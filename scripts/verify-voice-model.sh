#!/usr/bin/env bash
# Checks the bundled speech model against its manifest: every file present, the
# right size, the right SHA-256. Run by the Xcode build (a build phase of the input
# method) and by hand. The same sizes and hashes are in obadh-ios's
# ObadhApp/Resources/VoiceModelCatalog.json, which ships the identical files.
#
# Usage: scripts/verify-voice-model.sh [stamp file]
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
MODEL_DIR="$ROOT_DIR/Resources/ObadhModels/voice/bn-streaming"

/usr/bin/python3 - "$MODEL_DIR" <<'PY'
import hashlib, json, os, sys
directory = sys.argv[1]
manifest = json.load(open(os.path.join(directory, "manifest.json")))
failed = False
for entry in manifest["files"]:
    path = os.path.join(directory, entry["path"])
    if not os.path.isfile(path):
        print(f"error: voice model file missing: {entry['path']} (run scripts/fetch-voice-model.sh)", file=sys.stderr)
        failed = True
        continue
    size = os.path.getsize(path)
    digest = hashlib.sha256(open(path, "rb").read()).hexdigest()
    if size != entry["size"] or digest != entry["sha256"]:
        print(f"error: voice model file {entry['path']} does not match its manifest "
              f"(size {size}, sha256 {digest})", file=sys.stderr)
        failed = True
for required in ("LICENSE.txt", "NOTICE.txt"):
    if not os.path.isfile(os.path.join(directory, required)):
        print(f"error: voice model {required} missing", file=sys.stderr)
        failed = True
sys.exit(1 if failed else 0)
PY

if [[ -n "${1:-}" ]]; then
  mkdir -p "$(dirname "$1")"
  date > "$1"
fi
echo "voice model verified"
