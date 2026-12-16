"""Login Enterprise MCP server — OpenAPI-driven.

Design: 352 operations is far too many to expose as individual tools (it would eat
the model's context and make tool selection worse, not better). Instead:

  * A handful of curated, high-signal tools for the things people ask about daily.
  * Three discovery tools (search_endpoints / describe_endpoint / call_endpoint)
    that let the model reach *any* endpoint in the spec on demand.
  * Writes (POST/PUT/PATCH/DELETE) are off by default; set LE_ALLOW_WRITES=1.

Auth, first match wins:
  1. the "Authorization: Bearer <System Access Token>" header of the incoming MCP request (HTTP transport;
     this is how the Context Forge gateway passes the token it stores for this server, so the token never
     has to be on the machine running this server),
  2. LE_TOKEN (System Access Token from the LE UI, sent as Bearer),
  3. LE_CLIENT_ID + LE_CLIENT_SECRET (OAuth2 client-credentials against
     /identityServer/connect/token, scope "api"), with automatic refresh.
With none of them, tools return an error saying so; the server still starts and lists its tools.
"""
from __future__ import annotations

import contextvars, json, os, re, time
from pathlib import Path
from typing import Any, Optional

import httpx
from mcp.server.mcpserver import MCPServer

# ---------------------------------------------------------------- config
BASE_URL = os.environ.get("LE_BASE_URL", "").rstrip("/")          # https://leappliance.example.com
API_VERSION = os.environ.get("LE_API_VERSION", "v8-preview")     # or "v7"
SPEC_PATH = Path(os.environ.get("LE_OPENAPI", Path(__file__).with_name("openapi.json")))
ALLOW_WRITES = os.environ.get("LE_ALLOW_WRITES", "0") == "1"
VERIFY_TLS = os.environ.get("LE_VERIFY_TLS", "1") != "0"         # appliances often have self-signed certs

# Token carried by the MCP request being handled (set by _HeaderToken, never stored or logged).
_req_token: contextvars.ContextVar[Optional[str]] = contextvars.ContextVar("le_request_token", default=None)

class _HeaderToken:
    """Server middleware: remember the request's Bearer token for the duration of that request only."""
    async def __call__(self, ctx, call_next):
        headers = getattr(getattr(ctx, "request", None), "headers", None)
        auth = (headers.get("authorization") if headers else None) or ""
        token = auth[7:].strip() if auth[:7].lower() == "bearer " else None
        reset = _req_token.set(token or None)
        try:
            return await call_next(ctx)
        finally:
            _req_token.reset(reset)

mcp = MCPServer("login-enterprise", middleware=[_HeaderToken()], instructions=(
    "Tools for the Login VSI Login Enterprise public API. Start with the curated tools; "
    "for anything else use search_endpoints -> describe_endpoint -> call_endpoint. "
    "All list endpoints are paginated (count/offset); pass includeTotalCount=true to size a dataset."
))

# ---------------------------------------------------------------- spec index
_spec = json.loads(SPEC_PATH.read_text())
_ops: dict[str, dict] = {}
for path, methods in _spec["paths"].items():
    for method, op in methods.items():
        if method.lower() not in ("get", "post", "put", "patch", "delete"):
            continue
        oid = op["operationId"]
        if oid in _ops:  # the spec reuses a few operationIds; disambiguate by path tail
            oid = f"{oid}__{path.strip('/').split('/')[-1].strip('{}')}"
        _ops[oid] = {"method": method.upper(), "path": path, **op}

def _deref(node: Any, depth: int = 0) -> Any:
    """Inline $ref so describe_endpoint returns self-contained schemas."""
    if depth > 6:
        return node
    if isinstance(node, dict):
        if "$ref" in node:
            target = node["$ref"].split("/")[-1]
            return _deref(_spec["components"]["schemas"].get(target, {}), depth + 1)
        return {k: _deref(v, depth + 1) for k, v in node.items() if k not in ("additionalProperties",)}
    if isinstance(node, list):
        return [_deref(v, depth + 1) for v in node]
    return node

# ---------------------------------------------------------------- auth + http
class _Auth(httpx.Auth):
    def __init__(self):
        self.token = os.environ.get("LE_TOKEN")
        self.cid, self.secret = os.environ.get("LE_CLIENT_ID"), os.environ.get("LE_CLIENT_SECRET")
        self.exp = float("inf") if self.token else 0.0

    def _refresh(self):
        r = httpx.post(f"{BASE_URL}/identityServer/connect/token", verify=VERIFY_TLS, timeout=30,
                       data={"grant_type": "client_credentials", "client_id": self.cid,
                             "client_secret": self.secret, "scope": "api"})
        r.raise_for_status()
        body = r.json()
        self.token = body["access_token"]
        self.exp = time.time() + body.get("expires_in", 3600) - 60

    def auth_flow(self, request):
        token = _req_token.get()
        if not token:
            if not self.token and not (self.cid and self.secret):
                raise RuntimeError("No Login Enterprise token configured. Send one as 'Authorization: Bearer <token>' "
                                   "(e.g. register this server in the gateway with a bearer token), or set LE_TOKEN, "
                                   "or LE_CLIENT_ID + LE_CLIENT_SECRET")
            if time.time() >= self.exp:
                self._refresh()
            token = self.token
        request.headers["Authorization"] = f"Bearer {token}"
        yield request

