#!/usr/bin/env bash
# Build the input method and install it to /Library/Input Methods for development,
# the way a release installs: from an installer package, through installer(8).
# No logout.
#
# Asks for your password through sudo: /Library/Input Methods holds code that sees
# everything anyone types, so it stays root's. The installer app does the same
# thing behind the standard admin prompt; this is the quicker loop for development.
#
# Copying files into the installed bundle no longer works once a package has
# installed it: macOS refuses to modify an installed app bundle, even for root
# ("mkstempat: Operation not permitted"). The package replaces it as a whole, its
# preinstall script stops the running input method, and its postinstall script
# registers the new one as root, which is what System Settings reads.
#
# The package here is unsigned and the build carries the development signature;
# both are for this Mac only.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"; cd "$ROOT"
BUILT="build/dd/Build/Products/Release/Obadh.app"
STAGE="build/local-package"
PKG="$STAGE/Obadh.pkg"

echo "==> building…"
xcodebuild -project Obadh.xcodeproj -scheme Obadh -configuration Release \
  -destination "generic/platform=macOS" -derivedDataPath build/dd build | tail -1
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$BUILT/Contents/Info.plist")"

echo "==> packaging ${VERSION}…"
rm -rf "$STAGE"; mkdir -p "$STAGE/root"
ditto "$BUILT" "$STAGE/root/Obadh.app"
pkgbuild --root "$STAGE/root" \
  --install-location "/Library/Input Methods" \
  --component-plist packaging/pkg/component.plist \
  --scripts packaging/pkg/scripts \
  --identifier org.unmukto.inputmethod.obadh \
  --version "$VERSION" \
  --ownership recommended \
  "$PKG" >/dev/null

echo "==> installing…"
sudo /usr/sbin/installer -pkg "$PKG" -target /
rm -rf "$STAGE"

echo "Done. Text Input Services starts the new input method on the next keystroke."
