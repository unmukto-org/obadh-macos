import Foundation
import Testing

/// Conflict detection, against made-up systems. The rule under test: a voice
/// shortcut is usable only if nothing else is known to answer to those keys.
struct VoiceShortcutValidatorTests {
    typealias Conflict = VoiceShortcutConflict

    /// A new account: nothing in the preferences file at all.
    private let stock = SystemShortcuts.parse(symbolicHotKeys: nil)

    private func conflicts(
        _ shortcut: VoiceShortcut,
        _ role: VoiceShortcutRole = .toggle,
        system: SystemShortcuts? = nil
    ) -> [Conflict] {
        VoiceShortcutValidator.conflicts(for: shortcut, role: role, system: system ?? stock)
    }

    private func hotkey(_ enabled: Bool, _ ascii: Int, _ keyCode: Int, _ flags: Int) -> [String: Any] {
        ["enabled": enabled, "value": ["parameters": [ascii, keyCode, flags], "type": "standard"]]
    }

    // MARK: The defaults

    @Test func theDefaultsConflictWithNothingOnAStockMac() {
        let status = VoiceShortcutStatus.evaluate(
            toggle: VoiceSettings.defaultToggleShortcut, hold: VoiceSettings.defaultHoldShortcut, system: stock)
        #expect(status.toggle.conflicts.isEmpty)
        #expect(status.hold.conflicts.isEmpty)
        #expect(!status.hasConflict)
        #expect(status.toggle.usable == VoiceSettings.defaultToggleShortcut)
        #expect(status.hold.usable == VoiceSettings.defaultHoldShortcut)
        // One chord, for both.
        #expect(VoiceSettings.defaultHoldShortcut == VoiceSettings.defaultToggleShortcut)
        #expect(status.combined == VoiceSettings.defaultToggleShortcut)
    }

    /// This Mac's real preferences read without trouble. Reads only. What they
    /// contain is the machine's business, so nothing about the defaults is
    /// asserted here; the stock test above is the gate.
    @Test func readsTheRealSystemShortcuts() {
        let system = SystemShortcuts.current()
        #expect(system.hotkeys.allSatisfy { !$0.name.isEmpty && $0.keyCode != nil })
        #expect(system.appShortcuts.allSatisfy { !$0.name.isEmpty && !$0.modifiers.isEmpty })
        // Reading twice gives the same picture.
        #expect(SystemShortcuts.current() == system)
        let status = VoiceShortcutStatus.evaluate(
            toggle: VoiceSettings.defaultToggleShortcut, hold: VoiceSettings.defaultHoldShortcut, system: system)
        #expect(status.toggle.shortcut == VoiceSettings.defaultToggleShortcut)
    }

    // MARK: Typing keys and menu space

    @Test(arguments: [
        VoiceShortcut.chord(Key.a, []),
        VoiceShortcut.chord(Key.a, [.shift]),
        VoiceShortcut.chord(Key.a, [.option]),
        VoiceShortcut.chord(Key.a, [.option, .shift]),
        VoiceShortcut.chord(Key.space, []),
        VoiceShortcut.chord(Key.space, [.option]),       // non-breaking space
        VoiceShortcut.chord(Key.left, [.option]),        // back a word
        VoiceShortcut.chord(Key.delete, [.option]),      // delete a word
        VoiceShortcut.chord(Key.returnKey, []),
        VoiceShortcut.chord(Key.escape, []),
    ])
    func refusesKeysThatTypeOrEdit(shortcut: VoiceShortcut) {
        #expect(conflicts(shortcut) == [.typingKey])
        #expect(conflicts(shortcut, .hold) == [.typingKey])
    }

    @Test(arguments: [
        (Key.a, VoiceShortcut.Modifiers.command),                 // ⌘A select all
        (8, VoiceShortcut.Modifiers.command),                     // ⌘C
        (9, VoiceShortcut.Modifiers.command),                     // ⌘V
        (7, VoiceShortcut.Modifiers.command),                     // ⌘X
        (6, VoiceShortcut.Modifiers.command),                     // ⌘Z
        (6, [.shift, .command]),                                  // ⇧⌘Z redo
        (1, VoiceShortcut.Modifiers.command),                     // ⌘S
        (12, VoiceShortcut.Modifiers.command),                    // ⌘Q
        (13, VoiceShortcut.Modifiers.command),                    // ⌘W
        (3, VoiceShortcut.Modifiers.command),                     // ⌘F
        (9, [.option, .command]),                                 // ⌥⌘V move
        (53, [.option, .command]),                                // ⌥⌘Esc force quit
    ] as [(UInt16, VoiceShortcut.Modifiers)])
    func refusesTheMenuShortcutSpace(keyCode: UInt16, modifiers: VoiceShortcut.Modifiers) {
        #expect(conflicts(.chord(keyCode, modifiers)).contains(.menuShortcut))
    }

