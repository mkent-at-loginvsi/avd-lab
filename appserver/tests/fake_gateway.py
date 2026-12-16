"""Minimal stand-in for the Context Forge gateway API (shapes taken from v1.1.3 source), for offline tests.

Env: FAKE_EMAIL, FAKE_PASSWORD, FAKE_FAIL_CREATES (first N creates answer 502, like le-mcp still building).
GET /_stats returns {"creates": n, "updates": n, "gateways": [{name,url,transport,auth_type,token}]} (test-only: it shows the stored token).
GET /v1/gateways masks a stored bearer token as "*****", like the real gateway.
"""
import json, os, sys
from http.server import BaseHTTPRequestHandler, HTTPServer

TOKEN = "JWT-SECRET-TOKEN-XYZ"
state = {"gateways": [], "creates": 0, "updates": 0, "failed": 0}

def public(g):
    return {k: v for k, v in g.items() if k != "token"} | ({"auth_token": "*****"} if g.get("auth_type") == "bearer" else {})

class H(BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def _send(self, code, body):
        data = json.dumps(body).encode()
        self.send_response(code); self.send_header("Content-Type", "application/json"); self.send_header("Content-Length", str(len(data))); self.end_headers(); self.wfile.write(data)
    def _auth(self):
        if self.headers.get("Authorization") != f"Bearer {TOKEN}":
            self._send(401, {"detail": "Not authenticated"}); return False
        return True
    def _body(self):
        n = int(self.headers.get("Content-Length") or 0)
        return json.loads(self.rfile.read(n) or b"{}")
    def do_GET(self):
        if self.path == "/_stats": return self._send(200, {"creates": state["creates"], "updates": state["updates"], "gateways": state["gateways"]})
        if not self._auth(): return
        if self.path.startswith("/v1/gateways"): return self._send(200, [public(g) for g in state["gateways"]])
        if self.path.startswith("/v1/tools"): return self._send(200, [{"name": f"tool{i}"} for i in range(13)] if state["gateways"] else [])
        self._send(404, {"detail": "not found"})
    def do_POST(self):
        b = self._body()
        if self.path == "/v1/auth/email/login":
            if b.get("email") == os.environ["FAKE_EMAIL"] and b.get("password") == os.environ["FAKE_PASSWORD"]:
                return self._send(200, {"access_token": TOKEN, "token_type": "bearer", "expires_in": 3600})
            return self._send(401, {"detail": "Invalid email or password"})
        if self.path.startswith("/v1/gateways"):
            if not self._auth(): return
            if state["failed"] < int(os.environ.get("FAKE_FAIL_CREATES", "0")):
                state["failed"] += 1; return self._send(502, {"detail": "upstream not ready"})
            if any(g["name"] == b.get("name") for g in state["gateways"]):
                return self._send(409, {"detail": "Gateway name already exists"})
            state["creates"] += 1
            if b.get("auth_type") == "bearer" and not b.get("auth_token"):
                state["creates"] -= 1; return self._send(422, {"detail": "For 'bearer' auth, 'auth_token' must be provided."})
            g = {"id": f"gw{state['creates']}", "name": b["name"], "url": b["url"], "transport": b.get("transport"), "enabled": True, "reachable": True,
                 "auth_type": b.get("auth_type"), "token": b.get("auth_token")}
            state["gateways"].append(g)
            return self._send(201, public(g))
        self._send(404, {"detail": "not found"})
    def do_PUT(self):
        b = self._body()
        if not self._auth(): return
        if self.path.startswith("/v1/gateways/"):
            gid = self.path.split("/v1/gateways/", 1)[1].split("?")[0]
            for g in state["gateways"]:
                if g["id"] == gid:
                    if b.get("auth_type") == "bearer" and not b.get("auth_token"):
                        return self._send(422, {"detail": "For 'bearer' auth, 'auth_token' must be provided."})
                    for k in ("name", "url", "transport", "auth_type"):
                        if b.get(k) is not None: g[k] = b[k]
                    if "auth_token" in b: g["token"] = b["auth_token"]
                    state["updates"] += 1
                    return self._send(200, public(g))
            return self._send(404, {"detail": "Gateway not found"})
        self._send(404, {"detail": "not found"})

if __name__ == "__main__":
    HTTPServer(("127.0.0.1", int(sys.argv[1])), H).serve_forever()
