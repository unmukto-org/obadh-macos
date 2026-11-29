import Foundation

/// A keyboard shortcut for voice typing.
///
/// Two shapes, because the two ways of dictating want different keys:
/// - a chord, modifiers plus one key (⌃⌥V), pressed once;
/// - a single modifier key on its own (Right Option), held down.
///
/// Keys are stored by virtual key code, so a shortcut means a place on the
/// keyboard and keeps working when the keyboard layout changes. `keyLabel` is what
/// that key printed when the shortcut was recorded, kept only for display.
///
/// Plain Foundation: the input method, its Settings pane, the installer and the
/// tests all compile this file.
struct VoiceShortcut: Equatable, Hashable, Sendable {
    /// The four modifiers a chord can use. Caps Lock and Fn are never part of one.
    struct Modifiers: OptionSet, Hashable, Sendable {
        let rawValue: Int

        static let control = Modifiers(rawValue: 1 << 0)
        static let option = Modifiers(rawValue: 1 << 1)
        static let shift = Modifiers(rawValue: 1 << 2)
        static let command = Modifiers(rawValue: 1 << 3)

        /// In the order macOS writes them in menus.
        var symbols: String {
            var text = ""
            if contains(.control) { text += "⌃" }
            if contains(.option) { text += "⌥" }
            if contains(.shift) { text += "⇧" }
            if contains(.command) { text += "⌘" }
            return text
        }

        /// From AppKit's device-independent modifier flags (`NSEvent.ModifierFlags`
        /// raw value). The same masks are what `com.apple.symbolichotkeys` stores.
        init(cocoaFlags flags: UInt) {
            var modifiers: Modifiers = []
            if flags & 0x40000 != 0 { modifiers.insert(.control) }
            if flags & 0x80000 != 0 { modifiers.insert(.option) }
            if flags & 0x20000 != 0 { modifiers.insert(.shift) }
            if flags & 0x100000 != 0 { modifiers.insert(.command) }
            self = modifiers
        }

        init(rawValue: Int) { self.rawValue = rawValue }
    }

    /// A physical modifier key. Left and right are different keys.
    enum ModifierKey: String, CaseIterable, Sendable {
        case leftControl, rightControl
        case leftOption, rightOption
        case leftCommand, rightCommand
        case leftShift, rightShift
        case function, capsLock

        var keyCode: UInt16 {
            switch self {
            case .leftControl: 59
            case .rightControl: 62
            case .leftOption: 58
            case .rightOption: 61
            case .leftCommand: 55
            case .rightCommand: 54
            case .leftShift: 56
            case .rightShift: 60
            case .function: 63
            case .capsLock: 57
            }
        }

        init?(keyCode: UInt16) {
            guard let key = Self.allCases.first(where: { $0.keyCode == keyCode }) else { return nil }
            self = key
        }

        /// The chord modifier this key is, or nil for Fn and Caps Lock.
        var modifier: Modifiers? {
            switch self {
            case .leftControl, .rightControl: .control
            case .leftOption, .rightOption: .option
            case .leftCommand, .rightCommand: .command
            case .leftShift, .rightShift: .shift
            case .function, .capsLock: nil
            }
        }

        /// The device-independent AppKit flag that is set while the key is down.
        var cocoaFlag: UInt {
            switch self {
            case .leftControl, .rightControl: 0x40000
            case .leftOption, .rightOption: 0x80000
            case .leftCommand, .rightCommand: 0x100000
            case .leftShift, .rightShift: 0x20000
            case .function: 0x800000
            case .capsLock: 0x10000
            }
        }

        /// The device-dependent bit (IOKit's `NX_DEVICE…KEYMASK`) that tells this
        /// key from its twin on the other side, in the low bits of the same flags.
        var deviceFlag: UInt? {
            switch self {
            case .leftControl: 0x1
            case .leftShift: 0x2
            case .rightShift: 0x4
            case .leftCommand: 0x8
            case .rightCommand: 0x10
            case .leftOption: 0x20
            case .rightOption: 0x40
            case .rightControl: 0x2000
            case .function, .capsLock: nil
            }
        }

        var displayName: String {
            switch self {
            case .leftControl: "Left Control"
            case .rightControl: "Right Control"
            case .leftOption: "Left Option"
            case .rightOption: "Right Option"
            case .leftCommand: "Left Command"
            case .rightCommand: "Right Command"
            case .leftShift: "Left Shift"
            case .rightShift: "Right Shift"
            case .function: "Globe"
            case .capsLock: "Caps Lock"
            }
        }

        var symbol: String {
            switch self {
            case .leftControl, .rightControl: "⌃"
            case .leftOption, .rightOption: "⌥"
            case .leftCommand, .rightCommand: "⌘"
            case .leftShift, .rightShift: "⇧"
            case .function: "🌐"
            case .capsLock: "⇪"
            }
        }
    }

    enum Trigger: Equatable, Hashable, Sendable {
        case chord(keyCode: UInt16, modifiers: Modifiers)
        case modifier(ModifierKey)
    }

    var trigger: Trigger
    /// What the chord's key printed when it was recorded. Never compared.
    var keyLabel: String?

    static func == (lhs: VoiceShortcut, rhs: VoiceShortcut) -> Bool { lhs.trigger == rhs.trigger }
    func hash(into hasher: inout Hasher) { hasher.combine(trigger) }

    static func chord(_ keyCode: UInt16, _ modifiers: Modifiers, label: String? = nil) -> VoiceShortcut {
        VoiceShortcut(trigger: .chord(keyCode: keyCode, modifiers: modifiers), keyLabel: label)
    }