    @Test func refusesTheTextSystemsControlKeys() {
        // ⌃A, ⌃E, ⌃K and friends work in every Cocoa text field.
        for keyCode: UInt16 in [0, 11, 2, 14, 3, 4, 40, 37, 31, 17, 9, 16] {
            let found = conflicts(.chord(keyCode, [.control]))
            #expect(found.count == 1)
            guard case .standardShortcut = found.first else {
                Issue.record("⌃ key \(keyCode) gave \(found)")
                continue
            }
            // With Shift they extend the selection.
            #expect(!conflicts(.chord(keyCode, [.control, .shift])).isEmpty)
        }
    }

    @Test func refusesObadhsOwnSuggestionKeys() {
        #expect(conflicts(.chord(Key.n, [.control])) == [.obadhKey("the next suggestion")])
        #expect(conflicts(.chord(35, [.control])) == [.obadhKey("the previous suggestion")])
    }

    @Test func refusesFixedSystemShortcutsOutsideTheMenuSpace() {
        #expect(conflicts(.chord(Key.space, [.control, .command])) == [.standardShortcut("Emoji & Symbols")])
        #expect(conflicts(.chord(3, [.control, .command])) == [.standardShortcut("full screen")])
        #expect(conflicts(.chord(12, [.control, .command])) == [.standardShortcut("Lock Screen")])
        #expect(conflicts(.chord(9, [.option, .shift, .command])) == [.standardShortcut("Paste and Match Style")])
        #expect(conflicts(.chord(48, [.control])) == [.standardShortcut("the next tab")])
    }

    // MARK: System symbolic hotkeys

