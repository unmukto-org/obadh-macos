# Releasing

A release is two files attached to a GitHub Release on unmukto-org/obadh-macos.
`Obadh.dmg` is what people download: it holds the installer, Install Obadh, which
installs the input method when opened. `Obadh.pkg` is what Obadh Updater installs
on Macs that already have Obadh: the same signed package the installer carries.
Everything is signed with Developer ID certificates, and the input method, the
package, the installer and the disk image are each notarized by Apple and stapled,
so Gatekeeper accepts them on any Mac, online or not. macOS still asks once whether
to open an app downloaded from the internet; that is its normal confirmation, not a
warning.

The file name never changes, so this link always serves the newest release and is
the one the website uses:

    https://github.com/unmukto-org/obadh-macos/releases/latest/download/Obadh.dmg

Packaging also needs `python3`, for dmgbuild, which `package.sh` installs into
`build/` on first use.

Steps 1 and 2 are done once. Step 3 is every release.

## 1. The Developer ID certificates

Only the account holder can create this certificate.

1. Open Xcode.
2. In the menu bar, choose Xcode > Settings…, then click the Accounts tab.
3. Select your Apple ID in the list on the left. If it is not there, click + at the
   bottom left, choose Apple ID, and sign in.
4. On the right, select the team Nazmus Shakib Sayom, then click Manage
   Certificates….
5. Click + at the bottom left of the sheet and choose Developer ID Application.
   Then click + again and choose Developer ID Installer, which signs the package.
6. Wait for both to appear in the list, then click Done.

Check it from Terminal:

    security find-identity -v -p codesigning

One line should read `Developer ID Application: Nazmus Shakib Sayom (YRBZTPZS42)`;
`security find-identity -v` also lists `Developer ID Installer: Nazmus Shakib Sayom (YRBZTPZS42)`.

Back it up. The private key exists only on this Mac, and Apple allows a small number
of Developer ID certificates per account. In Keychain Access, open the login
keychain, select My Certificates, right-click the Developer ID Application
certificate, choose Export…, save it as a `.p12` file with a password, and keep it
somewhere safe.

## 2. The notarization credential

Notarization signs in to Apple with your Apple ID and an app-specific password, not
your real password.

1. Go to https://account.apple.com and sign in.
2. Open Sign-In and Security, then App-Specific Passwords.
3. Click + (Generate an app-specific password), name it `obadh-notary`, and click
   Create. Copy the password it shows; it is not shown again.
4. In Terminal, run, with your Apple ID email in place of `APPLE_ID`:

       xcrun notarytool store-credentials obadh-notary --apple-id APPLE_ID --team-id YRBZTPZS42

5. Paste the app-specific password when it asks. It is checked with Apple, then
   saved to the login keychain under the name `obadh-notary`.

Check it:

    xcrun notarytool history --keychain-profile obadh-notary

An empty history with no error means it works.

## 3. Each release

1. Set `MARKETING_VERSION` in `project.yml` to the new version, and raise
   `CURRENT_PROJECT_VERSION` in `Config/Signing.xcconfig` by one.
2. Run `xcodegen generate` and the tests, then commit and push to `main`.
3. Build:

       ./scripts/package.sh

   This builds, signs, notarizes and staples the input method with Obadh Updater
   inside it, then the package, the installer and the disk image, and stops with
   Apple's log if any is rejected. Notarization usually takes one to five minutes
   per file, four files in all. It also stops if the input method or the installer
   links any network symbol: only Obadh Updater may use the network. And it stops
   unless the input method, and only the input method, carries the microphone
   entitlement, and the speech model in the built bundle matches its manifest. The
   results are `dist/Obadh.dmg` and `dist/Obadh.pkg`.

   The speech runtime, `Frameworks/SherpaOnnxC.xcframework`, is not in the
   repository. `./scripts/bootstrap.sh` builds it (or
   `./scripts/build-sherpa-onnx.sh` alone); a checkout that has never run it cannot
   build. Nor are the speech model's files: `./scripts/fetch-voice-model.sh`
   (run by bootstrap) downloads them from the pinned release of
   https://github.com/unmukto-org/obadh-speech and refuses any file whose SHA-256
   differs from `manifest.json`. The engine's model files are fetched the same
   way by `./scripts/fetch-models.sh` (run by bootstrap and by every build), from
   the Hugging Face commits `models.lock` pins, and the package stops unless the
   built input method holds exactly those files.
