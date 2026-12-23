"""Document tools over the Paperless-ngx REST API (token auth), for ChatGPT.

ChatGPT reaches this server through OpenAI's tunnel-client, which runs beside
it in the pod, so there is no OAuth here: the Deployment binds it to the pod's
loopback (HOST=127.0.0.1) and only the tunnel can call it.

It can change a document's title, correspondent, type and tags, and create a
tag. It has no tool that deletes, uploads or replaces a file. What it may see
and change beyond that is up to the Paperless user the token belongs to.
"""

import base64
import io
import os
from typing import Any

import httpx
import pypdfium2
from mcp.server import MCPServer
from mcp.types import ImageContent, ToolAnnotations
from pydantic import Field

from serve import guarded

mcp = MCPServer("paperless")

BASE_URL = os.environ.get("PAPERLESS_URL", "http://paperless.paperless.svc.cluster.local").rstrip("/")
TOKEN = os.environ.get("PAPERLESS_TOKEN", "")
PUBLIC_URL = os.environ.get("PAPERLESS_PUBLIC_URL", "").rstrip("/")

# ChatGPT asks before a tool that is not marked read-only.
READ = ToolAnnotations(read_only_hint=True, open_world_hint=False)
WRITE = ToolAnnotations(read_only_hint=False, destructive_hint=False, open_world_hint=False)


def _headers() -> dict[str, str]:
    headers = {"Authorization": f"Token {TOKEN}", "Accept": "application/json; version=10"}
    # Since 3.5.1 Paperless answers 400 to any Host but the one in its own
    # PAPERLESS_URL, and the Service name is not that one.
    if PUBLIC_URL:
        headers["Host"] = httpx.URL(PUBLIC_URL).netloc.decode()
    return headers


def _client() -> httpx.AsyncClient:
    if not TOKEN:
        raise RuntimeError("PAPERLESS_TOKEN is not set")
    return httpx.AsyncClient(base_url=f"{BASE_URL}/api", headers=_headers(), timeout=30.0)


def _check(r: httpx.Response) -> None:
    # Paperless says in the body what was wrong; raise_for_status would hide it.
    if r.status_code >= 400:
        raise RuntimeError(f"Paperless answered {r.status_code}: {r.text[:600]}")


async def _get(path: str, **params: Any) -> Any:
    async with _client() as c:
        r = await c.get(path, params=params)
    _check(r)
    return r.json()


async def _send(method: str, path: str, body: dict) -> Any:
    async with _client() as c:
        r = await c.request(method, path, json=body)
    _check(r)
    return r.json()


async def _all(kind: str) -> list[dict]:
    """Every correspondent, document type or tag, across pages."""
    items: list[dict] = []
    page = 1
    while True:
        data = await _get(f"/{kind}/", page_size=200, page=page)
        items += data.get("results", [])
        if not data.get("next"):
            return items
        page += 1


async def _lookups() -> dict[str, dict[int, str]]:
    return {k: {x["id"]: x["name"] for x in await _all(k)} for k in ("correspondents", "document_types", "tags")}


def _summary(d: dict, lk: dict[str, dict[int, str]], snippet: int = 0) -> dict:
    out = {
        "id": d["id"],
        "title": d.get("title"),
        "created": (d.get("created") or "")[:10],
        "added": (d.get("added") or "")[:10],
        "correspondent": lk["correspondents"].get(d.get("correspondent")),
        "document_type": lk["document_types"].get(d.get("document_type")),
        "tags": [lk["tags"].get(t, str(t)) for t in d.get("tags") or []],
        "asn": d.get("archive_serial_number"),
        "url": f"{PUBLIC_URL}/documents/{d['id']}/details" if PUBLIC_URL else None,
    }
    if snippet:
        out["snippet"] = " ".join((d.get("content") or "").split())[:snippet]
    return out


def _id_by_name(table: dict[int, str], name: str, kind: str) -> int:
    wanted = name.strip().lower()
    for i, n in table.items():
        if n.lower() == wanted:
            return i
    raise RuntimeError(f"no {kind} named {name!r}; known: {sorted(table.values())}")


# --- read tools ------------------------------------------------------------


@mcp.tool(annotations=READ)
@guarded(httpx.HTTPError, RuntimeError)
async def search_documents(
    query: str = Field(..., description="Full-text query over titles and OCR text, e.g. 'Rechnung Objektiv' or 'Krankenkasse 2026'."),
    limit: int = Field(10, ge=1, le=50),
) -> list[dict]:
    """Full-text search, best matches first, with a short snippet of each document's text."""
    lk = await _lookups()
    data = await _get("/documents/", query=query, page_size=limit)
    return [_summary(d, lk, snippet=240) for d in data.get("results", [])]


