#!/usr/bin/env bash
# Puts the Bangla speech model in Resources/ObadhModels/voice/bn-streaming/ so the
# build can bundle it. The model files (28.6 MB) are not kept in git.
#
# They come from one pinned GitHub release, the same files the iOS app downloads,
# and each one must match the size and SHA-256 in manifest.json (committed) before
# it is moved into place. A file that does not match is deleted and the script
# fails; nothing unverified ever reaches the bundle. Files already present and
# matching are kept, so this is quick to re-run.
#
# Users never download anything: the model ships inside the signed, notarized
# installer, so the code signature covers it on every Mac.
#
# Usage: scripts/fetch-voice-model.sh [local directory holding the files]
#   With a directory, copies from it instead of downloading (still verified).
#   OBADH_VOICE_MODEL_URL overrides the release URL, for a mirror.
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
MODEL_DIR="$ROOT_DIR/Resources/ObadhModels/voice/bn-streaming"
BASE_URL="${OBADH_VOICE_MODEL_URL:-https://github.com/unmukto-org/obadh-ios/releases/download/voice-model-bn-streaming-int8-1}"
SOURCE_DIR="${1:-}"

/usr/bin/python3 - "$MODEL_DIR" "$BASE_URL" "$SOURCE_DIR" <<'PY'
import hashlib, json, os, shutil, subprocess, sys, tempfile
directory, base_url, source = sys.argv[1], sys.argv[2], sys.argv[3]
manifest = json.load(open(os.path.join(directory, "manifest.json")))

def matches(path, entry):
    if not os.path.isfile(path) or os.path.getsize(path) != entry["size"]:
        return False
    digest = hashlib.sha256()
    with open(path, "rb") as f:
        for block in iter(lambda: f.read(1 << 20), b""):
            digest.update(block)
    return digest.hexdigest() == entry["sha256"]

staging = tempfile.mkdtemp(prefix="obadh-voice-model-")
try:
    for entry in manifest["files"]:
        name = entry["path"]
        target = os.path.join(directory, name)
        if matches(target, entry):
            print(f"ok       {name}")
            continue
        staged = os.path.join(staging, name)
        if source:
            shutil.copyfile(os.path.join(source, name), staged)
        else:
            fetched = subprocess.run(["/usr/bin/curl", "--fail", "--location", "--silent", "--show-error",
                                      "--proto", "=https", "--tlsv1.2", "--retry", "3",
                                      "--output", staged, f"{base_url}/{name}"]).returncode == 0
            if not fetched and shutil.which("gh") and "releases/download/" in base_url:
                # A draft release is not public yet; a maintainer's gh login can still read it.
                repo = base_url.split("github.com/")[1].split("/releases/")[0]
                tag = base_url.rsplit("/", 1)[1]
                fetched = subprocess.run(["gh", "release", "download", tag, "-R", repo, "-p", name,
                                          "-O", staged, "--clobber"]).returncode == 0
            if not fetched:
                sys.exit(f"error: could not download {name} from {base_url}")
        if not matches(staged, entry):
            sys.exit(f"error: {name} does not match manifest.json (size or SHA-256); not installed")
        os.replace(staged, target)
        print(f"fetched  {name}")
finally:
    shutil.rmtree(staging, ignore_errors=True)
PY
"$ROOT_DIR/scripts/verify-voice-model.sh"
