import Foundation

/// Whether the person using this Mac still has to be told about voice typing.
///
/// Someone who installs Obadh sees voice typing in the installer. Someone whose
/// Obadh updated itself from a version without it has seen nothing, so the input
/// method tells them once (`WhatsNewPresenter`). This is the record that keeps
/// that to once: the newest version whose news has been shown, in the input
/// method's preferences.
///
/// No version before 1.2 wrote that record, so its absence alone cannot tell an
/// update from a new install. What can: an earlier version leaves other things in
/// the same preferences (its update checks at the least, from the first time the
/// input method was activated), and a new install has none of them yet.
struct WhatsNew {
    static let seenVersionKey = "whatsNewSeenVersion"

    /// The release that added voice typing.
    static let voiceTypingVersion = ReleaseVersion("1.2")!

    /// Keys only a version that has already run would have written. Voice typing's
    /// own keys are not among them: the installer writes those on a new install.
    static let earlierUseKeys = [
        UpdateDefaults.attemptedAtKey, UpdateDefaults.checkedAtKey, UpdateDefaults.automaticChecksKey,
        UpdateDefaults.availableVersionKey, UpdateDefaults.notifiedVersionKey,
        "candidateBarEnabled", "candidateCount", "autoInsertEnabled", "learnedWords",
    ]

    let defaults: UserDefaults

    /// The input method's domain, from whichever process asks.
    static func shared() -> WhatsNew {
        if Bundle.main.bundleIdentifier == ReleaseIdentity.inputMethodBundleIdentifier {
            return WhatsNew(defaults: .standard)
        }
        return WhatsNew(defaults: UserDefaults(suiteName: ReleaseIdentity.inputMethodBundleIdentifier) ?? .standard)
    }

    var seenVersion: ReleaseVersion? {
        defaults.string(forKey: Self.seenVersionKey).flatMap { ReleaseVersion($0) }
    }

    var hasEarlierUse: Bool {
        Self.earlierUseKeys.contains { defaults.object(forKey: $0) != nil }
    }

    /// Records that the news up to `version` has been shown, or needs no showing.
    /// Never moves the record backwards.
    func markSeen(_ version: ReleaseVersion) {
        if let seen = seenVersion, seen >= version { return }
        defaults.set(version.description, forKey: Self.seenVersionKey)
    }

    /// Whether the input method, running `version`, owes an announcement of voice
    /// typing. Asked once, when the input method is first activated and before it
    /// writes anything of its own.
    ///
    /// A new install owes none, and is recorded as up to date on the spot, so that
    /// what it goes on to write is never read as earlier use.
    func owesVoiceAnnouncement(running version: ReleaseVersion?) -> Bool {
        guard let version, version >= Self.voiceTypingVersion else { return false }
        if let seen = seenVersion { return seen < Self.voiceTypingVersion }
        if hasEarlierUse { return true }
        markSeen(version)
        return false
    }
}
