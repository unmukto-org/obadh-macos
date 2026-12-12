#!/usr/bin/env bash
# Build dist/Obadh.dmg: the installer, Install Obadh.app, inside a disk image.
#
# The installer carries dist/Obadh.pkg, an installer package holding the input
# method, which /usr/sbin/installer puts in /Library/Input Methods and whose
# postinstall script registers it. The same package is what an update installs.
#
# Five things are signed, inside out: Obadh Updater (inside the input method), the
# input method, the package around it, the installer around that, and the disk
# image. All but the updater are notarized on their own; the updater is notarized
# as part of the input method that carries it.
#
#   ./scripts/package.sh           the release build (needs the one-time setup in
#                                  docs/releasing.md: a Developer ID Application
#                                  certificate and the obadh-notary credential)
#   ./scripts/package.sh --local   same app and disk image, signed with the ordinary
#                                  development certificate and not notarized. Runs
#                                  on this Mac only; for testing the flow before a
#                                  release.
#
# Both builds run under the hardened runtime, so --local exercises the same
# restrictions a downloaded copy will.
#
# The disk image is always named Obadh.dmg, with no version in it. That is what
# makes https://github.com/unmukto-org/obadh-macos/releases/latest/download/Obadh.dmg
# a permanent link: the website points there once and never changes.
#
# Nothing here publishes anything. scripts/publish.sh does that, separately.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"; cd "$ROOT"

TEAM_ID="YRBZTPZS42"
PKG_IDENTIFIER="org.unmukto.inputmethod.obadh"
INSTALL_PATH="/Library/Input Methods/Obadh.app"
PROFILE="${OBADH_NOTARY_PROFILE:-obadh-notary}"
DIST="$ROOT/dist"
APP="$DIST/Install Obadh.app"
INPUT_METHOD="$DIST/Obadh.app"
UPDATER="$INPUT_METHOD/Contents/Helpers/ObadhUpdater.app"
PKG="$DIST/Obadh.pkg"
DMG="$DIST/Obadh.dmg"
ENTITLEMENTS="$ROOT/Config/Obadh.entitlements"
# The input method's own: the above plus audio input, for voice typing.
INPUT_METHOD_ENTITLEMENTS="$ROOT/Config/ObadhInputMethod.entitlements"
LOCAL=0
[ "${1:-}" = "--local" ] && LOCAL=1

fail() { echo "error: $*" >&2; exit 1; }

# Notarize a file and fail loudly, with Apple's own log, if it is not accepted.
# `notarytool submit --wait` can finish without the submission being accepted, so
# the status is read rather than trusted from the exit code.
notarize() {
  local file="$1" result status id
  echo "==> notarizing $(basename "$file") (usually one to five minutes)…"
  result="$(xcrun notarytool submit "$file" --keychain-profile "$PROFILE" --wait --output-format json)"
  status="$(printf '%s' "$result" | /usr/bin/python3 -c 'import json,sys; print(json.load(sys.stdin).get("status",""))')"
  id="$(printf '%s' "$result" | /usr/bin/python3 -c 'import json,sys; print(json.load(sys.stdin).get("id",""))')"
  if [ "$status" != "Accepted" ]; then
    echo "Notarization status: ${status:-unknown}. Apple's log:" >&2
    xcrun notarytool log "$id" --keychain-profile "$PROFILE" >&2 || true
    fail "notarization of $(basename "$file") was not accepted"
  fi
  echo "    accepted ($id)"
}

# Only Obadh Updater may use the network. The input method sees every keystroke and
# the installer runs with administrator rights, and neither opens a connection;
# this holds them to it by looking at what their binaries link. The updater is
# checked too, so a check that stopped finding anything would fail rather than pass.
NETWORK_SYMBOLS='URLSession|NSURLConnection|NSURLRequest|URLRequest|CFNetwork|CFStream|CFHTTP|nw_connection|nw_endpoint|getaddrinfo|_socket$|_connect$'
check_network_boundary() {
  local found
  for binary in "$INPUT_METHOD/Contents/MacOS/Obadh" "$APP/Contents/MacOS/Install Obadh"; do
    found="$(nm -u "$binary" | grep -cE "$NETWORK_SYMBOLS" || true)"
    [ "$found" = "0" ] || fail "$(basename "$binary") links $found network symbols; only Obadh Updater may"
  done
  found="$(nm -u "$UPDATER/Contents/MacOS/ObadhUpdater" | grep -cE "$NETWORK_SYMBOLS" || true)"
  [ "$found" != "0" ] || fail "the network symbol check found nothing in Obadh Updater, so it is not working"
  echo "    network: only Obadh Updater links it"
}

