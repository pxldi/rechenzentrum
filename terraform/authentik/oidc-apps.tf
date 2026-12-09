# =============================================================================
# OIDC Applications
#
# Apps that speak OpenID Connect themselves, rather than sitting behind the
# forward-auth proxy in forward-auth-apps.tf. Use this when the app has its own
# user model and its own API clients: forward-auth gates the whole hostname,
# which means a browser extension or a mobile app holding a bearer token gets an
# authentik redirect it cannot follow.
#
# Everything here is managed.
# =============================================================================

# --- Karakeep ---
#
# Karakeep's own login form is disabled (DISABLE_PASSWORD_AUTH), so this
# provider is the only thing that will issue it a session and no password is
# ever presented to Karakeep.
#
# That collapses two login surfaces into one. It does NOT yet mean the surviving
# one is hardened: as deployed, authentik has no MFA validation stage bound to
# default-authentication-flow, no reputation policy, and no rate limit at the
# Traefik layer -- webauthn.tf is entirely commented out. So today this is one
# unthrottled password form instead of two, which is the right shape and an
# unfinished job.
resource "authentik_provider_oauth2" "karakeep" {
  name      = "karakeep"
  client_id = "lwMBkkGObTNW7kYNLOOFYFL9ji7ReujXiCp4bjnQ"
  # Set explicitly rather than letting authentik generate one, because the same
  # value has to reach the app through SOPS. Supplied by the workflow from the
  # KARAKEEP_OIDC_CLIENT_SECRET repository secret; it is never in this file.
  client_secret = var.karakeep_oidc_client_secret

  authorization_flow  = data.authentik_flow.default-authorization-flow.id
  invalidation_flow   = data.authentik_flow.default-invalidation-flow.id
  authentication_flow = authentik_flow.authentication.uuid

  # Karakeep is handed one URL, OAUTH_WELLKNOWN_URL, and derives every endpoint
  # from the document it finds there. That document is per-application, so this
  # must stay per_provider rather than the global issuer.
  #
  # Without a signing key authentik falls back to signing id_tokens with HS256
  # using the client secret, and advertises only HS256 in its discovery
  # document. next-auth does not read that: openid-client keeps its default
  # id_token_signed_response_alg of RS256 and rejects the token with
  #
  #   unexpected JWT alg received, expected RS256, got: HS256
  #
  # after a completely successful authorization. Karakeep can be told otherwise
  # with OAUTH_ID_TOKEN_SIGNED_RESPONSE_ALG, but fixing the algorithm here is
  # the better half of the pair. This certificate is created and rotated by
  # authentik itself for exactly this purpose (authentik/crypto/apps.py, managed
  # goauthentik.io/crypto/jwt-managed).
  signing_key = data.authentik_certificate_key_pair.jwt.id

  # Left at authentik's default of hashed_user_id rather than user_email. `sub`
  # is what Karakeep stores as the account's provider id, so tying it to an
  # email address means changing an address orphans the account.
  issuer_mode                = "per_provider"
  include_claims_in_id_token = true

  # Must be set explicitly. The attribute is `optional + computed`, so leaving
  # it out does not inherit the value the admin UI would pick -- terraform sends
  # nothing and the API stores an empty list, which makes authentik reject the
  # authorize request with "Invalid grant_type for provider" and bounce the
  # browser straight back to the login page.
  grant_types = ["authorization_code", "refresh_token"]

  # next-auth builds the callback from the provider id, and Karakeep registers
  # its OIDC provider as `custom` (apps/web/server/auth.ts). Hence the path.
  # redirect_uri_type is what authentik already stores. Leaving it out made every
  # plan want to rewrite both URIs, because the provider sends the object without
  # it and reads it back set.
  allowed_redirect_uris = [
    {
      matching_mode     = "strict"
      redirect_uri_type = "authorization"
      url               = "https://links.${var.domain}/api/auth/callback/custom"
    },
  ]

  property_mappings = [
    for m in data.authentik_property_mapping_provider_scope.oidc : m.id
  ]
}

data "authentik_property_mapping_provider_scope" "oidc" {
  for_each   = toset(["openid", "email", "profile"])
  scope_name = each.value
}

