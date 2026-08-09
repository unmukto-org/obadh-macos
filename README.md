# Obadh for macOS

Obadh is a macOS input method for typing Bangla in Roman letters. It runs as a
system input source through InputMethodKit, so it works in any application that
accepts text.

The transliteration is done by [obadh_engine](https://github.com/nsssayom/obadh_engine),
a Rust engine, through its C ABI. The layer that talks to the engine is shared with
[obadh-ios](https://github.com/nsssayom/obadh-ios): both use the same `ObadhBridgeClient`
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

A macOS input method sits in a system input-methods directory, and macOS registers
it during the login scan.

```bash
sudo chmod -R 777 "/Library/Input Methods"   # once, so later installs need no sudo
./scripts/install-local.sh                    # build, install to /Library/Input Methods, reload
```

The first install is picked up at the next login, so log out and back in once.
After that, `install-local.sh` reloads the running method in place, and code or icon
changes apply without another logout. Add the source in System Settings > Keyboard >
Input Sources, with +, under Bangla: বাংলা (অবাধ).

Local development uses a dev-signed build. For distribution to other machines,
`scripts/notarize-app.sh` and `scripts/package.sh` produce the Developer-ID signed,
notarized package.

## How it works

`ObadhInputController` holds the Roman text as it is typed and shows the Bangla
transliteration as marked (underlined) text, committing it on space or return. The
whole active token is passed to the engine, so the full input scheme applies,
including digits and the symbol keys documented in
[obadh_engine](https://github.com/nsssayom/obadh_engine).

A candidate bar follows the caret when the engine has alternatives to offer for the
word being typed. The deterministic transliteration is always the first candidate
and starts selected, so typing that ignores the bar commits what the engine
produces and nothing else. The arrow keys, Tab, and Control-N or Control-P move
through the candidates, Return or space commits the selected one, and Escape
dismisses the bar. Number keys do not select candidates, because digits are part of
the input scheme: `sonkha1` transliterates to সনখা১. Dragging the bar by the grip on
its left holds it where it is dropped until the word is committed.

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

## Project layout

```
rust/ObadhBridge/     staticlib shim that pins the engine's C ABI symbols
Sources/InputMethod/  IMKServer bootstrap, ObadhInputController, composition state
Sources/CandidateWindow/  candidate bar panel, placement, and selection
Sources/Settings/     the menu-bar settings pane and the preferences it reads
Sources/Engine/       engine bridge shared with obadh-ios (ObadhBridgeClient, AutoInsertGate)
Resources/            app icon, branding, menu-bar icon, and the autocorrect lexicon
Tests/ObadhTests/     placement, composition, and bundled-artifact tests
docs/                 vocabulary mapping across the engine, obadh-ios, and this app
scripts/              build, install, and packaging
Config/               signing configuration and entitlements
```

Run the tests with `xcodebuild -scheme Obadh test`.
