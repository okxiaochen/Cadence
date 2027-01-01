#!/bin/sh
# Retakes the README's pictures, in docs/images.
#
#   scripts/screenshots.sh
#
# The window is a real one, photographed by its id: a copy of the app with a
# bundle id of its own, on a database made here and thrown away, opened behind
# whatever is in front. None of the installed app's tasks or settings are
# read. The background is solid because a translucent window would put a blur
# of the desktop in a public picture, and the accent is the system's blue
# whatever this Mac's is.
#
# Needs a Retina display that is awake, and the Playwright that
# scripts/web-test.sh installs (for the iPad and the drag).
set -eu

cd "$(dirname "$0")/.."
root=$(pwd)
work=${CADENCE_SHOTS_DIR:-/tmp/cadence-shots}
pw=${CADENCE_PW:-/tmp/cadence-web/pw}
port=8795
app="$work/Cadence.app"
db="$work/demo.sqlite"
id=dev.xiaochen.Cadence.shots
out="$root/docs/images"

[ -d "$pw/node_modules/playwright" ] || { echo "Run scripts/web-test.sh once first: it installs Playwright." >&2; exit 1; }

stop() { pkill -f "$app/Contents/MacOS/Cadence" 2>/dev/null || true; }
trap 'stop; defaults delete "$id" >/dev/null 2>&1 || true' EXIT

xcodegen generate >/dev/null
xcodebuild -project Cadence.xcodeproj -scheme Cadence -destination 'platform=macOS' \
  -configuration Debug -derivedDataPath "$work/build" build >"$work.log" 2>&1 \
  || { grep -E 'error:' "$work.log" | sort -u >&2; exit 1; }

stop
rm -rf "$app" "$db" "$db-wal" "$db-shm"
mkdir -p "$out"
cp -R "$work/build/Build/Products/Debug/Cadence.app" "$app"
plutil -replace CFBundleIdentifier -string "$id" "$app/Contents/Info.plist"
plutil -remove CFBundleURLTypes "$app/Contents/Info.plist"
codesign --force --deep -s - "$app" 2>/dev/null

# ---- A week of somebody's work ---------------------------------------------
# Placed on the days of this week, and done if before today, so the picture is
# of a week in progress whichever day it is taken.

cadence="$app/Contents/Helpers/cadence"
export CADENCE_DB="$db"
today=$(date +%u)
day() { date -v-"$((today - 1))"d -v+"$1"d +%Y-%m-%d; }
# <day> <time>, as a moment the command takes: in UTC, with its Z.
at() { date -u -r "$(date -j -f '%Y-%m-%d %H:%M:%S' "$1 $2:00" +%s)" +%Y-%m-%dT%H:%M:%SZ; }
add() {
  reply=$("$cadence" task add --raw "$@" --json) || exit 1
  echo "$reply" | sed -n 's/.*"id" *: *"\([^"]*\)".*/\1/p' | head -1
}
# on <0 for Monday…> <time> <title> [options]
on() {
  n=$1; time=$2; shift 2
  status=todo; [ $((n + 1)) -lt "$today" ] && status=done
  add "$@" --at "$(at "$(day "$n")" "$time")" --status "$status" >/dev/null
}

"$cadence" project add "Website" --color '#5E9EFF' >/dev/null
"$cadence" project add "Home" --color '#34C759' >/dev/null
"$cadence" project add "Book club" --color '#BF5AF2' >/dev/null
"$cadence" project add "Marathon" --color '#FF9F0A' >/dev/null

