# Obadh for macOS

Obadh is a macOS input method for typing Bangla in Roman letters. It runs as a
system input source through InputMethodKit, so it works in any application that
accepts text.

The transliteration is done by [obadh_engine](https://github.com/unmukto-org/obadh_engine),
a Rust engine, through its C ABI. The layer that talks to the engine follows
[obadh-ios](https://github.com/unmukto-org/obadh-ios): both decode the engine's
records the same way and share the auto-insert gate, so the two apps behave the
same way against the engine.

## Requirements

- macOS 15 or later
- Xcode, full install (`xcodebuild -create-xcframework` needs it)
- XcodeGen (`brew install xcodegen`)
- CMake (`brew install cmake`), to build the speech runtime
- Rust, via rustup (the build script adds the `aarch64-apple-darwin` and `x86_64-apple-darwin` targets)

## Build

```bash
brew install xcodegen
./scripts/bootstrap.sh
open Obadh.xcodeproj
```

`bootstrap.sh` compiles the engine's C ABI into a universal
`Frameworks/ObadhBridge.xcframework`, vendors its header from the resolved crate,
builds sherpa-onnx from source into `Frameworks/SherpaOnnxC.xcframework` for voice
typing (a few minutes the first time), downloads the engine's model files from
Hugging Face at the commits and SHA-256 sums in `models.lock` (the engine's own,
vendored by the same script) and the speech model (28.6 MB) from
[obadh-speech](https://github.com/unmukto-org/obadh-speech), checking each against
its pin, and runs `xcodegen generate`. No model file is kept in git. Every build
runs `scripts/fetch-models.sh` too, which makes no request once the files are
there. For signing, copy
`Config/Signing.local.xcconfig.example` to `Config/Signing.local.xcconfig` and set
`DEVELOPMENT_TEAM`.

## Install for development

A macOS input method lives in a system input-methods directory.

```bash
./scripts/install-local.sh    # build, package, install with installer(8) (asks for sudo)
```

Or build the disk image with `./scripts/package.sh --local` and run the installer
on it, which is what a user does.

`install-local.sh` builds a local, unsigned installer package and installs it with
`installer(8)`, as a release installs. The package's postinstall script registers
the input source through `TISRegisterInputSource`, as root, so it is usable
immediately rather than at the next login scan. Add the source in System Settings >
Keyboard > Input Sources, with +, under Bangla: বাংলা (অবাধ).

Do not copy files into the installed bundle, delete and recopy it, or start a second
copy while one is running. macOS refuses the first once a package has installed
it; the second eventually makes Text Input Services drop the input source; the
third takes the input method connection name from the copy the system owns. And do
not kill the input method repeatedly: macOS treats a signal death as a crash, and
after a few within a minute or two it bars the input method from every app already
running, which then types Latin until each is quit.

Local development uses a dev-signed build under the hardened runtime, the same
restrictions a released copy runs under. See Distribution below for releases.

## How it works

`ObadhInputController` holds the Roman text as it is typed and shows the Bangla
transliteration as marked (underlined) text, committing it on space or return. The
whole active token is passed to the engine, so the full input scheme applies,
including digits and the symbol keys documented in
[obadh_engine](https://github.com/unmukto-org/obadh_engine).

A candidate bar follows the caret when the engine has alternatives to offer for the
word being typed. The deterministic transliteration is the first candidate and
starts selected, so typing that ignores the bar commits what the engine produces,
unless a correction is promoted (below). The candidates after it are in the
engine's ranked order, which reads the text before the word: the input method asks
the application for it when a word begins, and ranks without it when the
application gives none. The arrow keys, Tab, and Control-N or Control-P move
through the candidates, Return or space commits the selected one, and Escape
dismisses the bar. Number keys do not select candidates, because digits are part of
the input scheme: `sonkha1` transliterates to সনখা১. Dragging the bar by the grip on
its left holds it where it is dropped until the word is committed.

An English word typed in Roman is offered as its Bangla spelling first, with the
English itself second: `school` gives স্কুল then school, `computer` gives
কম্পিউটার then computer. Space takes the Bangla and one press of the right arrow
takes the English, so writing an English word needs no switch of input source. It
does not wait on the Autocorrect setting, since an English word spelled in Bangla
is not a correction of a mistake. The
engine's own transliteration stays in the bar behind them, and stays the underlined
inline text. What makes this safe is the engine's provenance rather than edit
distance: the loanword channel matched the Roman word exactly (roman repair cost
0), the word is common, and the transliteration it replaces is not a lexicon word
at all (`school` transliterates to সছঅল). `AutoInsertGate.isTrustedLoanword` is
the rule; the edit-cost ceilings in the same file are for typos, whose costs mean
something.

For a token with no letters in it that the engine changes, the bar offers what was
typed alongside the Bangla: `2011` beside ২০১১, `.` beside ।, `10:30` beside ১০:৩০.
The Bangla is still what space inserts, and one press of the right arrow takes the
other. Fourteen non-letter characters transform (`$` `.` `:` `^` and the digits);
the other 28 pass through unchanged and get no bar, since there is nothing to
choose between.

The bar is an `NSPanel` that never becomes key, so keystrokes keep reaching the
application being typed into. Its candidates come from the engine's ranking
(`obadh_session_rank`) over the model files in `Resources/ObadhModels/engine`: the
lexicon, the loanwords, the transliteration model, the ranker and obadh-lm, which
the ranker reads. The ranking runs on a background queue, so it stays off the
keystroke path; the marked text needs no model at all. A word longer than the
engine's bound on a word's keys (64 characters) keeps its transliteration and gets
no candidates.

## Settings

The input source's menu in the menu bar has one item, Settings, which opens a pane
for turning the bar on and off and for how many suggestions it shows. Settings are
stored in `UserDefaults` and read on the next keystroke.

Autocorrect covers typo correction only, and is on unless turned off (it needs the
bar, which is what shows a correction before space inserts it). The English words
offered as their Bangla spelling come with the bar itself.

When space inserts a word that is not what was typed (a correction or an English
word's Bangla spelling), the word and its space stay underlined until the next key.
A backspace then puts back what was typed and keeps that spelling from autocorrect
from then on; any other key keeps the word. This is held rather than committed
because an input method cannot rewrite text once it is committed: hosts ignore the
replacement range.

## Voice typing

From 1.2 Obadh can type what is spoken, in Bangla, with a speech model that runs
on the Mac. While Obadh is the selected input source, tap ⌃⌥V to start and again
to stop, or hold it while speaking. It can be turned off in Settings, where the
two uses can also be given different keys; the recorder refuses any that macOS, a
text field or an app menu already uses, and a shortcut that something takes later
is paused and reported there, not changed.

Words are inserted as the recognizer settles on them, and the word still forming
is underlined, like a word being typed. An indicator by the caret shows that the
microphone is on.

The microphone opens only for a dictation, on a shortcut the user pressed. Audio is
held in memory while it is recognized and then zeroed; it is never saved or sent,
and the input method links no network code. macOS asks for the microphone the
first time a voice shortcut is used, on behalf of the input method.

It works only while Obadh is active because that needs no permission beyond the
microphone and cannot take a shortcut from another app.
[docs/voice-typing.md](docs/voice-typing.md) has that trade, the defaults, the
conflict rules, the model, the measurements, and the checks to run on an installed
build.

The pane says "suggestions" where the code and the engine say "candidates", and
its Autocorrect section covers only part of what the engine calls autocorrect.
Both differences are deliberate. [docs/vocabulary.md](docs/vocabulary.md) is the
mapping, including why "Show suggestions" has nothing to do with the engine's
autosuggest.

The process runs `LSBackgroundOnly`, so its activation policy is `.prohibited` and
it can never be activated. That is what stops the candidate bar taking focus from
the application being typed into, but it also means a window this process opens
never becomes key. `SettingsWindowController` raises the policy to `.accessory`
while the settings window is open and drops it back when the window closes.

The bundle registers as one Bangla input source, declared by `TISIntendedLanguage`
and `tsInputMethodCharacterRepertoireKey`, with a 16 pt square template menu-bar
icon from `tsInputMethodIconFileKey`. It runs outside the App Sandbox, which is
required for Text Input Services to register it as an input source.

## Distribution

`scripts/package.sh` builds `dist/Obadh.dmg`, which holds one app, the installer
`Install Obadh.app`. The installer carries `Obadh.pkg`, a signed installer package
holding the input method, `Obadh.app`, which itself carries Obadh Updater in
`Contents/Helpers`. Everything is Developer ID signed, and the input method, the
package, the installer and the disk image are each notarized and stapled.
`scripts/publish.sh` attaches the disk image and the package to a GitHub Release.
[docs/releasing.md](docs/releasing.md) has the one-time setup and the steps for each
release.

Inside the disk image the installer sits over a background that says
to double-click it, and there is no Applications shortcut to drag it to.
`packaging/dmg-settings.py` is the window layout, written by
[dmgbuild](https://github.com/dmgbuild/dmgbuild) rather than by scripting Finder,
and `scripts/render-dmg-background.swift` draws the background.

The installer (`Sources/Installer`) is an ordinary app named Obadh. They are two
bundles because macOS's Allow prompt reads "Allow <requesting app> to enable
<input source>" and takes both names from `CFBundleName`; as one bundle, the prompt
named বাংলা (অবাধ) twice.

Opened, the installer compares the version it carries with the one in
`/Library/Input Methods` and offers what fits: add Obadh, update it, reinstall it,
install this version over a newer one, turn it on for the current account (which
needs no password), or uninstall it. Uninstalling turns Obadh off for the current
account, switching to another source first, and removes the bundle for everyone.
Settings and learned words stay in each user's preferences, as an app's do.

The privileged part is `/usr/sbin/installer` run on the carried package, behind the
standard admin prompt. The root side copies the package into root's home and
verifies that copy (signed by this team, notarized, our package at exactly the
installer's version) before installing it, under a lock shared with Obadh Updater;
[docs/updates.md](docs/updates.md#the-installers-root-step) has the details. The
package cannot be relocated, so it can only install to `/Library/Input Methods`, and
it replaces the bundle as a whole: macOS refuses to modify an installed app bundle
even for root, which is why copying files into it stopped working. Its preinstall
script stops the running input method; its postinstall script registers it.

The postinstall script registers the input method as root, in the logged-in user's
session. The Allow prompt is drawn by the Keyboard pane of System Settings, which
looks the source up in the system-wide cache,
`/System/Library/Caches/com.apple.IntlDataCache.le.kbdx`, and only a registration
made as root updates it. Registered only as the user, the pane cannot find the
source, logs "Invalid value on inputSourceToBeEnabled", and no prompt appears,
although `TISEnableInputSource` returns success. The request to enable it is then
made as the user.

Questions about the source's state (status, select, disable) run in a fresh copy
of the installer with a helper argument and a timeout, because a process's view of
the input source list is cached: the process that asked first goes on reporting
the old answer forever. After about 15 seconds without an answer, setup offers to
ask again, which covers Don't Allow and a prompt lost behind a window. Every step
is logged: `log stream --predicate 'subsystem == "org.unmukto.obadh"'`.

The input method itself starts, or registers, only as
`/Library/Input Methods/Obadh.app`, so a stray launch, including from inside the
installer, cannot take the input method connection name from the running one.

Distribution needs Developer ID Application and Developer ID Installer
certificates and a notarytool credential.

## Updates

From 1.1, Obadh updates itself from GitHub Releases, with no server of its own.
Obadh Updater, a separate app inside the input method's bundle, checks once a day
while Obadh is in use. It is the only part of Obadh that uses the network: the
input method never opens a connection, with voice typing or without, and `scripts/package.sh` fails a release
whose input method or installer binary links any network symbol. A package is
installed only once it is verified, again as root on a root-owned copy, as
notarized, signed by this team, our package at our install location, and newer
than what is installed. [docs/updates.md](docs/updates.md) has the design, the trust
model, and how to test an update before publishing it.

## Project layout

```
rust/ObadhBridge/     staticlib shim that pins the engine's C ABI symbols
Sources/InputMethod/  IMKServer bootstrap, ObadhInputController, composition state
Sources/CandidateWindow/  candidate bar panel, placement, and selection
Sources/Settings/     the menu-bar settings pane and the preferences it reads
Sources/Installer/    the installer app: first-run setup and the privileged install
Sources/Updater/      Obadh Updater: the only code that uses the network
Sources/Distribution/ brand views and the admin prompt, for the installer and updater
Sources/Shared/       input-source registration, release identity and versions, voice shortcuts
Sources/Engine/       engine bridge (ObadhBridgeClient, EngineRecords, AutoInsertGate), as in obadh-ios
Sources/Voice/        voice typing: shortcuts, the dictation, capture, the indicator
Sources/Voice/Shared/ recognition pipeline and transcript logic shared with obadh-ios
Resources/            app icon, branding, menu-bar icon, the fetched engine and speech models
Tests/ObadhTests/     placement, composition, bundled-artifact and engine typing-case tests
docs/                 vocabulary mapping, voice typing, how updates work, and how to release
scripts/              build, install, packaging, and publishing
Config/               signing configuration and entitlements
```

Run the tests with `xcodebuild -scheme Obadh test`.

## License

Mozilla Public License 2.0 ([LICENSE](LICENSE)). Third-party components keep
their own licenses; see [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