_client: Optional[httpx.Client] = None
def client() -> httpx.Client:
    global _client
    if _client is None:
        if not BASE_URL:
            raise RuntimeError("LE_BASE_URL is not set")
        _client = httpx.Client(base_url=f"{BASE_URL}/publicApi", auth=_Auth(),
                               verify=VERIFY_TLS, timeout=60)
    return _client

def _request(method: str, path: str, params: dict | None = None, body: Any = None) -> Any:
    path = path.replace("/v8-preview/", f"/{API_VERSION}/")
    params = {k: v for k, v in (params or {}).items() if v is not None}
    try:
        r = client().request(method, path, params=params, json=body)
    except RuntimeError as e:                      # config problems
        return {"error": "configuration", "detail": str(e), "config": _config_summary()}
    except httpx.HTTPStatusError as e:             # token endpoint rejected us
        return {"error": "auth", "detail": f"token request returned {e.response.status_code}: {e.response.text[:500]}"}
    except httpx.ConnectError as e:
        return {"error": "connect", "detail": str(e), "hint": "DNS/firewall/VPN? Self-signed cert -> LE_VERIFY_TLS=0",
                "base_url": BASE_URL}
    except httpx.HTTPError as e:
        return {"error": type(e).__name__, "detail": str(e)}
    if r.status_code >= 400:
        # Surface ProblemDetails so the model can self-correct instead of guessing.
        try:
            detail = r.json()
        except ValueError:
            detail = r.text
        return {"error": r.status_code, "detail": detail, "url": str(r.request.url)}
    if r.status_code == 204 or not r.content:
        return {"status": r.status_code}
    ctype = r.headers.get("content-type", "")
    return r.json() if "json" in ctype else {"status": r.status_code, "content_type": ctype, "bytes": len(r.content)}

def _config_summary() -> dict:
    return {"LE_BASE_URL": BASE_URL or "(unset)", "LE_API_VERSION": API_VERSION,
            "auth_mode": "request-header" if _req_token.get() else
                         "token" if os.environ.get("LE_TOKEN") else
                         "client_credentials" if os.environ.get("LE_CLIENT_ID") else "(none)",
            "LE_ALLOW_WRITES": ALLOW_WRITES, "LE_VERIFY_TLS": VERIFY_TLS, "spec_ops": len(_ops)}

@mcp.tool()
def connection_check() -> dict:
    """Diagnose the server: shows effective config (no secrets) and tries one unauthenticated
    and one authenticated request against the appliance. Call this first if other tools fail."""
    out = {"config": _config_summary()}
    if not BASE_URL:
        out["verdict"] = "LE_BASE_URL is not set in the MCP server's environment"
        return out
    try:
        r = httpx.get(f"{BASE_URL}/identityServer/.well-known/openid-configuration", verify=VERIFY_TLS, timeout=15)
        out["reachability"] = {"status": r.status_code, "ok": r.status_code == 200}
    except Exception as e:
        out["reachability"] = {"error": type(e).__name__, "detail": str(e)}
        out["verdict"] = "cannot reach the appliance from where the MCP server runs"
        return out
    out["authenticated_call"] = _request("GET", "/v8-preview/system/version")
    out["verdict"] = ("OK" if "error" not in out["authenticated_call"]
                      else "reachable, but the authenticated call failed — see authenticated_call")
    return out

# ---------------------------------------------------------------- discovery tools
@mcp.tool()
def search_endpoints(query: str, limit: int = 25) -> list[dict]:
    """Find API operations by keyword (matches operationId, path, summary, tag).
    Returns operationId + method + path + summary. Use describe_endpoint next."""
    words = [w.lower() for w in re.split(r"\W+", query) if w]
    out = []
    for oid, op in _ops.items():
        hay = " ".join([oid, op["path"], op.get("summary", ""), *op.get("tags", [])]).lower()
        score = sum(hay.count(w) for w in words)
        if score:
            out.append((score, {"operationId": oid, "method": op["method"], "path": op["path"],
                                "summary": op.get("summary", ""), "tag": (op.get("tags") or [""])[0]}))
    out.sort(key=lambda x: -x[0])
    return [o for _, o in out[:limit]]

@mcp.tool()
def describe_endpoint(operation_id: str) -> dict:
    """Full parameter and request-body schema for one operation (refs inlined)."""
    op = _ops.get(operation_id)
    if not op:
        return {"error": f"unknown operationId {operation_id!r}; try search_endpoints"}
    return {
        "operationId": operation_id, "method": op["method"], "path": op["path"],
        "summary": op.get("summary"), "description": op.get("description"),
        "parameters": _deref(op.get("parameters", [])),
        "requestBody": _deref(op.get("requestBody", {}).get("content", {}).get("application/json", {}).get("schema")),
        "writes": op["method"] != "GET",
    }