    static func modifier(_ key: ModifierKey) -> VoiceShortcut {
        VoiceShortcut(trigger: .modifier(key), keyLabel: nil)
    }

    /// The modifiers that must be down: a chord's, or the lone key's own.
    var modifiers: Modifiers {
        switch trigger {
        case .chord(_, let modifiers): modifiers
        case .modifier(let key): key.modifier ?? []
        }
    }

    // MARK: Display

    /// "⌃⌥V", or "Right Option" for a lone modifier key.
    var displayString: String {
        switch trigger {
        case .chord(let keyCode, let modifiers):
            modifiers.symbols + Self.keyName(keyCode, recordedLabel: keyLabel)
        case .modifier(let key):
            key.displayName
        }
    }

    /// The pieces for drawing keycaps: ["⌃", "⌥", "V"], or ["Right ⌥"].
    var keycaps: [String] {
        switch trigger {
        case .chord(let keyCode, let modifiers):
            modifiers.symbols.map(String.init) + [Self.keyName(keyCode, recordedLabel: keyLabel)]
        case .modifier(let key):
            switch key {
            case .function, .capsLock: [key.symbol]
            default: [key.displayName.split(separator: " ")[0] + " " + key.symbol]
            }
        }
    }

    /// Keys whose name does not depend on the layout, then the recorded label, then
    /// the US name of the key in that place.
    static func keyName(_ keyCode: UInt16, recordedLabel: String? = nil) -> String {
        if let fixed = fixedKeyNames[keyCode] { return fixed }
        if let recordedLabel, !recordedLabel.isEmpty { return recordedLabel.uppercased() }
        return usKeyNames[keyCode] ?? "Key \(keyCode)"
    }

    static let fixedKeyNames: [UInt16: String] = [
        49: "Space", 36: "Return", 76: "Enter", 48: "Tab", 51: "Delete", 117: "Forward Delete",
        53: "Esc", 123: "←", 124: "→", 125: "↓", 126: "↑",
        115: "Home", 119: "End", 116: "Page Up", 121: "Page Down", 114: "Help", 71: "Clear",
        122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6", 98: "F7", 100: "F8",
        101: "F9", 109: "F10", 103: "F11", 111: "F12", 105: "F13", 107: "F14", 113: "F15",
        106: "F16", 64: "F17", 79: "F18", 80: "F19", 90: "F20",
    ]

    static let usKeyNames: [UInt16: String] = [
        0: "A", 11: "B", 8: "C", 2: "D", 14: "E", 3: "F", 5: "G", 4: "H", 34: "I", 38: "J",
        40: "K", 37: "L", 46: "M", 45: "N", 31: "O", 35: "P", 12: "Q", 15: "R", 1: "S",
        17: "T", 32: "U", 9: "V", 13: "W", 7: "X", 16: "Y", 6: "Z",
        29: "0", 18: "1", 19: "2", 20: "3", 21: "4", 23: "5", 22: "6", 26: "7", 28: "8", 25: "9",
        27: "-", 24: "=", 33: "[", 30: "]", 41: ";", 39: "'", 43: ",", 47: ".", 44: "/",
        42: "\\", 50: "`", 10: "§",
    ]

    /// F1 to F20. The only keys a chord may use with no ⌃ or ⌘, since they type
    /// nothing.
    static let functionKeyCodes: Set<UInt16> = [
        122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111, 105, 107, 113, 106, 64, 79, 80, 90,
    ]

    // MARK: Storage

    /// A property list, so `defaults read` shows something a person can follow.
    var propertyList: [String: Any] {
        switch trigger {
        case .chord(let keyCode, let modifiers):
            var plist: [String: Any] = ["kind": "chord", "keyCode": Int(keyCode), "modifiers": modifiers.rawValue]
            if let keyLabel { plist["label"] = keyLabel }
            return plist
        case .modifier(let key):
            return ["kind": "modifier", "key": key.rawValue]
        }
    }

    /// Nil for anything this build does not understand, so a value from a newer
    /// build, or a damaged one, falls back to the default instead of to a shortcut
    /// nobody chose.
    init?(propertyList: Any?) {
        guard let plist = propertyList as? [String: Any], let kind = plist["kind"] as? String else { return nil }
        switch kind {
        case "chord":
            guard let keyCode = plist["keyCode"] as? Int, (0...0xFFFF).contains(keyCode),
                  let raw = plist["modifiers"] as? Int, (0...15).contains(raw) else { return nil }
            self.init(trigger: .chord(keyCode: UInt16(keyCode), modifiers: Modifiers(rawValue: raw)),
                      keyLabel: plist["label"] as? String)
        case "modifier":
            guard let raw = plist["key"] as? String, let key = ModifierKey(rawValue: raw) else { return nil }
            self.init(trigger: .modifier(key), keyLabel: nil)
        default:
            return nil
        }
    }

    init(trigger: Trigger, keyLabel: String?) {
        self.trigger = trigger
        self.keyLabel = keyLabel
    }
}

/// The two ways to dictate. Each has one shortcut.
enum VoiceShortcutRole: String, CaseIterable, Sendable {
    /// Press once to start, again to stop.
    case toggle
    /// Hold to talk, release to stop.
    case hold

    var title: String {
        switch self {
        case .toggle: "Start and stop"
        case .hold: "Hold to talk"
        }
    }

    var other: VoiceShortcutRole { self == .toggle ? .hold : .toggle }
}
