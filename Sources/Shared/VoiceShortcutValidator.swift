import Foundation

/// Why a voice shortcut cannot be used. Each case is something the shortcut would
/// either take keys from or lose them to.
enum VoiceShortcutConflict: Equatable, Sendable {
    /// No ⌃ or ⌘ in it, so pressing it types a character or moves the caret.
    case typingKey
    /// ⌘, ⇧⌘ or ⌥⌘ with a key: the space app menus take their shortcuts from.
    case menuShortcut
    /// A shortcut macOS or its text system gives a fixed meaning.
    case standardShortcut(String)
    /// A shortcut turned on in System Settings > Keyboard > Keyboard Shortcuts.
    case systemShortcut(String)
    /// A shortcut the user gave a menu command (App Shortcuts) or a service.
    case appShortcut(String)
    /// Keys Obadh itself uses while typing.
    case obadhKey(String)
    /// A modifier key that cannot be held to talk.
    case unsuitableModifierKey(VoiceShortcut.ModifierKey)
    /// macOS acts on a double press of this modifier key.
    case systemDoublePress(String)
    /// Hold to talk with no modifier in it: there is no release to see.
    case holdNeedsModifier
    /// A lone modifier key can only be held, not pressed once.
    case toggleNeedsKey

    /// One plain sentence for the recorder and for Settings.
    var message: String {
        switch self {
        case .typingKey:
            "That types text. Add Control or Command."
        case .menuShortcut:
            "Command shortcuts like this belong to app menus."
        case .standardShortcut(let name):
            "macOS uses that for \(name)."
        case .systemShortcut(let name):
            "That is the macOS shortcut for \(name)."
        case .appShortcut(let name):
            "That is your shortcut for \(name)."
        case .obadhKey(let name):
            "Obadh uses that for \(name)."
        case .unsuitableModifierKey(let key):
            switch key {
            case .leftShift, .rightShift: "Shift is a typing key."
            case .capsLock: "Caps Lock cannot be held to talk."
            case .function: "macOS uses the Globe key."
            case .leftCommand: "Left Command starts too many shortcuts. Try Right Command."
            default: "\(key.displayName) cannot be used."
            }
        case .systemDoublePress(let name):
            "macOS uses that key, pressed twice, for \(name)."
        case .holdNeedsModifier:
            "Hold to talk needs Control, Option or Command in it."
        case .toggleNeedsKey:
            "Add a key. A modifier key alone can only be held."
        }
    }
}

/// Everything else on this Mac that answers to a keyboard shortcut, as far as
/// Obadh can read it. A plain value, so validation is a pure function and the
/// tests feed it made-up systems.
struct SystemShortcuts: Equatable, Sendable {
    struct Entry: Equatable, Sendable {
        var name: String
        var modifiers: VoiceShortcut.Modifiers
        /// The key by place. Nil when only its character is known.
        var keyCode: UInt16?
        /// The key by what it prints, lower case. Nil when only its place is known.
        var character: String?

        func matches(keyCode: UInt16, modifiers: VoiceShortcut.Modifiers, label: String?) -> Bool {
            guard modifiers == self.modifiers else { return false }
            if let own = self.keyCode, own == keyCode { return true }
            if let character, let label, !label.isEmpty, character == label.lowercased() { return true }
            return false
        }
    }

    struct DoublePress: Equatable, Sendable {
        var name: String
        var keys: Set<VoiceShortcut.ModifierKey>
    }

    /// Enabled entries of System Settings > Keyboard > Keyboard Shortcuts.
    var hotkeys: [Entry] = []
    /// Menu commands and services the user gave a shortcut.
    var appShortcuts: [Entry] = []
    /// Features macOS starts on a double press of a modifier key (Dictation).
    var doublePresses: [DoublePress] = []

    static let none = SystemShortcuts()
}

enum VoiceShortcutValidator {
    typealias Modifiers = VoiceShortcut.Modifiers

