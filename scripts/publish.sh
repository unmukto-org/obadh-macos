#!/usr/bin/env bash
# Publish what scripts/package.sh built: tag the release, upload Obadh.dmg and
# Obadh.pkg to a GitHub Release on unmukto-org/obadh-macos, and check that the
# permanent download link serves the disk image and that the API offers the package
# exactly as Obadh Updater will read it.
#
# The disk image is what people download. The package is what Obadh Updater
# installs: the same signed, notarized package the installer carries inside it.
#
#   ./scripts/publish.sh [notes.md]
#
# The public step asks first and does nothing without a "y".
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"; cd "$ROOT"

REPO="unmukto-org/obadh-macos"
DMG="$ROOT/dist/Obadh.dmg"
PKG="$ROOT/dist/Obadh.pkg"
TEAM_ID="YRBZTPZS42"
APP="$ROOT/dist/Install Obadh.app"
NOTES="${1:-}"
LATEST_URL="https://github.com/$REPO/releases/latest/download/Obadh.dmg"

fail() { echo "error: $*" >&2; exit 1; }
confirm() { read -r -p "$1 [y/N] " answer; [ "$answer" = "y" ] || { echo "Stopped. Nothing further was done."; exit 1; }; }

[ -f "$DMG" ] || fail "no dist/Obadh.dmg. Run ./scripts/package.sh first."
xcrun stapler validate -q "$DMG" 2>/dev/null \
  || fail "dist/Obadh.dmg has no notarization ticket. A --local build cannot be published."
spctl --assess --type open --context context:primary-signature "$DMG" 2>/dev/null \
  || fail "Gatekeeper rejects dist/Obadh.dmg"
[ -f "$PKG" ] || fail "no dist/Obadh.pkg. Run ./scripts/package.sh first."
xcrun stapler validate -q "$PKG" 2>/dev/null || fail "dist/Obadh.pkg has no notarization ticket."
# The same judgement Obadh Updater makes before it will install the package.
GATEKEEPER="$(spctl --assess --type install -vv "$PKG" 2>&1)" || fail "Gatekeeper rejects dist/Obadh.pkg"
grep -qx "source=Notarized Developer ID" <<<"$GATEKEEPER" || fail "dist/Obadh.pkg is not notarized Developer ID software"
grep -qE "^origin=Developer ID Installer: .+ \($TEAM_ID\)$" <<<"$GATEKEEPER" || fail "dist/Obadh.pkg is not signed by $TEAM_ID"
[ -z "$NOTES" ] || [ -f "$NOTES" ] || fail "no such notes file: $NOTES"

VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")"
TAG="v$VERSION"
SHA="$(shasum -a 256 "$DMG" | awk '{print $1}')"
PKG_SHA="$(shasum -a 256 "$PKG" | awk '{print $1}')"
# The package is the input method at this exact version, or the updater would offer
# one version and refuse to install what it downloads.
PKG_VERSION="$(pkgutil --expand "$PKG" "$ROOT/dist/.publish-check" >/dev/null && \
  /usr/bin/python3 -c 'import sys,xml.etree.ElementTree as E; print(E.parse(sys.argv[1]).getroot().get("version"))' "$ROOT/dist/.publish-check/PackageInfo")"
rm -rf "$ROOT/dist/.publish-check"

[ -z "$(git status --porcelain)" ] || fail "the working tree has uncommitted changes"
git fetch -q origin
[ "$(git rev-parse HEAD)" = "$(git rev-parse origin/main)" ] \
  || fail "HEAD is not origin/main. Push the commit the release was built from first."
if git rev-parse -q --verify "refs/tags/$TAG" >/dev/null || git ls-remote --exit-code --tags origin "$TAG" >/dev/null; then
  fail "tag $TAG already exists. Raise MARKETING_VERSION in project.yml for a new release."
fi

[ "$PKG_VERSION" = "$VERSION" ] || fail "dist/Obadh.pkg is version $PKG_VERSION, the installer is $VERSION"

echo "Obadh $VERSION"
echo "  commit $(git rev-parse --short HEAD)"
echo "  Obadh.dmg sha256 $SHA"
echo "  Obadh.pkg sha256 $PKG_SHA"
echo

# 1. The GitHub Release.
confirm "Tag $TAG and publish it as a GitHub Release on $REPO?"
git tag -a "$TAG" -m "Obadh $VERSION"
git push -q origin "$TAG"
notes_args=(--notes "")
[ -z "$NOTES" ] || notes_args=(--notes-file "$NOTES")
gh release create "$TAG" "$DMG" "$ROOT/dist/Obadh.dmg.sha256" "$PKG" \
  --repo "$REPO" --title "Obadh $VERSION" --latest --verify-tag "${notes_args[@]}"

# 2. The permanent link has to serve exactly this file, since the website links to it.
echo "==> checking $LATEST_URL"
served="$(curl -fsSL "$LATEST_URL" | shasum -a 256 | awk '{print $1}')"
[ "$served" = "$SHA" ] || fail "the latest link serves $served, not $SHA"
echo "    serves this build"

# 3. What Obadh Updater will read: the latest release, with exactly one Obadh.pkg at
#    the URL it expects and the digest of the file just uploaded.
echo "==> checking the release as Obadh Updater sees it"
API="$(curl -fsSL -H "Accept: application/vnd.github+json" -H "User-Agent: Obadh-Updater" \
  "https://api.github.com/repos/$REPO/releases/latest")"
printf '%s' "$API" | /usr/bin/python3 -c '
import json, sys
release = json.load(sys.stdin)
tag, repo, sha = sys.argv[1], sys.argv[2], sys.argv[3]
assert release["tag_name"] == tag, "latest is %s, not %s" % (release["tag_name"], tag)
assert not release["draft"] and not release["prerelease"], "latest is a draft or prerelease"
pkgs = [a for a in release["assets"] if a["name"] == "Obadh.pkg"]
assert len(pkgs) == 1, "%d Obadh.pkg assets" % len(pkgs)
url = "https://github.com/%s/releases/download/%s/Obadh.pkg" % (repo, tag)
assert pkgs[0]["browser_download_url"] == url, pkgs[0]["browser_download_url"]
assert pkgs[0].get("digest") in (None, "sha256:" + sha), "digest %s" % pkgs[0].get("digest")
' "$TAG" "$REPO" "$PKG_SHA" || fail "the published release is not what Obadh Updater expects"
echo "    Obadh.pkg is offered as $TAG, digest matches"

echo
echo "Published Obadh $VERSION."
echo "  $LATEST_URL"