# Voice typing. Only the input method may use the microphone: it must carry the
# audio-input entitlement and say why in its Info.plist, or macOS refuses the
# microphone without asking; the installer and the updater must not carry it. And
# the speech model it ships must be the one the manifest describes.
has_microphone_entitlement() {
  codesign -d --entitlements - --xml "$1" 2>/dev/null | grep -q "com.apple.security.device.audio-input"
}
check_voice_typing() {
  /usr/libexec/PlistBuddy -c 'Print :NSMicrophoneUsageDescription' "$INPUT_METHOD/Contents/Info.plist" >/dev/null 2>&1 \
    || fail "the input method has no NSMicrophoneUsageDescription"
  has_microphone_entitlement "$INPUT_METHOD" || fail "the input method is signed without the audio-input entitlement"
  for bundle in "$APP" "$UPDATER"; do
    has_microphone_entitlement "$bundle" && fail "$(basename "$bundle") carries the audio-input entitlement; only the input method may"
  done
  local model="$INPUT_METHOD/Contents/Resources/ObadhModels/voice/bn-streaming"
  for file in encoder.int8.onnx decoder.onnx joiner.int8.onnx tokens.txt manifest.json LICENSE.txt NOTICE.txt; do
    cmp -s "$model/$file" "$ROOT/Resources/ObadhModels/voice/bn-streaming/$file" \
      || fail "the speech model in the built input method is missing or differs: $file"
  done
  echo "    voice typing: microphone entitlement on the input method only, speech model intact"
}

"$ROOT/scripts/verify-voice-model.sh" >/dev/null || fail "the speech model does not match its manifest"
"$ROOT/scripts/fetch-models.sh" --check || fail "the engine's model files do not match models.lock"

