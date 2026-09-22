#!/usr/bin/env bash
# Build dist/Obadh.dmg: the installer, Install Obadh.app, inside a disk image.
# The installer carries the input method, Obadh.app, in Contents/Helpers. The input
# method, the installer and the disk image are each Developer ID signed, notarized
# and stapled.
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
APP="$DIST/Install Obadh.app"
INPUT_METHOD="$APP/Contents/Helpers/Obadh.app"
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
  cp -R "build/dd/Build/Products/Release/Install Obadh.app" "$APP"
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
  cp -R "build/dd/Build/Products/Release/Install Obadh.app" "$APP"

  # Inside out: the input method first, since signing the installer seals what is
  # inside it. The input method is notarized and stapled on its own, before it is
  # sealed in, because the installer copies it out to /Library/Input Methods and it
  # runs from there alone, so it has to carry its own ticket.
  echo "==> signing the input method (hardened runtime, secure timestamp)…"
  codesign --force --options runtime --timestamp \
    --entitlements "$ENTITLEMENTS" --sign "$IDENTITY" "$INPUT_METHOD"
  ditto -c -k --keepParent "$INPUT_METHOD" "$DIST/Obadh-input-method.zip"
  notarize "$DIST/Obadh-input-method.zip"
  rm -f "$DIST/Obadh-input-method.zip"
  xcrun stapler staple "$INPUT_METHOD"
  xcrun stapler validate "$INPUT_METHOD"

  echo "==> signing the installer…"
  codesign --force --options runtime --timestamp \
    --entitlements "$ENTITLEMENTS" --sign "$IDENTITY" "$APP"
fi

echo "==> verifying signatures…"
codesign --verify --strict --deep --verbose=1 "$APP"
for bundle in "$APP" "$INPUT_METHOD"; do
  [[ "$(codesign -dv "$bundle" 2>&1)" == *"(runtime)"* ]] \
    || fail "$(basename "$bundle") is not signed with the hardened runtime"
done

if [ "$LOCAL" -eq 0 ]; then
  ditto -c -k --keepParent "$APP" "$DIST/Obadh-installer.zip"
  notarize "$DIST/Obadh-installer.zip"
  rm -f "$DIST/Obadh-installer.zip"
  xcrun stapler staple "$APP"
  xcrun stapler validate "$APP"
  spctl --assess --type execute --verbose=2 "$APP"
fi

VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")"

echo "==> building the disk image…"
# dmgbuild writes the window layout directly, rather than scripting Finder, so the
# result is the same on every run and needs no automation permission. Pinned.
VENV="$ROOT/build/dmgbuild-venv"
if ! "$VENV/bin/dmgbuild" --help >/dev/null 2>&1; then
  python3 -m venv "$VENV"
  "$VENV/bin/pip" install -q --disable-pip-version-check dmgbuild==1.6.7
fi
"$VENV/bin/dmgbuild" -s packaging/dmg-settings.py \
  -D app="$APP" -D background="$ROOT/Resources/DiskImage/background.tiff" \
  "Obadh" "$DMG" >/dev/null

# Check the copy people actually open, the one inside the disk image. Finder
# metadata written onto the bundle there would break its signature.
MOUNT="$(mktemp -d)"
hdiutil attach -nobrowse -readonly -mountpoint "$MOUNT" "$DMG" >/dev/null
codesign --verify --strict --deep "$MOUNT/Install Obadh.app" \
  || { hdiutil detach "$MOUNT" -quiet; fail "the app inside the disk image fails signature verification"; }
hdiutil detach "$MOUNT" -quiet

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
