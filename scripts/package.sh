#!/usr/bin/env bash
# Build the disk image people download: a notarized Obadh.app that installs itself.
#
# There is no .pkg. Obadh.app IS the installer: opened from anywhere outside an
# Input Methods directory it shows first-run setup, copies itself to
# /Library/Input Methods with the standard admin prompt, and registers and enables
# the input source. That keeps the whole first run in one branded window, needs no
# Developer ID Installer certificate, and avoids pkgbuild's relocation behaviour,
# which silently redirects the payload to any other copy of the same bundle
# identifier that Launch Services happens to know about.
#
# Runs notarize-app.sh first (Developer-ID signed + notarized app), then images it.
#
# Pass --unsigned to build the disk image without signing or notarizing. That needs
# no certificates and is how the packaging is checked locally; the app keeps its
# ordinary development signature, so it still runs on this machine, but Gatekeeper
# will refuse it anywhere else.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"; cd "$ROOT"
PROFILE="${OBADH_NOTARY_PROFILE:-obadh-notary}"
DIST="$ROOT/dist"; APP="$DIST/Obadh.app"
UNSIGNED=0
[ "${1:-}" = "--unsigned" ] && UNSIGNED=1

if [ "$UNSIGNED" -eq 1 ]; then
  echo "==> UNSIGNED build (local check only, not distributable)"
  rm -rf "$DIST"; mkdir -p "$DIST"
  xcodebuild -project Obadh.xcodeproj -scheme Obadh -configuration Release \
    -derivedDataPath build/dd build | tail -1
  cp -R build/dd/Build/Products/Release/Obadh.app "$APP"
else
  ./scripts/notarize-app.sh
fi

VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")"
DMG="$DIST/Obadh-$VERSION.dmg"

echo "==> building disk image…"
STAGE="$DIST/dmg"; rm -rf "$STAGE"; mkdir -p "$STAGE"
cp -R "$APP" "$STAGE/Obadh.app"
# No /Applications symlink on purpose. Dragging it there would be wrong: the app
# puts itself in /Library/Input Methods, and a stray copy elsewhere is exactly what
# pkgbuild relocation used to latch onto.
rm -f "$DMG"
hdiutil create -volname "Obadh" -srcfolder "$STAGE" -ov -format UDZO "$DMG" >/dev/null

if [ "$UNSIGNED" -eq 1 ]; then
  echo
  echo "Unsigned disk image (local check only): $DMG"
  exit 0
fi

echo "==> signing and notarizing the disk image…"
APP_ID="$(security find-identity -v -p codesigning | awk -F'"' '/Developer ID Application/{print $2; exit}')"
codesign --force --timestamp --sign "$APP_ID" "$DMG"
xcrun notarytool submit "$DMG" --keychain-profile "$PROFILE" --wait
xcrun stapler staple "$DMG"
xcrun stapler validate "$DMG"

echo
echo "Signed + notarized disk image: $DMG"
echo "This is the artifact for GitHub Releases."
