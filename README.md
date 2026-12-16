# avd-lab (Semaphore)

Semaphore port of the Lab Manager `azure-avd-lab` template, reworked so the test
users can sign in to AVD (web client / Windows App):

- Session hosts (Windows 11 multi-session) are **Entra-joined** (`AADLoginForWindows`);
  the host pool sets `targetisaadjoined:i:1`.
- Terraform creates cloud-only Entra users `testuser01..N@<tenant>.onmicrosoft.com`
  (shared `test_user_password`) in a `SessionDesktop-*` group that has
  **Desktop Virtualization User** on the app group and **Virtual Machine User Login**
  on the resource group.
- `deploy_domain_controller=true` switches to AD mode: a DC, domain-joined session hosts and
  AD test users synced to Entra with Cloud Sync (password hash sync), so sign-in is Entra
  first, then the Windows Security prompt with the AD credentials. Default off. The Graph calls run
  as the service principal; registering the Cloud Sync agent on the DC needs a user, so create a
  cloud account with only the Hybrid Identity Administrator role (e.g. `cloudsync-agent@<tenant>`)
  and enter it at the `entra_admin_*` prompts. Global admins are blocked by security-defaults MFA.

Files:
- `ansible/deploy.yml` - Semaphore entrypoint: `terraform apply`, build inventory from
  the `ansible_inventory` output, then run `site.yml` (optional DC + AVD agent registration).
- `ansible/destroy.yml` - `terraform destroy`.
- `scripts/create-service-principal.sh` - creates the service principal (Azure roles plus
  Graph `User.ReadWrite.All`, `Group.ReadWrite.All`, `Directory.Read.All`, admin-consented)
  and prints the `ARM_*` values for the Semaphore environment.

Requirements: every test user needs an AVD-eligible license (Microsoft 365 E3/E5/Business
Premium or per-user AVD access), and must be exempt from MFA/Conditional Access rules that
block automated sign-in. `test_user_password` must meet Entra password complexity.

Terraform state is stored at `/var/lib/semaphore/tfstate/avd-lab.tfstate` on the
Semaphore host (a persistent volume).

## Login Enterprise appliance (`appliance/`)

Port of the Lab Manager `azure-loginenterprise-appliance` template: one Login Enterprise
Linux appliance (Hyper-V Gen 1 VHD) - the VHD is copied server-side into a new storage
account, turned into a managed image, and the VM is configured by cloud-init.

- `appliance/terraform/` - the Terraform (own state, separate from the AVD lab).
- `appliance/ansible/deploy.yml` / `destroy.yml` - Semaphore entrypoints; destroy needs no prompts.
- `scripts/stage-vhd.sh` - one-time conversion of Login VSI's appliance zip into a VHD page
  blob and a 7-day SAS URL to use as `vhd_source_url`.
- State: `/var/lib/semaphore/tfstate/le-appliance.tfstate`.

Deploy prompts: `vhd_source_url` (secret), `appliance_admin_password` (secret),
`vm_admin_password` (secret), `admin_source_cidr`, optional `vm_size` (default
`Standard_D4s_v4`, 4 vCPU), `dns_hostname` (public name
`<hostname>.<region>.cloudapp.azure.com`) and `appliance_domain_name` (defaults to that name). Uses the same `azure-avd-lab`
Semaphore environment (Azure service principal). Each lab makes its own VHD copy, so the
first apply is slow and destroy removes it. See `appliance/README.labmgr.md` for details.

See `README.labmgr.md` for the original Lab Manager description.

## App server (`appserver/`)

One Ubuntu VM (default `Standard_D4as_v4`) that runs Docker apps, each as its own compose project under
`/opt/appserver/apps/<app>/`. Its VNet (`10.80.0.0/16`) is peered with the AVD lab's VNet and the server has a
fixed private IP, `10.80.1.4`.

