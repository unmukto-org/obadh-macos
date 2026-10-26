import Foundation

/// What the input method and the updater know about updates, kept in the input
/// method's own preferences domain so there is one record and both read the same
/// thing.
///
/// The input method reads it to decide when the updater is due and whether its menu
/// and Settings should offer an update; the updater writes it after each check.
/// Neither trusts it for anything that matters: a version here only decides what is
/// offered, and whatever is installed is verified from scratch first.
struct UpdateDefaults {
    static let automaticChecksKey = "automaticUpdateChecks"
    static let checkedAtKey = "updateCheckedAt"
    static let attemptedAtKey = "updateCheckAttemptedAt"
    static let availableVersionKey = "availableUpdateVersion"
    static let notifiedVersionKey = "notifiedUpdateVersion"

    /// On. Updates are how fixes reach people, and a check sends nothing but the
    /// request itself.
    static let defaultAutomaticChecks = true

    let defaults: UserDefaults

    /// The input method's domain, from whichever process asks. The input method
    /// itself owns it as `.standard`; any other process opens it by name.
    static func shared() -> UpdateDefaults {
        if Bundle.main.bundleIdentifier == ReleaseIdentity.inputMethodBundleIdentifier {
            return UpdateDefaults(defaults: .standard)
        }
        return UpdateDefaults(defaults: UserDefaults(suiteName: ReleaseIdentity.inputMethodBundleIdentifier) ?? .standard)
    }

    var automaticChecks: Bool {
        defaults.object(forKey: Self.automaticChecksKey) as? Bool ?? Self.defaultAutomaticChecks
    }

    /// When a check last reached GitHub and got an answer.
    var checkedAt: Date? {
        get { defaults.object(forKey: Self.checkedAtKey) as? Date }
        nonmutating set { defaults.set(newValue, forKey: Self.checkedAtKey) }
    }

    /// When the input method last started a background check, answered or not.
    var attemptedAt: Date? {
        get { defaults.object(forKey: Self.attemptedAtKey) as? Date }
        nonmutating set { defaults.set(newValue, forKey: Self.attemptedAtKey) }
    }

    /// The newest release the last check found, when it was newer than what was
    /// installed. Cleared when there is nothing newer.
    var availableVersion: ReleaseVersion? {
        get { defaults.string(forKey: Self.availableVersionKey).flatMap { ReleaseVersion($0) } }
        nonmutating set { defaults.set(newValue?.description, forKey: Self.availableVersionKey) }
    }

    /// The release a notification was last posted for, so each one is announced
    /// once rather than every day until it is installed.
    var notifiedVersion: ReleaseVersion? {
        get { defaults.string(forKey: Self.notifiedVersionKey).flatMap { ReleaseVersion($0) } }
        nonmutating set { defaults.set(newValue?.description, forKey: Self.notifiedVersionKey) }
    }

    /// An update worth offering to a process running `current`: one that was found
    /// and is newer. After the update installs, the new version is `current`, and
    /// this goes quiet without anyone having to clear it.
    func offer(over current: ReleaseVersion?) -> ReleaseVersion? {
        guard let available = availableVersion, let current, available > current else { return nil }
        return available
    }
}

/// When a background check is due.
///
/// Once a day after a check that got an answer. A check that did not, offline or
/// rate-limited, is retried no sooner than an hour after it was started, because
/// the input method is activated on every switch between apps and must not start
/// the updater each time.
enum UpdateSchedule {
    static let checkInterval: TimeInterval = 24 * 60 * 60
    static let retryInterval: TimeInterval = 60 * 60

    static func isDue(now: Date, checkedAt: Date?, attemptedAt: Date?) -> Bool {
        // A time in the future means the clock was set back. It is treated as long
        // ago, or a wrong clock could stop checks for as long as it stays wrong.
        func isRecent(_ date: Date?, within interval: TimeInterval) -> Bool {
            guard let date else { return false }
            let elapsed = now.timeIntervalSince(date)
            return elapsed >= 0 && elapsed < interval
        }
        if isRecent(checkedAt, within: checkInterval) { return false }
        if isRecent(attemptedAt, within: retryInterval) { return false }
        return true
    }
}
