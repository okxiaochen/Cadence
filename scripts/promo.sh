#!/bin/sh
# Films the demo at the top of the README, in English and in Chinese.
#
#   scripts/promo.sh            both
#   scripts/promo.sh en|zh      one of them
#
# The film is docs/images/demo-<lang>.gif, and build/promo/<lang>.mp4 for
# posting. It is the real page on made-up tasks, in a copy of the app with a
# bundle id and a database of its own, photographed a frame at a time; the
# commands in it are run and what they print is what they printed. Who types
# them is acted: no model is asked.
#
# Needs the Playwright that scripts/web-test.sh installs, python3 with PIL, and
# a display that is awake.
set -eu

cd "$(dirname "$0")/.."
root=$(pwd)
work=${CADENCE_PROMO_DIR:-/tmp/cadence-promo}
export CADENCE_PW=${CADENCE_PW:-/tmp/cadence-web/pw}
[ -d "$CADENCE_PW/node_modules/playwright" ] || { echo "Run scripts/web-test.sh once first: it installs Playwright." >&2; exit 1; }
mkdir -p "$work" build/promo

if [ -z "${CADENCE_PROMO_BUILT:-}" ]; then
  xcodegen generate >/dev/null
  xcodebuild -project Cadence.xcodeproj -scheme Cadence -destination 'platform=macOS' \
    -configuration Debug -derivedDataPath "$work/build" build >"$work/build.log" 2>&1 \
    || { grep -E 'error:' "$work/build.log" | sort -u >&2; exit 1; }
  swiftc -O scripts/promo-encode.swift -o "$work/encode"
fi
export CADENCE_PROMO_BUILT=1

if [ $# -eq 0 ]; then
  "$0" en & en=$!
  "$0" zh & zh=$!
  status=0; wait $en || status=1; wait $zh || status=1
  exit $status
fi

lang=$1
case "$lang" in en) port=8801 ;; zh) port=8802 ;; *) echo "en or zh" >&2; exit 2 ;; esac
here="$work/$lang"
app="$here/Cadence.app"
db="$here/demo.sqlite"
id="dev.xiaochen.Cadence.promo-$lang"
stop() { pkill -f "$app/Contents/MacOS/Cadence" 2>/dev/null || true; }
trap 'stop; defaults delete "$id" >/dev/null 2>&1 || true' EXIT
stop
rm -rf "$here"; mkdir -p "$here/frames"
cp -R "$work/build/Build/Products/Debug/Cadence.app" "$app"
plutil -replace CFBundleIdentifier -string "$id" "$app/Contents/Info.plist"
plutil -remove CFBundleURLTypes "$app/Contents/Info.plist"
codesign --force --deep -s - "$app" 2>/dev/null
defaults write "$id" showsMenuBarItem -bool false
defaults write "$id" appAppearance -string light
defaults write "$id" AppleAccentColor -int 4

export CADENCE_BIN="$app/Contents/Helpers/cadence" CADENCE_LANG="$lang" CADENCE_OUT="$here/frames"
export CADENCE_WEB_URL="http://127.0.0.1:$port" CADENCE_ICON="$root/Cadence/Resources/Assets.xcassets/AppIcon.appiconset"
CADENCE_DB="$db" node scripts/promo.mjs seed
open -n -g -a "$app" --env CADENCE_DB="$db" --env CADENCE_WEB_PORT="$port" --env CADENCE_WEB_DIR="$root/Cadence/WebUI"
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do
  curl -s -m 1 -o /dev/null "$CADENCE_WEB_URL/api/version" && break
  sleep 0.5
done
CADENCE_DB="$db" node scripts/promo.mjs film
"$work/encode" "$here/frames" "build/promo/$lang.mp4"
python3 scripts/promo-gif.py "$here/frames" "docs/images/demo-$lang.gif"
