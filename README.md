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
sudo chmod -R 777 "/Library/Input Methods"   # once, so later installs need no sudo
./scripts/install-local.sh                    # build, install to /Library/Input Methods, reload
```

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
word being typed. The deterministic transliteration is always the first candidate
and starts selected, so typing that ignores the bar commits what the engine
produces and nothing else. The arrow keys, Tab, and Control-N or Control-P move
through the candidates, Return or space commits the selected one, and Escape
dismisses the bar. Number keys do not select candidates, because digits are part of
the input scheme: `sonkha1` transliterates to সনখা১. Dragging the bar by the grip on
its left holds it where it is dropped until the word is committed.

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

`scripts/package.sh` builds `dist/Obadh.dmg`: a Developer ID signed, notarized and
stapled `Obadh.app` that installs itself, in a disk image that is signed, notarized
and stapled too. There is no installer package. `scripts/publish.sh` attaches it to a
GitHub Release and updates the Homebrew cask. [docs/releasing.md](docs/releasing.md)
has the one-time setup and the steps for each release.

Opened from anywhere outside an Input Methods directory, the app shows first-run
setup, copies itself to `/Library/Input Methods` behind the standard admin prompt,
and registers, enables and selects the input source. The copy inside an Input
Methods directory is the input method itself. The bundle's own path decides which
role a launch takes, so a stray double-click cannot take the connection name from
the running input method.

Enabling an input source makes macOS ask the user to allow it. That answer arrives
whenever the user gives it, and a process's view of the input source list is cached,
so setup asks a freshly launched copy of itself (`Obadh --select`) whether the
source is enabled yet. Polling in-process reports the old answer forever.

Installed with Homebrew, the app goes to `~/Library/Input Methods` instead, and the
cask registers it; the input source is then added in Keyboard settings.

Distribution needs a Developer ID Application certificate and a notarytool
credential. A Developer ID Installer certificate is not needed, since nothing here
is a `.pkg`.

## Project layout

```
rust/ObadhBridge/     staticlib shim that pins the engine's C ABI symbols
Sources/InputMethod/  IMKServer bootstrap, ObadhInputController, composition state
Sources/CandidateWindow/  candidate bar panel, placement, and selection
Sources/Settings/     the menu-bar settings pane and the preferences it reads
Sources/Onboarding/   first-run setup, self-install, and input-source registration
Sources/Engine/       engine bridge shared with obadh-ios (ObadhBridgeClient, AutoInsertGate)
Resources/            app icon, branding, menu-bar icon, and the autocorrect lexicon
Tests/ObadhTests/     placement, composition, and bundled-artifact tests
docs/                 vocabulary mapping, and how to release
packaging/homebrew/   the Homebrew cask, filled in by scripts/publish.sh
scripts/              build, install, packaging, and publishing
Config/               signing configuration and entitlements
```

Run the tests with `xcodebuild -scheme Obadh test`.
