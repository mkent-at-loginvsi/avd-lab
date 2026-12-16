#!/usr/bin/env bash
# Offline checks for the app server's cloud-init/compose rendering. Run from anywhere.
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP" "$HERE/render/.terraform" "$HERE/render/.terraform.lock.hcl"' EXIT
FAILS=0
fail() { echo "FAIL: $*"; FAILS=$((FAILS + 1)); }
ok() { echo "ok:   $*"; }

cd "$HERE/render" && terraform init -input=false -no-color >/dev/null || { echo "terraform init failed"; exit 1; }

# render <name> <json vars>  -> $TMP/<name>/{userdata.json,rules.json,files/...}; returns terraform's exit code
render() {
  local name="$1" vars="$2"
  mkdir -p "$TMP/$name"
  printf '%s' "$vars" >"$TMP/$name/vars.json"
  (cd "$HERE/render" && terraform apply -auto-approve -input=false -no-color \
    -state="$TMP/$name/tf.tfstate" -var-file="$TMP/$name/vars.json") >"$TMP/$name/apply.log" 2>&1 || return 1
  (cd "$HERE/render" && terraform output -no-color -state="$TMP/$name/tf.tfstate" -json userdata >"$TMP/$name/userdata.json" \
    && terraform output -no-color -state="$TMP/$name/tf.tfstate" -json app_rules >"$TMP/$name/rules.json")
  python3 -I - "$TMP/$name" <<'PY'
import base64, json, os, sys, yaml
d = sys.argv[1]
doc = yaml.safe_load(json.load(open(f"{d}/userdata.json")))
open(f"{d}/cloud-init.yml.parsed", "w").write("ok")
for f in doc.get("write_files", []):
    p = d + "/files" + f["path"]
    os.makedirs(os.path.dirname(p), exist_ok=True)
    body = base64.b64decode(f["content"]).decode() if f.get("encoding") == "b64" else f["content"]
    open(p, "w").write(body)
PY
}
has() { [ -e "$TMP/$1/files$2" ]; }
rules() { python3 -I -c 'import json,sys;print(json.dumps(json.load(open(sys.argv[1])),sort_keys=True))' "$TMP/$1/rules.json"; }
compose_ok() { # compose_ok <scenario> <app>
  (cd "$TMP/$1/files/opt/appserver/apps/$2" && docker compose -f compose.yml config --format json >"$TMP/$1/$2.compose.json" 2>"$TMP/$1/$2.compose.err")
}

# (a) no optional apps
if render none '{"apps":[]}'; then
  has none /opt/appserver/apps/openemr/compose.yml && fail "(a) openemr files present with apps=[]" || ok "(a) no openemr files"
  [ "$(rules none)" = '[{"from_avd": false, "name": "mcp-gateway", "port": 8443}]' ] && ok "(a) only the gateway rule (8443, admin only)" || fail "(a) unexpected rules $(rules none)"
  has none /opt/appserver/apps/mcp-gateway/compose.yml && ok "(a) gateway files present with apps=[]" || fail "(a) gateway compose missing"
else fail "(a) render failed: $(tail -5 "$TMP/none/apply.log")"; fi

# (b) openemr enabled
if render oe '{"apps":["openemr"]}'; then
  has oe /opt/appserver/apps/openemr/compose.yml && ok "(b) openemr compose written" || fail "(b) openemr compose missing"
  [ "$(rules oe)" = '[{"from_avd": false, "name": "mcp-gateway", "port": 8443}, {"from_avd": true, "name": "openemr", "port": 443}]' ] && ok "(b) gateway rule then openemr 443 from avd" || fail "(b) unexpected rules $(rules oe)"
  compose_ok oe openemr && ok "(b) docker compose config" || fail "(b) compose config: $(cat "$TMP/oe/openemr.compose.err")"
else fail "(b) render failed: $(tail -5 "$TMP/oe/apply.log")"; fi

# (c) hostile password round-trips through env file + compose interpolation
PW='p$ss"w#rd'"'"'x\'
VARS="$(python3 -I -c 'import json,sys;print(json.dumps({"apps":["openemr"],"openemr_admin_password":sys.argv[1]}))' "$PW")"
if render pw "$VARS"; then
  if compose_ok pw openemr; then
    GOT="$(python3 -I -c 'import json,sys;print(json.load(open(sys.argv[1]))["services"]["openemr"]["environment"]["OE_PASS"].replace("$$","$"),end="")' "$TMP/pw/openemr.compose.json")"  # config prints $ as $$
    [ "$GOT" = "$PW" ] && ok "(c) password round-trips" || fail "(c) password mangled: got [$GOT] want [$PW]"
  else fail "(c) compose config: $(cat "$TMP/pw/openemr.compose.err")"; fi
