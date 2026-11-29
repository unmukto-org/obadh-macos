import Foundation
import Testing

/// Raw AppKit modifier flags, as events carry them. The low bits say which side.
enum Flag {
    static let control: UInt = 0x40000
    static let option: UInt = 0x80000
    static let shift: UInt = 0x20000
    static let command: UInt = 0x100000
    static let leftControl: UInt = control | 0x1
    static let rightControl: UInt = control | 0x2000
    static let leftOption: UInt = option | 0x20
    static let rightOption: UInt = option | 0x40
    static let rightCommand: UInt = command | 0x10
    static let leftShift: UInt = shift | 0x2
}

/// Key codes used across the voice tests.
enum Key {
    static let a: UInt16 = 0
    static let v: UInt16 = 9
    static let d: UInt16 = 2
    static let n: UInt16 = 45
    static let space: UInt16 = 49
    static let escape: UInt16 = 53
    static let delete: UInt16 = 51
    static let returnKey: UInt16 = 36
    static let left: UInt16 = 123
    static let f5: UInt16 = 96
    static let f13: UInt16 = 105
    static let rightOption: UInt16 = 61
    static let leftOption: UInt16 = 58
    static let leftControl: UInt16 = 59
    static let rightCommand: UInt16 = 54
    static let leftShift: UInt16 = 56
    static let capsLock: UInt16 = 57
}

/// A private preferences domain per test, removed afterwards.
final class ScratchDefaults {
    let name = "org.unmukto.obadh.tests.\(UUID().uuidString)"
    let defaults: UserDefaults

    init() { defaults = UserDefaults(suiteName: name)! }
    deinit { defaults.removePersistentDomain(forName: name) }

    var settings: VoiceSettings { VoiceSettings(defaults: defaults) }
}

struct VoiceShortcutModelTests {
    @Test func displaysChordsTheWayMenusDo() {
        #expect(VoiceShortcut.chord(Key.v, [.control, .option]).displayString == "⌃⌥V")
        #expect(VoiceShortcut.chord(Key.space, [.control, .option, .shift, .command]).displayString == "⌃⌥⇧⌘Space")
        #expect(VoiceShortcut.chord(Key.f13, []).displayString == "F13")
        #expect(VoiceShortcut.modifier(.rightOption).displayString == "Right Option")
        #expect(VoiceShortcut.chord(Key.v, [.control, .option]).keycaps == ["⌃", "⌥", "V"])
        #expect(VoiceShortcut.modifier(.rightOption).keycaps == ["Right ⌥"])
    }

    /// The label is what the key printed on the layout it was recorded with. It is
    /// shown, and never compared: the shortcut is the place on the keyboard.
    @Test func theRecordedLabelIsShownButNotCompared() {
        let recorded = VoiceShortcut.chord(Key.v, [.control, .option], label: "ভ")
        #expect(recorded.displayString == "⌃⌥ভ")
        #expect(recorded == VoiceShortcut.chord(Key.v, [.control, .option], label: "V"))
    }

    @Test func readsModifiersFromEventFlagsIgnoringSideAndLocks() {
        #expect(VoiceShortcut.Modifiers(cocoaFlags: Flag.rightOption | Flag.leftControl) == [.control, .option])
        // Caps Lock (0x10000), Fn (0x800000) and the numeric pad bit are not modifiers of a chord.
        #expect(VoiceShortcut.Modifiers(cocoaFlags: 0x10000 | 0x800000 | 0x200000) == [])
    }

    @Test(arguments: [
        VoiceShortcut.chord(Key.v, [.control, .option], label: "V"),
        VoiceShortcut.chord(Key.f13, []),
        VoiceShortcut.modifier(.rightOption),
        VoiceShortcut.modifier(.leftControl),
    ])
    func roundTripsThroughAPropertyList(shortcut: VoiceShortcut) {
        let restored = VoiceShortcut(propertyList: shortcut.propertyList)
        #expect(restored == shortcut)
        #expect(restored?.keyLabel == shortcut.keyLabel)
    }

    @Test func refusesPropertyListsItDoesNotUnderstand() {
        #expect(VoiceShortcut(propertyList: nil) == nil)
        #expect(VoiceShortcut(propertyList: "⌃⌥V") == nil)
        #expect(VoiceShortcut(propertyList: ["kind": "gesture"]) == nil)
        #expect(VoiceShortcut(propertyList: ["kind": "chord", "keyCode": 9]) == nil)
        #expect(VoiceShortcut(propertyList: ["kind": "chord", "keyCode": 9, "modifiers": 99]) == nil)
        #expect(VoiceShortcut(propertyList: ["kind": "chord", "keyCode": -1, "modifiers": 3]) == nil)
        #expect(VoiceShortcut(propertyList: ["kind": "modifier", "key": "middleOption"]) == nil)
    }

    @Test func everyModifierKeyHasItsOwnKeyCode() {
        let codes = VoiceShortcut.ModifierKey.allCases.map(\.keyCode)
        #expect(Set(codes).count == codes.count)
        for key in VoiceShortcut.ModifierKey.allCases {
            #expect(VoiceShortcut.ModifierKey(keyCode: key.keyCode) == key)
        }
        #expect(VoiceShortcut.ModifierKey(keyCode: Key.a) == nil)
    }
}

