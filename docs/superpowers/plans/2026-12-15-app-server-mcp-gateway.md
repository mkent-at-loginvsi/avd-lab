# App Server with MCP Gateway Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Turn the `openemr/` stack into a generic `appserver/` stack: one Ubuntu VM running Docker apps as compose projects, with IBM Context Forge (MCP gateway) always deployed and OpenEMR optional.

**Architecture:** A pure Terraform module (`modules/apps`) turns the `apps` list plus secrets into cloud-init (compose + env files per app), so it can be tested offline. The root stack keeps the existing network, VM and AVD peering and adds NSG rules and outputs per enabled app. Ansible/Semaphore entrypoints stay as they are, with `apps` passed as a comma-separated string.

**Tech Stack:** Terraform (azurerm ~> 3.100, random), cloud-init, Docker Compose v2, Ansible, Semaphore, `az` CLI.

**Spec:** `docs/superpowers/specs/2026-12-15-app-server-mcp-gateway-design.md` (read it first; the older `2026-12-14-openemr-app-server-design.md` describes the stack being renamed).

**Working notes:** `avd-lab/` is not a git repository, so there are no commit steps; each task ends with a "Checkpoint" of verification commands. Semaphore runs the code from its own repository, so after the work is done the user must sync it there (ask how). All paths below are relative to `avd-lab/`.

## Global Constraints

- Directory and names are `appserver`: state `appserver.tfstate`, RG `rg-appserver-<suffix>`, VM `vm-appserver`, DNS default `appserver-<suffix>`.
- Network unchanged: VNet `10.80.0.0/16`, subnet `10.80.1.0/24`, private IP `.4`, AVD peering as today (`peer_to_avd`, `avd_vnet_id`).
- Gateway is always deployed; `apps` (comma-separated string in Ansible, `list(string)` in Terraform, default empty) only holds optional apps; the only valid optional app is `openemr`.
- Gateway: HTTPS on **8443**, self-signed, NSG rule from `admin_source_cidr` only. OpenEMR: 443 from `admin_source_cidr` and `10.60.0.0/16`. SSH 22 from `admin_source_cidr` only.
- Gateway: 1 replica; Postgres and Redis are NOT published to the host; every container has `restart: unless-stopped`; Docker enabled at boot.
- Context Forge required env: `JWT_SECRET_KEY`, `AUTH_ENCRYPTION_SECRET`, `PLATFORM_ADMIN_PASSWORD`, `DEFAULT_USER_PASSWORD` (same value as admin password), plus `PLATFORM_ADMIN_EMAIL`, `APP_DOMAIN`. The first two and the Postgres password are `random_password` values.
- Default `vm_size` is `Standard_D4as_v4`. Secrets are written to `0600` env files as base64 in cloud-init.
- Changing `apps` replaces the VM (accepted). No data migration. No `ignore_changes`.
- Park/unpark must start `vm-appserver` with the DC before the session hosts.
- Never run a real `terraform apply`/Semaphore deploy without the user asking; Task 0 and Task 6's deploy offer need explicit user confirmation.

## Review Focus