    /// Every reason `shortcut` cannot be the shortcut for `role`. Empty means it
    /// collides with nothing Obadh knows of and may be saved and used.
    ///
    /// The other voice shortcut is not among the reasons. One chord may be both:
    /// that is the default, tapped to start and stop and held to talk. (A lone
    /// modifier key can only ever be the hold shortcut, so the two cannot meet
    /// there.)
    static func conflicts(
        for shortcut: VoiceShortcut,
        role: VoiceShortcutRole,
        system: SystemShortcuts
    ) -> [VoiceShortcutConflict] {
        var found: [VoiceShortcutConflict] = []

        switch shortcut.trigger {
        case .modifier(let key):
            guard role == .hold else { return found + [.toggleNeedsKey] }
            if !holdableModifierKeys.contains(key) {
                found.append(.unsuitableModifierKey(key))
            }
            for doublePress in system.doublePresses where doublePress.keys.contains(key) {
                found.append(.systemDoublePress(doublePress.name))
            }

        case .chord(let keyCode, let modifiers):
            let isFunctionKey = VoiceShortcut.functionKeyCodes.contains(keyCode)
            if modifiers.isDisjoint(with: [.control, .command]), !isFunctionKey {
                // Nothing, ⇧, ⌥ or ⌥⇧ with a key: a letter, a symbol from the Option
                // layer, a non-breaking space, a word-wise arrow.
                return found + [.typingKey]
            }
            if role == .hold, modifiers.isDisjoint(with: [.control, .option, .command]) {
                found.append(.holdNeedsModifier)
            }
            if menuModifierSets.contains(modifiers) {
                found.append(.menuShortcut)
            }
            for entry in obadhKeys where entry.matches(keyCode: keyCode, modifiers: modifiers, label: nil) {
                found.append(.obadhKey(entry.name))
            }
            if !found.contains(where: { if case .obadhKey = $0 { true } else { false } }) {
                for entry in standardShortcuts where entry.matches(keyCode: keyCode, modifiers: modifiers, label: nil) {
                    found.append(.standardShortcut(entry.name))
                }
            }
            for entry in system.hotkeys where entry.matches(keyCode: keyCode, modifiers: modifiers, label: shortcut.keyLabel) {
                found.append(.systemShortcut(entry.name))
            }
            for entry in system.appShortcuts where entry.matches(keyCode: keyCode, modifiers: modifiers, label: shortcut.keyLabel) {
                found.append(.appShortcut(entry.name))
            }
        }
        return found
    }

    /// Modifier keys that may be held to talk. Not Shift (it types capitals), not
    /// Caps Lock (it latches), not Globe (macOS acts on it: input sources, emoji,
    /// Dictation), and not Left Command, which begins ⌘Tab and ⌘Space, shortcuts
    /// the system takes before an input method sees the second key.
    static let holdableModifierKeys: Set<VoiceShortcut.ModifierKey> = [
        .leftControl, .rightControl, .leftOption, .rightOption, .rightCommand,
    ]

    /// App menus draw their shortcuts from these. Obadh cannot read another app's
    /// menus, so it stays out of the whole space instead of guessing.
    static let menuModifierSets: Set<Modifiers> = [
        [.command], [.shift, .command], [.option, .command],
    ]

    /// Keys the input method handles itself while a word is being typed.
    static let obadhKeys: [SystemShortcuts.Entry] = [
        .init(name: "the next suggestion", modifiers: [.control], keyCode: 45, character: nil),
        .init(name: "the previous suggestion", modifiers: [.control], keyCode: 35, character: nil),
    ]

    /// Fixed meanings outside the menu space: the Cocoa text system's Control keys
    /// (with and without Shift, which extends the selection), and the system-wide
    /// shortcuts that are not listed in Keyboard Shortcuts settings.
    static let standardShortcuts: [SystemShortcuts.Entry] = {
        var entries: [SystemShortcuts.Entry] = []
        let textKeys: [(UInt16, String)] = [
            (0, "moving to the start of the paragraph"), (11, "moving back a character"),
            (2, "deleting forward"), (14, "moving to the end of the paragraph"),
            (3, "moving forward a character"), (4, "deleting backward"),
            (40, "deleting to the end of the line"), (37, "centering the caret"),
            (45, "moving down a line"), (31, "inserting a line"), (35, "moving up a line"),
            (17, "swapping two characters"), (9, "paging down"), (16, "pasting the killed text"),
        ]
        for (keyCode, name) in textKeys {
            entries.append(.init(name: name, modifiers: [.control], keyCode: keyCode, character: nil))
            entries.append(.init(name: name + " (with selection)", modifiers: [.control, .shift], keyCode: keyCode, character: nil))
        }
        entries += [
            .init(name: "the next tab", modifiers: [.control], keyCode: 48, character: nil),
            .init(name: "the previous tab", modifiers: [.control, .shift], keyCode: 48, character: nil),
            .init(name: "Emoji & Symbols", modifiers: [.control, .command], keyCode: 49, character: nil),
            .init(name: "full screen", modifiers: [.control, .command], keyCode: 3, character: nil),
            .init(name: "Look Up", modifiers: [.control, .command], keyCode: 2, character: nil),
            .init(name: "Lock Screen", modifiers: [.control, .command], keyCode: 12, character: nil),
            .init(name: "Paste and Match Style", modifiers: [.option, .shift, .command], keyCode: 9, character: nil),
            .init(name: "Log Out", modifiers: [.option, .shift, .command], keyCode: 12, character: nil),
            .init(name: "Force Quit", modifiers: [.option, .shift, .command], keyCode: 53, character: nil),
        ]
        return entries
    }()
}

