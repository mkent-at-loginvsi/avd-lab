#!/bin/bash
# Self-signed certificate for the gateway's nginx (first boot only).
set -euo pipefail
d=/opt/appserver/apps/mcp-gateway/certs
mkdir -p "$d"
if [ ! -s "$d/tls.crt" ]; then
  openssl req -x509 -newkey rsa:2048 -nodes -days 825 -subj "/CN=${host}" \
    -addext "subjectAltName=DNS:${host},IP:10.80.1.4" \
    -keyout "$d/tls.key" -out "$d/tls.crt"
  chmod 0644 "$d/tls.crt" "$d/tls.key"
fi
