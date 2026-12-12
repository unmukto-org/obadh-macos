#!/usr/bin/env bash
# Build the Obadh engine's C ABI into a macOS xcframework (universal arm64 + x86_64).
# The engine crate (obadh_engine, cabi feature) owns the FFI surface; rust/ObadhBridge
# is a thin staticlib shim that pins its symbols. See rust/ObadhBridge/src/lib.rs.
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BRIDGE_DIR="$ROOT_DIR/rust/ObadhBridge"
FRAMEWORKS_DIR="$ROOT_DIR/Frameworks"
OUTPUT="$FRAMEWORKS_DIR/ObadhBridge.xcframework"
LIB_NAME="libobadh_macos_bridge.a"

if ! command -v xcodebuild >/dev/null 2>&1 || ! xcodebuild -version >/dev/null 2>&1; then
  echo "Full Xcode is required to create ObadhBridge.xcframework." >&2
  echo "Install Xcode, then run: sudo xcode-select -s /Applications/Xcode.app" >&2
  exit 1
fi

ARM_TARGET="aarch64-apple-darwin"
X86_TARGET="x86_64-apple-darwin"
UNIVERSAL_DIR="$BRIDGE_DIR/target/universal-macos/release"
UNIVERSAL_LIB="$UNIVERSAL_DIR/$LIB_NAME"

# Vendor the C header from the resolved crate source so it can never drift from the
# linked engine version: the equivalent of the engine's own header-sync test. The
# same goes for models.lock, which pins the model files this engine was released
# with (scripts/fetch-models.sh reads the copy at the repository root).
ENGINE_MANIFEST="$(cargo metadata --format-version 1 --manifest-path "$BRIDGE_DIR/Cargo.toml" \
  | python3 -c 'import json,sys; m=json.load(sys.stdin); print(next(p["manifest_path"] for p in m["packages"] if p["name"]=="obadh_engine"))')"
ENGINE_HEADER="$(dirname "$ENGINE_MANIFEST")/include/obadh.h"
if [ ! -f "$ENGINE_HEADER" ]; then
  echo "Engine C header not found at $ENGINE_HEADER (is obadh_engine built with the cabi feature?)." >&2
  exit 1
fi
cp "$ENGINE_HEADER" "$BRIDGE_DIR/include/obadh.h"
echo "Vendored engine C header from $ENGINE_HEADER"
ENGINE_LOCK="$(dirname "$ENGINE_MANIFEST")/models.lock"
if [ ! -f "$ENGINE_LOCK" ]; then
  echo "Engine models.lock not found at $ENGINE_LOCK." >&2
  exit 1
fi
cp "$ENGINE_LOCK" "$ROOT_DIR/models.lock"
echo "Vendored engine models.lock from $ENGINE_LOCK"

rustup target add "$ARM_TARGET" "$X86_TARGET"

cargo build --manifest-path "$BRIDGE_DIR/Cargo.toml" --release --target "$ARM_TARGET"
cargo build --manifest-path "$BRIDGE_DIR/Cargo.toml" --release --target "$X86_TARGET"

rm -rf "$OUTPUT" "$UNIVERSAL_DIR"
mkdir -p "$FRAMEWORKS_DIR" "$UNIVERSAL_DIR"

# One universal (fat) static archive — a Mac app is a single slice with both arches.
lipo -create \
  "$BRIDGE_DIR/target/$ARM_TARGET/release/$LIB_NAME" \
  "$BRIDGE_DIR/target/$X86_TARGET/release/$LIB_NAME" \
  -output "$UNIVERSAL_LIB"

xcodebuild -create-xcframework \
  -library "$UNIVERSAL_LIB" \
  -headers "$BRIDGE_DIR/include" \
  -output "$OUTPUT"

echo "Built $OUTPUT"
lipo -info "$UNIVERSAL_LIB"

# The app lists every crate linked here (Settings > Acknowledgements and
# THIRD_PARTY_NOTICES.md). Fail if the dependency set changed without them.
python3 "$ROOT_DIR/scripts/generate-acknowledgements.py" --check