on 0 09:30 "Plan the week" --tag planning --estimate 30m
on 0 10:30 "Sketch the new homepage" --project Website --tag design --estimate 2h
on 0 18:00 "Easy run, 5 km" --project Marathon --estimate 45m
on 1 09:00 "Write the pricing copy" --project Website --tag writing --estimate 1h30
on 1 11:30 "Call the plumber" --project Home --estimate 30m
on 1 14:00 "Review the photos" --project Website --tag design --estimate 1h
on 2 09:30 "Build the signup form" --project Website --estimate 2h
on 2 13:00 "Lunch with Ana" --tag people --estimate 1h
on 2 18:00 "Intervals, 6 × 400 m" --project Marathon --estimate 1h
on 3 10:00 "Test on older phones" --project Website --tag testing --estimate 1h30
on 3 14:00 "Read chapters 4–6" --project "Book club" --estimate 1h30
on 4 09:00 "Publish the homepage" --project Website --priority high --estimate 1h
on 4 11:00 "Write to the mailing list" --project Website --tag writing --estimate 1h
on 4 16:00 "Water the plants" --project Home --estimate 30m
on 5 09:00 "Long run, 16 km" --project Marathon --estimate 2h
on 6 11:00 "Book club at Sam's" --project "Book club" --tag people --estimate 2h

T=$(day $((today - 1)))
star=$(add "Get the homepage ready to publish" --project Website --tag design --priority high --due "$T" --estimate 1h \
  --notes "Everything that has to be true before Friday.

Keep the first screen to one sentence and one button.")
add "Choose the headline" --parent "$star" --status done >/dev/null
add "Compress the images" --parent "$star" --status done >/dev/null
add "Check it with a screen reader" --parent "$star" >/dev/null
add "Ask Ana to read it through" --parent "$star" >/dev/null
"$cadence" log time "$star" --from "$(at "$T" 08:00)" --to "$(at "$T" 08:40)" --note "Headline settled" >/dev/null
add "Reply to the photographer" --project Website --estimate 15m --due "$T" >/dev/null
add "Order new running shoes" --project Marathon --due "$T" >/dev/null
add "Pick the next book" --project "Book club" --tag people --due "$T" --estimate 20m >/dev/null
add "Fix the kitchen tap" --project Home --due "$T" --priority medium --estimate 45m >/dev/null
add "Plan the spring trip" --tag planning >/dev/null
add "Sort the photo library" --project Home >/dev/null
unset CADENCE_DB

# ---- The pictures ----------------------------------------------------------

launch() {
  stop; sleep 1
  defaults write "$id" showsMenuBarItem -bool false
  defaults write "$id" backgroundStyle -string solid
  defaults write "$id" appAppearance -string "$1"
  defaults write "$id" AppleAccentColor -int 4
  defaults write "$id" webInterfaceLayout -string split
  defaults write "$id" webInterfaceScale -string month
  open -n -g -a "$app" --env CADENCE_DB="$db" --env CADENCE_WEB_PORT="$port" --env CADENCE_WEB_DIR="$root/Cadence/WebUI"
  for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15; do
    curl -s -m 1 -o /dev/null "http://127.0.0.1:$port/api/version" && break
    sleep 1
  done
  sleep 2
}

# Every window of ours big enough to be the main one, by process and never by
# name: the installed Cadence is called the same.
window() {
  python3 - "$(pgrep -f "$app/Contents/MacOS/Cadence" | head -1)" "$1" <<'PY'
import Quartz, subprocess, sys
pid, path = int(sys.argv[1]), sys.argv[2]
ours = [w for w in Quartz.CGWindowListCopyWindowInfo(Quartz.kCGWindowListOptionOnScreenOnly, 0)
        if w['kCGWindowOwnerPID'] == pid and w['kCGWindowBounds']['Width'] > 700]
if len(ours) != 1:
    sys.exit(f'{len(ours)} windows of ours on screen')
subprocess.check_call(['screencapture', '-x', f"-l{ours[0]['kCGWindowNumber']}", path])
PY
}

for look in light dark; do
  launch "$look"
  curl -s -X POST -H 'Content-Type: application/json' -d '{"action":"select","args":{"ids":[]}}' "http://127.0.0.1:$port/api/call" >/dev/null
  # The offer to connect a calendar is for somebody using it, not a picture.
  curl -s -X POST -d "document.head.insertAdjacentHTML('beforeend', '<style>.cal-banner{display:none!important}</style>'); 1" "http://127.0.0.1:$port/debug/eval" >/dev/null
  sleep 1
  window "$out/window-$look.png"
done
launch light
CADENCE_PW="$pw" CADENCE_WEB_URL="http://127.0.0.1:$port" CADENCE_OUT="$out" node scripts/screenshots.mjs
ls -l "$out"