else fail "(c) render failed: $(tail -5 "$TMP/pw/apply.log")"; fi

# (e2) gateway compose + env (scenario "none")
if compose_ok none mcp-gateway; then
  ok "(e) gateway docker compose config"
  python3 -I - "$TMP/none/mcp-gateway.compose.json" <<'PY' && ok "(e) gateway compose rules" || fail "(e) gateway compose rules violated"
import json, sys
svc = json.load(open(sys.argv[1]))["services"]
bad = []
for name in ("postgres", "redis"):
    if name not in svc: bad.append(f"{name} service missing")
    elif svc[name].get("ports"): bad.append(f"{name} publishes ports")
for name, s in svc.items():
    if name != "migration" and s.get("restart") != "unless-stopped": bad.append(f"{name} restart={s.get('restart')}")
if "migration" in svc and svc["migration"].get("restart") not in (None, "no"): bad.append("migration must be one-shot")
if svc["gateway"].get("deploy", {}).get("replicas", 1) != 1: bad.append("gateway replicas != 1")
ports = [p["published"] for p in svc["nginx"].get("ports", [])]
if ports != ["8443"]: bad.append(f"nginx ports {ports}")
for b in bad: print("  -", b)
sys.exit(1 if bad else 0)
PY
  python3 -I - "$TMP/none/mcp-gateway.compose.json" <<'PY' && ok "(f) gateway env has required vars" || fail "(f) gateway env wrong"
import json, sys
env = json.load(open(sys.argv[1]))["services"]["gateway"]["environment"]
bad = [k for k in ("JWT_SECRET_KEY", "AUTH_ENCRYPTION_SECRET", "PLATFORM_ADMIN_PASSWORD", "DEFAULT_USER_PASSWORD", "PLATFORM_ADMIN_EMAIL") if not env.get(k)]
if env.get("DEFAULT_USER_PASSWORD") != env.get("PLATFORM_ADMIN_PASSWORD"): bad.append("DEFAULT_USER_PASSWORD != PLATFORM_ADMIN_PASSWORD")
if env.get("APP_DOMAIN") != "https://gw.example.com:8443": bad.append(f"APP_DOMAIN={env.get('APP_DOMAIN')}")
for b in bad: print("  -", b)
sys.exit(1 if bad else 0)
PY
else fail "(e) gateway compose config: $(cat "$TMP/none/mcp-gateway.compose.err")"; fi
has none /opt/appserver/apps/mcp-gateway/pre-start.sh && ok "(e) cert pre-start script written" || fail "(e) pre-start.sh missing"
grep -q "listen 8443 ssl" "$TMP/none/files/opt/appserver/apps/mcp-gateway/nginx.conf" 2>/dev/null && ok "(e) nginx listens 8443 ssl" || fail "(e) nginx.conf missing 8443 ssl"

# (h) hostile gateway password round-trips
GPW='g$w"a#y'"'"'z\Q9xLm'
if render gpw "$(python3 -I -c 'import json,sys;print(json.dumps({"gateway_admin_password":sys.argv[1]}))' "$GPW")"; then
  if compose_ok gpw mcp-gateway; then
    GOT="$(python3 -I -c 'import json,sys;print(json.load(open(sys.argv[1]))["services"]["gateway"]["environment"]["PLATFORM_ADMIN_PASSWORD"].replace("$$","$"),end="")' "$TMP/gpw/mcp-gateway.compose.json")"
    [ "$GOT" = "$GPW" ] && ok "(h) gateway password round-trips" || fail "(h) mangled: got [$GOT] want [$GPW]"
  else fail "(h) compose config: $(cat "$TMP/gpw/mcp-gateway.compose.err")"; fi
else fail "(h) render failed: $(tail -5 "$TMP/gpw/apply.log")"; fi

# (g) short gateway password fails at plan time
if render gshort '{"gateway_admin_password":"abc"}'; then fail "(g) short gateway password accepted"; else grep -q "gateway_admin_password must be at least 12" "$TMP/gshort/apply.log" && ok "(g) short gateway password rejected" || fail "(g) wrong error: $(tail -5 "$TMP/gshort/apply.log")"; fi