// MARK: - Reading the system

extension SystemShortcuts {
    /// One row of Keyboard Shortcuts settings as macOS ships it. The preferences
    /// file only holds the rows a user has touched (and often only their on/off
    /// state), so the rest has to come from here.
    struct HotkeyDefault: Sendable {
        var id: Int
        var name: String
        var keyCode: UInt16
        var modifiers: VoiceShortcut.Modifiers
        var enabled: Bool
    }

    /// `AppleSymbolicHotKeys` ids, with the shortcut and state of a new account.
    static let hotkeyDefaults: [HotkeyDefault] = [
        .init(id: 7, name: "Move focus to the menu bar", keyCode: 120, modifiers: [.control], enabled: true),
        .init(id: 8, name: "Move focus to the Dock", keyCode: 99, modifiers: [.control], enabled: true),
        .init(id: 9, name: "Move focus to the active or next window", keyCode: 118, modifiers: [.control], enabled: true),
        .init(id: 10, name: "Move focus to the window toolbar", keyCode: 96, modifiers: [.control], enabled: true),
        .init(id: 11, name: "Move focus to the floating window", keyCode: 97, modifiers: [.control], enabled: true),
        .init(id: 12, name: "Change the way Tab moves focus", keyCode: 98, modifiers: [.control], enabled: true),
        .init(id: 13, name: "Turn keyboard access on or off", keyCode: 122, modifiers: [.control], enabled: true),
        .init(id: 15, name: "Turn zoom on or off", keyCode: 28, modifiers: [.option, .command], enabled: false),
        .init(id: 17, name: "Zoom in", keyCode: 24, modifiers: [.option, .command], enabled: false),
        .init(id: 19, name: "Zoom out", keyCode: 27, modifiers: [.option, .command], enabled: false),
        .init(id: 21, name: "Invert colors", keyCode: 28, modifiers: [.control, .option, .command], enabled: false),
        .init(id: 23, name: "Turn image smoothing on or off", keyCode: 42, modifiers: [.option, .command], enabled: false),
        .init(id: 25, name: "Increase contrast", keyCode: 47, modifiers: [.control, .option, .command], enabled: false),
        .init(id: 26, name: "Decrease contrast", keyCode: 43, modifiers: [.control, .option, .command], enabled: false),
        .init(id: 27, name: "Move focus to the next window", keyCode: 50, modifiers: [.command], enabled: true),
        .init(id: 28, name: "Save picture of screen as a file", keyCode: 20, modifiers: [.shift, .command], enabled: true),
        .init(id: 29, name: "Copy picture of screen to the clipboard", keyCode: 20, modifiers: [.control, .shift, .command], enabled: true),
        .init(id: 30, name: "Save picture of selected area as a file", keyCode: 21, modifiers: [.shift, .command], enabled: true),
        .init(id: 31, name: "Copy picture of selected area to the clipboard", keyCode: 21, modifiers: [.control, .shift, .command], enabled: true),
        .init(id: 32, name: "Mission Control", keyCode: 126, modifiers: [.control], enabled: true),
        .init(id: 33, name: "Application windows", keyCode: 125, modifiers: [.control], enabled: true),
        .init(id: 34, name: "Mission Control", keyCode: 126, modifiers: [.control, .shift], enabled: true),
        .init(id: 35, name: "Application windows", keyCode: 125, modifiers: [.control, .shift], enabled: true),
        .init(id: 36, name: "Show Desktop", keyCode: 103, modifiers: [], enabled: true),
        .init(id: 37, name: "Show Desktop", keyCode: 103, modifiers: [.shift], enabled: true),
        .init(id: 51, name: "Move focus to the window drawer", keyCode: 50, modifiers: [.option, .command], enabled: true),
        .init(id: 52, name: "Turn Dock hiding on or off", keyCode: 2, modifiers: [.option, .command], enabled: true),
        .init(id: 57, name: "Move focus to status menus", keyCode: 100, modifiers: [.control], enabled: true),
        .init(id: 59, name: "Turn VoiceOver on or off", keyCode: 96, modifiers: [.command], enabled: true),
        .init(id: 60, name: "Select the previous input source", keyCode: 49, modifiers: [.control], enabled: true),
        .init(id: 61, name: "Select next source in Input menu", keyCode: 49, modifiers: [.control, .option], enabled: true),
        .init(id: 64, name: "Show Spotlight search", keyCode: 49, modifiers: [.command], enabled: true),
        .init(id: 65, name: "Show Finder search window", keyCode: 49, modifiers: [.option, .command], enabled: true),
        .init(id: 79, name: "Move left a space", keyCode: 123, modifiers: [.control], enabled: true),
        .init(id: 80, name: "Move left a space", keyCode: 123, modifiers: [.control, .shift], enabled: true),
        .init(id: 81, name: "Move right a space", keyCode: 124, modifiers: [.control], enabled: true),
        .init(id: 82, name: "Move right a space", keyCode: 124, modifiers: [.control, .shift], enabled: true),
        .init(id: 98, name: "Show Help menu", keyCode: 44, modifiers: [.shift, .command], enabled: true),
        .init(id: 118, name: "Switch to Desktop 1", keyCode: 18, modifiers: [.control], enabled: false),
        .init(id: 119, name: "Switch to Desktop 2", keyCode: 19, modifiers: [.control], enabled: false),
        .init(id: 120, name: "Switch to Desktop 3", keyCode: 20, modifiers: [.control], enabled: false),
        .init(id: 121, name: "Switch to Desktop 4", keyCode: 21, modifiers: [.control], enabled: false),
        .init(id: 162, name: "Show Accessibility controls", keyCode: 96, modifiers: [.option, .command], enabled: true),
        .init(id: 184, name: "Screenshot and recording options", keyCode: 23, modifiers: [.shift, .command], enabled: true),
    ]

