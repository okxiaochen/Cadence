#!/bin/sh
# Runs scripts/web-test.mjs against the scratch copy started by web-dev.sh.
#
#   scripts/web-test.sh              every check
#   scripts/web-test.sh resize       only the checks whose name contains a word
#   scripts/web-test.sh devices      only what another device is let do
#
# Playwright and its WebKit live outside the repository, installed on first
# use: this is a Swift project and has no node_modules of its own to keep.
set -eu

cd "$(dirname "$0")/.."
work=${CADENCE_DEV_DIR:-/tmp/cadence-web}
port=${CADENCE_WEB_PORT:-8791}
pw="$work/pw"

if [ ! -d "$pw/node_modules/playwright" ]; then
  mkdir -p "$pw"
  (cd "$pw" && npm init -y >/dev/null && npm install playwright >/dev/null && npx playwright install webkit)
fi

if ! curl -s -m 2 "http://127.0.0.1:$port/api/version" >/dev/null; then
  echo "Nothing is answering on port $port — run scripts/web-dev.sh first." >&2
  exit 1
fi

export CADENCE_PW="$pw" CADENCE_WEB_URL="http://127.0.0.1:$port" CADENCE_SHOTS="${CADENCE_SHOTS:-$work/shots}"

# The second file opens the scratch copy to the network while it runs, and
# reaches it by this Mac's other addresses. It puts the setting back.
status=0
if [ "${1:-}" != "devices" ]; then node scripts/web-test.mjs "$@" || status=$?; fi
if [ $# -eq 0 ] || [ "${1:-}" = "devices" ]; then
  echo
  node scripts/web-test-devices.mjs || status=$?
fi
exit $status
