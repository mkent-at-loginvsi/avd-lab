# le-mcp on the App Server Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Host the user's Login Enterprise MCP server (`le-mcp`) as an optional Docker app on the app server and register it in the Context Forge gateway automatically on every deploy.

**Architecture:** A copy of `le-mcp` (HTTP transport added) lives in the avd-lab repo and is built on the VM from its public GitHub URL. It joins a shared Docker network `appnet` with the gateway; the deploy playbook registers it in the gateway through the gateway's API. Everything plugs into the existing `modules/apps` framework.

**Tech Stack:** Python 3.12 / `mcp` 2.3.0 / `httpx`, Docker Compose v2, Terraform 1.5, Ansible, Semaphore.

**Spec:** `docs/superpowers/specs/2026-12-16-le-mcp-on-app-server-design.md` (read first; it builds on `2026-12-15-app-server-mcp-gateway-design.md`).

**Working notes:** `avd-lab/` is not a git repo: no commit steps; each task ends with a Checkpoint. Progress ledger: `docs/superpowers/plans/2026-12-16-le-mcp-on-app-server.progress.md`. Paths are relative to `avd-lab/` unless noted. The user's local project `/Users/mkent/Documents/projects/Work/LoginVSI/projects/le-mcp` is read-only for this work. Never print or store the Login Enterprise token (it is in the local `.mcp.json`; do not copy that file).

## Global Constraints

- `le-mcp` is an optional app: `apps` accepts `le-mcp` next to `openemr`; apps are normalised (trim, lower-case, de-duplicate); unknown names are rejected with a message listing both valid names.
- No port is published for `le-mcp`; it attaches only to Docker network `appnet` (`172.30.0.0/24`, created by `start.sh` before any app starts); the gateway attaches to `appnet` too and keeps its default network `172.29.0.0/24`.
- Gateway settings change only by: attaching to `appnet`, and `SSRF_ALLOWED_NETWORKS` = exactly `172.30.0.0/24` (private networks otherwise stay blocked).
- Source for the build: public URL `https://github.com/mkent-at-loginvsi/avd-lab.git#<le_mcp_source_ref>:appserver/apps/le-mcp` (`le_mcp_source_ref` default `main`); `git` installed by cloud-init.
- Pin `mcp==2.3.0`. Default transport stays stdio; `LE_TRANSPORT=streamable-http` serves on `0.0.0.0:${LE_PORT:-8000}` at path `/mcp`. Requests addressed to host `le-mcp:8000` must be accepted. The server must expose 13 tools (9 curated + 3 discovery + connection_check).
- Variables and defaults: `le_base_url` `https://leappliance.eastus.cloudapp.azure.com`, `le_token` (sensitive, required when `le-mcp` enabled), `le_allow_writes` `"1"` (only `"0"`/`"1"` allowed), `le_verify_tls` `"0"` (only `"0"`/`"1"`), `le_api_version` `v8-preview`, `le_mcp_source_ref` `main`.
- Secrets: the token goes only into `app.env` (`0600`, `$` doubled, same character rules as other passwords: no newline, no leading quote/space, no ` #`, no trailing space). `no_log` on every Ansible task that carries a password, token or JWT.
- Registration: gateway entry name `login-enterprise`, URL `http://le-mcp:8000/mcp`, streamable HTTP; idempotent (never creates a duplicate); a failure to register fails the deploy visibly and the final message gives manual steps.
- Do not run a real deploy or push to GitHub without the user's explicit yes (a deploy replaces the VM; the push goes to the public repo).

## Review Focus