resource "authentik_application" "karakeep" {
  name = "Karakeep"
  # The slug is load-bearing: it is what makes the discovery URL that
  # OAUTH_WELLKNOWN_URL in the app's config.env points at.
  slug              = "karakeep"
  protocol_provider = authentik_provider_oauth2.karakeep.id
  meta_launch_url   = "https://links.${var.domain}"
  meta_description  = "Bookmarks & Web Archive"
  meta_icon         = "https://cdn.jsdelivr.net/gh/selfhst/icons@main/png/karakeep.png"
  open_in_new_tab   = true
}

# Karakeep provisions an account for anyone who completes the OIDC flow. It has
# to: DISABLE_SIGNUPS refuses every first OAuth login rather than just unknown
# ones, so turning it on with the password form off locks the instance
# permanently (see the app's config.env).
#
# So the membership check lives here. Only members of this group can reach the
# application at all, and a login that authentik refuses never reaches Karakeep
# to be provisioned.
resource "authentik_group" "karakeep_users" {
  name         = "karakeep-users"
  is_superuser = false
}

resource "authentik_policy_binding" "karakeep_users" {
  target = authentik_application.karakeep.uuid
  group  = authentik_group.karakeep_users.id
  order  = 0
}

# --- Vault MCP, for claude.ai ---
#
# The OAuth client that a claude.ai custom connector uses to reach the vault
# MCP server (kubernetes/apps/chatops/vault). claude.ai does the authorization
# code flow with PKCE from Anthropic's servers and hands the access token to
# the MCP server, which verifies it against this provider's JWKS
# (images/homelab-mcp/src/oauth.py). The server therefore needs no secret, and
# the client is public: the id below is not a credential, the login and the
# group binding are.
resource "authentik_provider_oauth2" "vault_mcp" {
  name        = "vault-mcp"
  client_id   = "E2NX2npEUxw6ZTCRfGpCpA5iZmtsfabEXWcfngTz"
  client_type = "public"

  authorization_flow  = data.authentik_flow.default-authorization-flow.id
  invalidation_flow   = data.authentik_flow.default-invalidation-flow.id
  authentication_flow = authentik_flow.authentication.uuid

  # The MCP server checks iss against this provider's own issuer, so the
  # discovery document has to be the per-application one, same as Karakeep.
  # RS256 because the server verifies offline with the public key; HS256
  # would need the client secret a public client does not have.
  issuer_mode = "per_provider"
  signing_key = data.authentik_certificate_key_pair.jwt.id

  # claude.ai refreshes a token up to five minutes before it expires; with
  # authentik's default of five minutes every request would refresh.
  access_token_validity  = "hours=1"
  refresh_token_validity = "days=30"

  grant_types = ["authorization_code", "refresh_token"]

  # The one callback for claude.ai web, Desktop, mobile and Cowork.
  allowed_redirect_uris = [
    {
      matching_mode     = "strict"
      redirect_uri_type = "authorization"
      url               = "https://claude.ai/api/mcp/auth_callback"
    },
  ]

  # offline_access is what makes authentik issue a refresh token at all
  # (since 2024.2); claude.ai asks for it when the discovery document lists it.
  property_mappings = concat(
    [for m in data.authentik_property_mapping_provider_scope.oidc : m.id],
    [data.authentik_property_mapping_provider_scope.offline_access.id],
  )
}

data "authentik_property_mapping_provider_scope" "offline_access" {
  scope_name = "offline_access"
}

resource "authentik_application" "vault_mcp" {
  name = "Vault MCP"
  # The slug is the issuer: https://auth.<domain>/application/o/vault-mcp/,
  # which is OAUTH_ISSUER on the server and what the MCP server advertises
  # to claude.ai as its authorization server.
  slug              = "vault-mcp"
  protocol_provider = authentik_provider_oauth2.vault_mcp.id
  meta_description  = "The Obsidian vault, for claude.ai"
  meta_icon         = "https://cdn.jsdelivr.net/gh/selfhst/icons@main/png/obsidian.png"
}

