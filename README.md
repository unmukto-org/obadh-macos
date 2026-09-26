# Obadh for macOS

Obadh is a macOS input method for typing Bangla in Roman letters. It runs as a
system input source through InputMethodKit, so it works in any application that
accepts text.

The transliteration is done by [obadh_engine](https://github.com/unmukto-org/obadh_engine),
a Rust engine, through its C ABI. The layer that talks to the engine is shared with
[obadh-ios](https://github.com/unmukto-org/obadh-ios): both use the same `ObadhBridgeClient`
and auto-insert logic, so the two apps behave the same way against the engine.

## Requirements

- macOS 15 or later
- Xcode, full install (`xcodebuild -create-xcframework` needs it)
- XcodeGen (`brew install xcodegen`)
- Rust, via rustup (the build script adds the `aarch64-apple-darwin` and `x86_64-apple-darwin` targets)

## Build

```bash
brew install xcodegen
./scripts/bootstrap.sh
open Obadh.xcodeproj
```

`bootstrap.sh` compiles the engine's C ABI into a universal
`Frameworks/ObadhBridge.xcframework`, vendors its header from the resolved crate,
and runs `xcodegen generate`. For signing, copy
`Config/Signing.local.xcconfig.example` to `Config/Signing.local.xcconfig` and set
`DEVELOPMENT_TEAM`.

## Install for development

A macOS input method lives in a system input-methods directory.

```bash
./scripts/install-local.sh    # build, install to /Library/Input Methods, reload (asks for sudo)
```

Or build the disk image with `./scripts/package.sh --local` and run the installer
on it, which is what a user does.

`install-local.sh` updates the bundle in place and calls `Obadh --register`, which
registers the input source through `TISRegisterInputSource` so it is usable
immediately rather than at the next login scan. Add the source in System Settings >
Keyboard > Input Sources, with +, under Bangla: বাংলা (অবাধ).

Do not delete and recopy the installed bundle, and do not launch it with `open`.
The first eventually makes Text Input Services drop the input source; the second
takes the input method connection name from the copy the system owns. Either way
every keystroke is swallowed until it is repaired.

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
unless a correction is promoted (below). The arrow keys, Tab, and Control-N or Control-P move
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
application being typed into. Its candidates come from the autocorrect lexicon in
`Resources/ObadhModels`, read on a background queue so the FST search stays off the
keystroke path.

## Settings

The input source's menu in the menu bar has one item, Settings, which opens a pane
for turning the bar on and off and for how many suggestions it shows. Settings are
stored in `UserDefaults` and read on the next keystroke.

Autocorrect covers typo correction only. The English words offered as their Bangla
spelling come with the bar itself.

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
`Install Obadh.app`. The installer carries the input method, `Obadh.app`, in
`Contents/Helpers`. The input method, the installer and the disk image are each
Developer ID signed, notarized and stapled. There is no installer package. `scripts/publish.sh` attaches it to a
GitHub Release. [docs/releasing.md](docs/releasing.md)
has the one-time setup and the steps for each release.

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

The privileged part is one shell script behind the standard admin prompt. It keeps
`/Library/Input Methods` owned by root and not writable by anyone else, refuses a
symbolic link, checks the carried input method's signature against the team and
bundle ID before touching anything, and updates an existing install in place,
syncing files into the existing bundle directory rather than deleting it: deleting
and recreating the registered bundle made Text Input Services drop the source. The
installed copy is made root's, loses the quarantine mark the download put on it,
and has its signature verified again.

The script also registers the input method as root, in the logged-in user's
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

Distribution needs a Developer ID Application certificate and a notarytool
credential. A Developer ID Installer certificate is not needed, since nothing here
is a `.pkg`.

## Project layout

```
rust/ObadhBridge/     staticlib shim that pins the engine's C ABI symbols
Sources/InputMethod/  IMKServer bootstrap, ObadhInputController, composition state
Sources/CandidateWindow/  candidate bar panel, placement, and selection
Sources/Settings/     the menu-bar settings pane and the preferences it reads
Sources/Installer/    the installer app: first-run setup and the privileged copy
Sources/Shared/       input-source registration, used by both apps
Sources/Engine/       engine bridge shared with obadh-ios (ObadhBridgeClient, AutoInsertGate)
Resources/            app icon, branding, menu-bar icon, and the autocorrect lexicon
Tests/ObadhTests/     placement, composition, and bundled-artifact tests
docs/                 vocabulary mapping, and how to release
scripts/              build, install, packaging, and publishing
Config/               signing configuration and entitlements
```

Run the tests with `xcodebuild -scheme Obadh test`.