1. Token with `$ " ' # \` characters, or missing/invalid when `le-mcp` is enabled: round-trips unchanged into the container env; empty or unsafe token fails at plan time; token not required when `le-mcp` is off.
2. `apps` like `"le-mcp, OpenEMR ,le-mcp"` or `"mcp"`: normalised and de-duplicated, or rejected naming `openemr, le-mcp`.
3. Gateway-only deploy (`apps` empty): the gateway compose and `start.sh` still work with the new `appnet` (network exists, no dangling dependency on `le-mcp`).
4. Registration run twice, or when an entry exists: exactly one `login-enterprise` entry; wrong gateway password or unreachable gateway fails the task with a readable message and without printing a secret.
5. `le_allow_writes`/`le_verify_tls` values other than `0`/`1` (`"true"`, `""`) rejected; the HTTP server rejects nothing a gateway-addressed request needs (host header `le-mcp:8000`).

---

### Task 1: le-mcp source in the repo with an HTTP transport

**Files:**
- Create: `appserver/apps/le-mcp/Dockerfile`, `appserver/apps/le-mcp/pyproject.toml`, `appserver/apps/le-mcp/README.md`, `appserver/apps/le-mcp/le_mcp/server.py`, `appserver/apps/le-mcp/le_mcp/openapi.json` (copied from the local project; `.mcp.json`, `.claude/`, `le_mcp.egg-info`, root `openapi.json` and `__pycache__` are NOT copied)
- Create: `appserver/tests/le-mcp-smoke.sh`

**Interfaces:**
- Produces: image entrypoint `python -m le_mcp.server`; env `LE_TRANSPORT` (`stdio` default | `streamable-http`), `LE_PORT` (default `8000`); HTTP endpoint `POST /mcp`; the Dockerfile exposes nothing publicly (compose decides).

- [ ] **Step 1: Write the failing test.** `tests/le-mcp-smoke.sh` builds a venv in a temp dir, `pip install`s `appserver/apps/le-mcp`, then (a) starts `python -m le_mcp.server` with `LE_TRANSPORT=streamable-http LE_PORT=<free port> LE_BASE_URL=https://example.invalid` and, using `curl`, sends an MCP `initialize` then `tools/list` to `http://127.0.0.1:<port>/mcp` with `Host: le-mcp:8000`, asserting 12 tool names including `list_tests`, `search_endpoints`, `call_endpoint`; (b) with `LE_TRANSPORT` unset, pipes an `initialize` JSON-RPC line to stdio and asserts a result with `serverInfo`. It prints `SMOKE PASSED`/exits non-zero otherwise.
- [ ] **Step 2:** Run `bash appserver/tests/le-mcp-smoke.sh`. Expected: FAIL (source not copied).
- [ ] **Step 3:** Copy the files listed above. Change `main()` in `server.py` to read `LE_TRANSPORT`/`LE_PORT` and call `mcp.run(transport=..., host=..., port=...)` as the installed `MCPServer.run` signature allows (inspect it; handle the library's allowed-host/DNS-rebinding protection so `Host: le-mcp:8000` is accepted); stdio stays the default. Set `mcp==2.3.0` in `pyproject.toml` and make sure `le_mcp/openapi.json` ships with `pip install .` (package data, or copy it in the Dockerfile and set `LE_OPENAPI`). Dockerfile: `python:3.12-slim`, install, set `LE_TRANSPORT=streamable-http`, run `python -m le_mcp.server`.
- [ ] **Step 4:** Run `bash appserver/tests/le-mcp-smoke.sh`. Expected: `SMOKE PASSED`. If a docker daemon is available, also `docker build appserver/apps/le-mcp` (skip and say so otherwise).

**Checkpoint:** smoke test passes; the local project folder is unchanged.

---

### Task 2: `le-mcp` app in the module (compose, env, shared network, gateway SSRF allow-list)

**Files:**
- Create: `appserver/terraform/modules/apps/templates/le-mcp.compose.yml`
- Modify: `appserver/terraform/modules/apps/{variables.tf,main.tf,outputs.tf}`, `templates/mcp-gateway.compose.yml`, `templates/cloud-init.yml`, `appserver/terraform/{main.tf,variables.tf,outputs.tf}`, `appserver/tests/render/main.tf`, `appserver/tests/check.sh`

**Interfaces:**
- Consumes: module `apps` from the earlier plan (`apps`, `app_files`, `app_names`, `terraform_data.checks`).
- Produces, module: `apps` validation now allows `["openemr","le-mcp"]` (error text lists both); inputs `le_base_url`, `le_token` (sensitive, default `""`), `le_allow_writes`, `le_verify_tls`, `le_api_version`, `le_mcp_source_ref` (defaults per Global Constraints); output `le_mcp_enabled` (bool); files `/opt/appserver/apps/le-mcp/{compose.yml,app.env}`; `app_rules` unchanged (no rule for `le-mcp`).
- Produces, root: same variables with the same defaults (`le_token` default `""`), output `le_mcp_enabled`; `apps` still a comma-separated string normalised in `local.enabled_apps`.
- Cloud-init contract additions: package `git`; `start.sh` first runs `docker network inspect appnet >/dev/null 2>&1 || docker network create --subnet 172.30.0.0/24 appnet`.

- [ ] **Step 1: Write the failing tests** in `check.sh` (extend `tests/render/main.tf` with the new module inputs and a `le_token`/`apps` variable pass-through): (p) `apps=["le-mcp"]` renders `le-mcp/compose.yml` that passes `docker compose config`, has no `ports`, only the `appnet` network (external), `restart: unless-stopped`, a `build.context` equal to `https://github.com/mkent-at-loginvsi/avd-lab.git#main:appserver/apps/le-mcp`, and `app.env` containing `LE_BASE_URL`, `LE_TOKEN`, `LE_ALLOW_WRITES=1`, `LE_VERIFY_TLS=0`, `LE_API_VERSION`, `LE_TRANSPORT=streamable-http`; (q) the token `t$k"e#n'x\Zz9` round-trips through `docker compose config` (un-double `$$` as in existing tests); (r) `le-mcp` enabled with empty token, or token ending in a space or containing ` #`, fails with `le_token`; with `le-mcp` disabled an empty token is fine; (s) gateway compose (any scenario) attaches `gateway` to `appnet` (external) and its env has `SSRF_ALLOWED_NETWORKS` equal to a list containing only `172.30.0.0/24`; `start.sh` contains the `docker network create --subnet 172.30.0.0/24 appnet` line before the first `docker compose`; (t) `apps=["le-mcp","openemr"]` yields both apps; `apps=["nope"]` error mentions `openemr, le-mcp`; `le_allow_writes="true"` and `le_verify_tls=""` are rejected; (u) root: `apps=" le-mcp, OpenEMR ,le-mcp"` normalises to `["le-mcp","openemr"]` via `terraform console`.
- [ ] **Step 2:** Run `bash appserver/tests/check.sh`. Expected: FAIL on (p)–(u); earlier cases still pass.
- [ ] **Step 3:** Implement. Module: extend validation and variables (`le_allow_writes`/`le_verify_tls` validated to `0`/`1`), add `le_env` built like `gw_esc` (escape `$`), `le-mcp` files in `app_files`, `app_names` includes `le-mcp` last, precondition for `le_token` when enabled (same character rules as the other secrets). Compose: `le-mcp` service builds from the git URL, attaches to external `appnet`; gateway compose adds `appnet` (external, name `appnet`) to the `gateway` service and keeps the default network. Gateway env adds `SSRF_ALLOWED_NETWORKS` (JSON list, per the settings class). Cloud-init: add `git`, create `appnet` first in `start.sh`. Root: variables, module pass-through, output. Keep `terraform fmt` clean.
- [ ] **Step 4:** Run `bash appserver/tests/check.sh` (expect `ALL PASSED`), `terraform -chdir=appserver/terraform validate`, `terraform fmt -check -recursive appserver/terraform`.

**Checkpoint:** all of the above pass; gateway-only rendering still passes every earlier case.

---

### Task 3: Playbook: validation, Terraform variables, and gateway registration

**Files:**
- Modify: `appserver/ansible/deploy.yml`
- Create: `appserver/ansible/tasks/register-le-mcp.yml`, `appserver/tests/register-test.sh` (+ a small fake gateway script `appserver/tests/fake_gateway.py`)

**Interfaces:**
- Consumes: root variables from Task 2; gateway admin login (`gateway_admin_email`, `gateway_admin_password`); outputs `mcp_gateway_url`.
- Produces: `deploy.yml` handles `le-mcp` in `valid_apps`; passes `le_*` to `tf_vars`; asserts `le_token` is present (8+ chars) when enabled; `include_tasks: tasks/register-le-mcp.yml` after the gateway health wait. `register-le-mcp.yml` inputs: `gw_base_url` (e.g. `https://<ip>:8443`, tests use `http://127.0.0.1:<port>`), `gateway_admin_email`, `gateway_admin_password`; behaviour: log in, list gateway entries, create `login-enterprise` (`url http://le-mcp:8000/mcp`, streamable HTTP) if no entry of that name exists, retry while the server is still starting, print entry name and tool count; `no_log` on login and anything carrying the JWT.

- [ ] **Step 1: Write the failing tests.** (a) `ansible-playbook appserver/ansible/deploy.yml --tags validate` with dummy `ARM_*`/passwords: `apps=nope` fails naming `openemr, le-mcp`; `apps="le-mcp"` without `le_token` fails mentioning `le_token`; with a valid token it passes; `apps=""` passes. (b) `tests/register-test.sh` starts `fake_gateway.py` on a free port (implements login and `GET/POST /gateways` with the real API's request/response shapes you take from the gateway's v1.1.3 source: https://github.com/IBM/mcp-context-forge at tag `v1.1.3`, and counts creates), runs `register-le-mcp.yml` twice via a tiny wrapper playbook, and asserts: exactly one create, second run reports the entry exists, a wrong password makes the play fail with a message that does not contain the password, and the token/JWT never appears in the ansible output.
- [ ] **Step 2:** Run both. Expected: FAIL (tag test shows no failure for `nope` containing `le-mcp`; `register-test.sh` has no task file).
- [ ] **Step 3:** Implement in `deploy.yml` and `tasks/register-le-mcp.yml` (use the real API shapes from the source for login path, auth header, `GET`/`POST /gateways` payload and transport value; retries ~ 30×10 s while `le-mcp` builds). Final message: gateway URL, `login-enterprise` registered with N tools, and (when registration fails) the manual steps. Run registration only when `le-mcp` is in `app_list`, after the gateway health wait, with `validate_certs: false`.
- [ ] **Step 4:** Rerun both tests (expect pass), plus `ansible-playbook --syntax-check` for `deploy.yml` and `destroy.yml`. Update `destroy.yml` throwaway variables with `le_token` if Terraform now requires it (it must not: default `""` and the precondition only applies when enabled; confirm).

**Checkpoint:** validate cases and the fake-gateway test pass; syntax checks pass.

---

### Task 4: Docs, Semaphore configuration, and final verification

**Files:**
- Modify: `README.md` (App server section: `le-mcp` app, variables, token secret, how registration works, public-repo note, manual registration steps)
- Semaphore (via the MCP on `localhost:8500`, session procedure in the user's memory note): update environment `appserver` (id 2) with plain vars `le_base_url`, `le_allow_writes=1`, `le_verify_tls=0` (merge into the existing JSON without printing the `ARM_*` values); set the `apps` survey default of template 10 to `openemr,le-mcp`.

**Interfaces:** consumes everything above; produces nothing for later tasks.

- [ ] **Step 1:** Update the README (accurate against the code: names, defaults, `appnet`, SSRF allow-list, where the token goes).
- [ ] **Step 2:** Update the Semaphore environment and the template default as described, then read both back (names only, no values of `ARM_*`). Tell the user to add the encrypted Secret `le_token` to environment `appserver` in the Semaphore UI (their Login Enterprise System Access Token) and wait until they confirm.
- [ ] **Step 3:** Final verification: `bash appserver/tests/check.sh`, `bash appserver/tests/le-mcp-smoke.sh`, `bash appserver/tests/register-test.sh`, `terraform validate`, `terraform fmt -check -recursive appserver/terraform`, `ansible-playbook --syntax-check` on both app server playbooks. Expected: all pass.
- [ ] **Step 4:** Ask the user for a yes to (1) push to the public `main` (clone avd-lab to a temp dir, copy `appserver/`, README, docs, commit with the Co-Authored-By line, push) and (2) run `App Server - Deploy` with `apps=openemr,le-mcp` (replaces the VM). Only after each yes, do it, then poll the task. Expected final output: gateway `/health` OK, `login-enterprise` registered with 13 tools. Then check from the workstation that `https://<fqdn>:8443/health` is healthy.

**Checkpoint:** all verification commands pass; push and deploy happened only with the user's yes; the registered tool count is reported.

---

## Revision 1 (approved by the user 2026-12-16): the token lives in the gateway, not on the VM

Spec: "Revision 1" section of `docs/superpowers/specs/2026-12-16-le-mcp-on-app-server-design.md`. It supersedes every earlier step and constraint in this plan that mentions `le_token` in Terraform/cloud-init/`app.env`, the `le_token` precondition, tests (q)/(r), and "token required when le-mcp is enabled". Tasks 1-4 above are done; the tasks below redo the affected parts. Same working notes, ledger and rules.

**Added Global Constraints:** the token must never appear in cloud-init, `app.env`, Terraform variables/state, tfvars, any repo file, Ansible output or le-mcp logs. Token precedence in le-mcp: request `Authorization: Bearer` header, else `LE_TOKEN`, else `LE_CLIENT_ID`+`LE_CLIENT_SECRET`, else a tool error "No Login Enterprise token configured..." (no crash; `tools/list` works). Registration: `le_token` (Ansible variable, optional) non-empty -> create with `auth_type: bearer` + `auth_token`, or `PUT /v1/gateways/{id}` on every run if the entry exists; empty -> create without auth, leave an existing entry untouched.

**Added Review Focus:** (1) a header token must not stick to later requests or other sessions (two calls, two tokens); (2) header beats env, env is used when there is no header, neither -> readable error and no upstream call; (3) the token never appears in le-mcp's logs, the registration output or the rendered cloud-init; (4) updating an existing entry with a token must not wipe its URL/transport; empty `le_token` must not erase a token set by hand; (5) deploying with `apps=le-mcp` and no `le_token` passes validation end to end.

### Task R1: le-mcp takes the token per request

**Files:** Modify `appserver/apps/le-mcp/le_mcp/server.py`, `appserver/tests/le-mcp-smoke.sh`; Create `appserver/tests/fake_le.py`, `appserver/tests/le_mcp_client.py`.
**Interfaces:** Produces: `_req_token: ContextVar[str|None]`; `class _HeaderToken(ServerMiddleware)` registered via `MCPServer(..., middleware=[_HeaderToken()])`; `_Auth.auth_flow` precedence above; `_config_summary()["auth_mode"]` shows `"request-header"` when the current request carries a token. Test helpers: `fake_le.py <port> <outfile>` (answers any GET with `{"ok":true}` and appends the received `Authorization` header value, or `-`, to `<outfile>`); `le_mcp_client.py <port> <token|-> <tool>` prints the tool result text.
- [ ] **Step 1: Write the failing test** in `le-mcp-smoke.sh` (after the existing cases): start `fake_le.py`; start the server in HTTP mode with `LE_BASE_URL=http://127.0.0.1:<fake>` and no token env. Assert: call `system_version` with token `hdr-tok-1` -> upstream saw `Bearer hdr-tok-1`; in the same MCP session a second call with `hdr-tok-2` -> upstream saw `Bearer hdr-tok-2`; a call with no header -> result text contains `No Login Enterprise token configured` and the upstream received nothing new. Restart with `LE_TOKEN=env-tok`: no header -> `Bearer env-tok`; header `hdr-tok-3` -> `Bearer hdr-tok-3`. The server log contains none of `hdr-tok-*`/`env-tok`. Keep the existing 13-tool and stdio checks.
- [ ] **Step 2:** Run `bash appserver/tests/le-mcp-smoke.sh`. Expected: FAIL (header ignored / server refuses without a token).
- [ ] **Step 3:** Implement: `_Auth` no longer raises in `__init__` when nothing is configured; in `auth_flow` use `_req_token.get()` first, else the env token / client-credentials refresh, else `raise RuntimeError("No Login Enterprise token configured ...")` (existing handler turns it into a tool error); add `_HeaderToken` (reads `ctx.request.headers`, only `Bearer ` values, sets/resets `_req_token` around `call_next`); update the module docstring and the README of the app.
- [ ] **Step 4:** Run the smoke test again. Expected: `SMOKE PASSED`. Also `docker build appserver/apps/le-mcp` still succeeds.

### Task R2: remove the token from Terraform, cloud-init and the validation

**Files:** Modify `appserver/terraform/modules/apps/{variables.tf,main.tf}`, `appserver/terraform/{variables.tf,main.tf}`, `appserver/tests/render/main.tf`, `appserver/tests/check.sh`, `appserver/ansible/deploy.yml`, `appserver/tests/validate-test.sh`.
**Interfaces:** Consumes Task 2's module. Produces: no `le_token` variable or `LE_TOKEN` env key anywhere in Terraform; `deploy.yml` keeps `le_token` only as an Ansible variable for registration.
- [ ] **Step 1: Write the failing tests:** in `check.sh` replace (q)/(r) with: (q') rendered `le-mcp/app.env` has no `LE_TOKEN` key and the whole decoded userdata contains none of the token-looking test value `LE-token-abcdef123` even when the harness is given one (keep a harmless `le_token` input out of the harness entirely: instead assert `grep -c LE_TOKEN` on userdata is 0); (r') `apps=["le-mcp"]` renders and passes with no token input. In `validate-test.sh`: `apps=le-mcp` with no `le_token` now PASSES; `le_token` containing a newline is still rejected by the validate tag (single-line rule), a normal token passes.
- [ ] **Step 2:** Run both. Expected: FAIL.
- [ ] **Step 3:** Remove `le_token` from the module and root variables, the `le_esc` map, the precondition and the `tf_vars` of `deploy.yml`; drop the `le_token` length assert but keep a single-line/no-leading-quote check inside the `validate` task only when `le_token` is non-empty; update `tests/render/main.tf`.
- [ ] **Step 4:** Run `check.sh`, `validate-test.sh`, `terraform validate`, `terraform fmt -check -recursive`, `ansible-playbook --syntax-check`. Expected: all pass.

### Task R3: registration with a bearer token (create or update)

**Files:** Modify `appserver/ansible/tasks/register-le-mcp.yml`, `appserver/tests/fake_gateway.py`, `appserver/tests/register-test.sh`.
**Interfaces:** Consumes: Ansible variable `le_token` (optional, default empty). Produces: final message includes `with a Login Enterprise token` or `WITHOUT a Login Enterprise token (add one: set le_token and re-run the deploy, or paste it in <gw_base_url>/admin)`.
- [ ] **Step 1: Write the failing tests:** extend `fake_gateway.py`: store `auth_type`/`auth_token` per gateway (never return the token on GET; return `"auth_token": "*****"`), support `PUT /v1/gateways/{id}` (partial update; records an `updates` counter and the stored token), expose both in `/_stats`. Extend `register-test.sh`: (a) first run with `le_token=tok-one`: one create, stored `auth_type=bearer`, token `tok-one`, message says with a token; (b) second run `le_token=tok-two`: zero new creates, one update, stored token `tok-two`, URL and transport unchanged; (c) third run with empty `le_token`: no update, stored token still `tok-two`; (d) fresh gateway with empty `le_token`: created with no auth, message says WITHOUT; (e) neither token value appears in any Ansible output.
- [ ] **Step 2:** Run it. Expected: FAIL.
- [ ] **Step 3:** Implement in `register-le-mcp.yml`: body adds `auth_type`/`auth_token` only when `le_token` is non-empty; when the entry exists and `le_token` is non-empty, `PUT` `{auth_type: bearer, auth_token: ...}` to `/v1/gateways/<id>` (`no_log`, same retry and failure messages); message as in Interfaces.
- [ ] **Step 4:** Run `register-test.sh`, `validate-test.sh`, `check.sh`. Expected: all pass.

### Task R4: docs, Semaphore, final verification and review

- [ ] **Step 1:** Update `README.md` (token is optional and lives in the gateway; how to add it later: set the `le_token` Secret and re-run the deploy, or paste in `/admin`; no VM replacement; gateway DB loss note) and `appserver/apps/le-mcp/README.md`.
- [ ] **Step 2:** Run all four test suites plus `register-test.sh`/`validate-test.sh`, `terraform validate`/`fmt`, playbook syntax checks; grep the repo for the test token values and for `LE_TOKEN` in Terraform (expected: none outside `server.py`/README text).
- [ ] **Step 3:** Fresh reviewer on the changed files (R1-R3), fix Critical/Important findings test-first, ledger the rest.
- [ ] **Step 4:** Ask the user for the yes to push (public `main`) and then to deploy `apps=openemr,le-mcp`; `le_token` is NOT needed for this deploy. After the deploy: `login-enterprise` is registered WITHOUT a token with 13 tools; `connection_check` through the gateway reports "No Login Enterprise token configured".
