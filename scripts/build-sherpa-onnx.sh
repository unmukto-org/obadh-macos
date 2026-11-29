#!/usr/bin/env bash
# Builds Frameworks/SherpaOnnxC.xcframework from source, for voice typing.
#
# A static-library xcframework, like ObadhBridge: one universal archive (arm64 +
# x86_64) that is linked into the input method, so there is no extra bundle to embed
# or sign. It holds sherpa-onnx's C API, its C++ dependencies and ONNX Runtime.
#
# Text to speech and speaker diarization are compiled out, as in obadh-ios
# (scripts/build-sherpa-onnx.sh there). Upstream's prebuilt libraries have TTS on,
# which links eSpeak NG (GPL-3.0-or-later) and piper-phonemize. Obadh only
# recognizes speech, so it builds without them, and the script fails if any trace
# of them reaches the archive.
#
# Pinned by tag AND commit for sherpa-onnx and by checksum for ONNX Runtime. The
# other C++ dependencies are fetched by sherpa-onnx's CMake, which pins each by URL
# hash.
#
# Prerequisites: Xcode, cmake (brew install cmake). A few minutes on Apple silicon.
# Work files go to build/sherpa-onnx (override with SHERPA_ONNX_BUILD_DIR).
#
# Usage: scripts/build-sherpa-onnx.sh [--force]   (skips work when already installed)
set -euo pipefail

VERSION="1.13.8"
COMMIT="11afbd009a7f8c08f4bcf2fc1b265d0df4670fbf"
ORT_VERSION="1.28.2"
# The universal2 static ONNX Runtime sherpa-onnx's own CMake downloads for macOS.
# Checked here as well, so a changed pin upstream cannot pass unnoticed.
ORT_SHA256="6e75881bd42d7679581a72b77b2c290ad0b9296bb6c72bfb087b9777f532d5ea"
DEPLOYMENT_TARGET="15.0"
# Bumped whenever the build recipe changes, so a stale copy is rebuilt.
STAMP_VALUE="${VERSION}-asr-only-macos-1"

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK="${SHERPA_ONNX_BUILD_DIR:-$ROOT_DIR/build/sherpa-onnx}"
DEST="$ROOT_DIR/Frameworks/SherpaOnnxC.xcframework"
SRC="$WORK/src"
OUT="$WORK/build/macos"
JOBS="$(sysctl -n hw.ncpu)"

if [[ "${1:-}" != "--force" && -f "$DEST/.obadh-version" && "$(cat "$DEST/.obadh-version")" == "$STAMP_VALUE" ]]; then
  echo "sherpa-onnx $STAMP_VALUE already present"
  exit 0
fi

for tool in cmake xcodebuild git libtool lipo; do
  command -v "$tool" >/dev/null 2>&1 || { echo "$tool is required (for cmake: brew install cmake)" >&2; exit 1; }
done

mkdir -p "$WORK"

# Source at the pinned tag, checked against the pinned commit.
if [[ ! -d "$SRC/.git" || "$(git -C "$SRC" rev-parse HEAD)" != "$COMMIT" ]]; then
  rm -rf "$SRC"
  echo "Cloning sherpa-onnx v$VERSION"
  git -c advice.detachedHead=false clone --quiet --depth 1 --branch "v$VERSION" https://github.com/k2-fsa/sherpa-onnx.git "$SRC"
fi
actual="$(git -C "$SRC" rev-parse HEAD)"
if [[ "$actual" != "$COMMIT" ]]; then
  echo "sherpa-onnx v$VERSION is $actual, expected $COMMIT" >&2
  exit 1
fi
grep -q "onnxruntime-osx-universal2-static_lib-${ORT_VERSION}.zip" "$SRC/cmake/onnxruntime-osx-universal-static.cmake" \
  && grep -q "SHA256=${ORT_SHA256}" "$SRC/cmake/onnxruntime-osx-universal-static.cmake" \
  || { echo "sherpa-onnx v$VERSION no longer pins ONNX Runtime $ORT_VERSION ($ORT_SHA256)" >&2; exit 1; }

# The compiled tree is reused across runs, but only for the same recipe.
if [[ "$(cat "$WORK/build/.recipe" 2>/dev/null)" != "$STAMP_VALUE" ]]; then
  rm -rf "$WORK/build"
  mkdir -p "$WORK/build"
  echo "$STAMP_VALUE" > "$WORK/build/.recipe"
