# le-mcp (Login Enterprise MCP server), as hosted on the app server

Copied from the maintainer's local `le-mcp` project. Differences: `LE_TRANSPORT=streamable-http` (set in the Dockerfile)
serves MCP on `0.0.0.0:$LE_PORT/mcp` for the Context Forge gateway; with `LE_TRANSPORT` unset it speaks stdio as before.
`mcp` is pinned to 2.3.0. Configuration is by environment: `LE_BASE_URL`, `LE_TOKEN`, `LE_ALLOW_WRITES`, `LE_VERIFY_TLS`,
`LE_API_VERSION` (see `le_mcp/server.py`).

**Token.** The Login Enterprise System Access Token is taken, first match wins, from the `Authorization: Bearer <token>` header of
each MCP request (the Context Forge gateway sends the token it stores for this server), then `LE_TOKEN`, then
`LE_CLIENT_ID` + `LE_CLIENT_SECRET`. On the app server it is not in this container's environment at all: it lives in the gateway,
registered by the deploy playbook from the optional encrypted Semaphore secret `le_token`. With no token anywhere, the server
still starts and lists its tools, and each call returns "No Login Enterprise token configured". The token is never stored in this
repo and never logged.
