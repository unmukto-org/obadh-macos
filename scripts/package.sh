#!/usr/bin/env bash
# Build a signed, notarized installer .pkg that installs Obadh.app to
# /Library/Input Methods/ (system-wide, like Avro). This is the distribution
# artifact for direct download and the Homebrew cask.
#
# Runs notarize-app.sh first (Developer-ID signed + notarized app), then packages.
#
# Extra one-time prerequisite beyond notarize-app.sh:
#   A "Developer ID Installer" certificate in your keychain (same Xcode ▸ Manage
#   Certificates ▸ + menu as the Application cert).
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"; cd "$ROOT"
PROFILE="${OBADH_NOTARY_PROFILE:-obadh-notary}"
DIST="$ROOT/dist"; APP="$DIST/Obadh.app"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist" 2>/dev/null || echo 0.1.0)"
PKG="$DIST/Obadh-$VERSION.pkg"

INST_ID="$(security find-identity -v | awk -F'"' '/Developer ID Installer/{print $2; exit}')"
if [ -z "${INST_ID:-}" ]; then
  echo "ERROR: no 'Developer ID Installer' certificate found." >&2
  echo "Create it: Xcode ▸ Settings ▸ Accounts ▸ (team) ▸ Manage Certificates ▸ + ▸ Developer ID Installer" >&2
  exit 1
fi

# Produce the notarized, stapled app first.
./scripts/notarize-app.sh

echo "==> building installer pkg (installs to /Library/Input Methods)…"
STAGE="$DIST/root"; rm -rf "$STAGE"; mkdir -p "$STAGE"
cp -R "$APP" "$STAGE/Obadh.app"
pkgbuild --root "$STAGE" \
  --install-location "/Library/Input Methods" \
  --identifier "com.nsssayom.obadh" \
  --version "$VERSION" \
  --sign "$INST_ID" \
  "$PKG"

echo "==> notarizing the pkg…"
xcrun notarytool submit "$PKG" --keychain-profile "$PROFILE" --wait
xcrun stapler staple "$PKG"
xcrun stapler validate "$PKG"

echo
echo "Signed + notarized installer: $PKG"
echo "Install:  sudo installer -pkg \"$PKG\" -target /   (or double-click)"
echo "This is the artifact for GitHub Releases + the Homebrew cask."
