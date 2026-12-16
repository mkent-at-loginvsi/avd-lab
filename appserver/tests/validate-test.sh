#!/usr/bin/env bash
# deploy.yml's `validate` tag: apps list and secrets are checked before anything touches Azure.
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"; FAILS=0
fail() { echo "FAIL: $*"; FAILS=$((FAILS+1)); }; ok() { echo "ok:   $*"; }
BASE=(-e ARM_CLIENT_ID=x -e ARM_CLIENT_SECRET=x -e ARM_SUBSCRIPTION_ID=x -e ARM_TENANT_ID=x -e admin_source_cidr=1.2.3.4/32 -e vm_admin_password=x -e gateway_admin_password=Gateway-Admin-1)
v() { ANSIBLE_NOCOLOR=1 ansible-playbook "$HERE/../ansible/deploy.yml" --tags validate "${BASE[@]}" "$@" 2>&1; }
OUT="$(v -e apps=nope)";                       echo "$OUT" | grep -q "openemr, le-mcp" && ! echo "$OUT" | grep -q "failed=0" && ok "unknown app names both valid apps" || fail "apps=nope: $(echo "$OUT" | tail -3)"
OUT="$(v -e apps=le-mcp)";                     echo "$OUT" | grep -q "failed=0" && ok "le-mcp without le_token passes (token is optional)" || fail "le-mcp w/o token: $(echo "$OUT" | tail -3)"
OUT="$(v -e apps=le-mcp -e le_token=LE-token-abcdef123)"; echo "$OUT" | grep -q "failed=0" && ok "le-mcp with a normal token passes" || fail "le-mcp with token: $(echo "$OUT" | tail -3)"
OUT="$(v -e apps=le-mcp -e '{"le_token":"abcdefgh\nijklmnop"}')"; echo "$OUT" | grep -q "le_token" && ! echo "$OUT" | grep -q "failed=0" && ok "multi-line le_token rejected, message names le_token" || fail "newline token: $(echo "$OUT" | tail -3)"
OUT="$(v -e '{"apps":" LE-MCP , OpenEMR ,le-mcp"}' -e le_token=LE-token-abcdef123 -e openemr_admin_password=Lab-Admin-1)"; echo "$OUT" | grep -q "failed=0" && ok "messy apps string with token passes" || fail "messy apps: $(echo "$OUT" | tail -3)"
OUT="$(v -e apps=)";                           echo "$OUT" | grep -q "failed=0" && ok "empty apps passes (gateway only)" || fail "empty apps: $(echo "$OUT" | tail -3)"
[ "$FAILS" -eq 0 ] && echo "VALIDATE PASSED" || { echo "$FAILS FAILED"; exit 1; }