# (i) gateway must listen on all interfaces and have the admin UI/API enabled (Context Forge defaults are 127.0.0.1 / off)
python3 -I - "$TMP/none/mcp-gateway.compose.json" <<'PY' && ok "(i) gateway HOST/PORT/UI/admin API set" || fail "(i) gateway env missing HOST/PORT/UI flags"
import json, sys
env = json.load(open(sys.argv[1]))["services"]["gateway"]["environment"]
want = {"HOST": "0.0.0.0", "PORT": "4444", "MCPGATEWAY_UI_ENABLED": "true", "MCPGATEWAY_ADMIN_API_ENABLED": "true"}
bad = [f"{k}={env.get(k)!r} want {v!r}" for k, v in want.items() if env.get(k) != v]
for b in bad: print("  -", b)
sys.exit(1 if bad else 0)
PY

# (o) the gateway must trust X-Forwarded-Proto from nginx (otherwise post-login redirects go to http://):
#     nginx and gateway share a compose network with a pinned subnet, and FORWARDED_ALLOW_IPS is exactly that subnet (never "*")
python3 -I - "$TMP/none/mcp-gateway.compose.json" <<'PY' && ok "(o) gateway trusts proxy headers from the compose subnet only" || fail "(o) FORWARDED_ALLOW_IPS / pinned subnet wrong"
import json, sys
d = json.load(open(sys.argv[1]))
env = d["services"]["gateway"]["environment"]
subnets = [c["subnet"] for c in d.get("networks", {}).get("default", {}).get("ipam", {}).get("config", [])]
bad = []
if len(subnets) != 1: bad.append(f"default network subnets {subnets}")
elif env.get("FORWARDED_ALLOW_IPS") != subnets[0]: bad.append(f"FORWARDED_ALLOW_IPS={env.get('FORWARDED_ALLOW_IPS')!r} want {subnets[0]!r}")
if env.get("FORWARDED_ALLOW_IPS", "").strip() == "*": bad.append("must not be *")
for b in bad: print("  -", b)
sys.exit(1 if bad else 0)
PY
grep -q 'X-Forwarded-Proto https' "$TMP/none/files/opt/appserver/apps/mcp-gateway/nginx.conf" && ok "(o) nginx sends X-Forwarded-Proto https" || fail "(o) nginx does not send X-Forwarded-Proto https"

# (j) gateway password shorter than 12 rejected, exactly 12 accepted
if render g11 '{"gateway_admin_password":"Abcdefgh-12"}'; then fail "(j) 11-char gateway password accepted"; else ok "(j) 11-char gateway password rejected"; fi
render g12 '{"gateway_admin_password":"Abcdefgh-123"}' && ok "(j) 12-char gateway password accepted" || fail "(j) 12-char rejected: $(tail -5 "$TMP/g12/apply.log")"

# (k) passwords that compose would cut short (" #" comment, trailing space) are rejected
for pw in 'abcd #efgh12' 'abcdefghijkl '; do
  if render "k1" "$(python3 -I -c 'import json,sys;print(json.dumps({"apps":["openemr"],"openemr_admin_password":sys.argv[1]}))' "$pw")"; then fail "(k) openemr password [$pw] accepted"; else ok "(k) openemr password [$pw] rejected"; fi
done
for pw in 'Pass word#1 #xyz' 'Abcdefgh-1234 '; do
  if render "k2" "$(python3 -I -c 'import json,sys;print(json.dumps({"gateway_admin_password":sys.argv[1]}))' "$pw")"; then fail "(k) gateway password [$pw] accepted"; else ok "(k) gateway password [$pw] rejected"; fi
done

# (l) start.sh runs each app independently and again at every boot via systemd
SS="$TMP/none/files/opt/appserver/start.sh"
if grep -q '^set -e' "$SS" 2>/dev/null; then fail "(l) start.sh aborts on first failing app (set -e)"; else
  [ "$(grep -c 'docker compose' "$SS")" -ge 1 ] && [ "$(grep -c 'docker compose' "$SS")" = "$(grep -c '^) || echo' "$SS")" ] && ok "(l) every app start has its own || fallback" || fail "(l) apps in start.sh are not each guarded"; fi
has none /etc/systemd/system/appserver-apps.service && grep -q 'appserver-apps' "$TMP/none/userdata.json" && ok "(l) systemd unit re-runs start.sh at boot" || fail "(l) appserver-apps.service missing"

