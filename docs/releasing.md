# Releasing

A release is one file, `Obadh.dmg`, attached to a GitHub Release on
unmukto-org/obadh-macos. The disk image holds `Obadh.app`, which installs itself
when opened. Both the app and the disk image are signed with a Developer ID
Application certificate, notarized by Apple, and stapled, so they open on any Mac
without a Gatekeeper warning, online or not.

The file name never changes, so this link always serves the newest release and is
the one the website uses:

    https://github.com/unmukto-org/obadh-macos/releases/latest/download/Obadh.dmg

The same file is also installable with Homebrew, from the cask in
unmukto-org/homebrew-tap:

    brew install --cask unmukto-org/tap/obadh

Steps 1 to 3 are done once. Step 4 is every release.

## 1. The Developer ID Application certificate

Only the account holder can create this certificate.

1. Open Xcode.
2. In the menu bar, choose Xcode > Settings…, then click the Accounts tab.
3. Select your Apple ID in the list on the left. If it is not there, click + at the
   bottom left, choose Apple ID, and sign in.
4. On the right, select the team Nazmus Shakib Sayom, then click Manage
   Certificates….
5. Click + at the bottom left of the sheet and choose Developer ID Application.
6. Wait for it to appear in the list, then click Done.

Check it from Terminal:

    security find-identity -v -p codesigning

One line should read `Developer ID Application: Nazmus Shakib Sayom (YRBZTPZS42)`.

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

## 3. The Homebrew tap

Homebrew finds `unmukto-org/tap` in a public repository named `homebrew-tap`.

1. Go to https://github.com/organizations/unmukto-org/repositories/new.
2. Repository name: `homebrew-tap`. Visibility: Public.
3. Leave every "Initialize this repository" option off, and click Create
   repository.

`scripts/publish.sh` adds `Casks/obadh.rb` to it on the first release.

## 4. Each release

1. Set `MARKETING_VERSION` in `project.yml` to the new version, and raise
   `CURRENT_PROJECT_VERSION` in `Config/Signing.xcconfig` by one.
2. Run `xcodegen generate` and the tests, then commit and push to `main`.
3. Build:

       ./scripts/package.sh

   This builds, signs, notarizes and staples the app, then the disk image, and
   stops with Apple's log if either is rejected. Notarization usually takes one to
   five minutes per file. The result is `dist/Obadh.dmg`.
4. Try it on this Mac: open `dist/Obadh.dmg`, open Obadh, go through setup, and
   type something.
5. Publish:

       ./scripts/publish.sh

   It checks the disk image is notarized and built from the pushed `main`, then
   asks before each public step: the tag and GitHub Release, then the cask. Pass a
   Markdown file as its argument to use it as the release notes.

## Testing without notarizing

    ./scripts/package.sh --local

Builds the same app and disk image under the hardened runtime, signed with the
development certificate and not notarized. It opens on this Mac only. `publish.sh`
refuses it.
