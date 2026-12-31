#!/bin/sh
# Connects an AI the way somebody would: the protocol's own client library, a
# real browser on the page that asks, and HTTPS in front of the image that
# ships — then uses Cadence through it.
#
#   scripts/mcp-test.sh
#
# `public-test.py` is what gets in without being let in. This is whether
# being let in works.
set -eu
cd "$(dirname "$0")/.."
work=${CADENCE_DEV_DIR:-/tmp/cadence-web}
export CADENCE_PW="$work/pw" CADENCE_MCP="$work/mcp" CADENCE_SHOTS="$work/shots"
name=cadence-mcp-check

if [ ! -d "$CADENCE_PW/node_modules/playwright" ]; then
  mkdir -p "$CADENCE_PW"
  (cd "$CADENCE_PW" && npm init -y >/dev/null && npm install playwright >/dev/null && npx playwright install webkit)
fi
if [ ! -d "$CADENCE_MCP/node_modules/@modelcontextprotocol/client" ]; then
  mkdir -p "$CADENCE_MCP"
  # Both: the older one is what most programs still have in them.
  (cd "$CADENCE_MCP" && npm init -y >/dev/null && npm install @modelcontextprotocol/client @modelcontextprotocol/sdk >/dev/null)
fi
[ -f "$CADENCE_MCP/key.pem" ] || openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -subj /CN=localhost \
  -addext subjectAltName=DNS:localhost -keyout "$CADENCE_MCP/key.pem" -out "$CADENCE_MCP/cert.pem" 2>/dev/null

docker build -q -f deploy/Dockerfile --target fly -t cadence:fly . >/dev/null
trap 'docker rm -fv "$name" >/dev/null 2>&1 || true' EXIT
docker rm -fv "$name" >/dev/null 2>&1 || true
zone=$(readlink /etc/localtime | sed 's|.*zoneinfo/||')
docker run -d --name "$name" -p 127.0.0.1:8795:8790 -e CADENCE_ADDRESS=https://localhost:8794 -e TZ="$zone" cadence:fly >/dev/null
NODE_EXTRA_CA_CERTS="$CADENCE_MCP/cert.pem" node scripts/mcp-test.mjs "$name"