fi

if [[ ! -f "$OUT/install/lib/libsherpa-onnx-c-api.a" ]]; then
  echo "Building sherpa-onnx for macOS, arm64 and x86_64 (log: $OUT.log)"
  cmake -S "$SRC" -B "$OUT" \
    -DCMAKE_OSX_ARCHITECTURES="arm64;x86_64" \
    -DCMAKE_OSX_DEPLOYMENT_TARGET="$DEPLOYMENT_TARGET" \
    -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_INSTALL_PREFIX="$OUT/install" \
    -DBUILD_SHARED_LIBS=OFF \
    -DSHERPA_ONNX_ENABLE_C_API=ON \
    -DSHERPA_ONNX_ENABLE_TTS=OFF \
    -DSHERPA_ONNX_ENABLE_SPEAKER_DIARIZATION=OFF \
    -DSHERPA_ONNX_ENABLE_BINARY=OFF \
    -DSHERPA_ONNX_BUILD_C_API_EXAMPLES=OFF \
    -DSHERPA_ONNX_ENABLE_PYTHON=OFF \
    -DSHERPA_ONNX_ENABLE_TESTS=OFF \
    -DSHERPA_ONNX_ENABLE_CHECK=OFF \
    -DSHERPA_ONNX_ENABLE_PORTAUDIO=OFF \
    -DSHERPA_ONNX_ENABLE_JNI=OFF \
    -DSHERPA_ONNX_ENABLE_WEBSOCKET=OFF \
    > "$OUT.log" 2>&1 \
  && cmake --build "$OUT" -j "$JOBS" --target install >> "$OUT.log" 2>&1 \
  || { tail -40 "$OUT.log" >&2; echo "Building sherpa-onnx failed, see $OUT.log" >&2; exit 1; }
else
  echo "Reusing the compiled tree"
fi

STAGE="$WORK/stage"
rm -rf "$STAGE"
mkdir -p "$STAGE/Headers/SherpaOnnxC"

# One archive from everything the C API needs, so the app links a single library.
LIBRARY="$STAGE/libSherpaOnnxC.a"
libtool -static -no_warning_for_no_symbols -o "$LIBRARY" "$OUT"/install/lib/*.a 2> "$STAGE/libtool.log" \
  || { cat "$STAGE/libtool.log" >&2; exit 1; }

for arch in arm64 x86_64; do
  lipo "$LIBRARY" -verify_arch "$arch" || { echo "$LIBRARY has no $arch slice" >&2; exit 1; }
done

# Guard: nothing from eSpeak NG or piper-phonemize may reach the archive. Upstream's
# TTS build carries dozens of these strings. ("wespeaker" is a speaker embedding
# model name in sherpa-onnx itself, hence the [^w].)
hits="$(strings -a "$LIBRARY" | grep -E '(^|[^w])espeak|ESPEAK|eSpeak[- ]?[Nn][Gg]|[Pp]iper|phontab|phonindex|phondata' || true)"
if [[ -n "$hits" ]]; then
  echo "$LIBRARY still contains text to speech code:" >&2
  echo "$hits" | head -5 >&2
  exit 1
fi

# The module map sits in a directory named after the module, not at the top of
# Headers: Xcode copies every static xcframework's headers into one include
# directory, where a second top-level module.modulemap would collide with
# ObadhBridge's.
cp "$OUT/install/include/sherpa-onnx/c-api/c-api.h" "$STAGE/Headers/SherpaOnnxC/"
cat > "$STAGE/Headers/SherpaOnnxC/module.modulemap" <<'MAP'
module SherpaOnnxC {
    header "c-api.h"
    link "c++"
    export *
}
MAP

rm -rf "$DEST"
mkdir -p "$ROOT_DIR/Frameworks"
xcodebuild -create-xcframework \
  -library "$LIBRARY" \
  -headers "$STAGE/Headers" \
  -output "$DEST" >/dev/null
echo "$STAMP_VALUE" > "$DEST/.obadh-version"
echo "Installed $DEST"
lipo -info "$DEST"/macos-*/libSherpaOnnxC.a