# The vault is one person's notes. A separate group rather than
# rechenzentrum-users, so that the household accounts, which can start this
# flow with the public client id, are refused at the login.
resource "authentik_group" "vault_mcp_users" {
  name         = "vault-mcp-users"
  is_superuser = false
  users        = [data.authentik_user.pxldi.id]
}

resource "authentik_policy_binding" "vault_mcp_users" {
  target = authentik_application.vault_mcp.uuid
  group  = authentik_group.vault_mcp_users.id
  order  = 0
}

# --- Tandoor, Snacky, calendar and openGym MCP, for claude.ai ---
#
# The same arrangement as the vault's, one client per server: each server
# checks that a token's aud is its own client id, so a token issued for one
# connector is refused by the others. Tandoor's server checks tokens itself;
# Snacky's sits behind the gate in images/homelab-mcp/src/mcp_gate.
# openGym's server checks tokens itself, like Tandoor's.
locals {
  mcp_connectors = {
    tandoor-mcp = {
      client_id   = "QGbHNMokfArGxiq2I2AoeZbkqBpVvyr8d58D9Mhm"
      name        = "Tandoor MCP"
      description = "Recipes, meal plan and shopping list, for claude.ai"
      icon        = "https://cdn.jsdelivr.net/gh/selfhst/icons@main/png/tandoor-recipes.png"
    }
    snacky-mcp = {
      client_id   = "YDWJiIWVPrimLNEEiKrn68hJuUkbkwTMpIA9LNtI"
      name        = "Snacky MCP"
      description = "The nutrition log, for claude.ai"
      icon        = "https://cdn.jsdelivr.net/gh/selfhst/icons@main/png/grocy.png"
    }
    calendar-mcp = {
      client_id   = "DEuYsEASNNtWlMwviGPOBFof0oghFuwaK6VprRTv"
      name        = "Calendar MCP"
      description = "Nextcloud calendars and tasks, for claude.ai"
      icon        = "https://cdn.jsdelivr.net/gh/selfhst/icons@main/png/nextcloud.png"
    }
    opengym-mcp = {
      client_id   = "6wV32lCFNE3rvYBwASMcHlDTOKVFDgiiBjcpS7VX"
      name        = "openGym MCP"
      description = "Workouts, progression and weigh-ins, for claude.ai"
      icon        = "https://cdn.jsdelivr.net/gh/selfhst/icons@main/png/wger.png"
    }
  }
}

resource "authentik_provider_oauth2" "mcp_connector" {
  for_each = local.mcp_connectors

  name        = each.key
  client_id   = each.value.client_id
  client_type = "public"

  authorization_flow  = data.authentik_flow.default-authorization-flow.id
  invalidation_flow   = data.authentik_flow.default-invalidation-flow.id
  authentication_flow = authentik_flow.authentication.uuid

  issuer_mode = "per_provider"
  signing_key = data.authentik_certificate_key_pair.jwt.id

  access_token_validity  = "hours=1"
  refresh_token_validity = "days=30"

  grant_types = ["authorization_code", "refresh_token"]

  allowed_redirect_uris = [
    {
      matching_mode     = "strict"
      redirect_uri_type = "authorization"
      url               = "https://claude.ai/api/mcp/auth_callback"
    },
  ]

  property_mappings = concat(
    [for m in data.authentik_property_mapping_provider_scope.oidc : m.id],
    [data.authentik_property_mapping_provider_scope.offline_access.id],
  )
}

resource "authentik_application" "mcp_connector" {
  for_each = local.mcp_connectors

  name = each.value.name
  # The slug is the issuer, as for the vault: OAUTH_ISSUER on the server.
  slug              = each.key
  protocol_provider = authentik_provider_oauth2.mcp_connector[each.key].id
  meta_description  = each.value.description
  meta_icon         = each.value.icon
}

# These servers write (recipes, meal plans, log entries, events, tasks,
# workouts) with the one credential the server holds, so whoever passes this
# login writes as the owner. Same reason as vault-mcp-users for a group of its
# own.
resource "authentik_group" "mcp_connector_users" {
  name         = "mcp-connector-users"
  is_superuser = false
  users        = [data.authentik_user.pxldi.id]
}