# (m) structural: NSG denies the AVD VNet to the gateway/SSH ports (Azure's AllowVnetInBound would otherwise permit it)
grep -q 'access *= "Deny"' "$HERE/../terraform/main.tf" && grep -q '4000' "$HERE/../terraform/main.tf" && ok "(m) NSG deny rule for AVD VNet present" || fail "(m) no deny rule for AVD VNet -> gateway/SSH"

# (n) structural: deploy.yml checks the gateway's /health, not just the open port
grep -q '/health' "$HERE/../ansible/deploy.yml" && grep -q 'ansible.builtin.uri' "$HERE/../ansible/deploy.yml" && ok "(n) deploy.yml probes /health" || fail "(n) deploy.yml does not probe /health"

# (p) le-mcp app: compose, env, network, no published ports, build from the public git URL
if render lemcp '{"apps":["le-mcp"]}'; then
  has lemcp /opt/appserver/apps/le-mcp/compose.yml && ok "(p) le-mcp compose written" || fail "(p) le-mcp compose missing"
  if compose_ok lemcp le-mcp; then
    python3 -I - "$TMP/lemcp/le-mcp.compose.json" <<'PY' && ok "(p) le-mcp compose rules + env" || fail "(p) le-mcp compose/env wrong"
import json, sys
d = json.load(open(sys.argv[1]))
s = d["services"]["le-mcp"]
bad = []
if s.get("ports"): bad.append("publishes ports")
if sorted(s.get("networks", {})) != ["appnet"]: bad.append(f"networks {sorted(s.get('networks', {}))}")
if s.get("restart") != "unless-stopped": bad.append("restart policy")
if s.get("build", {}).get("context") != "https://github.com/mkent-at-loginvsi/avd-lab.git#main:appserver/apps/le-mcp": bad.append(f"build context {s.get('build')}")
n = d.get("networks", {}).get("appnet", {})
if not n.get("external") or n.get("name") != "appnet": bad.append(f"appnet network {n}")
env = s["environment"]
want = {"LE_BASE_URL": "https://leappliance.example.com", "LE_ALLOW_WRITES": "1", "LE_VERIFY_TLS": "0", "LE_API_VERSION": "v8-preview", "LE_TRANSPORT": "streamable-http"}
for k, v in want.items():
    if env.get(k) != v: bad.append(f"{k}={env.get(k)!r} want {v!r}")
if "LE_TOKEN" in env: bad.append("LE_TOKEN present in le-mcp environment")
for b in bad: print("  -", b)
sys.exit(1 if bad else 0)
PY
  else fail "(p) le-mcp compose config: $(cat "$TMP/lemcp/le-mcp.compose.err")"; fi
else fail "(p) render failed: $(tail -5 "$TMP/lemcp/apply.log")"; fi

# (q) the Login Enterprise token never reaches the VM: no LE_TOKEN key and no token variable anywhere in the render
if render ltk '{"apps":["le-mcp"]}'; then
  if grep -rIl "LE_TOKEN" "$TMP/ltk" 2>/dev/null | grep -v "apply.log\|\.tfstate\|/\.terraform" | grep -q .; then fail "(q) LE_TOKEN appears in the rendered files: $(grep -rIl LE_TOKEN "$TMP/ltk" | head -3)"; else ok "(q) no LE_TOKEN in the rendered cloud-init/app files"; fi
else fail "(q) render failed: $(tail -5 "$TMP/ltk/apply.log")"; fi

# (r) le-mcp needs no token variable at all (apps=["le-mcp"] alone renders), and the module takes none
render lr '{"apps":["le-mcp"]}' && ok "(r) apps=[le-mcp] renders with no token input" || fail "(r) le-mcp alone fails to render: $(tail -5 "$TMP/lr/apply.log")"
grep -rn "le_token" "$HERE/../terraform" --include=*.tf >/dev/null 2>&1 && fail "(r) le_token still referenced in Terraform: $(grep -rln le_token "$HERE/../terraform" --include=*.tf | head -3)" || ok "(r) no le_token in Terraform"

# (s) gateway joins appnet and may call only that subnet; start.sh creates appnet first
if compose_ok none mcp-gateway; then
  python3 -I - "$TMP/none/mcp-gateway.compose.json" <<'PY' && ok "(s) gateway on appnet + SSRF allow-list" || fail "(s) gateway appnet/SSRF wrong"
