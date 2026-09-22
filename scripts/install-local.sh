#!/usr/bin/env bash
# Build and install the input method to /Library/Input Methods for development,
# then reload it. No logout.
#
# Asks for your password through sudo: /Library/Input Methods holds code that sees
# everything anyone types, so it stays root's. The installer app does the same
# thing behind the standard admin prompt; this is the quicker loop for development.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"; cd "$ROOT"
BUILT="build/dd/Build/Products/Release/Obadh.app"
DEST="/Library/Input Methods/Obadh.app"

echo "==> building…"
xcodebuild -project Obadh.xcodeproj -scheme Obadh -configuration Release \
  -destination "generic/platform=macOS" -derivedDataPath build/dd build | tail -1

echo "==> installing…"
# Update the bundle IN PLACE. Deleting it first (rm -rf, then cp -R) eventually
# makes Text Input Services drop the input source: it disappears from
# AppleEnabledInputSources while still sitting in AppleSelectedInputSources, and
# from then on every key is swallowed. TISEnableInputSource does not bring it back
# (it reports the source as already enabled), and neither does lsregister; the
# source has to be re-added by hand in Keyboard settings. Syncing the files into
# the existing bundle directory keeps it registered.
sudo /bin/sh -c '
  set -e
  mkdir -p "/Library/Input Methods"
  chown root:wheel "/Library/Input Methods"
  chmod 755 "/Library/Input Methods"
  pkill -x Obadh || true
  if [ -d "$2" ]; then rsync -a --delete "$1/" "$2/"; else ditto "$1" "$2"; fi
  chown -R root:wheel "$2"
  chmod -R go-w "$2"
  pkill -x Obadh || true
' sh "$BUILT" "$DEST"

echo "==> reloading…"
# Re-register the bundle. Text Input Services relaunches the input method from the
# new files on the next keystroke.
# As root too: System Settings reads the system-wide input source cache, which only
# a root registration updates. See SystemInstall.install().
"$DEST/Contents/MacOS/Obadh" --register || true
sudo launchctl asuser "$(id -u)" "$DEST/Contents/MacOS/Obadh" --register || true

echo "Done. Switch away and back with the Globe key (or Control-Space) if the"
echo "menu-bar name or icon has not refreshed."