resource "authentik_policy_binding" "mcp_connector_users" {
  for_each = local.mcp_connectors

  target = authentik_application.mcp_connector[each.key].uuid
  group  = authentik_group.mcp_connector_users.id
  order  = 0
}

# --- Anchor ---
#
# Notes app at keep.<domain> (kubernetes/apps/anchor). Its password sign-in is
# off, so this provider is its only login. Two clients run the flow: Anchor's
# server for the web (callback under /api/auth/oidc) and the Android app
# itself through AppAuth (anchor://oidc/callback), which then hands its access
# token to Anchor. The app cannot hold a secret, so the client is public and
# both sides use PKCE. The id below is not a credential; the login and the
# group binding are.
resource "authentik_provider_oauth2" "anchor" {
  name        = "anchor"
  client_id   = "4Yv7fkWuNmN0XigjKjKVWnef5W8gzrG2oPkbaNnM"
  client_type = "public"

  authorization_flow  = data.authentik_flow.default-authorization-flow.id
  invalidation_flow   = data.authentik_flow.default-invalidation-flow.id
  authentication_flow = authentik_flow.authentication.uuid

  # OIDC_ISSUER_URL in the app is the per-application issuer, and both
  # openid-client and AppAuth compare it with the discovery document. RS256
  # because a public client has no secret to verify HS256 with.
  issuer_mode                = "per_provider"
  signing_key                = data.authentik_certificate_key_pair.jwt.id
  include_claims_in_id_token = true

  grant_types = ["authorization_code", "refresh_token"]

  allowed_redirect_uris = [
    {
      matching_mode     = "strict"
      redirect_uri_type = "authorization"
      url               = "https://keep.${var.domain}/api/auth/oidc/callback"
    },
    {
      matching_mode     = "strict"
      redirect_uri_type = "authorization"
      url               = "anchor://oidc/callback"
    },
  ]

  property_mappings = [
    for m in data.authentik_property_mapping_provider_scope.oidc : m.id
  ]
}

resource "authentik_application" "anchor" {
  name = "Anchor"
  # The slug is the issuer: https://auth.<domain>/application/o/anchor/.
  slug              = "anchor"
  protocol_provider = authentik_provider_oauth2.anchor.id
  meta_launch_url   = "https://keep.${var.domain}"
  meta_description  = "Notes"
  meta_icon         = "https://cdn.jsdelivr.net/gh/ZhFahim/anchor@v0.18.1/web/public/icons/anchor_icon.png"
  open_in_new_tab   = true
}

data "authentik_user" "hannjo" {
  username = "hannjo"
}

# Anchor creates an active account for anyone who completes the flow, and the
# first one becomes its admin. So this binding decides who gets in, and pxldi
# has to log in first.
resource "authentik_group" "anchor_users" {
  name         = "anchor-users"
  is_superuser = false
  users = [
    data.authentik_user.pxldi.id,
    data.authentik_user.hannjo.id,
  ]
}

resource "authentik_policy_binding" "anchor_users" {
  target = authentik_application.anchor.uuid
  group  = authentik_group.anchor_users.id
  order  = 0
}

