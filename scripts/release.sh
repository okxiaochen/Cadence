#!/usr/bin/env bash
# Cut a release: test, build, package, tag, publish.
#
#   ./scripts/release.sh 0.2.0
#
# Bumps MARKETING_VERSION in project.yml, so the version in the app bundle and
# the git tag can never drift apart.
set -euo pipefail

VERSION="${1:-}"
if [[ -z "$VERSION" ]]; then
  echo "usage: $0 <version>   e.g. $0 0.2.0" >&2
  exit 1
fi
if [[ ! "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  echo "version must look like 1.2.3" >&2
  exit 1
fi

cd "$(dirname "$0")/.."

if [[ -n "$(git status --porcelain)" ]]; then
  echo "working tree is dirty — commit first" >&2
  exit 1
fi

# What is published as the release body, and shown inside the app when an
# update is offered. Checked before the tests rather than after, because
# finding out at the end costs a full Release build to be told to go and write
# four lines.
# Two of them is how an empty release body gets published: the rename below
# takes the *first* heading, so an empty one in front sends the real notes into
# a section nobody reads. It has happened twice.
HEADINGS=$(grep -c '^## Unreleased$' CHANGELOG.md || true)
if [[ "$HEADINGS" -gt 1 ]]; then
  echo "CHANGELOG.md has $HEADINGS '## Unreleased' headings; there can be one." >&2
  echo "The first is the one that becomes this version, so notes under a later" >&2
  echo "one would never be published. Merge them." >&2
  exit 1
fi

NOTES=$(awk '/^## Unreleased$/{f=1;next} /^## /{f=0} f' CHANGELOG.md | sed '/^[[:space:]]*$/d')
if [[ -z "$NOTES" ]]; then
  echo "CHANGELOG.md has nothing under '## Unreleased'." >&2
  echo "These notes are shown in the app's update sheet, not just on GitHub —" >&2
  echo "somebody reads them to decide whether to install. Write them first." >&2
  exit 1
fi
NOTES_FILE="$(mktemp)"
awk '/^## Unreleased$/{f=1;next} /^## /{f=0} f' CHANGELOG.md > "$NOTES_FILE"

echo "==> bumping to $VERSION"
/usr/bin/sed -i '' -E "s/^( *MARKETING_VERSION: ).*/\1\"$VERSION\"/" project.yml
BUILD_NUMBER=$(( $(git rev-list --count HEAD) + 1 ))
/usr/bin/sed -i '' -E "s/^( *CURRENT_PROJECT_VERSION: ).*/\1\"$BUILD_NUMBER\"/" project.yml
xcodegen generate >/dev/null

# The entries just written become this version's section, and a fresh empty
# Unreleased takes their place.
awk -v ver="$VERSION" -v day="$(date +%Y-%m-%d)" '
  /^## Unreleased$/ { print; print ""; print "## " ver " — " day; next }
  { print }
' CHANGELOG.md > CHANGELOG.tmp && mv CHANGELOG.tmp CHANGELOG.md

echo "==> tests"
xcodebuild -project Cadence.xcodeproj -scheme Cadence \
  -destination 'platform=macOS' test 2>&1 | tail -3

# Sign with the stable self-signed identity when it is available. Passed on the
# command line rather than baked into project.yml so a fresh clone still builds
# — it just falls back to ad-hoc, and loses permission persistence.
SIGN_IDENTITY="Cadence Self-Signed"
SIGN_ARGS=()
if security find-identity -v -p codesigning 2>/dev/null | grep -q "$SIGN_IDENTITY"; then
  echo "==> signing identity: $SIGN_IDENTITY"
  SIGN_ARGS=(CODE_SIGN_IDENTITY="$SIGN_IDENTITY" CODE_SIGN_STYLE=Manual)
else
  echo "!! no signing identity — building ad-hoc." >&2
  echo "!! Calendar permission will reset for everyone on this update." >&2
  echo "!! Run ./scripts/setup-signing-identity.sh first." >&2
fi

echo "==> release build"
rm -rf dist
xcodebuild -project Cadence.xcodeproj -scheme Cadence \
  -configuration Release -destination 'platform=macOS' \
  -derivedDataPath dist/build "${SIGN_ARGS[@]}" build 2>&1 | tail -2

APP="dist/build/Build/Products/Release/Cadence.app"

# The command line tool rides inside the app, and nothing at build time fails
# if the copy phase is dropped — the only symptom would be a Settings panel on
# a shipped release saying the tool is unavailable, and every `cadence` on a
# PATH breaking on the next update.
echo "==> command line tool"
HELPER="$APP/Contents/Helpers/cadence"
[[ -x "$HELPER" ]] || { echo "no cadence in $HELPER — the copy phase is gone" >&2; exit 1; }
codesign --verify "$HELPER" || { echo "the embedded cadence is not signed" >&2; exit 1; }
"$HELPER" --version

# The window is a page, and the page is a folder copied into the app. Dropped,
# nothing fails to build: the release simply opens an empty window.
echo "==> the page"
for file in index.html pair.html app.css js/core.js js/main.js; do
  [[ -s "$APP/Contents/Resources/WebUI/$file" ]] || { echo "no WebUI/$file in the app" >&2; exit 1; }
done

echo "==> designated requirement"
codesign -d -r- "$APP" 2>&1 | grep designated || true
ZIP="dist/Cadence-$VERSION-macOS.zip"
ditto -c -k --sequesterRsrc --keepParent "$APP" "$ZIP"
echo "==> packaged $(du -h "$ZIP" | cut -f1)"

# Sign the zip. Installed copies refuse an update they cannot verify, so a
# release without this is a release nobody can install.
echo "==> signing"
swift scripts/sign-release.swift sign "$ZIP"
[[ -f "$ZIP.sig" ]] || { echo "signing produced no .sig" >&2; exit 1; }

# The file the updater actually reads, so the check never touches
# api.github.com. The REST API allows 60 unauthenticated requests an hour per
# *address*, shared with every other tool on the user's machine, and a 304 is
# only free to a caller sending an Authorization header — which a public app
# has none to send. `releases/latest/download/release.json` is served by the
# same infrastructure as the zip and has no such budget.
#
# Written in the shape GitHub's own API returns, so `ReleaseFeed.parse` reads
# this and the API fallback with one parser and cannot drift between them.
# The asset URLs are deterministic from the tag, so this needs no round trip.
echo "==> release.json"
META="dist/release.json"
BASE="https://github.com/okxiaochen/Cadence/releases/download/v$VERSION"
jq -n \
  --arg tag "v$VERSION" \
  --arg name "Cadence $VERSION" \
  --rawfile body "$NOTES_FILE" \
  --arg page "https://github.com/okxiaochen/Cadence/releases/tag/v$VERSION" \
  --arg zipName "$(basename "$ZIP")" \
  --argjson zipSize "$(stat -f%z "$ZIP")" \
  --arg zipURL "$BASE/$(basename "$ZIP")" \
  --arg sigName "$(basename "$ZIP.sig")" \
  --argjson sigSize "$(stat -f%z "$ZIP.sig")" \
  --arg sigURL "$BASE/$(basename "$ZIP.sig")" \
  '{
     tag_name: $tag, name: $name, body: $body, html_url: $page,
     draft: false, prerelease: false,
     assets: [
       { name: $zipName, size: $zipSize, browser_download_url: $zipURL },
       { name: $sigName, size: $sigSize, browser_download_url: $sigURL }
     ]
   }' > "$META"

git add project.yml CHANGELOG.md
git commit -m "Release $VERSION"
git tag "v$VERSION"
git push origin main --tags

gh release create "v$VERSION" "$ZIP" "$ZIP.sig" "$META" \
  --title "Cadence $VERSION" \
  --notes-file "$NOTES_FILE"

# A release without this is one that quietly sends every updater back to the
# rate-limited API, which is the bug this whole file was changed to fix.
# Retried, because the asset has just been uploaded and the redirect behind
# `latest/download` can take a few seconds to see it. One attempt would make
# this a check that cries wolf, and a check that cries wolf gets deleted.
echo "==> verifying the updater's own path"
RESOLVED=""
for _ in 1 2 3 4 5; do
  RESOLVED=$(curl -sL -o /dev/null -w '%{http_code}' \
    "https://github.com/okxiaochen/Cadence/releases/latest/download/release.json")
  [[ "$RESOLVED" == "200" ]] && break
  sleep 3
done
[[ "$RESOLVED" == "200" ]] || {
  echo "release.json is not resolving at releases/latest/download (got $RESOLVED)." >&2
  echo "The release is published, but updaters will fall back to the rate-" >&2
  echo "limited API until this asset is reachable. Check the release page." >&2
  exit 1
}

echo "==> done: $(gh release view "v$VERSION" --json url -q .url)"
