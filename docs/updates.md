# Updates

Obadh for Mac updates itself from GitHub Releases. There is no server of our own:
a release is a GitHub Release on `unmukto-org/obadh-macos`, and Obadh Updater reads
it from GitHub's public API.

## What the user sees

Once a day, while Obadh is in use, it checks for a newer release. When there is one:

- a notification, "Obadh 1.2 is available", the first time that release is found;
- an item in Obadh's menu in the menu bar, "Update Obadh to 1.2…", for as long as
  it is waiting;
- in Settings, under Updates, "Update to 1.2…" in place of "Check Now".

Any of the three opens Obadh Updater's window, which shows the release notes.
Update Now downloads the release, checks it, and asks for the Mac's password; the
input method is replaced, and typing carries on. Settings can turn automatic checks
off; Check Now works either way.

## Parts

| Part | Where | Network | Root |
|---|---|---|---|
| Input method | `/Library/Input Methods/Obadh.app` | never | never |
| Obadh Updater | `Obadh.app/Contents/Helpers/ObadhUpdater.app` | the only part that does | only its install step |
| Installer | `Install Obadh.app`, on the disk image | never | its install step |

The input method decides when a check is due, starts the updater with
`--scheduled`, and reads back what it found. It never opens a connection.
`scripts/package.sh` enforces this on every release build: the input method's and
the installer's binaries must not link any network symbol, and the updater's must,
so a check that stops finding them fails instead of passing.

The updater is a separate process for that reason. The process that sees every
keystroke never talks to the network, and the one that talks to the network never
sees a keystroke.

Code is split by who may run it:

- `Sources/Shared/`: release identity, versions, the shared update state. Linked by
  all three.
- `Sources/Distribution/`: the brand views and the administrator prompt. The
  installer and the updater only.
- `Sources/Updater/`: everything else. The updater only. The input method's target
  excludes it.

## Trust

The feed is never trusted with anything that matters. It decides what to offer;
what gets installed is decided by the package itself, against Apple's signature
chain. A package is installed only if all of these hold
(`PackageVerifier`):

1. It is a regular file of at most 64 MiB.
2. `pkgutil --check-signature` reports it signed for distribution by a
   `Developer ID Installer: … (YRBZTPZS42)` certificate, chaining through Developer
   ID Certification Authority to Apple Root CA, and notarized by Apple.
3. `spctl --assess --type install` accepts it as `Notarized Developer ID`, with the
   same signer as its origin. This is Gatekeeper's own judgement, made
   independently of step 2.
4. Its `PackageInfo`, which the signature covers, names our package identifier,
   `/Library/Input Methods` as the install location, a root install that cannot be
   relocated, and exactly one input method bundle, `./Obadh.app` with our bundle
   identifier. The package's version and the bundle's version both equal the
   release's.
5. That version is strictly newer than the one installed, so an old signed release
   served in place of a new one cannot roll anyone back.

Every check fails closed: output that cannot be read, a tool that does not answer
in time, or a missing field rejects the package. Apple's tools are run by absolute
path, with a fixed environment and no standard input.

The updater runs the checks twice. The first run is in the user's process, before
the password is asked for, so a bad download never gets as far as the prompt. The
second is the one that counts, run as root.

### The root step

`ObadhUpdater --install-package <package> <version>`, started through the
administrator prompt by the updater's fixed installed path
(`RootInstall`). It:

1. runs only as root, and only as
   `/Library/Input Methods/Obadh.app/Contents/Helpers/ObadhUpdater.app/Contents/MacOS/ObadhUpdater`,
   with every directory from there up to `/` owned by root, writable by no one
   else, and not a symbolic link;
2. creates a work directory inside root's own temporary directory, found with
   `confstr` (not `TMPDIR`, which the prompt can inherit from the user) and used
   only if its real path is root's alone;
3. copies the downloaded package into it through one descriptor opened without
   following links, checking the size on that descriptor, so the user's side can
   no longer change what is installed;