@mcp.tool(annotations=READ)
@guarded(httpx.HTTPError, RuntimeError)
async def list_documents(
    correspondent: str = Field("", description="Filter by correspondent name."),
    document_type: str = Field("", description="Filter by document type name, e.g. 'Rechnung'."),
    tag: str = Field("", description="Filter by tag name."),
    limit: int = Field(20, ge=1, le=100),
) -> list[dict]:
    """Newest documents first, optionally filtered by correspondent, type or tag."""
    lk = await _lookups()
    params: dict[str, Any] = {"ordering": "-created", "page_size": limit}
    if correspondent:
        params["correspondent__id"] = _id_by_name(lk["correspondents"], correspondent, "correspondent")
    if document_type:
        params["document_type__id"] = _id_by_name(lk["document_types"], document_type, "document type")
    if tag:
        params["tags__id__all"] = _id_by_name(lk["tags"], tag, "tag")
    data = await _get("/documents/", **params)
    return [_summary(d, lk) for d in data.get("results", [])]


@mcp.tool(annotations=READ)
@guarded(httpx.HTTPError, RuntimeError)
async def get_document(
    document_id: int,
    max_chars: int = Field(6000, ge=200, le=40000, description="How much of the OCR text to return."),
) -> dict:
    """One document with its metadata, notes and (the start of) its full text."""
    lk = await _lookups()
    d = await _get(f"/documents/{document_id}/")
    out = _summary(d, lk)
    text = d.get("content") or ""
    out["text"] = text[:max_chars]
    out["truncated"] = len(text) > max_chars
    out["notes"] = [n.get("note") for n in d.get("notes") or []]
    return out


@mcp.tool(annotations=READ)
@guarded(httpx.HTTPError, RuntimeError)
async def list_labels() -> dict:
    """Every correspondent, document type and tag, with document counts where Paperless reports them."""
    return {
        kind: [{"name": x["name"], "documents": x.get("document_count")} for x in await _all(kind)]
        for kind in ("correspondents", "document_types", "tags")
    }


@mcp.tool(annotations=READ)
@guarded(httpx.HTTPError, RuntimeError)
async def get_document_page(
    document_id: int,
    page: int = Field(1, ge=1, description="1-based page number."),
    dpi: int = Field(120, ge=60, le=250, description="Render resolution; 120 reads fine, 250 for small print."),
) -> ImageContent:
    """One page of a document as a picture. For a stamp, a table or a layout the
    OCR text does not carry; get_document is enough for plain text."""
    async with _client() as c:
        r = await c.get(f"/documents/{document_id}/preview/")
    _check(r)
    jpeg = io.BytesIO()
    # pypdfium2's PdfiumError is a RuntimeError, so a file that is not a PDF is reported as such.
    with pypdfium2.PdfDocument(r.content) as doc:
        if page > len(doc):
            raise RuntimeError(f"document {document_id} has {len(doc)} page(s)")
        doc[page - 1].render(scale=dpi / 72).to_pil().convert("RGB").save(jpeg, "JPEG")
    return ImageContent(type="image", data=base64.b64encode(jpeg.getvalue()).decode(), mime_type="image/jpeg")


# --- write tools -----------------------------------------------------------


@mcp.tool(annotations=WRITE)
@guarded(httpx.HTTPError, RuntimeError)
async def update_document(
    document_id: int,
    title: str | None = Field(None, min_length=1, max_length=128),
    correspondent: str | None = Field(None, description="Correspondent name; must exist (see list_labels)."),
    document_type: str | None = Field(None, description="Document type name; must exist (see list_labels)."),
    add_tags: list[str] = Field(default_factory=list, description="Tag names to add; must exist, create_tag first if not."),
    remove_tags: list[str] = Field(default_factory=list, description="Tag names to take off. Tags not named here stay."),
) -> dict:
    """Change a document's title, correspondent, type or tags. Only given fields
    change. Returns the values from before, so a change can be undone."""
    lk = await _lookups()
    body: dict[str, Any] = {}
    if title is not None:
        body["title"] = title
    if correspondent is not None:
        body["correspondent"] = _id_by_name(lk["correspondents"], correspondent, "correspondent")
    if document_type is not None:
        body["document_type"] = _id_by_name(lk["document_types"], document_type, "document type")
    add = [_id_by_name(lk["tags"], t, "tag") for t in add_tags]
    remove = {_id_by_name(lk["tags"], t, "tag") for t in remove_tags}
    if not (body or add or remove):
        raise RuntimeError("nothing to change: give a title, correspondent, document_type, add_tags or remove_tags")
    old = await _get(f"/documents/{document_id}/")
    if add or remove:
        # Paperless takes the whole list, so start from the one it has.
        body["tags"] = [t for t in dict.fromkeys([*(old.get("tags") or []), *add]) if t not in remove]
    before = _summary(old, lk)
    after = _summary(await _send("PATCH", f"/documents/{document_id}/", body), lk)
    return {**after, "before": {k: before[k] for k in sorted(body)}}


@mcp.tool(annotations=WRITE)
@guarded(httpx.HTTPError, RuntimeError)
async def create_tag(name: str = Field(..., min_length=1, max_length=128)) -> dict:
    """Create a tag, without an auto-matching rule."""
    t = await _send("POST", "/tags/", {"name": name, "matching_algorithm": 0})
    return {"id": t["id"], "name": t["name"]}