# --- Audiobookshelf ---
#
# Audiobooks and podcasts at listen.<domain> (kubernetes/apps/audiobookshelf).
# Audiobookshelf keeps its OIDC settings in its own database, so the client id
# and secret are entered once in its Settings > Authentication, not passed
# through SOPS. The secret is left for authentik to generate; read it from the
# provider in the admin UI.
#
# The server runs the flow for the web and for the phone apps. The apps open
# /auth/openid with PKCE and audiobookshelf://oauth as their redirect, and
# Audiobookshelf sends authentik its own /auth/openid/mobile-redirect, which
# then hands the code to the app. Neither the app scheme nor the app ever talks
# to authentik directly.
resource "authentik_provider_oauth2" "audiobookshelf" {
  name        = "audiobookshelf"
  client_id   = "2KML48Luyp8z1uEI4U9aXO4imXfmsEvoJwc03iPX"
  client_type = "confidential"

  authorization_flow  = data.authentik_flow.default-authorization-flow.id
  invalidation_flow   = data.authentik_flow.default-invalidation-flow.id
  authentication_flow = authentik_flow.authentication.uuid

  # Audiobookshelf's "Auto-populate" reads the per-application discovery
  # document, and it only verifies RS256.
  issuer_mode                = "per_provider"
  signing_key                = data.authentik_certificate_key_pair.jwt.id
  include_claims_in_id_token = true

  grant_types = ["authorization_code", "refresh_token"]

  # Audiobookshelf serves under its ROUTER_BASE_PATH, /audiobookshelf by
  # default, and builds the redirect from it ("Subfolder for redirect URLs" in
  # its settings).
  allowed_redirect_uris = [
    {
      matching_mode     = "strict"
      redirect_uri_type = "authorization"
      url               = "https://listen.${var.domain}/audiobookshelf/auth/openid/callback"
    },
    {
      matching_mode     = "strict"
      redirect_uri_type = "authorization"
      url               = "https://listen.${var.domain}/audiobookshelf/auth/openid/mobile-redirect"
    },
  ]

  property_mappings = [
    for m in data.authentik_property_mapping_provider_scope.oidc : m.id
  ]
}

resource "authentik_application" "audiobookshelf" {
  name = "Audiobookshelf"
  # The slug is the issuer: https://auth.<domain>/application/o/audiobookshelf/.
  slug              = "audiobookshelf"
  protocol_provider = authentik_provider_oauth2.audiobookshelf.id
  meta_launch_url   = "https://listen.${var.domain}"
  meta_description  = "Audiobooks & Podcasts"
  meta_icon         = "https://cdn.jsdelivr.net/gh/selfhst/icons@main/png/audiobookshelf.png"
  open_in_new_tab   = true
}

# Audiobookshelf auto-registers anyone who completes the flow (as a plain
# user; root stays the admin), so this binding decides who gets in.
resource "authentik_group" "audiobookshelf_users" {
  name         = "audiobookshelf-users"
  is_superuser = false
  users        = [data.authentik_user.pxldi.id]
}

resource "authentik_policy_binding" "audiobookshelf_users" {
  target = authentik_application.audiobookshelf.uuid
  group  = authentik_group.audiobookshelf_users.id
  order  = 0
}

# --- RomM ---
#
# ROM library at games.<domain> (kubernetes/apps/romm). Its password login and
# setup wizard are off, so this provider is its only login. The secret is set
# here rather than generated, because RomM reads it from romm-app (SOPS); the
# workflow passes the ROMM_OIDC_CLIENT_SECRET repository secret.
resource "authentik_provider_oauth2" "romm" {
  name          = "romm"
  client_id     = "fJsh8W2Go9STabIZoNOIhTwmGELaIYxlZ7phtvqD"
  client_type   = "confidential"
  client_secret = var.romm_oidc_client_secret

  authorization_flow  = data.authentik_flow.default-authorization-flow.id
  invalidation_flow   = data.authentik_flow.default-invalidation-flow.id
  authentication_flow = authentik_flow.authentication.uuid

  # RomM reads the per-application discovery document (OIDC_SERVER_METADATA_URL)
  # and authlib verifies the id_token against its JWKS, so RS256.
  issuer_mode                = "per_provider"
  signing_key                = data.authentik_certificate_key_pair.jwt.id
  include_claims_in_id_token = true

  grant_types = ["authorization_code", "refresh_token"]

  allowed_redirect_uris = [
    {
      matching_mode     = "strict"
      redirect_uri_type = "authorization"
      url               = "https://games.${var.domain}/api/oauth/openid"
    },
  ]

  # openid and profile from authentik; profile carries the groups claim RomM
  # maps to roles. email is RomM's own, see below.
  property_mappings = concat(
    [for k, m in data.authentik_property_mapping_provider_scope.oidc : m.id if k != "email"],
    [authentik_property_mapping_provider_scope.romm_email.id],
  )
}

