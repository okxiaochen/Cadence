#!/bin/sh
# Runs a scratch copy of the app on made-up tasks, beside the installed one.
#
#   scripts/web-dev.sh            build, and launch in the background
#   scripts/web-dev.sh --reseed   the same, on a fresh set of tasks
#   scripts/web-dev.sh --stop     quit it
#
# The copy that runs is not the build product but a duplicate with a bundle id
# of its own. That is the whole point of this script. Two copies of Cadence
# with one bundle id share preferences, and so everything keyed on them: the
# scratch copy reads "mirror to Reminders: on" from the real app's settings,
# and the two fight over the menu bar item's saved visibility until the
# scratch one sits at 100% CPU and the real one's is switched off. A different
# id gives the scratch copy nothing of the real app's to touch.
#
# The page is served from the source folder, so editing a file under
# Cadence/WebUI needs a reload of the page, not a build:
#   http://127.0.0.1:8791        the same page in a browser, for scripts to drive
#   POST /debug/eval             run a script in the app's own web view
set -eu

cd "$(dirname "$0")/.."
root=$(pwd)
work=${CADENCE_DEV_DIR:-/tmp/cadence-web}
port=${CADENCE_WEB_PORT:-8791}
app="$work/Cadence Scratch.app"
db="$work/demo.sqlite"
id=dev.xiaochen.Cadence.scratch

stop() {
  pkill -f "$app/Contents/MacOS/Cadence" 2>/dev/null || return 0
  # Until it has gone: one started while the last still has the port gets none.
  for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do
    pgrep -f "$app/Contents/MacOS/Cadence" >/dev/null || return 0
    sleep 0.2
  done
  pkill -9 -f "$app/Contents/MacOS/Cadence" 2>/dev/null || true
}

if [ "${1:-}" = "--stop" ]; then stop; exit 0; fi

xcodegen generate >/dev/null
# A failed build leaves the last good product where it was. Launching that
# and reporting success is how a fix gets "tested" without being in the app.
log=$(mktemp)
if ! xcodebuild -project Cadence.xcodeproj -scheme Cadence -destination 'platform=macOS' \
  -configuration Debug build >"$log" 2>&1; then
  grep -E 'error:' "$log" | sort -u >&2
  echo "The build failed; nothing was launched." >&2
  rm -f "$log"
  exit 1
fi
rm -f "$log"

built=$(xcodebuild -project Cadence.xcodeproj -scheme Cadence -configuration Debug \
  -showBuildSettings 2>/dev/null | awk -F' = ' '/ BUILT_PRODUCTS_DIR /{print $2; exit}')
[ -d "$built/Cadence.app" ] || { echo "No build at $built/Cadence.app" >&2; exit 1; }

stop
mkdir -p "$work"
rm -rf "$app"
cp -R "$built/Cadence.app" "$app"
plutil -replace CFBundleIdentifier -string "$id" "$app/Contents/Info.plist"
plutil -replace CFBundleName -string "Cadence Scratch" "$app/Contents/Info.plist"
# It answers no links: `cadence://` belongs to the real app.
plutil -remove CFBundleURLTypes "$app/Contents/Info.plist"
codesign --force --deep -s - "$app" 2>/dev/null
# No second Cadence in the menu bar.
defaults write "$id" showsMenuBarItem -bool false

cadence="$app/Contents/Helpers/cadence"
if [ "${1:-}" = "--reseed" ] || [ ! -f "$db" ]; then
  rm -f "$db" "$db-wal" "$db-shm"
  CADENCE_DB="$db" scripts/seed-tasks.sh "$cadence"
fi

# -g: behind whatever is in front. Starting it is not a reason to take focus.
open -n -g -a "$app" \
  --env CADENCE_DB="$db" \
  --env CADENCE_WEB_PORT="$port" \
  --env CADENCE_WEB_DIR="$root/Cadence/WebUI"

echo "Cadence Scratch is running on $db"
echo "In a browser: http://127.0.0.1:$port"
