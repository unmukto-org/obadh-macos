#!/usr/bin/env bash
# Build → Developer-ID sign (hardened runtime) → notarize → staple → install.
# Produces a notarized Obadh.app that macOS will actually register as an input
# source (a dev-signed one is refused — input methods must be notarized on
# current macOS). Output: dist/Obadh.app, also installed to ~/Library/Input Methods.
#
# ── One-time prerequisites (YOU run these; they need Apple credentials I can't handle) ──
#
#   1) A "Developer ID Application" certificate in your keychain:
#        Xcode ▸ Settings… ▸ Accounts ▸ (your team) ▸ Manage Certificates… ▸ +
#        ▸ "Developer ID Application"
#
#   2) A notarytool credential profile named "obadh-notary". First make an
#      app-specific password at https://appleid.apple.com
#      (Sign-In and Security ▸ App-Specific Passwords), then:
#        xcrun notarytool store-credentials obadh-notary \
#          --apple-id "sayomshakib@gmail.com" --team-id YRBZTPZS42 \
#          --password "xxxx-xxxx-xxxx-xxxx"
#
# Then just: ./scripts/notarize-app.sh
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"; cd "$ROOT"
PROFILE="${OBADH_NOTARY_PROFILE:-obadh-notary}"
DIST="$ROOT/dist"; APP="$DIST/Obadh.app"
DEST="$HOME/Library/Input Methods/Obadh.app"

APP_ID="$(security find-identity -v -p codesigning | awk -F'"' '/Developer ID Application/{print $2; exit}')"
if [ -z "${APP_ID:-}" ]; then
  echo "ERROR: no 'Developer ID Application' certificate found in your keychain." >&2
  echo "Create it: Xcode ▸ Settings ▸ Accounts ▸ (team) ▸ Manage Certificates ▸ + ▸ Developer ID Application" >&2
  exit 1
fi
echo "Signing identity: $APP_ID"

rm -rf "$DIST"; mkdir -p "$DIST"
echo "==> building (unsigned)…"
xcodebuild -project Obadh.xcodeproj -scheme Obadh -configuration Release \
  -derivedDataPath build/dd build CODE_SIGNING_ALLOWED=NO | tail -1
cp -R build/dd/Build/Products/Release/Obadh.app "$APP"

echo "==> Developer-ID signing with hardened runtime…"
codesign --force --options runtime --timestamp --sign "$APP_ID" "$APP"
codesign --verify --strict --verbose=2 "$APP"

echo "==> notarizing (Apple notary service; can take 1–5 min)…"
ditto -c -k --keepParent "$APP" "$DIST/Obadh.zip"
xcrun notarytool submit "$DIST/Obadh.zip" --keychain-profile "$PROFILE" --wait
xcrun stapler staple "$APP"
xcrun stapler validate "$APP"
echo "==> gatekeeper check:"
spctl -a -vvv -t exec "$APP" 2>&1 | grep -E "accepted|source=" | sed 's/^/    /' || true

echo "==> installing to ~/Library/Input Methods…"
pkill -f "Input Methods/Obadh.app" 2>/dev/null || true; sleep 1
rm -rf "$DEST"; cp -R "$APP" "$DEST"

echo
echo "Done. Now LOG OUT AND BACK IN once, then add Obadh under"
echo "System Settings ▸ Keyboard ▸ Input Sources ▸ + ▸ Bangla."
echo
echo "If it still doesn't appear, install system-wide (matches Avro) and re-login:"
echo "  sudo cp -R \"$APP\" \"/Library/Input Methods/\""