# authentik's managed email mapping sends email_verified = false, and RomM
# refuses any login whose email is not verified when the provider advertises
# the claim. Accounts here are created by the admin, who sets the address, so
# this mapping asserts it. RomM matches a new login to an existing account by
# email only when that account has no OIDC subject yet, and with password login
# off every account is created through OIDC with one.
resource "authentik_property_mapping_provider_scope" "romm_email" {
  name        = "RomM: OpenID 'email' (verified)"
  scope_name  = "email"
  description = "Email address"
  expression  = <<-EOT
    return {
        "email": request.user.email,
        "email_verified": True,
    }
  EOT
}

resource "authentik_application" "romm" {
  name = "RomM"
  # The slug is the issuer: https://auth.<domain>/application/o/romm/.
  slug              = "romm"
  protocol_provider = authentik_provider_oauth2.romm.id
  meta_launch_url   = "https://games.${var.domain}"
  meta_description  = "Game Library"
  meta_icon         = "https://cdn.jsdelivr.net/gh/selfhst/icons@main/png/romm.png"
  open_in_new_tab   = true
}

# RomM maps these group names, from the groups claim, to its roles
# (OIDC_ROLE_ADMIN and OIDC_ROLE_VIEWER in the deployment) on every login.
# A member of either may open the application.
resource "authentik_group" "romm_admins" {
  name         = "romm-admins"
  is_superuser = false
  users        = [data.authentik_user.pxldi.id]
}

resource "authentik_group" "romm_users" {
  name         = "romm-users"
  is_superuser = false
}

resource "authentik_policy_binding" "romm_admins" {
  target = authentik_application.romm.uuid
  group  = authentik_group.romm_admins.id
  order  = 0
}

resource "authentik_policy_binding" "romm_users" {
  target = authentik_application.romm.uuid
  group  = authentik_group.romm_users.id
  order  = 1
}

# --- Aurral ---
#
# Music at aurral.<domain> (kubernetes/apps/media/aurral). It sat behind
# forward-auth until 2026-12-02, but Aurral Pocket, the phone app, calls /api
# with Aurral's own session and cannot follow an authentik redirect. So Aurral
# signs people in itself through this provider, and the route keeps only the
# LAN/tailnet gate.
#
# Public client: Aurral sends a PKCE S256 challenge, state and nonce on every
# login (backend/services/oidcAuth.ts) and supports
# OIDC_TOKEN_ENDPOINT_AUTH_METHOD=none, so no secret has to reach it. The id
# below is not a credential; the login and the group binding are. Pocket's own
# aurralpocket://sso redirect is handled by Aurral's server, so authentik only
# ever sees the one callback.
#
# The slug and the provider name are aurral-sso, not aurral, because the
# forward-auth application and provider held "aurral".
resource "authentik_provider_oauth2" "aurral" {
  # Provider names are unique across all provider types, and the forward-auth
  # proxy provider was called "aurral".
  name        = "aurral-sso"
  client_id   = "yOO02aOoGFx5LS3P4RYMLGFmPJh7wo7Rl5wlDprk"
  client_type = "public"

  authorization_flow  = data.authentik_flow.default-authorization-flow.id
  invalidation_flow   = data.authentik_flow.default-invalidation-flow.id
  authentication_flow = authentik_flow.authentication.uuid

  # OIDC_ISSUER is the per-application issuer, and openid-client verifies the
  # id_token with RS256 against its JWKS; a public client has no secret for
  # HS256.
  issuer_mode                = "per_provider"
  signing_key                = data.authentik_certificate_key_pair.jwt.id
  include_claims_in_id_token = true

  grant_types = ["authorization_code", "refresh_token"]

  allowed_redirect_uris = [
    {
      matching_mode     = "strict"
      redirect_uri_type = "authorization"
      url               = "https://aurral.${var.domain}/sso/callback"
    },
  ]

  # profile carries the groups claim that OIDC_GROUPS_CLAIM reads.
  property_mappings = [
    for m in data.authentik_property_mapping_provider_scope.oidc : m.id
  ]
}

