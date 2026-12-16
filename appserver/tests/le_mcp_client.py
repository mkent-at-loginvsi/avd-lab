"""Tiny MCP client for tests. Usage: le_mcp_client.py <port> <tool> <token|-> [<token|-> ...]
Opens one MCP session and calls <tool> once per token argument ("-" = no Authorization header),
printing one line of result text per call."""
import json, sys, urllib.request

port, tool, tokens = sys.argv[1], sys.argv[2], sys.argv[3:]
URL = f"http://127.0.0.1:{port}/mcp"
BASE = {"Content-Type": "application/json", "Accept": "application/json, text/event-stream", "Host": "le-mcp:8000"}

def post(body, sid=None, token=None):
    h = dict(BASE)
    if sid: h["Mcp-Session-Id"] = sid
    if token and token != "-": h["Authorization"] = f"Bearer {token}"
    r = urllib.request.urlopen(urllib.request.Request(URL, json.dumps(body).encode(), h), timeout=30)
    txt = r.read().decode()
    data = [l[6:] for l in txt.splitlines() if l.startswith("data: ")]
    return r.headers.get("mcp-session-id"), (json.loads(data[0]) if data else (json.loads(txt) if txt.strip() else None))

sid, _ = post({"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {
    "protocolVersion": "2025-03-26", "capabilities": {}, "clientInfo": {"name": "t", "version": "0"}}}, token=tokens[0])
post({"jsonrpc": "2.0", "method": "notifications/initialized"}, sid, tokens[0])
for i, tok in enumerate(tokens):
    _, res = post({"jsonrpc": "2.0", "id": 10 + i, "method": "tools/call",
                   "params": {"name": tool, "arguments": {}}}, sid, tok)
    r = res.get("result") or {}
    text = " ".join(c.get("text", "") for c in r.get("content", [])) or json.dumps(res.get("error"))
    print(text.replace("\n", " "))