1. `apps` with stray input (`" OpenEMR, "`, `"openemr,openemr"`, `"nope"`): trimmed, lower-cased, de-duplicated; unknown names fail with a message listing valid ones.
2. `openemr` enabled but `openemr_admin_password` empty/short: fails at plan time, not at first boot.
3. Passwords containing `$`, `"`, `'`, `#`, `\` in env files: must reach the containers unchanged (compose interpolates `$` in `env_file`).
4. `apps` empty: only the gateway exists: no OpenEMR files, NSG rule, DB passwords in use, or `openemr_*` outputs (outputs are `null`, not errors).
5. Postgres/Redis never appear under `ports:` in the rendered gateway compose; `peer_to_avd=false` still plans and destroy still works when the AVD lab is gone.

---

### Task 0: Remove the currently deployed OpenEMR stack (needs user confirmation)

**Files:** none.

**Interfaces:** Produces: no `rg-openemr-*` resource group and no `avd-to-vnet-openemr-*` peering left in Azure.

- [ ] **Step 1:** Tell the user you are about to destroy `vm-openemr` (`RG-OPENEMR-E99E14`) and its peering using the existing `OpenEMR - Destroy` Semaphore template, and wait for a yes.
- [ ] **Step 2:** Run that template. Use the Semaphore MCP on port 8500 if its tools are available (ToolSearch for "semaphore"); otherwise ask the user to run it.
- [ ] **Step 3:** Verify: `az group list --query "[?contains(to_lower(name),'openemr')].name" -o tsv` prints nothing, and `az network vnet peering list -g RG-AVDLAB-69850F --vnet-name <the vnet-avdlab-* VNet> --query "[].name" -o tsv` shows no `openemr` peering. If the state file was missing and resources remain, ask before deleting them with `az group delete`.

**Checkpoint:** both commands above print nothing relevant.

---

### Task 1: Rename the stack to `appserver` (no behavior change)

**Files:**
- Move: `openemr/` → `appserver/` (`mv`)
- Modify: `appserver/terraform/main.tf`, `peering.tf`, `outputs.tf`, `variables.tf` (descriptions only), `appserver/ansible/deploy.yml`, `destroy.yml` (state default `appserver`)

**Interfaces:**
- Produces: Terraform resource labels `azurerm_public_ip.appserver`, `azurerm_network_interface.appserver`, `azurerm_linux_virtual_machine.appserver`; `local.dns_label` default `appserver-<suffix>`; peering names `appserver-to-avd` / `avd-to-<vnet>`; outputs `appserver_public_ip`, `appserver_fqdn`, `appserver_private_ip`, `peered_avd_vnet`, `resource_group_name`. OpenEMR-specific outputs/variables stay until Task 2.

- [ ] **Step 1:** Move the directory; rename every `openemr` in resource names/labels/tags/descriptions that is about the server (not the OpenEMR app: keep `openemr_*` variables, env, cloud-init for now) to `appserver`, including `terraform_data.require_avd` message text and the two playbook headers/state default.
- [ ] **Step 2:** Run `terraform -chdir=appserver/terraform init -backend=false -input=false && terraform -chdir=appserver/terraform validate`. Expected: `Success! The configuration is valid.`
- [ ] **Step 3:** Run `terraform -chdir=appserver/terraform fmt -check` (expected: no output) and `ansible-playbook --syntax-check appserver/ansible/deploy.yml appserver/ansible/destroy.yml` (expected: `playbook:` lines, no errors).

**Checkpoint:** `grep -rn "openemr" appserver/terraform/main.tf appserver/terraform/peering.tf` only shows OpenEMR-app lines (env/locals for the app), none about server names.

---

### Task 2: App framework (`modules/apps`) with OpenEMR as the optional app

**Files:**
- Create: `appserver/terraform/modules/apps/{variables.tf,main.tf,outputs.tf}`, `appserver/terraform/modules/apps/templates/cloud-init.yml`, `.../templates/openemr.compose.yml`
- Create: `appserver/tests/render/main.tf` (test root calling the module with fake secrets), `appserver/tests/check.sh`
- Modify: `appserver/terraform/main.tf` (use the module, drop the old inline userdata and OpenEMR env locals), `variables.tf`, `outputs.tf`
- Delete: `appserver/terraform/templates/cloud-init.yml` (moved into the module)

**Interfaces:**
- Produces, module `apps` inputs: `apps` (`list(string)`, validated: each in `["openemr"]`), `openemr_version` (string), `openemr_admin_password` (sensitive string), `openemr_db_root_password`, `openemr_db_password` (sensitive strings).
- Produces, module outputs: `userdata` (string, cloud-init), `app_rules` (`list(object({name=string, port=number, from_avd=bool}))`, e.g. `{name="openemr", port=443, from_avd=true}`), `openemr_enabled` (bool).
- Produces, root: variable `apps` (`string`, comma-separated, default `""`) normalised in a local `enabled_apps` (trimmed, lower-cased, de-duplicated, empty entries dropped); validation that `openemr_admin_password` is ≥8 chars and single-line when `openemr` is enabled (`openemr_admin_password` default `""`); outputs `openemr_url`/`openemr_private_url` return `null` when not enabled.
- Cloud-init contract: for each app writes `/opt/appserver/apps/<app>/compose.yml` and `.env` (`0600`, base64), installs `docker.io` and `docker-compose-v2`, `systemctl enable --now docker`, then `docker compose -f … up -d` per app from a single `/opt/appserver/start.sh`.

- [ ] **Step 1: Write the failing test.** `tests/check.sh` runs `terraform init/apply` in `tests/render` (no providers, outputs only) for these scenarios and fails on any assertion: (a) `apps=[]` → `app_rules` is `[]`, userdata has no `/opt/appserver/apps/openemr`; (b) `apps=["openemr"]` → one rule with port 443, userdata YAML parses (`python3 -I -c 'import yaml'`), and the embedded `compose.yml` passes `docker compose config` (or, if docker is absent, parses as YAML) ; (c) `openemr_admin_password='p$ss"w#rd\'x\\'` → after base64-decoding `.env`, the value equals the input and the compose env interpolation does not alter it (in the `.env` file `$` is written as `$$`); (d) `apps=["nope"]` → `terraform apply` fails and the error lists `openemr`.
- [ ] **Step 2:** Run `bash appserver/tests/check.sh`. Expected: FAIL (module missing).
- [ ] **Step 3:** Implement the module. OpenEMR compose = `openemr-db` (`mariadb:10.11`, volume `openemr-db`) + `openemr` (`openemr/openemr:${openemr_version}`, ports 80/443, volume `openemr-sites`, env from `.env`), `restart: unless-stopped`, same variables as the old `openemr.env`/`db.env`. Escape `$` as `$$` in generated `.env` values.
- [ ] **Step 4:** Wire the root: `module "apps"` call, `custom_data = base64encode(module.apps.userdata)`, DB `random_password`s stay in root, NSG `dynamic "security_rule"` over `module.apps.app_rules` (admin rule at priority `200 + 10*index`, and when `from_avd` a second rule from `local.avd_vnet_cidr` at `300 + 10*index`), removing the static 443 rules; keep SSH rule. Set `vm_size` default `Standard_D4as_v4`.
- [ ] **Step 5:** Run `bash appserver/tests/check.sh` (expect `ALL PASSED`), then `terraform -chdir=appserver/terraform validate` and `fmt -check`.

**Checkpoint:** check.sh passes; `terraform validate` passes.

---

### Task 3: Context Forge gateway app (always on)

**Files:**
- Create: `appserver/terraform/modules/apps/templates/mcp-gateway.compose.yml`, `.../templates/mcp-gateway.nginx.conf`
- Modify: `modules/apps/{variables,main,outputs}.tf`, root `main.tf`, `variables.tf`, `outputs.tf`, `appserver/tests/check.sh`, `appserver/tests/render/main.tf`

**Interfaces:**
- Consumes: Task 2's module and `app_rules`.
- Produces, module inputs (added): `mcp_gateway_version` (string), `public_url` (string, e.g. `https://<fqdn>:8443`), `gateway_admin_email`, `gateway_admin_password`, `gateway_jwt_secret`, `gateway_auth_secret`, `gateway_db_password` (last four sensitive).
- Produces, module output `app_rules` now always starts with `{name="mcp-gateway", port=8443, from_avd=false}`.
- Produces, root variables: `mcp_gateway_version` (default decided in Step 1), `gateway_admin_email` (default `admin@example.com`), `gateway_admin_password` (sensitive, ≥8 chars, single line); `random_password.gateway_{jwt,auth,db}`; outputs `mcp_gateway_url` (`https://<fqdn>:8443`), `mcp_gateway_private_url` (`https://10.80.1.4:8443`).

