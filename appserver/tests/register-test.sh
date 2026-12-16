#!/usr/bin/env bash
# Runs ansible/tasks/register-le-mcp.yml against tests/fake_gateway.py: creates once, is idempotent, retries while
# le-mcp starts, fails readably on a bad password / unreachable gateway, and never prints the password or the JWT.
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
TMP="$(mktemp -d)"; GW_PID=""; GW2_PID=""; GW3_PID=""; GW4_PID=""
trap '[ -n "$GW_PID" ] && kill "$GW_PID" 2>/dev/null; [ -n "$GW2_PID" ] && kill "$GW2_PID" 2>/dev/null; rm -rf "$TMP"' EXIT
FAILS=0; fail() { echo "FAIL: $*"; FAILS=$((FAILS+1)); }; ok() { echo "ok:   $*"; }
PORT="$(python3 -I -c 'import socket;s=socket.socket();s.bind(("127.0.0.1",0));print(s.getsockname()[1])')"
EMAIL="admin@example.com"; PW='Right-Pass-123#x'; BADPW='Wrong-Pass-456$y'
FAKE_EMAIL="$EMAIL" FAKE_PASSWORD="$PW" FAKE_FAIL_CREATES=2 python3 -I "$HERE/fake_gateway.py" "$PORT" & GW_PID=$!
for _ in $(seq 30); do curl -s "http://127.0.0.1:$PORT/_stats" >/dev/null && break; sleep 0.2; done
run() { # run <password> <logfile> [extra -e ...]
  local pw="$1" log="$2"; shift 2
  ANSIBLE_NOCOLOR=1 ansible-playbook "$HERE/register-wrapper.yml" -e "gw_base_url=http://127.0.0.1:$PORT" -e "gateway_admin_email=$EMAIL" \
    -e "{\"gateway_admin_password\": \"$pw\"}" -e register_retry_delay=1 -e register_retries=6 "$@" >"$log" 2>&1
}
creates() { curl -s "http://127.0.0.1:$PORT/_stats" | python3 -I -c 'import json,sys;print(json.load(sys.stdin)["creates"])'; }