    /// Names for rows that have no fixed shortcut of their own, used when the
    /// preferences give them one.
    static let hotkeyNames: [Int: String] = [
        62: "Dashboard", 73: "Look up in Dictionary", 160: "Show Launchpad", 163: "Show Notification Center",
        164: "Dictation", 175: "Turn Do Not Disturb on or off", 176: "Siri", 190: "Quick Note",
        222: "Stage Manager",
    ]

    /// Builds the picture from raw preference values. Pure, so the tests can hand
    /// it any system they like.
    ///
    /// - symbolicHotKeys: `AppleSymbolicHotKeys` from `com.apple.symbolichotkeys`.
    /// - keyEquivalents: `NSUserKeyEquivalents` dictionaries, each with the name of
    ///   the app it belongs to ("all apps" for the global one).
    /// - services: `NSServicesStatus` from `pbs`.
    static func parse(
        symbolicHotKeys: [String: Any]?,
        keyEquivalents: [(app: String, shortcuts: [String: Any])] = [],
        services: [String: Any]? = nil
    ) -> SystemShortcuts {
        var system = SystemShortcuts()
        let stored = symbolicHotKeys ?? [:]
        var seen: Set<Int> = []

        func parameters(_ record: [String: Any]) -> (keyCode: Int, flags: UInt)? {
            guard let value = record["value"] as? [String: Any],
                  let raw = value["parameters"] as? [Any] else { return nil }
            // A double press of a modifier key has also been seen written as type
            // "modifier" with two parameters, the flags and their inverse.
            if value["type"] as? String == "modifier", let flags = (raw.first as? NSNumber)?.uintValue {
                return (0xFFFF, flags & 0xFFFF_FFFF)
            }
            guard raw.count >= 3,
                  let keyCode = (raw[1] as? NSNumber)?.intValue,
                  let flags = (raw[2] as? NSNumber)?.uintValue else { return nil }
            return (keyCode, flags)
        }

        for standard in hotkeyDefaults {
            seen.insert(standard.id)
            let record = stored[String(standard.id)] as? [String: Any]
            let enabled = (record?["enabled"] as? NSNumber)?.boolValue ?? standard.enabled
            guard enabled else { continue }
            if let record, let stored = parameters(record) {
                guard stored.keyCode != 0xFFFF, let keyCode = UInt16(exactly: stored.keyCode) else { continue }
                system.hotkeys.append(.init(name: standard.name, modifiers: .init(cocoaFlags: stored.flags),
                                            keyCode: keyCode, character: nil))
            } else {
                system.hotkeys.append(.init(name: standard.name, modifiers: standard.modifiers,
                                            keyCode: standard.keyCode, character: nil))
            }
        }

        // Rows not in the table: usable only when the preferences spell them out.
        for (key, value) in stored {
            guard let id = Int(key), !seen.contains(id), let record = value as? [String: Any],
                  (record["enabled"] as? NSNumber)?.boolValue == true,
                  let stored = parameters(record) else { continue }
            let name = hotkeyNames[id] ?? "a macOS keyboard shortcut"
            if stored.keyCode == 0xFFFF {
                // No key, only modifiers: a double press of a modifier key, which is
                // how Dictation's "Press Control Twice" family is stored.
                let keys = doublePressKeys(flags: stored.flags)
                if !keys.isEmpty { system.doublePresses.append(.init(name: name, keys: keys)) }
            } else if let keyCode = UInt16(exactly: stored.keyCode) {
                system.hotkeys.append(.init(name: name, modifiers: .init(cocoaFlags: stored.flags),
                                            keyCode: keyCode, character: nil))
            }
        }

        for (app, shortcuts) in keyEquivalents {
            for (title, value) in shortcuts {
                guard let text = value as? String, var entry = entry(keyEquivalent: text) else { continue }
                entry.name = "\(title) in \(app)"
                system.appShortcuts.append(entry)
            }
        }
        for (identifier, value) in services ?? [:] {
            guard let record = value as? [String: Any],
                  let text = record["key_equivalent"] as? String,
                  (record["enabled_services_menu"] as? NSNumber)?.boolValue != false,
                  var entry = entry(keyEquivalent: text) else { continue }
            // "(null) - Copy Path - runWorkflowAsService": the middle is the name.
            let parts = identifier.components(separatedBy: " - ")
            entry.name = "the service \(parts.count >= 2 ? parts[1] : identifier)"
            system.appShortcuts.append(entry)
        }

        system.hotkeys.sort { ($0.name, $0.keyCode ?? 0) < ($1.name, $1.keyCode ?? 0) }
        system.appShortcuts.sort { $0.name < $1.name }
        system.doublePresses.sort { $0.name < $1.name }
        return system
    }

