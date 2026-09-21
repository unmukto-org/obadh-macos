#!/usr/bin/env bash
# Publish the disk image that scripts/package.sh built: tag the release, upload
# Obadh.dmg to a GitHub Release on unmukto-org/obadh-macos, check the permanent
# download link serves it, and update the Homebrew cask in unmukto-org/homebrew-tap.
#
#   ./scripts/publish.sh [notes.md]
#
# Every public step asks first and does nothing without a "y".
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"; cd "$ROOT"

REPO="unmukto-org/obadh-macos"
TAP="unmukto-org/homebrew-tap"
DMG="$ROOT/dist/Obadh.dmg"
APP="$ROOT/dist/Obadh.app"
NOTES="${1:-}"
LATEST_URL="https://github.com/$REPO/releases/latest/download/Obadh.dmg"

fail() { echo "error: $*" >&2; exit 1; }
confirm() { read -r -p "$1 [y/N] " answer; [ "$answer" = "y" ] || { echo "Stopped. Nothing further was done."; exit 1; }; }

[ -f "$DMG" ] || fail "no dist/Obadh.dmg. Run ./scripts/package.sh first."
xcrun stapler validate -q "$DMG" 2>/dev/null \
  || fail "dist/Obadh.dmg has no notarization ticket. A --local build cannot be published."
spctl --assess --type open --context context:primary-signature "$DMG" 2>/dev/null \
  || fail "Gatekeeper rejects dist/Obadh.dmg"
[ -z "$NOTES" ] || [ -f "$NOTES" ] || fail "no such notes file: $NOTES"

VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")"
TAG="v$VERSION"
SHA="$(shasum -a 256 "$DMG" | awk '{print $1}')"

[ -z "$(git status --porcelain)" ] || fail "the working tree has uncommitted changes"
git fetch -q origin
[ "$(git rev-parse HEAD)" = "$(git rev-parse origin/main)" ] \
  || fail "HEAD is not origin/main. Push the commit the release was built from first."
if git rev-parse -q --verify "refs/tags/$TAG" >/dev/null || git ls-remote --exit-code --tags origin "$TAG" >/dev/null; then
  fail "tag $TAG already exists. Raise MARKETING_VERSION in project.yml for a new release."
fi

echo "Obadh $VERSION"
echo "  commit $(git rev-parse --short HEAD)"
echo "  sha256 $SHA"
echo

# 1. The GitHub Release.
confirm "Tag $TAG and publish it as a GitHub Release on $REPO?"
git tag -a "$TAG" -m "Obadh $VERSION"
git push -q origin "$TAG"
notes_args=(--notes "")
[ -z "$NOTES" ] || notes_args=(--notes-file "$NOTES")
gh release create "$TAG" "$DMG" "$ROOT/dist/Obadh.dmg.sha256" \
  --repo "$REPO" --title "Obadh $VERSION" --latest --verify-tag "${notes_args[@]}"

# 2. The permanent link has to serve exactly this file, since the website links to it.
echo "==> checking $LATEST_URL"
served="$(curl -fsSL "$LATEST_URL" | shasum -a 256 | awk '{print $1}')"
[ "$served" = "$SHA" ] || fail "the latest link serves $served, not $SHA"
echo "    serves this build"

# 3. The Homebrew cask.
confirm "Update the obadh cask in $TAP to $VERSION and push it?"
TAPDIR="$(mktemp -d)/homebrew-tap"
gh repo clone "$TAP" "$TAPDIR" -- -q
mkdir -p "$TAPDIR/Casks"
sed -e "s/^  version \".*\"/  version \"$VERSION\"/" \
    -e "s/^  sha256 \".*\"/  sha256 \"$SHA\"/" \
    packaging/homebrew/obadh.rb > "$TAPDIR/Casks/obadh.rb"
git -C "$TAPDIR" add Casks/obadh.rb
git -C "$TAPDIR" commit -q -m "obadh $VERSION"
git -C "$TAPDIR" push -q origin HEAD:main
echo
echo "Published Obadh $VERSION."
echo "  $LATEST_URL"
echo "  brew install --cask unmukto-org/tap/obadh"
