#!/usr/bin/env bash
# Smoke test for appserver/apps/le-mcp: installs it into a throwaway venv, then checks the streamable-HTTP
# transport (as the gateway will call it, Host: le-mcp:8000) and that stdio is still the default.
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
SRC="$HERE/../apps/le-mcp"
TMP="$(mktemp -d)"
SERVER_PID=""
trap '[ -n "$SERVER_PID" ] && kill "$SERVER_PID" 2>/dev/null; rm -rf "$TMP"' EXIT
fail() { echo "FAIL: $*"; exit 1; }

[ -f "$SRC/pyproject.toml" ] || fail "no $SRC/pyproject.toml (source not copied yet)"
# Install from a copy so pip's build/ and egg-info never land in the source tree.
cp -R "$SRC" "$TMP/src" && python3 -m venv "$TMP/venv" && "$TMP/venv/bin/pip" install -q "$TMP/src" >"$TMP/pip.log" 2>&1 || fail "pip install failed: $(tail -5 "$TMP/pip.log")"
PORT="$(python3 -I -c 'import socket;s=socket.socket();s.bind(("127.0.0.1",0));print(s.getsockname()[1])')"

# (a) HTTP transport
LE_TRANSPORT=streamable-http LE_PORT="$PORT" LE_BASE_URL=https://example.invalid "$TMP/venv/bin/python" -m le_mcp.server >"$TMP/server.log" 2>&1 &
SERVER_PID=$!
python3 -I - "$PORT" <<'PY' || { echo "--- server log"; tail -20 "$TMP/server.log"; fail "http transport"; }
import json, sys, time, urllib.request
port = sys.argv[1]
URL = f"http://127.0.0.1:{port}/mcp"
H = {"Content-Type": "application/json", "Accept": "application/json, text/event-stream", "Host": "le-mcp:8000"}
def post(body, sid=None):
    h = dict(H)
    if sid: h["Mcp-Session-Id"] = sid
    r = urllib.request.urlopen(urllib.request.Request(URL, json.dumps(body).encode(), h), timeout=15)
    txt = r.read().decode()
    data = [l[6:] for l in txt.splitlines() if l.startswith("data: ")]
    return r.headers.get("mcp-session-id"), (json.loads(data[0]) if data else (json.loads(txt) if txt.strip() else None))
for _ in range(40):
    try:
        sid, res = post({"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-03-26","capabilities":{},"clientInfo":{"name":"smoke","version":"0"}}})
        break
    except Exception as e:
        err = e; time.sleep(0.5)
else:
    sys.exit(f"server never answered initialize: {err}")
assert res and "result" in res, res
post({"jsonrpc":"2.0","method":"notifications/initialized"}, sid)
_, tools = post({"jsonrpc":"2.0","id":2,"method":"tools/list","params":{}}, sid)
names = sorted(t["name"] for t in tools["result"]["tools"])
assert len(names) == 13, (len(names), names)
for want in ("list_tests", "search_endpoints", "call_endpoint", "connection_check"):
    assert want in names, (want, names)
print("http ok:", len(names), "tools")
PY
kill "$SERVER_PID" 2>/dev/null; SERVER_PID=""

# (c) per-request token: header beats env, env is the fallback, neither -> readable error and no upstream call
FPORT="$(python3 -I -c 'import socket;s=socket.socket();s.bind(("127.0.0.1",0));print(s.getsockname()[1])')"
FAKE_PID=""; trap '[ -n "$SERVER_PID" ] && kill "$SERVER_PID" 2>/dev/null; [ -n "$FAKE_PID" ] && kill "$FAKE_PID" 2>/dev/null; rm -rf "$TMP"' EXIT
python3 -I "$HERE/fake_le.py" "$FPORT" "$TMP/seen" & FAKE_PID=$!
sleep 1
start_srv() { # $1 = extra env assignment (or "X=1")
  env LE_TRANSPORT=streamable-http LE_PORT="$PORT" LE_BASE_URL="http://127.0.0.1:$FPORT" "$1" "$TMP/venv/bin/python" -m le_mcp.server >"$TMP/server2.log" 2>&1 &
  SERVER_PID=$!
  for _ in $(seq 40); do curl -s -o /dev/null "http://127.0.0.1:$PORT/mcp" && break; sleep 0.3; done
}
stop_srv() { kill "$SERVER_PID" 2>/dev/null; wait "$SERVER_PID" 2>/dev/null; SERVER_PID=""; }
: > "$TMP/seen"
start_srv X=1
OUT="$(python3 -I "$HERE/le_mcp_client.py" "$PORT" list_launchers hdr-tok-1 hdr-tok-2 - 2>&1)"
echo "$OUT" | sed -n 3p | grep -q "No Login Enterprise token configured" || fail "no-token call did not return the readable error: $OUT"
[ "$(sed -n 1p "$TMP/seen")" = "Bearer hdr-tok-1" ] && [ "$(sed -n 2p "$TMP/seen")" = "Bearer hdr-tok-2" ] || fail "header tokens not forwarded per call: $(cat "$TMP/seen")"
[ "$(wc -l < "$TMP/seen" | tr -d ' ')" = "2" ] || fail "the no-token call still reached the appliance: $(cat "$TMP/seen")"
echo "header token per request ok (two sessions-calls, two tokens, no sticking, no upstream call without a token)"
stop_srv
: > "$TMP/seen"
start_srv LE_TOKEN=env-tok
python3 -I "$HERE/le_mcp_client.py" "$PORT" list_launchers - hdr-tok-3 - >/dev/null 2>&1
[ "$(sed -n 1p "$TMP/seen")" = "Bearer env-tok" ] && [ "$(sed -n 2p "$TMP/seen")" = "Bearer hdr-tok-3" ] && [ "$(sed -n 3p "$TMP/seen")" = "Bearer env-tok" ] || fail "env/header precedence wrong: $(cat "$TMP/seen")"
echo "env fallback and header precedence ok"
stop_srv
grep -q "hdr-tok\|env-tok" "$TMP/server2.log" && fail "a token value appears in the server log"
echo "no token in server log ok"

# (b) stdio stays the default
OUT="$(printf '%s\n' '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-03-26","capabilities":{},"clientInfo":{"name":"smoke","version":"0"}}}' | env -u LE_TRANSPORT LE_BASE_URL=https://example.invalid timeout 20 "$TMP/venv/bin/python" -m le_mcp.server 2>/dev/null | head -1)"
echo "$OUT" | grep -q '"serverInfo"' && echo "stdio ok" || fail "stdio initialize gave: $OUT"
echo "SMOKE PASSED"