import json, sys
d = json.load(open(sys.argv[1]))
g = d["services"]["gateway"]
bad = []
if sorted(g.get("networks", {})) != ["appnet", "default"]: bad.append(f"gateway networks {sorted(g.get('networks', {}))}")
if not d.get("networks", {}).get("appnet", {}).get("external"): bad.append("appnet not external")
raw = g["environment"].get("SSRF_ALLOWED_NETWORKS")
try: val = json.loads(raw)
except Exception: val = raw
if val != ["172.30.0.0/24"]: bad.append(f"SSRF_ALLOWED_NETWORKS={raw!r}")
for b in bad: print("  -", b)
sys.exit(1 if bad else 0)
PY
fi
SS="$TMP/none/files/opt/appserver/start.sh"
NL="$(grep -n 'docker network create --subnet 172.30.0.0/24 appnet' "$SS" | head -1 | cut -d: -f1)"; DC="$(grep -n 'docker compose' "$SS" | head -1 | cut -d: -f1)"
{ [ -n "$NL" ] && [ -n "$DC" ] && [ "$NL" -lt "$DC" ]; } && ok "(s) appnet created before the first app" || fail "(s) appnet creation missing or after first app (net=$NL compose=$DC)"
grep -q -- '- git' "$TMP/none/userdata.json" && ok "(s) git package installed" || fail "(s) git package missing from cloud-init"

# (t) both apps, naming, and 0/1 switches
render both '{"apps":["le-mcp","openemr"]}' && has both /opt/appserver/apps/le-mcp/compose.yml && has both /opt/appserver/apps/openemr/compose.yml && ok "(t) both optional apps rendered" || fail "(t) both apps: $(tail -4 "$TMP/both/apply.log")"
render badname '{"apps":["mcp"]}' ; grep -q "Valid optional apps: openemr, le-mcp" "$TMP/badname/apply.log" && ok "(t) unknown app lists both valid names" || fail "(t) message: $(tail -4 "$TMP/badname/apply.log")"
for kv in '"le_allow_writes":"true"' '"le_verify_tls":""'; do
  if render sw "{\"apps\":[\"le-mcp\"],$kv}"; then fail "(t) switch value $kv accepted"; else ok "(t) switch value $kv rejected"; fi
done

# (v) le-mcp builds before openemr (registration happens early; openemr's slow first start must not delay it)
SB="$TMP/both/files/opt/appserver/start.sh"
LN="$(grep -n 'apps/le-mcp/compose.yml' "$SB" | head -1 | cut -d: -f1)"; ON="$(grep -n 'apps/openemr/compose.yml' "$SB" | head -1 | cut -d: -f1)"
{ [ -n "$LN" ] && [ -n "$ON" ] && [ "$LN" -lt "$ON" ]; } && ok "(v) le-mcp starts before openemr" || fail "(v) start order wrong (le-mcp line=$LN, openemr line=$ON)"

# (d) unknown app name fails and names the valid one
if render bad '{"apps":["nope"]}'; then fail "(d) unknown app was accepted"; else
  grep -q "Valid optional apps: openemr" "$TMP/bad/apply.log" && ok "(d) unknown app rejected, valid names listed" || fail "(d) error did not list openemr"; fi

# (e) openemr enabled with a short password fails at plan time
if render short '{"apps":["openemr"],"openemr_admin_password":"abc"}'; then fail "(e) short password accepted"; else grep -q "at least 8 characters" "$TMP/short/apply.log" && ok "(e) short password rejected" || fail "(e) wrong error: $(tail -5 "$TMP/short/apply.log")"; fi

# (f) root normalises the comma-separated apps string
cd "$HERE/../terraform" && terraform init -backend=false -input=false >/dev/null 2>&1
GOT="$(echo 'jsonencode(local.enabled_apps)' | terraform console -no-color -var 'apps= OpenEMR , ,openemr' -var vm_admin_password=x -var admin_source_cidr=1.2.3.4/32 2>&1 | tail -1)"
[ "$GOT" = '"[\"openemr\"]"' ] && ok "(f) apps string normalised" || fail "(f) normalisation gave: $GOT"

GOT="$(echo 'jsonencode(local.enabled_apps)' | terraform console -no-color -var 'apps= le-mcp, OpenEMR ,le-mcp' -var vm_admin_password=x -var admin_source_cidr=1.2.3.4/32 -var gateway_admin_password=x 2>&1 | tail -1)"
[ "$GOT" = '"[\"le-mcp\",\"openemr\"]"' ] && ok "(u) le-mcp,openemr normalised and de-duplicated" || fail "(u) normalisation gave: $GOT"

[ "$FAILS" -eq 0 ] && echo "ALL PASSED" || { echo "$FAILS FAILED"; exit 1; }
