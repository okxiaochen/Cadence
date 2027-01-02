#!/bin/sh
# Turns notifications on the way somebody would, and waits for them: a real
# browser, HTTPS in front of the image that ships, and a stand-in for Apple that
# opens what it is sent the way a phone does.
#
#   scripts/push-test.sh
#
# Takes up to a minute and a half, as a task has to come due. What iOS does with a
# notification once it has one is for a phone to show.
set -eu
cd "$(dirname "$0")/.."
work=${CADENCE_DEV_DIR:-/tmp/cadence-web}
export CADENCE_PW="$work/pw" CADENCE_TLS="$work/tls" CADENCE_SHOTS="$work/shots"
name=cadence-push-check
mkdir -p "$CADENCE_PW" "$CADENCE_TLS" "$CADENCE_SHOTS"

[ -d "$CADENCE_PW/node_modules/playwright" ] ||
  (cd "$CADENCE_PW" && npm init -y >/dev/null && npm install playwright >/dev/null)
(cd "$CADENCE_PW" && npx playwright install webkit chromium >/dev/null)
[ -f "$CADENCE_TLS/key.pem" ] || openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -subj /CN=localhost \
  -addext subjectAltName=DNS:localhost -keyout "$CADENCE_TLS/key.pem" -out "$CADENCE_TLS/cert.pem" 2>/dev/null

docker build -q -f deploy/Dockerfile --target fly -t cadence:fly . >/dev/null
trap 'docker rm -fv "$name" >/dev/null 2>&1 || true' EXIT
docker rm -fv "$name" >/dev/null 2>&1 || true
zone=$(readlink /etc/localtime | sed 's|.*zoneinfo/||')
docker run -d --name "$name" -p 127.0.0.1:8801:8790 --add-host host.docker.internal:host-gateway \
  -e CADENCE_ADDRESS=https://localhost:8802 -e CADENCE_PUSH_ALSO=http://host.docker.internal:8803 -e TZ="$zone" cadence:fly >/dev/null
NODE_EXTRA_CA_CERTS="$CADENCE_TLS/cert.pem" node scripts/push-test.mjs "$name"
