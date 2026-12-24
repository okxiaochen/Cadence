#!/bin/sh
# Runs the page-drawn interface on made-up tasks, beside the installed app.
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
  pkill -f "$app/Contents/MacOS/Cadence" 2>/dev/null || true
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
  export CADENCE_DB="$db"
  add() { "$cadence" task add "$@" >/dev/null; }
  "$cadence" project add "Cadence" --color '#5E9EFF' >/dev/null
  "$cadence" project add "Home" --color '#34C759' >/dev/null
  "$cadence" project add "Reading" --color '#BF5AF2' >/dev/null
  add "Draft the release notes" --project Cadence --tag writing --estimate 45m --at "today 10:00" \
    --notes "Lead with the new interface. Keep it to what changes for the reader."
  add "Review calendar drag behaviour" --project Cadence --tag design --priority high --estimate 1h --at "today 14:00"
  add "Reply to Mina about the lease" --project Home --estimate 15m --due today
  add "Book the dentist" --project Home --due today --priority medium
  add "Renew the domain" --due -1d --tag admin
  add "Buy a birthday present for Sam" --project Home --due today --tag people
  add "Fix the sidebar width jump" --project Cadence --tag bug --estimate 30m --due today
  add "Read chapter 4" --project Reading --estimate 40m --at "today 20:00"
  add "Plan next week" --tag planning --estimate 30m --at "tomorrow 09:30"
  add "Call the bank" --project Home --estimate 15m --at "tomorrow 11:00"
  add "Write the migration test" --project Cadence --tag bug --estimate 1h30 --at "tomorrow 14:00"
  add "Clean the bike chain" --project Home --tag outdoors --due tomorrow
  add "Sketch the detail panel" --project Cadence --tag design --estimate 1h
  add "Sort the photo library" --project Home
  add "Notes on Dune part two" --project Reading --tag writing
  add "Try the new coffee place" --tag people
  parent=$("$cadence" task add "Ship the web interface" --project Cadence --priority high --due today --json \
    | sed -n 's/.*"id" *: *"\([^"]*\)".*/\1/p' | head -1)
  "$cadence" task add "List and calendar" --parent "$parent" --status done >/dev/null
  "$cadence" task add "Detail panel" --parent "$parent" >/dev/null
  "$cadence" task add "Settings" --parent "$parent" >/dev/null
  unset CADENCE_DB
fi

# -g: behind whatever is in front. Starting it is not a reason to take focus.
open -n -g -a "$app" \
  --env CADENCE_DB="$db" \
  --env CADENCE_WEB_UI=1 \
  --env CADENCE_WEB_PORT="$port" \
  --env CADENCE_WEB_DIR="$root/Cadence/WebUI"

echo "Cadence Scratch is running on $db"
echo "In a browser: http://127.0.0.1:$port"