/// The stored configuration. It lives in Obadh's own preferences and only changes
/// when the user changes it.
struct VoiceSettingsTests {
    @Test func aFirstRunIsOnWithOneChordForBothShortcuts() {
        let scratch = ScratchDefaults()
        let settings = scratch.settings
        #expect(VoiceSettings.defaultEnabled)
        #expect(settings.isEnabled)
        #expect(settings.shortcut(for: .toggle) == .chord(Key.v, [.control, .option]))
        #expect(settings.shortcut(for: .hold) == .chord(Key.v, [.control, .option]))
        // No lone modifier key by default.
        if case .modifier = VoiceSettings.defaultHoldShortcut.trigger { Issue.record("the default hold is a lone modifier") }
        #expect(!settings.isCustomized(.toggle))
        #expect(!settings.isCustomized(.hold))
        // Nothing is written by reading.
        #expect((scratch.defaults.persistentDomain(forName: scratch.name) ?? [:]).isEmpty)
    }

    /// Off is a choice like any other, and is kept.
    @Test func turningItOffIsStored() {
        let scratch = ScratchDefaults()
        scratch.settings.isEnabled = false
        #expect(!VoiceSettings(defaults: UserDefaults(suiteName: scratch.name)!).isEnabled)
    }

    @Test func storesWhatWasChosenAndReadsItBack() {
        let scratch = ScratchDefaults()
        scratch.settings.isEnabled = true
        scratch.settings.setShortcut(.chord(Key.d, [.control, .command], label: "D"), for: .toggle)
        scratch.settings.setShortcut(.modifier(.rightCommand), for: .hold)

        // A second reader of the same domain, as the input method is to the pane.
        let reader = VoiceSettings(defaults: UserDefaults(suiteName: scratch.name)!)
        #expect(reader.isEnabled)
        #expect(reader.shortcut(for: .toggle) == .chord(Key.d, [.control, .command]))
        #expect(reader.shortcut(for: .toggle)?.keyLabel == "D")
        #expect(reader.shortcut(for: .hold) == .modifier(.rightCommand))
        #expect(reader.isCustomized(.toggle))
    }

    /// Choosing the default is still a choice: it is stored, so a later build with
    /// a different default cannot move it.
    @Test func aChosenDefaultIsStoredLikeAnyOther() {
        let scratch = ScratchDefaults()
        scratch.settings.setShortcut(VoiceSettings.defaultToggleShortcut, for: .toggle)
        #expect(scratch.settings.isCustomized(.toggle))
        #expect(scratch.defaults.dictionary(forKey: VoiceSettings.toggleShortcutKey)?["keyCode"] as? Int == 9)
    }

    @Test func aClearedShortcutStaysClearedAndResetBringsBackTheDefault() {
        let scratch = ScratchDefaults()
        scratch.settings.setShortcut(nil, for: .hold)
        #expect(scratch.settings.shortcut(for: .hold) == nil)
        #expect(scratch.settings.shortcut(for: .toggle) == VoiceSettings.defaultToggleShortcut)
        scratch.settings.resetShortcut(for: .hold)
        #expect(scratch.settings.shortcut(for: .hold) == VoiceSettings.defaultHoldShortcut)
        #expect(!scratch.settings.isCustomized(.hold))
    }

    /// A value this build cannot read (a newer build's, or damage) must not become
    /// some shortcut nobody chose.
    @Test func anUnreadableStoredShortcutFallsBackToTheDefault() {
        let scratch = ScratchDefaults()
        scratch.defaults.set(["kind": "sequence", "keys": [1, 2]], forKey: VoiceSettings.toggleShortcutKey)
        scratch.defaults.set("garbage", forKey: VoiceSettings.holdShortcutKey)
        #expect(scratch.settings.shortcut(for: .toggle) == VoiceSettings.defaultToggleShortcut)
        #expect(scratch.settings.shortcut(for: .hold) == VoiceSettings.defaultHoldShortcut)
    }

    /// Evaluating conflicts never writes: a collision is reported, and the stored
    /// shortcut is exactly what it was.
    @Test func aConflictNeverRewritesTheStoredShortcut() {
        let scratch = ScratchDefaults()
        let chosen = VoiceShortcut.chord(Key.space, [.control, .option], label: " ")
        scratch.settings.setShortcut(chosen, for: .toggle)
        let before = scratch.defaults.dictionary(forKey: VoiceSettings.toggleShortcutKey)! as NSDictionary

        let system = SystemShortcuts.parse(symbolicHotKeys: nil)
        let status = VoiceShortcutStatus.evaluate(settings: scratch.settings, system: system)
        #expect(status.toggle.conflicts == [.systemShortcut("Select next source in Input menu")])
        #expect(status.toggle.usable == nil)
        #expect(status.toggle.shortcut == chosen)
        #expect(scratch.defaults.dictionary(forKey: VoiceSettings.toggleShortcutKey)! as NSDictionary == before)
    }
}