4. Try it on this Mac: open `dist/Obadh.dmg`, double-click Install Obadh, go
   through setup, and type something. For a release that touches voice typing, go
   through [the checks on an installed build](voice-typing.md#checks-on-an-installed-build).
5. Rehearse the update to it, as [below](#rehearsing-the-update-before-publishing):
   with the previous release installed, serve this one from a local feed and
   install it through Obadh Updater. A release whose update has not been installed
   this way is not ready: an updater that cannot install it strands everyone on
   the version before.
6. Publish:

       ./scripts/publish.sh

   It checks the disk image and the package are notarized and built from the pushed
   `main`, then asks before publishing the tag and GitHub Release. Afterwards it
   reads the release back from GitHub's API exactly as Obadh Updater will, and fails
   unless it offers this version's package with the right digest. Pass a Markdown
   file as its argument to use it as the release notes; Obadh Updater shows them.
   Each version's notes are kept in `docs/release-notes/`, for example
   `./scripts/publish.sh docs/release-notes/1.2.md`.

## Rehearsing the update before publishing

The update that matters is the one the installed release performs, with the
updater it shipped with. That code cannot be changed any more, so the rehearsal
has to go through it, unmodified.

What the updater in 1.1 allows (read from the `v1.1` tag, which is the commit the
published release was built from; the updater behaves the same today):

- It asks `https://api.github.com/repos/unmukto-org/obadh-macos/releases/latest`
  and nothing else, unless a root-owned
  `/Library/Preferences/org.unmukto.inputmethod.obadh.updater.plist` gives a
  `FeedBaseURL` (`FeedSource.overrideSource`). The file and every directory above
  it must be root's. The base must be HTTPS, or plain HTTP to `127.0.0.1` or
  `localhost`. So 1.1 can be pointed at a local feed, by an administrator, with no
  special build.
- The override changes where it looks and nothing about what it accepts. The
  package must be signed by this team's Developer ID Installer certificate,
  notarized, accepted by Gatekeeper, carry the input method at exactly the
  release's version, and be newer than what is installed. A `--local` package is
  refused. There is no debug switch, in 1.1 or now, that relaxes this, and none
  should be added: the checks are the thing being rehearsed.
- 1.1's and 1.2's updaters refuse a package over 64 MiB (67,108,864 bytes), in
  the feed, after the download and again as root. 1.1's package was 6 MB, 1.2's
  about 46 MB with the speech model, and engine 1.0's models bring it to about
  60 MB, which fits only with the newer payload compression (`pkgbuild
  --compression latest`, for the input method's minimum macOS).
  `scripts/package.sh` fails a package over 60 MiB, short of the wall, so a
  growing package is heard about before an update can no longer reach anyone.
  The updater from engine 1.0's release allows 128 MiB; raising the limit in a
  release helps only the releases it installs.
- A download may take 15 minutes, Gatekeeper's assessment 120 s, expanding the
  package 120 s, and `installer` 15 minutes. All were set for a 6 MB package. The
  rehearsal is where a 46 MB one meets them.
- It stops the input method through the package's preinstall script (SIGTERM,
  ten seconds), then starts the new one itself. From 1.2 the new one has the
  microphone entitlement and the speech model inside it.

So the rehearsal needs the real, notarized 1.2 package. Notarizing is not
publishing: `./scripts/package.sh` sends the files to Apple and writes them to
`dist/`; nothing reaches GitHub until `./scripts/publish.sh` is confirmed.

Use a second user account or a VM if the update will be installed more than once
(see [updates.md](updates.md): an input method stopped too often is barred).

1. Have the published previous release installed: download `Obadh.dmg` from the
   release page, run Install Obadh, type with it, and leave voice typing alone.
   `defaults read "/Library/Input Methods/Obadh.app/Contents/Info"
   CFBundleShortVersionString` prints the old version.
2. Build the new release with `./scripts/package.sh` (not `--local`).
3. Serve it:

       ./scripts/serve-test-feed.py --notes docs/release-notes/1.2.md

   It answers `releases/latest` and the package, on `127.0.0.1:8765` only, in the
   shape GitHub's API has (`theRehearsalFeedIsAReleaseTheUpdaterAccepts` holds it
   to what the updater decodes). Leave it running in that Terminal window.
4. Point the installed updater at it:

       sudo defaults write /Library/Preferences/org.unmukto.inputmethod.obadh.updater FeedBaseURL http://127.0.0.1:8765
       sudo chown root:wheel /Library/Preferences/org.unmukto.inputmethod.obadh.updater.plist
       sudo chmod 644 /Library/Preferences/org.unmukto.inputmethod.obadh.updater.plist

5. In another Terminal window, watch:
   `log stream --predicate 'subsystem == "org.unmukto.obadh"'`.
6. From Obadh's menu choose Settings…, then Check Now. Obadh Updater offers the
   new version with its notes. Update, and give the password.
7. Check:
   - The updater reports the new version installed. The `defaults read` from step
     1 prints it.
   - Typing works in the app that was in front and in one that was in the
     background, without logging out.
   - About a second after clicking into a text field, with nothing being typed,
     the voice typing card appears at the top right, once. Typing continues under
     it. See How It Works opens the tutorial; the switch and Change Shortcut…
     work.
   - ⌃⌥V asks for the microphone, naming বাংলা (অবাধ), and after Allow, dictates.
   - Quit the input method once (`killall Obadh`) and click into a field: the
     card does not come back.
   - Settings > Check Now says Obadh is up to date.
8. Remove the override and stop the server (Control-C):

       sudo rm /Library/Preferences/org.unmukto.inputmethod.obadh.updater.plist

What this cannot cover is GitHub itself: the redirect to its asset storage, its
digest, and the real size over a real connection. So, right after publishing:

1. `publish.sh` has already read the release back from the API and checked the
   package's URL and digest. If it failed there, delete the release before
   anything else; no updater has installed it yet unless someone pressed Check Now
   in those minutes.
2. On a Mac (or account) still on the previous release, with no override file:
   Settings > Check Now, update, and repeat the checks in step 7.
3. Background checks run once a day per Mac, so most people are offered the
   release over the following day. That is the window in which a release that
   cannot be installed is cheapest to withdraw.

## Testing without notarizing

    ./scripts/package.sh --local

Builds the same app and disk image under the hardened runtime, signed with the
development certificate and not notarized. It opens on this Mac only. `publish.sh`
refuses it.