- [ ] **Step 1: Choose the image.** Check which pre-built Context Forge image/tag exists (`docker manifest inspect ghcr.io/ibm/mcp-context-forge:<tag>` or the GHCR/Docker Hub tags page; the docs mention `1.0.0-RC-3`). Set it as the `mcp_gateway_version` default and note the image name in the compose template. If no usable public image exists, tell the user and use the build-on-VM fallback from the spec (clone the repo at the tag in cloud-init, build with `docker compose build`).
- [ ] **Step 2: Write the failing test.** Extend `check.sh` with: (e) rendered gateway compose passes `docker compose config`; no service named `postgres` or `redis` has a `ports:` key; every service has `restart: unless-stopped` (migration one-shot excepted); gateway replicas = 1; (f) the gateway `.env` contains all four required variables (non-empty), `DEFAULT_USER_PASSWORD` equals `PLATFORM_ADMIN_PASSWORD`, `APP_DOMAIN` equals the `public_url` input; (g) `apps=[]` now still yields the gateway files and an `app_rules` of exactly one 8443 rule with `from_avd=false`; (h) a password with `$ " ' # \` round-trips as in Task 2.
- [ ] **Step 3:** Run `bash appserver/tests/check.sh`. Expected: FAIL on (e)–(h).
- [ ] **Step 4:** Implement the gateway compose: `gateway` (1 replica, low `GUNICORN_WORKERS`, `CACHE_TYPE=redis`, `DATABASE_URL` to Postgres, no host port), one-shot `migration` (`python -m mcpgateway.bootstrap_db`) run before the gateway, `postgres` (pinned tag, volume, password from env, restart policy added), `redis` (pinned tag, restart policy, no host port), `nginx` terminating TLS with a self-signed certificate generated on first boot (cloud-init `openssl` into `/opt/appserver/apps/mcp-gateway/certs`) and listening on 8443, proxying to the gateway. Set `SECURE_COOKIES=true`, `AUTH_REQUIRED=true`, `API_ALLOW_BASIC_AUTH=false`, `LOG_LEVEL=INFO`.
- [ ] **Step 5:** Wire root variables, `random_password`s, `public_url = "https://${azurerm_public_ip.appserver.fqdn}:8443"` (use `local.dns_label` + `local.dns_zone` to avoid a dependency cycle with the VM), outputs.
- [ ] **Step 6:** Run `bash appserver/tests/check.sh` (expect `ALL PASSED`) and `terraform validate` / `fmt -check`.

**Checkpoint:** check.sh passes; with `apps=[]` the plan-time inputs need no OpenEMR values.

---

### Task 4: Ansible deploy and destroy for the app server

**Files:**
- Modify: `appserver/ansible/deploy.yml`, `appserver/ansible/destroy.yml`

**Interfaces:**
- Consumes: root variables from Tasks 2–3.
- Produces: Semaphore survey variables for deploy: `admin_source_cidr`, `vm_admin_password`, `gateway_admin_password`, `gateway_admin_email`, `apps`, `openemr_admin_password`, `vm_size`, `dns_hostname`, `mcp_gateway_version`, `openemr_version`, `peer_to_avd`, `location`, `vm_admin_username`.

- [ ] **Step 1: Write the failing test.** Run `ansible-playbook appserver/ansible/deploy.yml --tags validate -e apps=nope -e ARM_CLIENT_ID=x -e ARM_CLIENT_SECRET=x -e ARM_SUBSCRIPTION_ID=x -e ARM_TENANT_ID=x -e admin_source_cidr=1.2.3.4/32 -e vm_admin_password=x -e gateway_admin_password=x`. Expected now: FAIL (no `validate` tag). After the change: fails with a message that names `openemr` as the valid value; with `-e apps=" OpenEMR , "` it succeeds.
- [ ] **Step 2:** Add a first task tagged `validate` in `deploy.yml` that normalises `apps` (same rules as Task 2's `enabled_apps`), rejects unknown names, and requires `openemr_admin_password` when `openemr` is enabled. Pass `apps` to `tf_vars` as a list and add the gateway variables; wait for port 8443 (and 443 only if OpenEMR is enabled); the final message prints the gateway URL (`/admin` login: `gateway_admin_email`), the private URL, and OpenEMR's URLs only when enabled.
- [ ] **Step 3:** `destroy.yml`: state default `appserver`, throwaway values for `gateway_admin_password` and `openemr_admin_password`; destroy must still succeed with no AVD lab.
- [ ] **Step 4:** Run the commands above plus `ansible-playbook --syntax-check` on both playbooks.

**Checkpoint:** validate tag behaves as described; syntax checks pass.

---

### Task 5: Park/unpark, README, and Semaphore templates

**Files:**
- Modify: `ansible/park.yml` (regex and comments), `README.md` (replace the OpenEMR section with an App Server section: gateway, optional apps, ports, variables, Semaphore templates, the Task 0 note about the old stack)

**Interfaces:**
- Produces: Semaphore templates `App Server - Deploy` (`appserver/ansible/deploy.yml`) and `App Server - Destroy` (`appserver/ansible/destroy.yml`), same repository/inventory/environment `azure-avd-lab` as the other templates; deploy survey = the variables listed in Task 4, with the three passwords secret.

- [ ] **Step 1: Write the failing test.** `ansible localhost -m debug -a "msg={{ ['vm-dc','vm-appserver','vm-sh-0','vm-leappliance'] | select('search','(^|-)(dc|appserver)\$') | list }}"` must print `['vm-dc', 'vm-appserver']`. Run it with the current regex first to see it fail (`vm-appserver` missing).
- [ ] **Step 2:** Change the regex in `park.yml` to `(^|-)(dc|appserver)$` (and the two comments mentioning OpenEMR), rerun the test: passes.
- [ ] **Step 3:** Update `README.md`.
- [ ] **Step 4:** Create the two Semaphore templates (and any variable group the survey needs; reuse the existing `azure-avd-lab` environment for the `ARM_*` values). Use the Semaphore MCP on port 8500 if its tools are available (ToolSearch "semaphore"); otherwise list the exact settings in the README and ask the user to create them. Remove the old `OpenEMR - Deploy`/`Destroy` templates only if the user agrees.

**Checkpoint:** regex test passes; README no longer describes `openemr/`.

---

### Task 6: Final verification and deploy offer

**Files:** none (read-only checks), `README.md` if gaps are found.

- [ ] **Step 1:** Run `bash appserver/tests/check.sh`, `terraform -chdir=appserver/terraform validate`, `terraform fmt -check -recursive appserver/terraform`, and `ansible-playbook --syntax-check` on both playbooks, `park.yml`, and the AVD ones. All must pass.
- [ ] **Step 2:** `grep -rIn -i openemr appserver ansible README.md` — every hit must be about the optional OpenEMR app (module, variables, docs), none in server/resource/state names.
- [ ] **Step 3:** Ask how the code gets into Semaphore's repository, then offer a real deploy through `App Server - Deploy` (first with `apps` empty, then with `openemr`). Do not run it unless the user says yes. After a deploy: `curl -k https://<fqdn>:8443/health` returns `{"status":"healthy"}` and `/admin` accepts the admin login.

**Checkpoint:** all commands pass; the user has decided on the deploy.
