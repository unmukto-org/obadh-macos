import Foundation

/// Tells someone whose Obadh has just updated that it now has voice typing: once,
/// and not while they are in the middle of a word.
///
/// The decision is made the first time the input method is activated after it
/// starts. If an announcement is owed, it waits for a quiet moment: a second in
/// which the input method is active and nothing is being typed or dictated. Then a
/// small card appears in a corner of the screen (`WhatsNewCard`). The card never
/// takes focus, so typing goes on under it. It is recorded as shown the moment it
/// appears, so it can never appear again, whatever happens to it or to the process
/// afterwards.
///
/// Main-thread-confined, like the controller that calls it. Everything it touches
/// is passed in, so the tests drive it with a hand-stepped timer.
final class WhatsNewPresenter: @unchecked Sendable {
    static let shared = WhatsNewPresenter(
        state: { .shared() },
        // Only the input method itself has news to give. Any other process that
        // compiles this (the tests) gets no version, so nothing is read, written
        // or shown.
        runningVersion: {
            Bundle.main.bundleIdentifier == ReleaseIdentity.inputMethodBundleIdentifier
                ? UpdaterLauncher.runningVersion : nil
        },
        // Not while an installer or the updater is in front: their own windows are
        // the place for news then.
        isBlocked: { WhatsNewCardController.isSetupInFront },
        present: { WhatsNewCardController.shared.show() },
        schedule: { delay, work in
            // Fired on the main run loop, which is where it was made.
            nonisolated(unsafe) let work = work
            let timer = Timer(timeInterval: delay, repeats: false) { _ in work() }
            RunLoop.main.add(timer, forMode: .common)
            return { timer.invalidate() }
        }
    )

    /// How long the input method must be idle before the card may appear.
    static let quietTime: TimeInterval = 1.0

    private let state: () -> WhatsNew
    private let runningVersion: () -> ReleaseVersion?
    private let isBlocked: () -> Bool
    private let present: () -> Void
    private let schedule: (TimeInterval, @escaping () -> Void) -> () -> Void

    private var decided = false
    private(set) var isPending = false
    private var cancelTimer: (() -> Void)?

    init(
        state: @escaping () -> WhatsNew,
        runningVersion: @escaping () -> ReleaseVersion?,
        isBlocked: @escaping () -> Bool = { false },
        present: @escaping () -> Void,
        schedule: @escaping (TimeInterval, @escaping () -> Void) -> () -> Void
    ) {
        self.state = state
        self.runningVersion = runningVersion
        self.isBlocked = isBlocked
        self.present = present
        self.schedule = schedule
    }

    /// The input method was activated in a text field. Must be called before
    /// anything else writes to the preferences in that activation: the first call
    /// decides whether this is an update, from what is already there.
    func inputMethodActivated(isBusy: @escaping () -> Bool) {
        if !decided {
            decided = true
            isPending = state().owesVoiceAnnouncement(running: runningVersion())
        }
        quietMoment(isBusy: isBusy)
    }

    /// A word was just committed, or a dictation ended: a pause may follow.
    func quietMoment(isBusy: @escaping () -> Bool) {
        guard isPending else { return }
        cancelTimer?()
        cancelTimer = schedule(Self.quietTime) { [weak self] in
            self?.showIfQuiet(isBusy: isBusy)
        }
    }

    /// The field went away. The card waits for the next one.
    func inputMethodDeactivated() {
        cancelTimer?()
        cancelTimer = nil
    }

    private func showIfQuiet(isBusy: () -> Bool) {
        cancelTimer = nil
        // Typing or dictating again already: the next pause will do.
        guard isPending, !isBusy(), !isBlocked() else { return }
        isPending = false
        // Recorded first. If showing fails, it is not tried again: once, or never.
        if let version = runningVersion() { state().markSeen(version) }
        present()
    }
}
