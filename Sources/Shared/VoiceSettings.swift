import Foundation

/// Voice typing's settings, in the input method's own preferences.
///
/// Nothing outside Obadh can change these, and Obadh itself only ever writes them
/// when the user changes one in Settings (or flips the switch in the installer).
/// In particular a conflict never rewrites a shortcut: a shortcut that collides
/// with something else is reported and held back (see `VoiceShortcutValidator`),
/// and it works again, unchanged, the moment the collision is gone.
///
/// A shortcut that was never set is not stored at all, so it follows the default;
/// one the user cleared is stored as "none" and stays cleared.
struct VoiceSettings {
    static let enabledKey = "voiceTypingEnabled"
    static let toggleShortcutKey = "voiceToggleShortcut"
    static let holdShortcutKey = "voiceHoldShortcut"

    /// On. Nothing listens and macOS is not asked for the microphone until a voice
    /// shortcut or the menu item is used, and the shortcut is a three-key chord
    /// that is not pressed by accident. A stored choice, including off, is kept.
    static let defaultEnabled = true

    /// ⌃⌥V, V for voice. Not a macOS shortcut, not a text-editing key, and not one
    /// of the ⌃⌥ keys the common window managers take. docs/voice-typing.md has the
    /// survey behind both defaults.
    static let defaultToggleShortcut = VoiceShortcut.chord(9, [.control, .option], label: "V")

    /// The same chord, held: tap ⌃⌥V to start and stop, or hold it while speaking
    /// (`VoiceShortcutMachine` tells the two apart). One shortcut to learn, and no
    /// lone modifier key, which not every keyboard has and which sits under other
    /// shortcuts.
    static let defaultHoldShortcut = defaultToggleShortcut

    static func defaultShortcut(for role: VoiceShortcutRole) -> VoiceShortcut {
        switch role {
        case .toggle: defaultToggleShortcut
        case .hold: defaultHoldShortcut
        }
    }

    static func key(for role: VoiceShortcutRole) -> String {
        switch role {
        case .toggle: toggleShortcutKey
        case .hold: holdShortcutKey
        }
    }

    let defaults: UserDefaults

    /// The input method's domain, from whichever process asks: the input method
    /// owns it as `.standard`, the installer opens it by name.
    static func shared() -> VoiceSettings {
        if Bundle.main.bundleIdentifier == ReleaseIdentity.inputMethodBundleIdentifier {
            return VoiceSettings(defaults: .standard)
        }
        return VoiceSettings(defaults: UserDefaults(suiteName: ReleaseIdentity.inputMethodBundleIdentifier) ?? .standard)
    }

    var isEnabled: Bool {
        get { defaults.object(forKey: Self.enabledKey) as? Bool ?? Self.defaultEnabled }
        nonmutating set { defaults.set(newValue, forKey: Self.enabledKey) }
    }

    /// The shortcut for `role`: what the user set, the default if they never set
    /// one (or the stored value cannot be read), or nil if they cleared it.
    func shortcut(for role: VoiceShortcutRole) -> VoiceShortcut? {
        guard let stored = defaults.object(forKey: Self.key(for: role)) else {
            return Self.defaultShortcut(for: role)
        }
        if let plist = stored as? [String: Any], plist["kind"] as? String == "none" { return nil }
        return VoiceShortcut(propertyList: stored) ?? Self.defaultShortcut(for: role)
    }

    /// Stores exactly what was chosen, the default included, so a later change of
    /// the default cannot move a shortcut the user picked.
    func setShortcut(_ shortcut: VoiceShortcut?, for role: VoiceShortcutRole) {
        defaults.set(shortcut?.propertyList ?? ["kind": "none"], forKey: Self.key(for: role))
    }

    /// Back to following the default.
    func resetShortcut(for role: VoiceShortcutRole) {
        defaults.removeObject(forKey: Self.key(for: role))
    }

    /// Whether the user has chosen this shortcut themselves.
    func isCustomized(_ role: VoiceShortcutRole) -> Bool {
        defaults.object(forKey: Self.key(for: role)) != nil
    }
}
