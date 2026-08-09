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

The bundle registers as one Bangla input source, declared by `TISIntendedLanguage`
and `tsInputMethodCharacterRepertoireKey`, with a 16 pt square template menu-bar
icon from `tsInputMethodIconFileKey`. It runs outside the App Sandbox, which is
required for Text Input Services to register it as an input source.

## Project layout

```
rust/ObadhBridge/     staticlib shim that pins the engine's C ABI symbols
Sources/InputMethod/  IMKServer bootstrap, ObadhInputController, Info.plist
Sources/Engine/       engine bridge shared with obadh-ios (ObadhBridgeClient, AutoInsertGate)
Resources/            app icon, branding, and the menu-bar icon
scripts/              build, install, and packaging
Config/               signing configuration and entitlements
```
