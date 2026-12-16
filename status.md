# avd-lab status

Last updated: 2026-12-16. Covers the app server (`appserver/`): Context Forge MCP gateway, optional OpenEMR, optional `le-mcp`.
Design and plans: `docs/superpowers/specs/` and `docs/superpowers/plans/` (the `.progress.md` files are the decision ledgers).

## Current state

| Piece | State |
|---|---|
| App server VM (`vm-appserver`, Standard_D4as_v4, eastus, peered to the AVD VNet) | Deployed via Semaphore template `App Server - Deploy` (task 40, `apps=openemr,le-mcp`), succeeded in about 13 minutes |
| MCP gateway (IBM Context Forge v1.1.3, nginx TLS on 8443) | Healthy. Admin UI works, post-login redirect stays on `https://` (confirmed by the owner) |
| OpenEMR 7.0.3 | Running, login page answers |
| `le-mcp` (Login Enterprise MCP server) | Built on the VM from this repo, registered in the gateway as `login-enterprise`, 13 tools |
| Login Enterprise token | Set by hand in the gateway admin page (not through Semaphore yet). Lost if the VM is replaced |
| GitHub `main` | `90bedde` (local checkout in sync) |

## Verified on the real deployment (2026-12-16)
- Gateway `/health` healthy; `/admin` requires auth.
- Through the gateway at `/mcp`: `initialize`, `tools/list` (13 tools, names prefixed `login-enterprise-`), `connection_check` (reaches the appliance, authenticated call OK), `list_tests` (real data).
- Write through the gateway: `Configuration_UpdateAccount` on the first test account set Custom5 to a test value (HTTP 204, read back confirmed, other fields unchanged).
- The appliance rejects bad tokens with 401, so a successful call proves the stored token reached it.

## Not verified yet
- Adding the token through the Semaphore Secret `le_token` plus a re-run of the deploy (update in place, no VM replacement). Tested only against a fake gateway.
- park/unpark restart of the apps, destroy when the AVD lab is gone, rebuild of `le-mcp` after a failed first build (remedy: run `Labs - Park` then `Labs - Unpark`).
- A wrong or expired token is not detected at deploy time (use `connection_check` through the gateway).

## How to operate
- Deploy: Semaphore template 10 `App Server - Deploy`. Survey: `apps` (`openemr,le-mcp`), `vm_size`, `dns_hostname`, `mcp_gateway_version`, `openemr_version`, `peer_to_avd`, `le_allow_writes`, `le_verify_tls`, `le_base_url`. Passwords are encrypted Secrets in the Semaphore environment `appserver`.
- Add the Login Enterprise token: add Secret `le_token` (extra variable) to environment `appserver` and re-run the deploy, or paste it in the gateway admin page (MCP Servers, `login-enterprise`, edit, Bearer Token). See README.
- Changing `apps` or any `le_*` setting except the token replaces the VM (gateway database and OpenEMR data are recreated; the deploy registers `login-enterprise` again).
- Connect a client: `https://<app server host>:8443/mcp` with a gateway API token as bearer (self-signed certificate; reachable only from `admin_source_cidr`).

## Decisions
- One VM, one Docker Compose project per app (`/opt/appserver/apps/<app>/`); the gateway is always on, OpenEMR and `le-mcp` are optional.
- Context Forge is the MCP gateway; the app server replaces the old OpenEMR-only stack. Network `10.80.0.0/16`, peered to the AVD VNet; an explicit NSG deny keeps the AVD VNet away from 22/8443.
- `le-mcp` is copied into this public repo and built on the VM from GitHub (owner accepted that `server.py` and `openapi.json` are public). It is a one-time copy; it moves to its own repo later.
- `le-mcp` has no published port. It sits on a private Docker network `appnet` (172.30.0.0/24) shared with the gateway, and the gateway may call only that subnet (`SSRF_ALLOWED_NETWORKS`).
- Writes are on by default (`le_allow_writes=1`), controlled by a Semaphore survey variable.
- The Login Enterprise token is optional at deploy time and is not in cloud-init, Terraform or the repo. `le-mcp` reads it per request from the Bearer header the gateway forwards (then `LE_TOKEN`, then client credentials). Reason: a new lab has no appliance yet, and adding the token must not replace the VM.
- Context Forge v1.1.3 keeps the gateway-level token unencrypted in its own database on the VM. Accepted for a lab; documented in the README.
- le-mcp starts before OpenEMR (registration waits for it); registration retries for 60 x 10 s.
- Passwords are encrypted Semaphore Secrets, never typed per run and never in the repo.
- Full rulings, with costs if wrong, are in the `.progress.md` ledgers.

## Known limits and deferred minors
- Token update has no retry if `le-mcp` is still starting (re-run fixes it).
- A 409 that is not a name clash (same URL registered under another name) gives an unreadable error.
- With an existing entry and no `le_token`, the final message does not say whether a token is configured.
- A null (rather than empty) `le_token` would break the playbook.
- Verbose Ansible (`-vvvv`) prints extra variables, token included.
- Some tests are weaker than they read: the fake gateway proves its own merge logic, the smoke test uses one session, the log check is weak at default log level.
- Earlier deferred: nginx caches the upstream IP; `tls.key` is mode 0644; the unknown-app message always starts "Unknown app(s) []"; root `apps` is a string; OpenEMR port 80 is published; no per-app port-collision check.

## Housekeeping
- A 30-day gateway API token was created for testing on 2026-12-16 and shared in a chat session. Revoke it in the gateway admin page.
- The Azure service principal secret was printed into an earlier session once; rotate it.
- One test value (Custom5) is left on the first Login Enterprise test account; clear it if unwanted.