    @Test func refusesEnabledSystemShortcutsOfAStockMac() {
        #expect(conflicts(.chord(Key.space, [.control])) == [.systemShortcut("Select the previous input source")])
        #expect(conflicts(.chord(Key.space, [.control, .option])) == [.systemShortcut("Select next source in Input menu")])
        #expect(conflicts(.chord(Key.space, [.command])).contains(.systemShortcut("Show Spotlight search")))
        #expect(conflicts(.chord(126, [.control])) == [.systemShortcut("Mission Control")])
        #expect(conflicts(.chord(123, [.control])) == [.systemShortcut("Move left a space")])
        #expect(conflicts(.chord(120, [.control])) == [.systemShortcut("Move focus to the menu bar")])
        #expect(conflicts(.chord(103, [])) == [.systemShortcut("Show Desktop")])
        #expect(conflicts(.chord(20, [.control, .shift, .command]))
                == [.systemShortcut("Copy picture of screen to the clipboard")])
    }

    /// Shortcuts macOS ships switched off are free until someone switches them on.
    @Test func aShortcutThatIsOffInSystemSettingsIsFree() {
        #expect(conflicts(.chord(28, [.control, .option, .command])).isEmpty)   // Invert colors
        #expect(conflicts(.chord(18, [.control])).isEmpty)                      // Switch to Desktop 1

        let enabled = SystemShortcuts.parse(symbolicHotKeys: ["118": ["enabled": true], "21": ["enabled": 1]])
        #expect(conflicts(.chord(18, [.control]), system: enabled) == [.systemShortcut("Switch to Desktop 1")])
        #expect(conflicts(.chord(28, [.control, .option, .command]), system: enabled)
                == [.systemShortcut("Invert colors")])
    }

    /// A stock shortcut the user turned off is free; one they moved conflicts at
    /// its new keys and no longer at the old ones.
    @Test func followsWhatTheUserChangedInSystemSettings() {
        let changed = SystemShortcuts.parse(symbolicHotKeys: [
            "60": ["enabled": false],
            // "Select next source" moved from ⌃⌥Space to ⌃⌥V: exactly our default.
            "61": hotkey(true, 118, 9, 786_432),
            // Spotlight moved to ⌃⌥⌘Space.
            "64": hotkey(true, 32, 49, 1_835_008),
        ])
        #expect(conflicts(.chord(Key.space, [.control]), system: changed).isEmpty)
        #expect(conflicts(.chord(Key.space, [.control, .option]), system: changed).isEmpty)
        #expect(conflicts(VoiceSettings.defaultToggleShortcut, system: changed)
                == [.systemShortcut("Select next source in Input menu")])
        #expect(conflicts(.chord(Key.space, [.control, .option, .command]), system: changed)
                == [.systemShortcut("Show Spotlight search")])
        #expect(!conflicts(.chord(Key.space, [.command]), system: changed).contains(.systemShortcut("Show Spotlight search")))
    }

    /// The preferences file often records only that a row is on, without its keys
    /// (seen on a real Mac for 79 to 82). The stock keys then still apply.
    @Test func anEntryWithoutKeysKeepsItsStockShortcut() {
        let partial = SystemShortcuts.parse(symbolicHotKeys: ["79": ["enabled": true], "81": ["enabled": 1]])
        #expect(conflicts(.chord(123, [.control]), system: partial) == [.systemShortcut("Move left a space")])
        #expect(conflicts(.chord(124, [.control]), system: partial) == [.systemShortcut("Move right a space")])
    }

    /// Rows this build has no name for still count once they are on and have keys.
    @Test func anUnknownEnabledSystemShortcutStillConflicts() {
        let system = SystemShortcuts.parse(symbolicHotKeys: [
            "999": hotkey(true, 118, 9, 786_432),
            "998": hotkey(false, 100, 2, 786_432),
            "163": hotkey(true, 110, 45, 1_310_720),   // Notification Center on ⌃⌘N
        ])
        #expect(conflicts(VoiceSettings.defaultToggleShortcut, system: system)
                == [.systemShortcut("a macOS keyboard shortcut")])
        #expect(conflicts(.chord(Key.d, [.control, .option]), system: system).isEmpty)
        #expect(conflicts(.chord(Key.n, [.control, .command]), system: system)
                == [.systemShortcut("Show Notification Center")])
    }

    /// The arrow keys carry the Fn and numeric-pad bits in the stored mask.
    @Test func ignoresTheFunctionAndKeypadBitsInStoredMasks() {
        let system = SystemShortcuts.parse(symbolicHotKeys: ["79": hotkey(true, 65535, 123, 8_650_752)])
        #expect(conflicts(.chord(123, [.control]), system: system) == [.systemShortcut("Move left a space")])
    }

    @Test func survivesMalformedPreferences() {
        let system = SystemShortcuts.parse(symbolicHotKeys: [
            "abc": "nonsense",
            "60": "not a dictionary",
            "61": ["enabled": true, "value": ["parameters": [1, 2]]],
            "64": ["enabled": true, "value": ["parameters": ["a", "b", "c"]]],
            "500": ["enabled": true, "value": ["parameters": [65535, 99_999, 0]]],
        ], keyEquivalents: [("Notes", ["Bad": 7, "Empty": "", "No key": "@~"])], services: ["x": "y"])
        // The stock rows are still there; nothing crashed and nothing was invented.
        #expect(conflicts(.chord(Key.space, [.control]), system: system)
                == [.systemShortcut("Select the previous input source")])
        #expect(conflicts(VoiceSettings.defaultToggleShortcut, system: system).isEmpty)
    }

    // MARK: App shortcuts and services

    @Test func refusesTheUsersOwnAppShortcuts() {
        let system = SystemShortcuts.parse(symbolicHotKeys: nil, keyEquivalents: [
            ("all apps", ["Paste and Match Style": "@~^v"]),
            ("Notes", ["Strikethrough": "^~v", "Send": "^~\r", "Next": "^~\u{F703}"]),
        ], services: [
            "(null) - Open in Editor - runWorkflowAsService": ["key_equivalent": "^~d"],
            "(null) - Disabled One - runWorkflowAsService": ["key_equivalent": "^~f", "enabled_services_menu": false],
        ])
        #expect(conflicts(VoiceSettings.defaultToggleShortcut, system: system)
                == [.appShortcut("Strikethrough in Notes")])
        #expect(conflicts(.chord(Key.v, [.control, .option, .command]), system: system)
                == [.appShortcut("Paste and Match Style in all apps")])
        #expect(conflicts(.chord(Key.returnKey, [.control, .option]), system: system) == [.appShortcut("Send in Notes")])
        #expect(conflicts(.chord(124, [.control, .option]), system: system) == [.appShortcut("Next in Notes")])
        #expect(conflicts(.chord(Key.d, [.control, .option]), system: system)
                == [.appShortcut("the service Open in Editor")])
        #expect(conflicts(.chord(3, [.control, .option]), system: system).isEmpty)
    }

    /// An app shortcut is written as a character. On another layout that character
    /// sits on a different key, so the label recorded with ours is compared too.
    @Test func matchesAppShortcutsByCharacterOnOtherLayouts() {
        let system = SystemShortcuts.parse(symbolicHotKeys: nil, keyEquivalents: [("Mail", ["Archive": "^~é"])])
        #expect(conflicts(.chord(41, [.control, .option], label: "É"), system: system) == [.appShortcut("Archive in Mail")])
        #expect(conflicts(.chord(41, [.control, .option], label: ";"), system: system).isEmpty)
    }

    @Test func parsesKeyEquivalentStrings() {
        #expect(SystemShortcuts.entry(keyEquivalent: "@$k")?.modifiers == [.shift, .command])
        #expect(SystemShortcuts.entry(keyEquivalent: "@$k")?.keyCode == 40)
        #expect(SystemShortcuts.entry(keyEquivalent: "^~ ")?.keyCode == Key.space)
        // The key can be one of the modifier characters.
        #expect(SystemShortcuts.entry(keyEquivalent: "@$")?.modifiers == [.command])
        #expect(SystemShortcuts.entry(keyEquivalent: "@$")?.character == "$")
        #expect(SystemShortcuts.entry(keyEquivalent: "k") == nil)
        #expect(SystemShortcuts.entry(keyEquivalent: "") == nil)
        #expect(SystemShortcuts.entry(keyEquivalent: "@kk") == nil)
    }

    // MARK: The two voice shortcuts against each other

    /// One chord may be both shortcuts: tapped to start and stop, held to talk.
    @Test func theSameChordMayBeBothVoiceShortcuts() {
        let chord = VoiceShortcut.chord(Key.d, [.control, .option])
        let both = VoiceShortcutStatus.evaluate(toggle: chord, hold: chord, system: stock)
        #expect(both.toggle.usable == chord && both.hold.usable == chord)
        #expect(!both.hasConflict)
        #expect(both.combined == chord)
        // The label does not make them different.
        let labelled = VoiceShortcutStatus.evaluate(
            toggle: chord, hold: .chord(Key.d, [.control, .option], label: "ড"), system: stock)
        #expect(labelled.combined == chord)

        // Different shortcuts are not combined.
        let apart = VoiceShortcutStatus.evaluate(toggle: chord, hold: .modifier(.rightOption), system: stock)
        #expect(apart.combined == nil && !apart.hasConflict)
        #expect(VoiceShortcutStatus.evaluate(toggle: chord, hold: nil, system: stock).combined == nil)
    }

    /// Being the same as the other shortcut excuses nothing else: every other
    /// refusal still applies to each role.
    @Test func aSharedChordIsStillCheckedAgainstEverythingElse() {
        let taken = VoiceShortcut.chord(Key.space, [.control, .option])
        let status = VoiceShortcutStatus.evaluate(toggle: taken, hold: taken, system: stock)
        #expect(status.toggle.conflicts == [.systemShortcut("Select next source in Input menu")])
        #expect(status.hold.conflicts == [.systemShortcut("Select next source in Input menu")])
        #expect(status.combined == nil)
        // A key with no modifier to let go of can be tapped but not held.
        let f13 = VoiceShortcut.chord(Key.f13, [])
        let bare = VoiceShortcutStatus.evaluate(toggle: f13, hold: f13, system: stock)
        #expect(bare.toggle.usable == f13)
        #expect(bare.hold.conflicts == [.holdNeedsModifier])
        #expect(bare.combined == nil)
    }

    @Test func aClearedShortcutHasNoConflictAndIsNotUsable() {
        let status = VoiceShortcutStatus.evaluate(toggle: nil, hold: VoiceSettings.defaultHoldShortcut, system: stock)
        #expect(status.toggle.conflicts.isEmpty)
        #expect(status.toggle.usable == nil)
        #expect(status.hold.usable == VoiceSettings.defaultHoldShortcut)
        #expect(!status.hasConflict)
    }

    // MARK: Lone modifier keys

    @Test func onlySomeModifierKeysCanBeHeldToTalk() {
        for key in [VoiceShortcut.ModifierKey.rightOption, .leftOption, .rightControl, .leftControl, .rightCommand] {
            #expect(conflicts(.modifier(key), .hold).isEmpty, "\(key)")
        }
        for key in [VoiceShortcut.ModifierKey.leftShift, .rightShift, .capsLock, .function, .leftCommand] {
            #expect(conflicts(.modifier(key), .hold) == [.unsuitableModifierKey(key)], "\(key)")
        }
    }

    @Test func aLoneModifierKeyCannotBeTheToggle() {
        #expect(conflicts(.modifier(.rightOption), .toggle) == [.toggleNeedsKey])
    }

    /// Hold to talk ends when a modifier comes up, the only release an input method
    /// can see. A chord with none in it could never end.
    @Test func aHoldChordNeedsAModifierToRelease() {
        #expect(conflicts(.chord(Key.f13, []), .toggle).isEmpty)
        #expect(conflicts(.chord(Key.f13, []), .hold) == [.holdNeedsModifier])
        #expect(conflicts(.chord(Key.f13, [.shift]), .hold) == [.holdNeedsModifier])
        #expect(conflicts(.chord(Key.f13, [.option]), .hold).isEmpty)
        #expect(conflicts(.chord(Key.d, [.control, .option]), .hold).isEmpty)
    }

    /// Dictation's "Press Control Twice" family is stored as hotkey 164 with no key
    /// and a modifier mask. Holding that same key to talk would sit on top of it.
    @Test func refusesAModifierKeyMacOSActsOnWhenPressedTwice() {
        let controlTwice = SystemShortcuts.parse(symbolicHotKeys: ["164": hotkey(true, 65535, 65535, 262_144)])
        #expect(conflicts(.modifier(.leftControl), .hold, system: controlTwice) == [.systemDoublePress("Dictation")])
        #expect(conflicts(.modifier(.rightControl), .hold, system: controlTwice) == [.systemDoublePress("Dictation")])
        #expect(conflicts(.modifier(.rightOption), .hold, system: controlTwice).isEmpty)

        let rightCommandTwice = SystemShortcuts.parse(symbolicHotKeys: ["164": hotkey(true, 65535, 65535, 1_048_592)])
        #expect(conflicts(.modifier(.rightCommand), .hold, system: rightCommandTwice) == [.systemDoublePress("Dictation")])
        #expect(conflicts(.modifier(.rightOption), .hold, system: rightCommandTwice).isEmpty)

        // The other way it is written: type "modifier", the flags and their inverse.
        func modifierForm(_ flags: UInt) -> [String: Any] {
            ["enabled": true, "value": ["parameters": [flags, ~flags], "type": "modifier"]]
        }
        let written = SystemShortcuts.parse(symbolicHotKeys: ["164": modifierForm(1_048_592)])
        #expect(conflicts(.modifier(.rightCommand), .hold, system: written) == [.systemDoublePress("Dictation")])
        #expect(conflicts(.modifier(.rightControl), .hold, system: written).isEmpty)
        let eitherCommand = SystemShortcuts.parse(symbolicHotKeys: ["164": modifierForm(1_048_576)])
        #expect(conflicts(.modifier(.rightCommand), .hold, system: eitherCommand) == [.systemDoublePress("Dictation")])
        // None of it touches a chord.
        #expect(conflicts(VoiceSettings.defaultToggleShortcut, .hold, system: eitherCommand).isEmpty)

        // Switched off, as on this Mac ([65535, 65535, 0], disabled): nothing.
        let off = SystemShortcuts.parse(symbolicHotKeys: ["164": hotkey(false, 65535, 65535, 0)])
        #expect(off.doublePresses.isEmpty)
        #expect(conflicts(.modifier(.leftControl), .hold, system: off).isEmpty)
    }

    @Test func everyConflictHasAPlainSentence() {
        let all: [Conflict] = [
            .typingKey, .menuShortcut, .standardShortcut("x"), .systemShortcut("x"), .appShortcut("x"),
            .obadhKey("x"), .unsuitableModifierKey(.leftShift),
            .unsuitableModifierKey(.capsLock), .unsuitableModifierKey(.function),
            .unsuitableModifierKey(.leftCommand), .systemDoublePress("x"), .holdNeedsModifier, .toggleNeedsKey,
        ]
        for conflict in all {
            #expect(conflict.message.hasSuffix("."))
            #expect(!conflict.message.contains("—"))
        }
    }
}
