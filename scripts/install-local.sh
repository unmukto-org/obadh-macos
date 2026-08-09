#!/usr/bin/env bash
# Build + install to /Library/Input Methods + HOT-RELOAD — no sudo, no logout.
#
# ONE-TIME setup (makes the system Input Methods dir writable so dev iteration
# never needs sudo again):
#     sudo chmod -R 777 "/Library/Input Methods"
#
# The FIRST time an input method is installed it registers on the next login scan
# (one logout). After that — every code / name / icon change — macOS reloads it
# when its process is killed, so this script just reinstalls and kills it. No
# logout per iteration.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"; cd "$ROOT"
DEST="/Library/Input Methods/Obadh.app"

if [ ! -w "/Library/Input Methods" ]; then
  echo "One-time setup needed so this can run without sudo:" >&2
  echo '  sudo chmod -R 777 "/Library/Input Methods"' >&2
  exit 1
fi

echo "==> building…"
xcodebuild -project Obadh.xcodeproj -scheme Obadh -configuration Release \
  -derivedDataPath build/dd build | tail -1

echo "==> installing (no sudo — dir is writable)…"
rm -rf "$DEST"
cp -R build/dd/Build/Products/Release/Obadh.app "$DEST"
xattr -dr com.apple.quarantine "$DEST" 2>/dev/null || true

echo "==> hot-reloading (no logout)…"
# Kill the input method → macOS relaunches the new bundle when next used.
killall Obadh 2>/dev/null || true
# Refresh the menu-bar / switcher agents so an updated NAME or ICON shows.
killall TextInputMenuAgent TextInputSwitcher 2>/dev/null || true

echo "Done. If the menu-bar name/icon doesn't refresh, toggle away and back with"
echo "the Globe key (or ⌃Space) once — no logout needed."