    /// The modifier keys a double-press trigger names. Control and Globe mean
    /// either side; Command means the right key when the right-hand device bit is
    /// set, and either key otherwise.
    static func doublePressKeys(flags: UInt) -> Set<VoiceShortcut.ModifierKey> {
        var keys: Set<VoiceShortcut.ModifierKey> = []
        if flags & 0x40000 != 0 { keys.formUnion([.leftControl, .rightControl]) }
        if flags & 0x80000 != 0 { keys.formUnion([.leftOption, .rightOption]) }
        if flags & 0x20000 != 0 { keys.formUnion([.leftShift, .rightShift]) }
        if flags & 0x800000 != 0 { keys.insert(.function) }
        if flags & 0x100000 != 0 {
            let right = flags & 0x10 != 0, left = flags & 0x8 != 0
            if right || !left { keys.insert(.rightCommand) }
            if left || !right { keys.insert(.leftCommand) }
        }
        return keys
    }

    /// An `NSUserKeyEquivalents` string: `@` Command, `~` Option, `^` Control, `$`
    /// Shift, then the key's character. Nil for one with no modifier or no key.
    static func entry(keyEquivalent text: String) -> Entry? {
        var modifiers: VoiceShortcut.Modifiers = []
        var rest = Substring(text)
        // The last character is always the key, even when it is one of the four
        // ("@$" is Command with the $ key).
        scan: while rest.count > 1, let first = rest.first {
            switch first {
            case "@": modifiers.insert(.command)
            case "~": modifiers.insert(.option)
            case "^": modifiers.insert(.control)
            case "$": modifiers.insert(.shift)
            default: break scan
            }
            rest = rest.dropFirst()
        }
        guard rest.count == 1, !modifiers.isEmpty, let scalar = rest.unicodeScalars.first else { return nil }
        let character = String(rest).lowercased()
        if let keyCode = specialKeyCodes[scalar.value] {
            return Entry(name: "", modifiers: modifiers, keyCode: keyCode, character: nil)
        }
        let keyCode = VoiceShortcut.usKeyNames.first { $0.value.lowercased() == character }?.key
        return Entry(name: "", modifiers: modifiers, keyCode: keyCode, character: character)
    }