run "$PW" "$TMP/r1.log" && ok "first run succeeds (after 2 transient 502s)" || { fail "first run failed"; tail -15 "$TMP/r1.log"; }
[ "$(creates)" = "1" ] && ok "exactly one create" || fail "creates=$(creates)"
grep -q "13 tools" "$TMP/r1.log" && ok "reports the tool count" || fail "no tool count in output"
run "$PW" "$TMP/r2.log" && grep -q "already registered" "$TMP/r2.log" && [ "$(creates)" = "1" ] && ok "second run is a no-op" || { fail "second run not idempotent"; tail -10 "$TMP/r2.log"; }
if run "$BADPW" "$TMP/r3.log"; then fail "wrong password accepted"; else grep -q "Could not log in" "$TMP/r3.log" && ok "wrong password fails readably" || { fail "wrong-password message unreadable"; tail -10 "$TMP/r3.log"; }; fi
# gateway that never accepts the registration (le-mcp build failed): the message must say how to recover (re-running alone does not rebuild)
PORT2="$(python3 -I -c 'import socket;s=socket.socket();s.bind(("127.0.0.1",0));print(s.getsockname()[1])')"
FAKE_EMAIL="$EMAIL" FAKE_PASSWORD="$PW" FAKE_FAIL_CREATES=999 python3 -I "$HERE/fake_gateway.py" "$PORT2" & GW2_PID=$!
for _ in $(seq 30); do curl -s "http://127.0.0.1:$PORT2/_stats" >/dev/null && break; sleep 0.2; done
ANSIBLE_NOCOLOR=1 ansible-playbook "$HERE/register-wrapper.yml" -e "gw_base_url=http://127.0.0.1:$PORT2" -e "gateway_admin_email=$EMAIL" -e "{\"gateway_admin_password\": \"$PW\"}" -e register_retry_delay=1 -e register_retries=2 >"$TMP/r5.log" 2>&1 && fail "never-ready gateway reported success" || { grep -q "Labs - Park" "$TMP/r5.log" && grep -q "Labs - Unpark" "$TMP/r5.log" && ok "create failure message says how to rebuild (Park/Unpark)" || { fail "create-failure message lacks the Park/Unpark remedy"; tail -8 "$TMP/r5.log"; }; }
kill "$GW2_PID" 2>/dev/null
grep -q "register_retries | default(60)" "$HERE/../ansible/tasks/register-le-mcp.yml" && ok "default retry window is 60 x delay" || fail "default register_retries is not 60"
# --- bearer token: created with it, updated in place, never erased by an empty le_token, never printed
stat() { curl -s "http://127.0.0.1:$1/_stats" | python3 -I -c "import json,sys;d=json.load(sys.stdin);g=(d['gateways'] or [{}])[0];print($2)"; }
startgw() { # startgw <varname-for-port> <varname-for-pid>
  local p; p="$(python3 -I -c 'import socket;s=socket.socket();s.bind(("127.0.0.1",0));print(s.getsockname()[1])')"
  FAKE_EMAIL="$EMAIL" FAKE_PASSWORD="$PW" python3 -I "$HERE/fake_gateway.py" "$p" & local pid=$!
  for _ in $(seq 30); do curl -s "http://127.0.0.1:$p/_stats" >/dev/null && break; sleep 0.2; done
  printf -v "$1" %s "$p"; printf -v "$2" %s "$pid"
}
runp() { # runp <port> <logfile> [extra -e ...]
  local port="$1" log="$2"; shift 2
  ANSIBLE_NOCOLOR=1 ansible-playbook "$HERE/register-wrapper.yml" -e "gw_base_url=http://127.0.0.1:$port" -e "gateway_admin_email=$EMAIL" \
    -e "{\"gateway_admin_password\": \"$PW\"}" -e register_retry_delay=1 -e register_retries=3 "$@" >"$log" 2>&1
}
startgw P3 GW3_PID; trap '[ -n "$GW_PID" ] && kill "$GW_PID" 2>/dev/null; [ -n "$GW2_PID" ] && kill "$GW2_PID" 2>/dev/null; kill $GW3_PID $GW4_PID 2>/dev/null; rm -rf "$TMP"' EXIT
runp "$P3" "$TMP/t1.log" -e le_token=tok-one-AAAA && [ "$(stat "$P3" "d['creates']")" = "1" ] && [ "$(stat "$P3" "g['auth_type']+':'+g['token']")" = "bearer:tok-one-AAAA" ] && grep -q "with a Login Enterprise token" "$TMP/t1.log" && ok "created with the bearer token" || { fail "create with token"; tail -8 "$TMP/t1.log"; }
runp "$P3" "$TMP/t2.log" -e le_token=tok-two-BBBB && [ "$(stat "$P3" "d['creates']")" = "1" ] && [ "$(stat "$P3" "d['updates']")" = "1" ] && [ "$(stat "$P3" "g['token']")" = "tok-two-BBBB" ] && [ "$(stat "$P3" "g['url']+' '+g['transport']")" = "http://le-mcp:8000/mcp STREAMABLEHTTP" ] && ok "existing entry updated in place with the new token (URL/transport intact)" || { fail "update with token"; tail -8 "$TMP/t2.log"; }
runp "$P3" "$TMP/t3.log" && [ "$(stat "$P3" "d['updates']")" = "1" ] && [ "$(stat "$P3" "g['token']")" = "tok-two-BBBB" ] && grep -q "left unchanged" "$TMP/t3.log" && ok "empty le_token leaves an existing token alone" || { fail "empty token erased/updated"; tail -8 "$TMP/t3.log"; }
startgw P4 GW4_PID
runp "$P4" "$TMP/t4.log" && [ "$(stat "$P4" "str(g['auth_type'])")" = "None" ] && grep -q "WITHOUT a Login Enterprise token" "$TMP/t4.log" && ok "no token: created without auth, message says how to add one" || { fail "create without token"; tail -8 "$TMP/t4.log"; }
if grep -l -e tok-one-AAAA -e tok-two-BBBB "$TMP"/t*.log >/dev/null 2>&1; then fail "a Login Enterprise token appears in the ansible output"; else ok "no Login Enterprise token in any output"; fi

kill "$GW_PID" 2>/dev/null; GW_PID=""; sleep 0.5
if run "$PW" "$TMP/r4.log" -e register_retries=2; then fail "unreachable gateway reported success"; else grep -q "Could not log in" "$TMP/r4.log" && ok "unreachable gateway fails readably" || { fail "unreachable message unreadable"; tail -10 "$TMP/r4.log"; }; fi
if grep -l -e "$PW" -e "$BADPW" -e "JWT-SECRET-TOKEN-XYZ" "$TMP"/r*.log >/dev/null 2>&1; then fail "a secret appears in the ansible output: $(grep -l -e "$PW" -e "$BADPW" -e JWT-SECRET-TOKEN-XYZ "$TMP"/r*.log | xargs -n1 basename | tr '\n' ' ')"; else ok "no password or JWT in any output"; fi
[ "$FAILS" -eq 0 ] && echo "REGISTER PASSED" || { echo "$FAILS FAILED"; exit 1; }
