#!/bin/sh
# Sets a phone's widget up the way somebody would, and draws it: a real browser
# on the page, HTTPS in front of the image that ships, and the script exactly
# as Scripting would download it.
#
#   scripts/widget-test.sh
#
# Scripting itself only runs on a phone, so what the script is run in here is a
# stand-in written from its documentation (`widget-test.mjs`). This says the
# script asks, draws and ticks as it should; not that iOS lays it out well.
set -eu
cd "$(dirname "$0")/.."
work=${CADENCE_DEV_DIR:-/tmp/cadence-web}
export CADENCE_PW="$work/pw" CADENCE_TS="$work/ts" CADENCE_SHOTS="$work/shots"
name=cadence-widget-check
mkdir -p "$CADENCE_PW" "$CADENCE_TS" "$CADENCE_SHOTS"

[ -d "$CADENCE_PW/node_modules/playwright" ] ||
  (cd "$CADENCE_PW" && npm init -y >/dev/null && npm install playwright >/dev/null && npx playwright install webkit)
[ -d "$CADENCE_TS/node_modules/typescript" ] ||
  (cd "$CADENCE_TS" && npm init -y >/dev/null && npm install typescript@5 >/dev/null)
[ -f "$CADENCE_TS/key.pem" ] || openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -subj /CN=localhost \
  -addext subjectAltName=DNS:localhost -keyout "$CADENCE_TS/key.pem" -out "$CADENCE_TS/cert.pem" 2>/dev/null

docker build -q -f deploy/Dockerfile --target fly -t cadence:fly . >/dev/null
trap 'docker rm -fv "$name" >/dev/null 2>&1 || true' EXIT
docker rm -fv "$name" >/dev/null 2>&1 || true
zone=$(readlink /etc/localtime | sed 's|.*zoneinfo/||')
docker run -d --name "$name" -p 127.0.0.1:8797:8790 -e CADENCE_ADDRESS=https://localhost:8798 -e TZ="$zone" cadence:fly >/dev/null
for _ in 1 2 3 4 5 6 7 8 9 10; do docker exec "$name" cadence device list >/dev/null 2>&1 && break; sleep 0.3; done
scripts/seed-tasks.sh docker exec "$name" cadence
NODE_EXTRA_CA_CERTS="$CADENCE_TS/cert.pem" node scripts/widget-test.mjs "$name"
