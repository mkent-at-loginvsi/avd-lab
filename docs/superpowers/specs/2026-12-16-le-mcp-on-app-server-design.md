# Host le-mcp on the app server and register it in the MCP gateway

## Intent
`le-mcp` is the user's Login Enterprise MCP server (Python, stdio, `/Users/mkent/Documents/projects/Work/LoginVSI/projects/le-mcp`).
It runs on their laptop today. Move it to the app server as another Docker app and register it in the Context Forge
gateway, so any AI agent on `admin_source_cidr` reaches Login Enterprise through the gateway's one authenticated HTTPS
endpoint. This follows `2026-12-15-app-server-mcp-gateway-design.md` (the app server and gateway already exist).
It is a one-time move: the user does not expect to change `le-mcp` often and will give it its own repo later.

## Goals
- `le-mcp` becomes an optional app on the app server: `apps=openemr,le-mcp` (same mechanism as OpenEMR).
- The gateway knows it as an MCP server after every deploy (registered automatically, idempotent).
- Writes are on (the user needs them), controlled by a Semaphore variable. The Login Enterprise token is optional at deploy time (a new lab has no appliance yet, so no token): it lives in the gateway (not in cloud-init, Terraform or the repo; the gateway keeps it unencrypted in its own database on the VM), and can be added or changed later without replacing the VM (see Revision 1).
- Nothing about the move needs the laptop afterwards; the local project folder is left untouched.