# The engine's model files in the built input method must be the ones models.lock
# pins, and nothing else: obadh_model_open reads fixed names from the directory.
check_engine_models() {
  local built="$INPUT_METHOD/Contents/Resources/ObadhModels/engine"
  local source="$ROOT/Resources/ObadhModels/engine"
  [ "$(ls "$built" 2>/dev/null)" = "$(ls "$source")" ] \
    || fail "the engine's model files in the built input method are not the fetched set"
  for file in "$source"/*; do
    cmp -s "$file" "$built/$(basename "$file")" \
      || fail "the engine's model file in the built input method differs: $(basename "$file")"
  done
  echo "    engine models: the files models.lock pins, intact"
}

rm -rf "$DIST"; mkdir -p "$DIST"

# Wraps the input method in the installer package, which is what actually installs
# it. `installer` refuses to relocate it (packaging/pkg/component.plist), so it can
# only ever land in /Library/Input Methods.
build_package() {
  local signing=("$@")
  local stage="$DIST/pkgroot"
  rm -rf "$stage"; mkdir -p "$stage"
  cp -R "$INPUT_METHOD" "$stage/Obadh.app"
  # The payload uses the newer compression pkgbuild picks for the input method's
  # minimum macOS (its LSMinimumSystemVersion, from MACOSX_DEPLOYMENT_TARGET), which
  # is what keeps engine 1.0's models under the installed updaters' limit below.
  # Every macOS the input method runs on reads it; pkgbuild has it from 12.0.
  local min_os; min_os="$(/usr/libexec/PlistBuddy -c 'Print :LSMinimumSystemVersion' "$INPUT_METHOD/Contents/Info.plist")" \
    || fail "the input method has no LSMinimumSystemVersion"
  [ "${min_os%%.*}" -ge 12 ] 2>/dev/null \
    || fail "the input method's minimum macOS is $min_os; pkgbuild --compression latest needs 12.0 or later"
  pkgbuild --root "$stage" \
    --install-location "$(dirname "${INSTALL_PATH}")" \
    --component-plist packaging/pkg/component.plist \
    --scripts packaging/pkg/scripts \
    --identifier "$PKG_IDENTIFIER" \
    --version "$VERSION" \
    --ownership recommended \
    --compression latest \
    --min-os-version "$min_os" \
    ${signing[@]+"${signing[@]}"} "$PKG" >/dev/null
  rm -rf "$stage"
  # Obadh Updater refuses a package over its PackageVerifier.sizeLimit, and the
  # updater that decides is the one already installed. 1.1 and 1.2 refuse anything
  # over 64 MiB, so a larger package could never reach anyone through an update.
  local size; size="$(stat -f %z "$PKG")"
  [ "$size" -le 67108864 ] || fail "dist/Obadh.pkg is $size bytes; installed updaters refuse anything over 67108864"
  # And the build fails at 60 MiB, short of that wall, so a package that keeps
  # growing is heard about while there is still room to act.
  [ "$size" -le 62914560 ] \
    || fail "dist/Obadh.pkg is $size bytes, over 62914560 (60 MiB); the updaters in 1.1 and 1.2 refuse anything over 64 MiB"
  echo "    package: $size bytes, $((67108864 - size)) under the 64 MiB the installed updaters accept"
}

if [ "$LOCAL" -eq 1 ]; then
  echo "==> LOCAL build: development signature, unsigned package, not notarized"
  # The only build whose installer accepts an unsigned package. It is decided at
  # compile time, never by the installer inspecting its own files at run time; the
  # release build below never sets it.
  xcodebuild -project Obadh.xcodeproj -scheme Obadh -configuration Release \
    -destination "generic/platform=macOS" -derivedDataPath build/dd build \
    SWIFT_ACTIVE_COMPILATION_CONDITIONS=OBADH_DEVELOPMENT_INSTALLER | tail -1
  cp -R "build/dd/Build/Products/Release/Install Obadh.app" "$APP"
  cp -R "build/dd/Build/Products/Release/Obadh.app" "$INPUT_METHOD"
  # An earlier build embedded the input method here; Xcode leaves what it no longer
  # copies behind, and it would be signed into the installer as a second payload.
  rm -rf "$APP/Contents/Helpers"
  VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$INPUT_METHOD/Contents/Info.plist")"
  check_network_boundary

  echo "==> building the installer package…"
  build_package

  # Putting the package inside breaks the seal Xcode just made, so it is signed
  # again, with the same certificate Xcode used.
  cp "$PKG" "$APP/Contents/Resources/Obadh.pkg"
  # By fingerprint, not name: a keychain often holds several certificates with the
  # same name, and codesign refuses an ambiguous one.
  DEV_IDENTITY="$(security find-identity -v -p codesigning \
    | awk '/Apple Development/ {print $2; exit}')"
  [ -n "$DEV_IDENTITY" ] || fail "no 'Apple Development' certificate to sign the local build with"
  codesign --force --options runtime --timestamp=none \
    --entitlements "$ENTITLEMENTS" --sign "$DEV_IDENTITY" "$APP"
else
  IDENTITY="$(security find-identity -v -p codesigning \
    | awk -F'"' -v team="($TEAM_ID)" '/Developer ID Application/ && index($2, team) {print $2; exit}')"
  [ -n "$IDENTITY" ] || fail "no 'Developer ID Application' certificate for team $TEAM_ID. See docs/releasing.md, step 1."
  PKG_IDENTITY="$(security find-identity -v \
    | awk -F'"' -v team="($TEAM_ID)" '/Developer ID Installer/ && index($2, team) {print $2; exit}')"
  [ -n "$PKG_IDENTITY" ] || fail "no 'Developer ID Installer' certificate for team $TEAM_ID. See docs/releasing.md, step 1."
  if ! NOTARY_CHECK="$(xcrun notarytool history --keychain-profile "$PROFILE" 2>&1)"; then
    case "$NOTARY_CHECK" in
      *"agreement is missing or has expired"*)
        fail "Apple requires the account holder to accept an updated agreement at developer.apple.com before notarizing." ;;
      *)
        fail "notarytool could not use the credential '$PROFILE' ($NOTARY_CHECK). See docs/releasing.md, step 2." ;;
    esac
  fi
  [ -z "$(git status --porcelain)" ] || fail "the working tree has uncommitted changes; a release is built from a commit"
  echo "Signing as: $IDENTITY"

  echo "==> building…"
  # Explicitly empty: a release installer must require a signed package, and a
  # condition left in the environment must not change that.
  xcodebuild -project Obadh.xcodeproj -scheme Obadh -configuration Release \
    -destination "generic/platform=macOS" -derivedDataPath build/dd build CODE_SIGNING_ALLOWED=NO \
    SWIFT_ACTIVE_COMPILATION_CONDITIONS= | tail -1
  cp -R "build/dd/Build/Products/Release/Install Obadh.app" "$APP"
  cp -R "build/dd/Build/Products/Release/Obadh.app" "$INPUT_METHOD"
  rm -rf "$APP/Contents/Helpers"
  VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$INPUT_METHOD/Contents/Info.plist")"
  check_network_boundary

  # Inside out, since each layer seals what is inside it: the updater, then the
  # input method that carries it. The input method is notarized and stapled on its
  # own, before the package wraps it, because it ends up installed on its own and
  # has to carry its own ticket.
  echo "==> signing Obadh Updater, then the input method (hardened runtime, secure timestamp)…"
  codesign --force --options runtime --timestamp \
    --entitlements "$ENTITLEMENTS" --sign "$IDENTITY" "$UPDATER"
  codesign --force --options runtime --timestamp \
    --entitlements "$INPUT_METHOD_ENTITLEMENTS" --sign "$IDENTITY" "$INPUT_METHOD"
  ditto -c -k --keepParent "$INPUT_METHOD" "$DIST/Obadh-input-method.zip"
  notarize "$DIST/Obadh-input-method.zip"
  rm -f "$DIST/Obadh-input-method.zip"
  xcrun stapler staple "$INPUT_METHOD"
  xcrun stapler validate "$INPUT_METHOD"

  echo "==> building and signing the installer package…"
  build_package --sign "$PKG_IDENTITY"
  notarize "$PKG"
  xcrun stapler staple "$PKG"
  xcrun stapler validate "$PKG"
  spctl --assess --type install --verbose=2 "$PKG"

  cp "$PKG" "$APP/Contents/Resources/Obadh.pkg"
  echo "==> signing the installer…"
  codesign --force --options runtime --timestamp \
    --entitlements "$ENTITLEMENTS" --sign "$IDENTITY" "$APP"
fi

echo "==> verifying signatures…"
check_voice_typing
check_engine_models
codesign --verify --strict --deep --verbose=1 "$APP"
codesign --verify --strict --deep --verbose=1 "$INPUT_METHOD"
codesign --verify --strict --verbose=1 "$UPDATER"
for bundle in "$APP" "$INPUT_METHOD" "$UPDATER"; do
  [[ "$(codesign -dv "$bundle" 2>&1)" == *"(runtime)"* ]] \
    || fail "$(basename "$bundle") is not signed with the hardened runtime"
done

if [ "$LOCAL" -eq 0 ]; then
  ditto -c -k --keepParent "$APP" "$DIST/Obadh-installer.zip"
  notarize "$DIST/Obadh-installer.zip"
  rm -f "$DIST/Obadh-installer.zip"
  xcrun stapler staple "$APP"
  xcrun stapler validate "$APP"
  spctl --assess --type execute --verbose=2 "$APP"
fi

echo "==> building the disk image…"
# dmgbuild writes the window layout directly, rather than scripting Finder, so the
# result is the same on every run and needs no automation permission. Pinned.
VENV="$ROOT/build/dmgbuild-venv"
if ! "$VENV/bin/dmgbuild" --help >/dev/null 2>&1; then
  python3 -m venv "$VENV"
  "$VENV/bin/pip" install -q --disable-pip-version-check dmgbuild==1.6.7
fi
"$VENV/bin/dmgbuild" -s packaging/dmg-settings.py \
  -D app="$APP" -D background="$ROOT/Resources/DiskImage/background.tiff" \
  "Obadh" "$DMG" >/dev/null

# Check the copy people actually open, the one inside the disk image. Finder
# metadata written onto the bundle there would break its signature.
MOUNT="$(mktemp -d)"
hdiutil attach -nobrowse -readonly -mountpoint "$MOUNT" "$DMG" >/dev/null
codesign --verify --strict --deep "$MOUNT/Install Obadh.app" \
  || { hdiutil detach "$MOUNT" -quiet; fail "the app inside the disk image fails signature verification"; }
hdiutil detach "$MOUNT" -quiet

if [ "$LOCAL" -eq 0 ]; then
  echo "==> signing, notarizing and stapling the disk image…"
  codesign --force --timestamp --sign "$IDENTITY" "$DMG"
  notarize "$DMG"
  xcrun stapler staple "$DMG"
  xcrun stapler validate "$DMG"
  spctl --assess --type open --context context:primary-signature --verbose=2 "$DMG"
fi

SHA="$(shasum -a 256 "$DMG" | awk '{print $1}')"
echo "$SHA  Obadh.dmg" > "$DIST/Obadh.dmg.sha256"

echo
echo "Obadh $VERSION"
echo "  $DMG"
echo "  sha256 $SHA"
if [ "$LOCAL" -eq 1 ]; then
  echo "  LOCAL build: development-signed and not notarized. Do not publish it."
else
  echo "  Signed, notarized and stapled. Publish it with ./scripts/publish.sh"
fi
