#!/bin/sh
# The Linux server, in a container, on made-up tasks — and the page checks
# against it.
#
#   scripts/server-dev.sh                  build it and start it afresh
#   scripts/server-dev.sh test [word…]     the page checks, or some of them
#   scripts/server-dev.sh stop             and its tasks are gone too
#
# It is the image that ships (`deploy/Dockerfile`), so what is checked is that
# and not something like it. It listens on 127.0.0.1:8792.
set -eu
cd "$(dirname "$0")/.."
name=cadence-server-dev
port=8792
url="http://127.0.0.1:$port"
inside() { docker exec "$name" "$@"; }

stop() {
  docker rm -f "$name" >/dev/null 2>&1 || true
  docker volume rm "$name" >/dev/null 2>&1 || true
}

case "${1:-start}" in
stop) stop ;;
start)
  docker build -q -f deploy/Dockerfile -t cadence:dev . >/dev/null
  stop
  zone=$(readlink /etc/localtime | sed 's|.*zoneinfo/||')
  docker run -d --name "$name" -p "127.0.0.1:$port:8790" -v "$name:/data" -e TZ="$zone" cadence:dev >/dev/null
  scripts/seed-tasks.sh docker exec "$name" cadence
  inside cadence device add --host 127.0.0.1 --port "$port"
  ;;
test)
  shift
  code=$(inside cadence device add --json | sed -n 's/.*"secret" *: *"\([^"]*\)".*/\1/p')
  cookie=$(curl -s -i -H "Origin: $url" -d "{\"code\":\"$code\",\"name\":\"Page checks\"}" "$url/pair" \
    | sed -n 's/^Set-Cookie: \([^;]*\);.*/\1/p')
  [ -n "$cookie" ] || { echo "The server would not add this browser." >&2; exit 1; }
  pw=${CADENCE_DEV_DIR:-/tmp/cadence-web}/pw
  CADENCE_PW="$pw" CADENCE_WEB_URL="$url" CADENCE_WEB_COOKIE="$cookie" node scripts/web-test.mjs "$@"
  ;;
*) echo "start, test or stop." >&2; exit 2 ;;
esac