| App | Always on? | Port | Reachable from |
|-----|-----------|------|----------------|
| MCP gateway (IBM Context Forge: gateway, Postgres, Redis, nginx TLS) | yes | `8443` (self-signed) | `admin_source_cidr` |
| OpenEMR (+ MariaDB), `apps=openemr` | optional | `443` (self-signed) | `admin_source_cidr` and the AVD VNet |
| le-mcp (Login Enterprise MCP server), `apps=le-mcp` | optional | none (internal, `http://le-mcp:8000/mcp`) | only the gateway, over the Docker network `appnet` |

SSH (22) is open to `admin_source_cidr` only; the AVD VNet is explicitly denied on 22 and 8443 (Azure would otherwise
allow peered VNets). Everything restarts by itself after a park/unpark, and a systemd unit (`appserver-apps`) re-runs
the idempotent start script at every boot, so an app that failed once is retried. Passwords must not start with a quote
or space, contain ` #`, or end in a space (Compose would cut them short).

- **MCP gateway:** `https://<fqdn>:8443/admin` (login: `gateway_admin_email` / `gateway_admin_password`, at least 12 characters; Context Forge refuses shorter ones),
  `/health` for a health check. Image `ghcr.io/ibm/mcp-context-forge:<mcp_gateway_version>`. Postgres and Redis are
  not published on the VM. The `le-mcp` app (below) is registered automatically; other MCP servers are added by hand.
- **OpenEMR:** set `apps` to `openemr` (comma-separated for more apps later) and give `openemr_admin_password`.
  Login is user `admin`. Use `https://10.80.1.4` as `remoteapp_arguments` in the AVD deploy.
- **le-mcp:** set `apps` to `openemr,le-mcp` (any order). It is the Login Enterprise MCP server
  (`appserver/apps/le-mcp/`, a copy of the maintainer's local project served over streamable HTTP instead of stdio). The VM
  builds it from this **public** repo (`le_mcp_source_ref`, default `main`), runs it on the Docker network `appnet`
  (`172.30.0.0/24`) shared with the gateway, and the deploy registers it in the gateway as `login-enterprise`
  (idempotent; re-running never duplicates it). The gateway may call only that subnet (`SSRF_ALLOWED_NETWORKS`); other
  private networks stay blocked. Settings: `le_base_url` (default `https://leappliance.eastus.cloudapp.azure.com`),
  `le_allow_writes` (`1` allows POST/PUT/PATCH/DELETE to Login Enterprise, `0` is read-only), `le_verify_tls`
  (`0` accepts the appliance's self-signed certificate), and `le_api_version`.
  **The Login Enterprise token is optional at deploy time and is not put in the VM's startup configuration.** A new lab has no appliance yet,
  so deploy without it: `login-enterprise` is registered without a token and its tools answer "No Login Enterprise token
  configured". Once the appliance exists, add the encrypted Semaphore Secret `le_token` (the Login Enterprise System Access
  Token) to the `appserver` environment and re-run `App Server - Deploy` with the same settings: nothing is replaced, the
  deploy updates the gateway entry in place (the gateway keeps the token in its own database on the VM and sends it to le-mcp as a Bearer
  header on every call). Or paste it in the gateway's `/admin` (MCP Servers, `login-enterprise`, edit, Bearer Token); an
  empty `le_token` never erases a token set there. The token is never stored in the repo, cloud-init, Terraform state or logs. **Note:** Context Forge v1.1.3 does not encrypt the gateway-level token at rest, so anyone with root on the VM or a copy of its disk can read it; treat the app server like any host holding that token. Add `le_token` in Semaphore as an **extra variable** Secret (not an environment variable), or the playbook never sees it and registers without a token. A wrong or expired token is not detected at deploy time: call `connection_check` through the gateway to confirm.
  If registration fails the deploy fails with the reason; re-run it, or add the server by hand in the gateway's `/admin` (name `login-enterprise`,
  URL `http://le-mcp:8000/mcp`, transport Streamable HTTP). Tests: `appserver/tests/le-mcp-smoke.sh`,
  `register-test.sh`, `validate-test.sh`.