    /// Characters AppKit uses for keys that print nothing, to their key codes.
    static let specialKeyCodes: [UInt32: UInt16] = [
        0x20: 49, 0x09: 48, 0x0D: 36, 0x03: 76, 0x08: 51, 0x7F: 51, 0x1B: 53,
        0xF700: 126, 0xF701: 125, 0xF702: 123, 0xF703: 124,
        0x2191: 126, 0x2193: 125, 0x2190: 123, 0x2192: 124,
        0xF704: 122, 0xF705: 120, 0xF706: 99, 0xF707: 118, 0xF708: 96, 0xF709: 97,
        0xF70A: 98, 0xF70B: 100, 0xF70C: 101, 0xF70D: 109, 0xF70E: 103, 0xF70F: 111,
        0xF710: 105, 0xF711: 107, 0xF712: 113, 0xF713: 106, 0xF714: 64, 0xF715: 79,
        0xF716: 80, 0xF717: 90,
        0xF728: 117, 0xF729: 115, 0xF72B: 119, 0xF72C: 116, 0xF72D: 121,
    ]

    /// What this Mac has now. Reads preferences only; nothing here needs a
    /// permission. Safe to call from any thread.
    static func current() -> SystemShortcuts {
        func value(_ key: String, _ domain: String) -> Any? {
            CFPreferencesAppSynchronize(domain as CFString)
            return CFPreferencesCopyAppValue(key as CFString, domain as CFString)
        }
        let hotkeys = value("AppleSymbolicHotKeys", "com.apple.symbolichotkeys") as? [String: Any]

        var equivalents: [(app: String, shortcuts: [String: Any])] = []
        if let global = CFPreferencesCopyValue(
            "NSUserKeyEquivalents" as CFString, kCFPreferencesAnyApplication,
            kCFPreferencesCurrentUser, kCFPreferencesAnyHost
        ) as? [String: Any] {
            equivalents.append(("all apps", global))
        }
        // The apps with shortcuts of their own are listed by Keyboard settings.
        let apps = value("com.apple.custommenu.apps", "com.apple.universalaccess") as? [String] ?? []
        for app in apps where app != "NSGlobalDomain" {
            if let shortcuts = value("NSUserKeyEquivalents", app) as? [String: Any] {
                equivalents.append((app, shortcuts))
            }
        }
        let services = value("NSServicesStatus", "pbs") as? [String: Any]
        return parse(symbolicHotKeys: hotkeys, keyEquivalents: equivalents, services: services)
    }
}

/// Both voice shortcuts, checked against each other and the system.
struct VoiceShortcutStatus: Equatable, Sendable {
    struct Item: Equatable, Sendable {
        var shortcut: VoiceShortcut?
        var conflicts: [VoiceShortcutConflict]

        /// Set, and free of conflicts. Only such a shortcut is ever acted on.
        var usable: VoiceShortcut? { conflicts.isEmpty ? shortcut : nil }
    }

    var toggle: Item
    var hold: Item

    subscript(role: VoiceShortcutRole) -> Item {
        role == .toggle ? toggle : hold
    }

    var hasConflict: Bool { !toggle.conflicts.isEmpty || !hold.conflicts.isEmpty }

    static func evaluate(settings: VoiceSettings, system: SystemShortcuts) -> VoiceShortcutStatus {
        evaluate(toggle: settings.shortcut(for: .toggle), hold: settings.shortcut(for: .hold), system: system)
    }

    static func evaluate(toggle: VoiceShortcut?, hold: VoiceShortcut?, system: SystemShortcuts) -> VoiceShortcutStatus {
        func item(_ shortcut: VoiceShortcut?, _ role: VoiceShortcutRole) -> Item {
            guard let shortcut else { return Item(shortcut: nil, conflicts: []) }
            return Item(shortcut: shortcut, conflicts: VoiceShortcutValidator.conflicts(
                for: shortcut, role: role, system: system))
        }
        return VoiceShortcutStatus(toggle: item(toggle, .toggle), hold: item(hold, .hold))
    }

    /// The one chord that is both shortcuts, when they are the same and usable:
    /// tap it to start and stop, hold it to talk.
    var combined: VoiceShortcut? {
        guard let shortcut = toggle.usable, shortcut == hold.usable, case .chord = shortcut.trigger else { return nil }
        return shortcut
    }
}