4. verifies that copy completely, against the version installed at that moment;
5. hands the same copy to `/usr/sbin/installer -pkg … -target /`;
6. checks the result: the installed version is the release's, and the installed
   bundle and all nested code satisfy
   `anchor apple generic and identifier "org.unmukto.inputmethod.obadh" and certificate leaf[subject.OU] = "YRBZTPZS42" and certificate 1[field.1.2.840.113635.100.6.2.6] exists and certificate leaf[field.1.2.840.113635.100.6.1.13] exists and notarized`.

Each outcome has its own exit status (`RootInstall.Outcome`) and one line on
standard error, which the prompt hands back to the window.

### The network

One request a day to
`https://api.github.com/repos/unmukto-org/obadh-macos/releases/latest`, which is the
newest release that is neither a draft nor a prerelease. It sends no cookies, no
credentials and nothing about the Mac: the session is ephemeral, and the
User-Agent is `Obadh-Updater`, with no version or system details. Release assets
redirect to `release-assets.githubusercontent.com`; a download follows redirects
only over HTTPS to `github.com` or a `*.githubusercontent.com` host.

The answer is checked field by field (`ReleaseFeed.decode`). The tag must be a
version (`v1.2`). Exactly one asset must be named `Obadh.pkg`, and it must be at
exactly `https://github.com/unmukto-org/obadh-macos/releases/download/<tag>/Obadh.pkg`,
uploaded, and of a sane size. When GitHub reports a SHA-256 digest, the download
must match it. Size and digest are integrity checks, not trust; trust is the
signature.

### What this protects against

| Threat | Why it fails |
|---|---|
| Someone on the network | TLS to GitHub, and then the package must be notarized and signed by this team regardless. |
| A compromised GitHub account or repository | It can publish anything, but not a package signed by this team's Developer ID Installer key and notarized. |
| A signed old release served as the latest | Not newer than what is installed: refused. |
| Malware running as the user, swapping the download | Root copies it into a directory only root can enter, then verifies and installs that copy. |
| Malware running as the user, editing the updater | It lives in `/Library/Input Methods`, which only root can change, and the root step refuses to run from anywhere else. |
| Malware running as the user, editing the update state | It can only change what is offered. Installing still requires everything above, and the user's password. |
| A theft of the Developer ID private key | Not defended against here. The key exists only on the release Mac. |

## Testing a release before it is published

Publishing to the real repository would offer the release to everyone, so a
release is tested from a local feed instead. Only an administrator can point the
updater at one: it reads the override only from a root-owned file whose every
parent directory is root's too.

    sudo defaults write /Library/Preferences/org.unmukto.inputmethod.obadh.updater FeedBaseURL http://127.0.0.1:8765
    sudo chown root:wheel /Library/Preferences/org.unmukto.inputmethod.obadh.updater.plist
    sudo chmod 644 /Library/Preferences/org.unmukto.inputmethod.obadh.updater.plist

The server must lay out paths as GitHub does: `releases/latest` returns the API's
JSON, with `html_url` and the package's `browser_download_url` under the same base,
and `releases/download/<tag>/Obadh.pkg` serves the package. The base must be HTTPS,
or plain HTTP to `127.0.0.1` or `localhost`. Nothing else changes: the package
must still be notarized, signed by this team and newer than what is installed.

Remove the override afterwards:

    sudo rm /Library/Preferences/org.unmukto.inputmethod.obadh.updater.plist

A release is not done until an update to it has been installed from such a feed,
by a notarized build of the release before it.

## When it fails

Every failure ends on a screen with Try Again and Download from GitHub, which opens
the release page: the manual way to update works whatever went wrong. Dismissing
the password prompt goes back to the release, not to an error.

A version installed before 1.1 has no updater, so those users update once by hand,
by downloading the disk image and running Install Obadh. The installer replaces any
earlier version, including 1.0, which was installed by copying files rather than
from a package.

Diagnostics: `log stream --predicate 'subsystem == "org.unmukto.obadh"'`, and the
detail line on the failure screen.