resource "authentik_application" "aurral" {
  name = "Aurral"
  # The slug is the issuer: https://auth.<domain>/application/o/aurral-sso/.
  slug              = "aurral-sso"
  protocol_provider = authentik_provider_oauth2.aurral.id
  meta_launch_url   = "https://aurral.${var.domain}"
  meta_description  = "Music Discovery & Requests"
  meta_icon         = "https://cdn.jsdelivr.net/gh/selfhst/icons@main/png/aurral.png"
  open_in_new_tab   = true
}

# Aurral creates an account for anyone who completes the flow, so the same
# people who reached it through forward-auth may open it here.
resource "authentik_policy_binding" "aurral_users" {
  target = authentik_application.aurral.uuid
  group  = authentik_group.rechenzentrum_users.id
  order  = 0
}

# Aurral sets the role from the identity provider at every SSO login
# (OIDC_ADMIN_GROUPS), and an admin who signs in without it becomes a plain
# user. Members of this group stay admins.
resource "authentik_group" "aurral_admins" {
  name         = "aurral-admins"
  is_superuser = false
  users        = [data.authentik_user.pxldi.id]
}

# --- quest ---
#
# The kanban that replaced Planka (kubernetes/apps/quest), called schnipsel up
# to 0.3.2. It logs people in through this provider itself, with no
# forward-auth in front, because its API clients send bearer tokens. People
# open it at todo.<domain>; schnipsel.<domain> stays a house-only alias for API
# clients, so its callback stays registered. The secret is set here rather than
# generated, because quest reads it from quest-app (SOPS); the workflow passes
# it from the repository secret that still carries the old name.
#
# The rename keeps the provider, its client id, secret and callbacks, and the
# application's uuid, so the policy binding and everyone's subject stay. The
# slug is the issuer, so it moves to .../application/o/quest/ with the app's
# OIDC_ISSUER.
resource "authentik_provider_oauth2" "quest" {
  name          = "quest"
  client_id     = "WRJuTmjL2t1eSyhhuXkYbFyY8gqtJLE3gsG20U76"
  client_type   = "confidential"
  client_secret = var.quest_oidc_client_secret

  authorization_flow  = data.authentik_flow.default-authorization-flow.id
  invalidation_flow   = data.authentik_flow.default-invalidation-flow.id
  authentication_flow = authentik_flow.authentication.uuid

  # The app reads the per-application discovery document and verifies the
  # id_token against its JWKS, so RS256.
  issuer_mode                = "per_provider"
  signing_key                = data.authentik_certificate_key_pair.jwt.id
  include_claims_in_id_token = true

  grant_types = ["authorization_code", "refresh_token"]

  allowed_redirect_uris = [
    {
      matching_mode     = "strict"
      redirect_uri_type = "authorization"
      url               = "https://schnipsel.${var.domain}/auth/callback"
    },
    {
      matching_mode     = "strict"
      redirect_uri_type = "authorization"
      url               = "https://todo.${var.domain}/auth/callback"
    },
  ]

  property_mappings = [
    for m in data.authentik_property_mapping_provider_scope.oidc : m.id
  ]
}

resource "authentik_application" "quest" {
  name = "QUEST"
  # The slug is the issuer: https://auth.<domain>/application/o/quest/.
  slug              = "quest"
  protocol_provider = authentik_provider_oauth2.quest.id
  meta_launch_url   = "https://todo.${var.domain}"
  meta_description  = "Kanban"
  meta_icon         = "https://cdn.jsdelivr.net/gh/selfhst/icons@main/png/planka.png"
  open_in_new_tab   = true
}

# The same two people as Planka. The group and its members are in
# forward-auth-apps.tf.
resource "authentik_policy_binding" "quest_users" {
  target = authentik_application.quest.uuid
  group  = authentik_group.survivorlike_viewers.id
  order  = 0
}

# The rename to quest updates these objects in place. Without the moved
# blocks OpenTofu would destroy and recreate them, with a new application uuid.
moved {
  from = authentik_provider_oauth2.schnipsel
  to   = authentik_provider_oauth2.quest
}

moved {
  from = authentik_application.schnipsel
  to   = authentik_application.quest
}

moved {
  from = authentik_policy_binding.schnipsel_users
  to   = authentik_policy_binding.quest_users
}
