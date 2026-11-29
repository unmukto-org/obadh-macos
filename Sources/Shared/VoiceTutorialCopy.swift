import Foundation

/// The one sentence that says how to use voice typing with the shortcuts as they
/// are set on this Mac. Settings, the installer and the note shown after an update
/// all say it, so it is written once.
enum VoiceTutorialCopy {
    /// Nil when no shortcut can be used (both cleared, or both paused by a
    /// conflict): the menu item is then the only way in, and the caller says so.
    static func usage(_ status: VoiceShortcutStatus) -> String? {
        if let both = status.combined {
            return "Tap \(both.displayString) to start and stop, or hold it while you speak."
        }
        switch (status.toggle.usable, status.hold.usable) {
        case (let toggle?, let hold?):
            return "Press \(toggle.displayString) to start and stop, or hold \(hold.displayString) while you speak."
        case (let toggle?, nil):
            return "Press \(toggle.displayString) to start and stop."
        case (nil, let hold?):
            return "Hold \(hold.displayString) while you speak."
        case (nil, nil):
            return nil
        }
    }
}