@mcp.tool()
def call_endpoint(operation_id: str, path_params: dict[str, Any] | None = None,
                  query: dict[str, Any] | None = None, body: Any = None) -> Any:
    """Invoke any operation from the spec. Supply path_params for {placeholders},
    query for query-string params, body for JSON request bodies.
    Non-GET operations require LE_ALLOW_WRITES=1 on the server."""
    op = _ops.get(operation_id)
    if not op:
        return {"error": f"unknown operationId {operation_id!r}"}
    if op["method"] != "GET" and not ALLOW_WRITES:
        return {"error": "writes disabled", "hint": "start the server with LE_ALLOW_WRITES=1"}
    path = op["path"]
    for k, v in (path_params or {}).items():
        path = path.replace("{" + k + "}", str(v))
    if "{" in path:
        return {"error": f"unfilled path parameter in {path}"}
    return _request(op["method"], path, query, body)

# ---------------------------------------------------------------- curated tools
@mcp.tool()
def list_tests(test_type: str | None = None, filter: str | None = None, count: int = 50, offset: int = 0) -> Any:
    """List tests. test_type: applicationTest | loadTest | continuousTest."""
    return _request("GET", "/v8-preview/tests", {"testType": test_type, "filter": filter,
                                                  "count": count, "offset": offset, "includeTotalCount": True})

@mcp.tool()
def get_test(test_id: str, include: str = "all") -> Any:
    """Get a test by id. include: none|connectionResources|workload|thresholds|all."""
    return _request("GET", f"/v8-preview/tests/{test_id}", {"include": include})

@mcp.tool()
def list_test_runs(test_id: str, count: int = 20, offset: int = 0) -> Any:
    """Test runs for a test, newest first."""
    return _request("GET", f"/v8-preview/tests/{test_id}/test-runs",
                    {"orderBy": "created", "direction": "desc", "count": count, "offset": offset, "includeTotalCount": True})

@mcp.tool()
def get_test_run(test_run_id: str) -> Any:
    """Test run details incl. config snapshot, EUX score / VSImax (load tests), success counts."""
    return _request("GET", f"/v8-preview/test-runs/{test_run_id}", {"include": "all"})

@mcp.tool()
def get_load_test_eux(test_run_id: str) -> Any:
    """EUX score timeline for a load/continuous test run (hourly aggregate + VSImax statistics)."""
    return {"statistics": _request("GET", f"/v8-preview/test-runs/{test_run_id}/statistics"),
            "eux_per_hour": _request("GET", f"/v8-preview/test-runs/{test_run_id}/aggregated-eux-results")}

@mcp.tool()
def list_events(test_run_id: str | None = None, event_types: list[str] | None = None,
                count: int = 50, offset: int = 0) -> Any:
    """Events (failures, threshold breaches, test lifecycle). Optionally scoped to one test run.
    Common event_types: loginFailure, applicationFailure, applicationThresholdExceeded, launcherOffline."""
    params = {"orderBy": "timestamp", "direction": "desc", "count": count, "offset": offset,
              "includeTotalCount": True, "eventTypes": event_types}
    path = f"/v8-preview/test-runs/{test_run_id}/events" if test_run_id else "/v8-preview/events"
    return _request("GET", path, params)

@mcp.tool()
def list_launchers(online: bool | None = None, filter: str | None = None, count: int = 100) -> Any:
    """Launchers with online state, version and location."""
    return _request("GET", "/v8-preview/launchers", {"online": online, "filter": filter, "count": count, "includeTotalCount": True})

@mcp.tool()
def continuous_test_health(time_range: str = "last15Minutes", include_disabled: bool = False) -> Any:
    """Fleet-wide continuous-test diagnostics: login/app failure rates, latency, login time per test.
    time_range: last15Minutes | last30Minutes | lastHour."""
    return _request("GET", f"/v8-preview/test-runs/continuous-tests/diagnostics/{time_range}",
                    {"includeDisabled": include_disabled})

@mcp.tool()
def system_version() -> Any:
    """Appliance version (current vs latest) and EUX version."""
    return {"system": _request("GET", "/v8-preview/system/version"),
            "eux": _request("GET", "/v8-preview/system/eux-version")}

def main():
    # Transport is chosen by env: stdio (default, for local MCP clients) or streamable-http (behind the gateway).
    transport = os.environ.get("LE_TRANSPORT", "stdio")
    if transport == "stdio":
        mcp.run()
    elif transport == "streamable-http":
        from mcp.server.transport_security import TransportSecuritySettings
        # The gateway calls us as http://le-mcp:8000/mcp on a private Docker network; nothing else can reach this
        # port, so Host-header (DNS rebinding) checks, meant for servers on localhost, are switched off.
        mcp.run("streamable-http", host="0.0.0.0", port=int(os.environ.get("LE_PORT", "8000")),
                transport_security=TransportSecuritySettings(enable_dns_rebinding_protection=False))
    else:
        raise SystemExit(f"LE_TRANSPORT must be 'stdio' or 'streamable-http', got {transport!r}")

if __name__ == "__main__":
    main()
