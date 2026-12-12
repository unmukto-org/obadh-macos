#!/usr/bin/env bash
# One-shot dev setup: build the engine and speech xcframeworks, fetch the engine's
# and the speech model's files, and generate the Xcode project.
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

if [ ! -f Config/Signing.local.xcconfig ]; then
  echo "note: Config/Signing.local.xcconfig missing — copy the .example and set DEVELOPMENT_TEAM." >&2
fi

command -v xcodegen >/dev/null 2>&1 || { echo "install xcodegen: brew install xcodegen" >&2; exit 1; }

./scripts/build-rust-xcframework.sh
# The engine's model files, pinned by models.lock.
./scripts/fetch-models.sh
# The speech runtime for voice typing. Skipped when already built; needs cmake.
./scripts/build-sherpa-onnx.sh
./scripts/fetch-voice-model.sh
xcodegen generate
echo "Done. Open Obadh.xcodeproj, or build: xcodebuild -scheme Obadh -configuration Release"
