#!/usr/bin/env bash
# Build dist/Obadh.dmg: a Developer ID signed, notarized and stapled Obadh.app that
# installs itself, inside a signed, notarized and stapled disk image.
#
#   ./scripts/package.sh           the release build (needs the one-time setup in
#                                  docs/releasing.md: a Developer ID Application
#                                  certificate and the obadh-notary credential)
#   ./scripts/package.sh --local   same app and disk image, signed with the ordinary
#                                  development certificate and not notarized. Runs
#                                  on this Mac only; for testing the flow before a
#                                  release.
#
# Both builds run under the hardened runtime, so --local exercises the same
# restrictions a downloaded copy will.
#
# The disk image is always named Obadh.dmg, with no version in it. That is what
# makes https://github.com/unmukto-org/obadh-macos/releases/latest/download/Obadh.dmg
# a permanent link: the website points there once and never changes.
#
# Nothing here publishes anything. scripts/publish.sh does that, separately.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"; cd "$ROOT"

TEAM_ID="YRBZTPZS42"
PROFILE="${OBADH_NOTARY_PROFILE:-obadh-notary}"
DIST="$ROOT/dist"
APP="$DIST/Obadh.app"
DMG="$DIST/Obadh.dmg"
ENTITLEMENTS="$ROOT/Config/Obadh.entitlements"
LOCAL=0
[ "${1:-}" = "--local" ] && LOCAL=1

fail() { echo "error: $*" >&2; exit 1; }

# Notarize a file and fail loudly, with Apple's own log, if it is not accepted.
# `notarytool submit --wait` can finish without the submission being accepted, so
# the status is read rather than trusted from the exit code.
notarize() {
  local file="$1" result status id
  echo "==> notarizing $(basename "$file") (usually one to five minutes)…"
  result="$(xcrun notarytool submit "$file" --keychain-profile "$PROFILE" --wait --output-format json)"
  status="$(printf '%s' "$result" | /usr/bin/python3 -c 'import json,sys; print(json.load(sys.stdin).get("status",""))')"
  id="$(printf '%s' "$result" | /usr/bin/python3 -c 'import json,sys; print(json.load(sys.stdin).get("id",""))')"
  if [ "$status" != "Accepted" ]; then
    echo "Notarization status: ${status:-unknown}. Apple's log:" >&2
    xcrun notarytool log "$id" --keychain-profile "$PROFILE" >&2 || true
    fail "notarization of $(basename "$file") was not accepted"
  fi
  echo "    accepted ($id)"
}

rm -rf "$DIST"; mkdir -p "$DIST"

if [ "$LOCAL" -eq 1 ]; then
  echo "==> LOCAL build: development signature, not notarized, this Mac only"
  xcodebuild -project Obadh.xcodeproj -scheme Obadh -configuration Release \
    -destination "generic/platform=macOS" -derivedDataPath build/dd build | tail -1
  cp -R build/dd/Build/Products/Release/Obadh.app "$APP"
else
  IDENTITY="$(security find-identity -v -p codesigning \
    | awk -F'"' -v team="($TEAM_ID)" '/Developer ID Application/ && index($2, team) {print $2; exit}')"
  [ -n "$IDENTITY" ] || fail "no 'Developer ID Application' certificate for team $TEAM_ID. See docs/releasing.md, step 1."
  xcrun notarytool history --keychain-profile "$PROFILE" >/dev/null 2>&1 \
    || fail "no notarytool credential named '$PROFILE'. See docs/releasing.md, step 2."
  [ -z "$(git status --porcelain)" ] || fail "the working tree has uncommitted changes; a release is built from a commit"
  echo "Signing as: $IDENTITY"

  echo "==> building…"
  xcodebuild -project Obadh.xcodeproj -scheme Obadh -configuration Release \
    -destination "generic/platform=macOS" -derivedDataPath build/dd build CODE_SIGNING_ALLOWED=NO | tail -1
  cp -R build/dd/Build/Products/Release/Obadh.app "$APP"

  echo "==> signing the app (hardened runtime, secure timestamp)…"
  codesign --force --options runtime --timestamp \
    --entitlements "$ENTITLEMENTS" --sign "$IDENTITY" "$APP"
fi

echo "==> verifying the app signature…"
codesign --verify --strict --deep --verbose=1 "$APP"
[[ "$(codesign -dv "$APP" 2>&1)" == *"(runtime)"* ]] || fail "the app is not signed with the hardened runtime"

if [ "$LOCAL" -eq 0 ]; then
  # The app is notarized and stapled on its own, not only inside the disk image. It
  # copies itself to /Library/Input Methods, and that copy has to carry its own
  # ticket, or Gatekeeper would need to go online the first time it runs there.
  ditto -c -k --keepParent "$APP" "$DIST/Obadh-app.zip"
  notarize "$DIST/Obadh-app.zip"
  rm -f "$DIST/Obadh-app.zip"
  xcrun stapler staple "$APP"
  xcrun stapler validate "$APP"
  spctl --assess --type execute --verbose=2 "$APP"
fi

VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")"

echo "==> building the disk image…"
STAGE="$DIST/dmg"; mkdir -p "$STAGE"
cp -R "$APP" "$STAGE/Obadh.app"
# No /Applications shortcut: the app is not meant to go there. Opening it runs setup,
# which puts it in /Library/Input Methods.
hdiutil create -volname "Obadh $VERSION" -srcfolder "$STAGE" -ov -format UDZO "$DMG" >/dev/null
rm -rf "$STAGE"

if [ "$LOCAL" -eq 0 ]; then
  echo "==> signing, notarizing and stapling the disk image…"
  codesign --force --timestamp --sign "$IDENTITY" "$DMG"
  notarize "$DMG"
  xcrun stapler staple "$DMG"
  xcrun stapler validate "$DMG"
  spctl --assess --type open --context context:primary-signature --verbose=2 "$DMG"
fi

SHA="$(shasum -a 256 "$DMG" | awk '{print $1}')"
echo "$SHA  Obadh.dmg" > "$DIST/Obadh.dmg.sha256"

echo
echo "Obadh $VERSION"
echo "  $DMG"
echo "  sha256 $SHA"
if [ "$LOCAL" -eq 1 ]; then
  echo "  LOCAL build: development-signed and not notarized. Do not publish it."
else
  echo "  Signed, notarized and stapled. Publish it with ./scripts/publish.sh"
fi