- **Changing `apps` or any `le_*` setting except the token replaces the VM** (cloud-init changes force it); adding or rotating `le_token` does not. Data lives on the OS disk, so when the VM is replaced the gateway database (a token pasted in `/admin`, anything registered by hand, issued API tokens) and OpenEMR's data are recreated; the deploy registers `login-enterprise` again, and re-applies the token only if the `le_token` Secret is set. If `le-mcp` fails to build on first boot, re-running the deploy does not retry it: run `Labs - Park` then `Labs - Unpark` (the app server starts every app at boot), then re-run the deploy.
- `appserver/terraform/` - the stack (own state, `/var/lib/semaphore/tfstate/appserver.tfstate`). The apps are
  rendered by `appserver/terraform/modules/apps` (one compose file and env file per app). It finds the AVD VNet
  (`vnet-avdlab-*`, tag `managed_by=semaphore`) and creates the peering in both directions, so **deploy the AVD
  lab first** (or set `peer_to_avd=false`, or pass `avd_vnet_id`).
- `appserver/ansible/deploy.yml` / `destroy.yml` - Semaphore entrypoints; destroy needs no prompts and works
  even if the AVD lab is already gone.
- `appserver/tests/check.sh` - offline checks of the rendered cloud-init and compose files (needs `terraform`,
  `docker` (client only) and `python3` with PyYAML).
- Park/unpark: the resource group is tagged `managed_by=semaphore`, so `Labs - Park/Unpark` include it;
  unpark starts it together with the domain controller, before the session hosts.

Semaphore templates (project `AVD-Lab`, same repository and inventory as the others, environment `appserver`):
`App Server - Deploy` (`appserver/ansible/deploy.yml`) and `App Server - Destroy` (`appserver/ansible/destroy.yml`).
The `appserver` environment holds the Azure `ARM_*` values, `admin_source_cidr` and `gateway_admin_email` as plain
variables, and `vm_admin_password`, `gateway_admin_password` and `openemr_admin_password` as encrypted Secrets
(added in the Semaphore UI, so they are never typed per run). The deploy survey only asks for `apps`, `vm_size`,
`dns_hostname`, `mcp_gateway_version`, `openemr_version`, `peer_to_avd`, `le_allow_writes` (`1` = le-mcp may change things in Login Enterprise, `0` = read-only), `le_verify_tls` and `le_base_url`. `le_token` is an optional encrypted Secret in the `appserver` environment (add it once the Login Enterprise appliance exists). This replaces the old
`OpenEMR - Deploy` / `OpenEMR - Destroy` templates.

## Publishing a RemoteApp

Deploy takes `remoteapp_name`, `remoteapp_path` and `remoteapp_arguments` (a fixed command line
passed on every launch, e.g. the appliance URL; users can't change it), plus an optional icon
(`remoteapp_icon_path` / `remoteapp_icon_index`: a file on the session host and an index in it;
empty path = the program's own icon). When the path is set, Terraform adds a
RemoteApp application group (`rag-avdlab-*`) on the host pool, publishes that program, registers
the group with the workspace and grants the `SessionDesktop-*` group (the same users as the
desktop) the Desktop Virtualization User role on it. The program must already be installed at
that path on every session host. Leave the path empty to publish no RemoteApp.

A user assigned to both the desktop and a RemoteApp group on one host pool sees only one type, set
by the host pool's preferred application group type (`preferred_app_group_type`). It defaults to
`RailApplications` (apps only, the Windows App "Apps" tab) when a RemoteApp is published, and
`Desktop` otherwise. To offer both desktop and apps set `app_host_count` (e.g. 1): Terraform then creates a second,
RemoteApp-only host pool (`hp-avdlab-apps-*`) with its own session host(s) (`vm-app-N`, hostnames
`APPn`, `vm_size_app_host`), the RemoteApp group moves to it, and the first pool keeps serving the
desktop, so users see both. The playbook copies the program's folder (`C:\Logon`) from the first
desktop host to the app hosts, so install the program on `vm-sh-0` first.