## Non-goals / anti-goals
- No new public port: `le-mcp` is reachable only from the gateway over a Docker network, never from the internet or the AVD VNet.
- No per-agent authorization beyond the gateway's own login/JWT; no token rotation; no write policy inside the gateway.
- No separate repo, CI or image registry for `le-mcp` (user's later step). No changes to the LE appliance stack.
- Failure even if it works: the LE token or API spec leaking (the token must never be committed, logged, put in cloud-init, compose files or Terraform state),
  registration silently not happening, or a missing token blocking a deploy.

## Constraints
- `avd-lab` is a PUBLIC GitHub repo (`mkent-at-loginvsi/avd-lab`, branch `main`). The user explicitly accepted that `le_mcp/server.py`
  and the 1.3 MB Login Enterprise `openapi.json` become public. The token is not in any file.
- Cloud-init (`custom_data`) is limited to 64 KB, so the source cannot be embedded; the VM must fetch it.
- `le-mcp` is stdio-only today (`mcp.run()`), uses `mcp.server.mcpserver.MCPServer` (`mcp` 2.3.0, supports `transport="streamable-http"`) and `httpx`.
  Its env: `LE_BASE_URL`, `LE_TOKEN` (or `LE_CLIENT_ID`/`LE_CLIENT_SECRET`), `LE_ALLOW_WRITES`, `LE_VERIFY_TLS`, `LE_API_VERSION`, `LE_OPENAPI`.
- The LE appliance is `https://leappliance.eastus.cloudapp.azure.com` (self-signed certificate); its firewall currently allows 443 from anywhere.
  If that is ever restricted, the app server's public IP must be allowed (not part of this work).
- The gateway (Context Forge v1.1.3) registers MCP servers by URL over SSE or streamable HTTP, through its API (`/docs` on the gateway).
- Reuse the existing framework: `modules/apps`, `appserver/tests/check.sh`, Semaphore environment `appserver` (id 2), templates 10/11.

## Approaches considered
- **A. Copy `le-mcp` into the avd-lab repo; the VM builds it from GitHub (chosen by the user).** No credentials; simplest. Cost: code and spec are public; a copy until the user's own repo exists.
- B. Same, but fetch the OpenAPI spec from the appliance at start. Only the Python goes public, but needs an unverified assumption about the appliance and more code change.
- C. New private repo, VM clones with a read-only token (Semaphore secret). Nothing public, one more secret to manage.
- D. CI builds an image into GHCR. Overkill for a one-time move.
Transport: serve streamable HTTP natively (small code change) rather than wrapping stdio with a bridge.

## Design (A)
- **Source in the repo:** `appserver/apps/le-mcp/` containing `Dockerfile`, `pyproject.toml`, `le_mcp/server.py`, `le_mcp/openapi.json`, a short README. Copied from the local project;
  the only code change is in `main()`: env `LE_TRANSPORT` (default `stdio`; `streamable-http` serves on `0.0.0.0:${LE_PORT:-8000}`; the builder handles the MCP library's host-header/DNS-rebinding checks so requests addressed to `le-mcp:8000` work).
  The Dockerfile: Python 3.12 slim, `pip install .`, `LE_TRANSPORT=streamable-http`, runs `python -m le_mcp.server`.
- **Compose project `le-mcp`:** one service `le-mcp`, `build:` context is the public git URL `https://github.com/mkent-at-loginvsi/avd-lab.git#<ref>:appserver/apps/le-mcp`
  (`le_mcp_source_ref`, default `main`), `restart: unless-stopped`, `env_file: app.env`, no published ports.
  `git` is installed by cloud-init so the build can fetch the context.
- **Shared network:** start.sh creates the Docker network `appnet` once (`docker network inspect appnet || docker network create appnet`) before any app. The gateway compose attaches its `gateway` service to `appnet`
  as well as its default network; `le-mcp` attaches only to `appnet`. The gateway reaches it at `http://le-mcp:8000/mcp`. The gateway's trusted-proxy subnet setting is unchanged.
- **Variables (Terraform root + module):** `apps` accepts `le-mcp`; `le_base_url` (default `https://leappliance.eastus.cloudapp.azure.com`),
  `le_allow_writes` (string `"1"`/`"0"`, default `"1"`), `le_verify_tls` (default `"0"`), `le_api_version` (default `v8-preview`), `le_mcp_source_ref` (default `main`).
  There is no token variable in Terraform at all (Revision 1): the token never reaches cloud-init, `app.env` or Terraform state.
- **Semaphore:** `le_token` is an optional encrypted Secret the user adds to environment `appserver` once the appliance exists; `le_base_url`, `le_allow_writes`, `le_verify_tls` are survey fields with working defaults. Survey default for `apps` is `openemr,le-mcp`.
- **Registration (Ansible `deploy.yml`):** when `le-mcp` is in `apps`, after the gateway `/health` is OK: log in to the gateway as the platform admin (`gateway_admin_email` / `gateway_admin_password`) over `https://<ip>:8443` with `validate_certs: false`,
  look up gateway entries named `login-enterprise`, and create it if missing (`url=http://le-mcp:8000/mcp`, transport streamable HTTP); if it exists, leave it (Revision 1 adds the token update below). Retries while `le-mcp` is still building.
  Failure to register fails the task visibly (a re-run is safe) and the final message says how to register by hand. `no_log` on anything carrying a password or token.
- **Docs/tests:** README section; `check.sh` extended (compose renders and passes `docker compose config`, no published ports, attaches only to `appnet`, no `LE_TOKEN` anywhere in the render, `apps=[le-mcp]` renders with no token input (Revision 1; the earlier hostile-token round-trip test no longer applies),
  gateway compose still valid with `appnet`); a local test starts the HTTP server and checks an MCP `initialize` plus `tools/list` return the expected 13 tools.

## Revision 1 (user chose "Option 2", 2026-12-16): the token lives in the gateway, not on the VM
Why: on a new lab build the Login Enterprise appliance, and so its System Access Token, does not exist yet; the app server must deploy without it, and adding the token later must not replace the VM.
- **le-mcp reads the token per request.** In `server.py`, the Login Enterprise token is taken from (1) the `Authorization: Bearer <token>` header of the incoming MCP request (the MCP library exposes request headers to tools through the `Context` object, `ctx.headers`, `None` on stdio),
  else (2) the `LE_TOKEN` env var (still supported; this keeps local stdio use unchanged), else (3) `LE_CLIENT_ID`/`LE_CLIENT_SECRET` as today. With none of them, tools return a clear error saying no Login Enterprise token is configured (rather than crashing),
  `tools/list` and registration still work. The header token is used for that request only and is never logged.
- **The gateway forwards it.** Context Forge registers a server with `auth_type: "bearer"` and `auth_token`; it keeps the token in its own database (Context Forge v1.1.3 stores the gateway-level value as a plain JSON field, so it is NOT encrypted at rest; per-tool copies are encoded) and sends `Authorization: Bearer <token>` to le-mcp on discovery and on every tool call.
- **Registration (Ansible) handles the token:** if the Semaphore Secret `le_token` is non-empty, register `login-enterprise` with `auth_type: bearer`, `auth_token: <le_token>`; if the entry already exists, update it in place with `PUT /v1/gateways/{id}` (`GatewayUpdate`, same fields)
  on every run (the gateway masks the stored token, so "changed?" cannot be detected; an idempotent update is harmless). If `le_token` is empty, register without auth, and if an entry exists leave it as is (a token added by hand in the gateway's `/admin` is not erased).
  The final message says whether a token is configured and, if not, how to add it (set `le_token`, re-run the deploy; or paste it in the gateway's admin page).
- **Consequences:** `le_token` is removed from the Terraform module/root variables, `app.env`, the cloud-init document, `tests/render`, and `deploy.yml`'s `tf_vars`; it exists only as an Ansible variable used by `register-le-mcp.yml` (`no_log`). The `validate` tag no longer requires it.
  Adding, rotating or removing the token never changes cloud-init, so it never replaces the VM. The gateway database (and with it the stored token) is lost whenever the VM is replaced for another reason; the next deploy re-registers it from the Secret.
- **Anti-goals:** the token must not appear in the Ansible output, Terraform state/plan, cloud-init, any file in the repo, or le-mcp's logs; le-mcp must not echo request headers.
- **Left to the builder:** how `Context` is injected into the `_request` helper so every tool (curated and discovery) uses the per-request token (ideally one small change in `_request`/`_Auth`, not per tool); keeping the `httpx` client/OAuth refresh behaviour for the env-based modes;
  the exact `GatewayUpdate` payload (a partial update must not wipe the URL/transport) and that the gateway accepts a bearer token update on an existing entry.

## Calls I made (correct any)
`le-mcp` is an optional app (`apps`), not always-on; streamable HTTP via env switch, stdio stays default; shared Docker network `appnet`; registration from the playbook through the gateway API with admin login;
writes default on, TLS verification default off (matches the user's current local config); source ref `main`; the local project folder is not modified; the copy in avd-lab becomes the maintained source until the user's own repo.

Added after the builder check (my calls):
- **SSRF:** Context Forge v1.1.3 blocks private destinations by default (`SSRF_ALLOW_PRIVATE_NETWORKS=false`, `SSRF_ALLOW_LOCALHOST=false`), so
  registering `http://le-mcp:8000/mcp` (a Docker 172.x address) would be refused. Fix, as narrow as possible: pin `appnet` to its own subnet
  (`172.30.0.0/24`, distinct from the gateway's default network `172.29.0.0/24`) and set the gateway env `SSRF_ALLOWED_NETWORKS` to exactly that CIDR
  (list format as the settings class expects, builder to confirm). Private networks stay blocked in general. This is the only change to the gateway's settings besides attaching to `appnet`.
- **Semaphore reaches the gateway:** confirmed by the first two deploys (Semaphore's own `/health` probe on `https://<ip>:8443` succeeded in tasks 38 and 39), because Semaphore runs from the user's admin network.
  If that ever changes, registration fails visibly and the final message gives the manual steps.
- **Pin `mcp==2.3.0`** in the copied `pyproject.toml` (the code needs the 2.x `MCPServer`). The spec stays at `le_mcp/openapi.json` (where `server.py` already looks for it); the builder makes sure the Docker image contains it (package data or copying the directory) so no path logic changes.
- **State across deploys:** any change to `apps` or other app settings (not the token, Revision 1) changes cloud-init and replaces the VM (gateway database included), so registration is simply recreated; a re-run with no changes leaves the VM and the registration alone. No deregistration when `le-mcp` is removed from `apps` (the VM is replaced anyway).
- **Order in `start.sh`:** `appnet` is created before any app starts.

## Left to the builder
Exact Dockerfile, how `MCPServer` takes host/port and allowed hosts, the gateway's registration API shape in v1.1.3 (paths, payload, auth header, whether a transport value is required), health/readiness wait before registering,
exact network and alias details, test mechanics.

## Verification
`bash appserver/tests/check.sh`, `terraform validate/fmt`, `ansible-playbook --syntax-check` plus the `validate` tag test, a local HTTP-transport smoke test. A real deploy needs the user's yes (it replaces the VM again);
afterwards check the gateway lists `login-enterprise` with its tools and a tool call succeeds.
