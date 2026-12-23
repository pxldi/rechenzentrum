"""The document server's tools against a fake Paperless API.

Needs the MCP SDK and pypdfium2, so it runs inside the homelab-mcp image (see the
image workflow) and is skipped where they are not installed. Like Paperless
since 3.5.1, the fake answers 400 to a Host that is not its public name.
"""

import asyncio
import base64
import importlib.util
import io
import json
import sys
import unittest
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "images/homelab-mcp/src"))

HAVE_SDK = all(importlib.util.find_spec(m) is not None for m in ("mcp", "httpx", "pydantic", "pypdfium2"))


class FakePaperless:
    def __init__(self):
        self.labels = {
            "correspondents": [{"id": 1, "name": "Stadtwerke", "document_count": 1}],
            "document_types": [{"id": 1, "name": "Rechnung", "document_count": 1}],
            # Two pages of tags: the third is only found by following `next`.
            "tags": [{"id": i, "name": n, "document_count": 0} for i, n in ((1, "Strom"), (2, "Steuer"), (3, "Neu"))],
        }
        self.doc = {
            "id": 7, "title": "scan_0001", "created": "2026-11-02", "added": "2026-11-03T08:00:00Z",
            "correspondent": None, "document_type": 1, "tags": [1], "content": "Abschlag  Strom\n" * 40, "notes": [{"note": "bezahlt"}],
        }
        self.calls = []

    def handle(self, request):
        import httpx

        path, method, q = request.url.path.removeprefix("/api"), request.method, request.url.params
        body = json.loads(request.content) if request.content else None
        self.calls.append((method, path, dict(q), body))
        if request.headers["host"] != "paperless.example.test":
            return httpx.Response(400, text="Bad Request")
        if request.headers["authorization"] != "Token t":
            return httpx.Response(401, json={"detail": "Invalid token."})
        kind = path.strip("/")
        if kind in self.labels and method == "GET":
            page = int(q["page"])
            rows = self.labels[kind][(page - 1) * 2 : page * 2]
            return httpx.Response(200, json={"results": rows, "next": "more" if len(self.labels[kind]) > page * 2 else None})
        if path == "/tags/" and method == "POST":
            return httpx.Response(201, json={"id": 9, **body})
        if path == "/documents/" and method == "GET":
            return httpx.Response(200, json={"results": [self.doc]})
        if path == "/documents/7/" and method == "GET":
            return httpx.Response(200, json=self.doc)
        if path == "/documents/7/" and method == "PATCH":
            self.doc = {**self.doc, **body}
            return httpx.Response(200, json=self.doc)
        if path == "/documents/7/preview/":
            import pypdfium2

            pdf, out = pypdfium2.PdfDocument.new(), io.BytesIO()
            pdf.new_page(595, 842)
            pdf.save(out)
            return httpx.Response(200, content=out.getvalue())
        return httpx.Response(404, json={"detail": "Not found."})


@unittest.skipUnless(HAVE_SDK, "needs the MCP SDK (run inside the homelab-mcp image)")
class PaperlessToolsTest(unittest.TestCase):
    def setUp(self):
        import httpx

        from paperless_mcp import server

        self.s = server
        self.fake = FakePaperless()
        transport = httpx.MockTransport(self.fake.handle)
        real = httpx.AsyncClient
        for p in (
            mock.patch.object(server, "TOKEN", "t"),
            mock.patch.object(server, "PUBLIC_URL", "https://paperless.example.test"),
            mock.patch.object(server.httpx, "AsyncClient", lambda **kw: real(transport=transport, **kw)),
        ):
            p.start()
            self.addCleanup(p.stop)

    def call(self, name, /, **args):
        """Through the SDK, so defaults, limits and result conversion are the real ones."""
        return asyncio.run(self.s.mcp.call_tool(name, args))

    def data(self, name, /, **args):
        # A tool that returns a list answers structured, one that returns a dict as JSON text.
        out = self.call(name, **args)
        return out.structured_content["result"] if out.structured_content else json.loads(out.content[0].text)

    def writes(self):
        return [c for c in self.fake.calls if c[0] != "GET"]

    def test_search_names_the_labels(self):
        hit = self.data("search_documents", query="strom")[0]
        self.assertEqual((hit["document_type"], hit["tags"]), ("Rechnung", ["Strom"]))
        self.assertEqual(hit["url"], "https://paperless.example.test/documents/7/details")
        self.assertLessEqual(len(hit["snippet"]), 240)

    def test_list_filters_by_name(self):
        self.data("list_documents", tag="neu")
        self.assertEqual([c[2]["tags__id__all"] for c in self.fake.calls if c[1] == "/documents/"], ["3"])

    def test_get_document_cuts_the_text(self):
        out = self.data("get_document", document_id=7, max_chars=200)
        self.assertEqual((len(out["text"]), out["truncated"], out["notes"]), (200, True, ["bezahlt"]))

    def test_labels_follow_pages(self):
        self.assertEqual([t["name"] for t in self.data("list_labels")["tags"]], ["Strom", "Steuer", "Neu"])

    def test_page_is_an_image(self):
        out = self.call("get_document_page", document_id=7, dpi=60).content[0]
        self.assertEqual((out.type, out.mime_type), ("image", "image/jpeg"))
        self.assertTrue(base64.b64decode(out.data).startswith(b"\xff\xd8"))

    def test_update_keeps_other_tags_and_returns_the_old_values(self):
        out = self.data("update_document", document_id=7, title="Stromabschlag November", correspondent="stadtwerke", add_tags=["Neu"])
        self.assertEqual(self.writes(), [("PATCH", "/documents/7/", {}, {"title": "Stromabschlag November", "correspondent": 1, "tags": [1, 3]})])
        self.assertEqual(out["tags"], ["Strom", "Neu"])
        self.assertEqual(out["before"], {"correspondent": None, "tags": ["Strom"], "title": "scan_0001"})

    def test_remove_tag(self):
        self.assertEqual(self.data("update_document", document_id=7, remove_tags=["Strom"])["tags"], [])

    def test_unknown_or_empty_change_writes_nothing(self):
        from mcp.server.mcpserver.exceptions import ToolError

        for args in ({"add_tags": ["Gibtsnicht"]}, {}):
            with self.assertRaises(ToolError):
                self.call("update_document", document_id=7, **args)
        self.assertEqual(self.writes(), [])

    def test_create_tag(self):
        self.assertEqual(self.data("create_tag", name="Garantie"), {"id": 9, "name": "Garantie"})

    def test_only_the_two_write_tools_are_not_read_only(self):
        tools = asyncio.run(self.s.mcp.list_tools())
        self.assertEqual({t.name for t in tools if not t.annotations.read_only_hint}, {"update_document", "create_tag"})


if __name__ == "__main__":
    unittest.main()
