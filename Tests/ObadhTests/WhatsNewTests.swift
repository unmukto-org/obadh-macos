import Foundation
import Testing

/// The announcement of voice typing after an update: owed once to someone who
/// updated, never to someone who installed, and never twice.
struct WhatsNewTests {
    private let v11 = ReleaseVersion("1.1")!
    private let v12 = ReleaseVersion("1.2")!
    private let v13 = ReleaseVersion("1.3")!

    /// What 1.1 leaves in the preferences of anyone who has typed with it: at the
    /// least, when it last started a check for updates.
    private func updatedFrom11(_ scratch: ScratchDefaults) {
        scratch.defaults.set(Date(timeIntervalSinceNow: -3600), forKey: UpdateDefaults.attemptedAtKey)
    }

    @Test func aNewInstallOwesNothingAndIsRecordedAsUpToDate() {
        let scratch = ScratchDefaults()
        let state = WhatsNew(defaults: scratch.defaults)
        #expect(!state.owesVoiceAnnouncement(running: v12))
        #expect(state.seenVersion == v12)
        // What it writes afterwards is not mistaken for earlier use.
        updatedFrom11(scratch)
        #expect(!state.owesVoiceAnnouncement(running: v12))
        #expect(!WhatsNew(defaults: scratch.defaults).owesVoiceAnnouncement(running: v13))
    }

    @Test(arguments: [
        UpdateDefaults.attemptedAtKey, UpdateDefaults.checkedAtKey, UpdateDefaults.automaticChecksKey,
        ObadhPreferences.candidateBarEnabledKey, ObadhPreferences.candidateCountKey,
        ObadhPreferences.autoInsertEnabledKey, "learnedWords",
    ])
    func anythingAnEarlierVersionWroteMeansAnUpdate(key: String) {
        let scratch = ScratchDefaults()
        scratch.defaults.set(true, forKey: key)
        let state = WhatsNew(defaults: scratch.defaults)
        #expect(state.hasEarlierUse)
        #expect(state.owesVoiceAnnouncement(running: v12))
        // Asking does not settle it: it stays owed until it is shown.
        #expect(state.seenVersion == nil)
        #expect(state.owesVoiceAnnouncement(running: v12))
    }

    /// The installer's own voice screen writes the switch. That is not earlier use.
    @Test func whatTheInstallerWritesOnANewInstallIsNotEarlierUse() {
        let scratch = ScratchDefaults()
        scratch.settings.isEnabled = false
        scratch.settings.setShortcut(.chord(Key.d, [.control, .option]), for: .toggle)
        #expect(!WhatsNew(defaults: scratch.defaults).hasEarlierUse)
        #expect(!WhatsNew(defaults: scratch.defaults).owesVoiceAnnouncement(running: v12))
    }

    @Test func onceSeenItIsNeverOwedAgain() {
        let scratch = ScratchDefaults()
        updatedFrom11(scratch)
        let state = WhatsNew(defaults: scratch.defaults)
        #expect(state.owesVoiceAnnouncement(running: v12))
        state.markSeen(v12)
        #expect(!state.owesVoiceAnnouncement(running: v12))
        // Not after a restart, and not after the next update.
        #expect(!WhatsNew(defaults: UserDefaults(suiteName: scratch.name)!).owesVoiceAnnouncement(running: v12))
        #expect(!WhatsNew(defaults: UserDefaults(suiteName: scratch.name)!).owesVoiceAnnouncement(running: v13))
    }

    /// Updating with the installer: its voice screen is the introduction.
    @Test func theInstallerHavingShownItSettlesIt() {
        let scratch = ScratchDefaults()
        updatedFrom11(scratch)
        WhatsNew(defaults: scratch.defaults).markSeen(v12)
        #expect(!WhatsNew(defaults: scratch.defaults).owesVoiceAnnouncement(running: v12))
    }

    @Test func theRecordNeverMovesBackwardsAndBadValuesAreIgnored() {
        let scratch = ScratchDefaults()
        let state = WhatsNew(defaults: scratch.defaults)
        state.markSeen(v13)
        state.markSeen(v12)
        #expect(state.seenVersion == v13)
        scratch.defaults.set("not a version", forKey: WhatsNew.seenVersionKey)
        #expect(state.seenVersion == nil)
    }

    @Test func aVersionWithoutVoiceTypingOrAnUnknownOneOwesNothingAndWritesNothing() {
        let scratch = ScratchDefaults()
        updatedFrom11(scratch)
        let state = WhatsNew(defaults: scratch.defaults)
        #expect(!state.owesVoiceAnnouncement(running: v11))
        #expect(!state.owesVoiceAnnouncement(running: nil))
        #expect(state.seenVersion == nil)
        let fresh = ScratchDefaults()
        #expect(!WhatsNew(defaults: fresh.defaults).owesVoiceAnnouncement(running: nil))
        #expect(WhatsNew(defaults: fresh.defaults).seenVersion == nil)
    }
}

/// When the card appears.
struct WhatsNewPresenterTests {
    private final class Stage: @unchecked Sendable {
        let scratch = ScratchDefaults()
        var version: ReleaseVersion? = ReleaseVersion("1.2")
        var busy = false
        var blocked = false
        var shown = 0
        var timers: [(delay: TimeInterval, work: () -> Void, cancelled: Bool)] = []

        func presenter() -> WhatsNewPresenter {
            WhatsNewPresenter(
                state: { WhatsNew(defaults: self.scratch.defaults) },
                runningVersion: { self.version },
                isBlocked: { self.blocked },
                present: { self.shown += 1 },
                schedule: { delay, work in
                    let index = self.timers.count
                    self.timers.append((delay, work, false))
                    return { self.timers[index].cancelled = true }
                }
            )
        }

        /// Every timer still standing fires.
        func fire() {
            for index in timers.indices where !timers[index].cancelled {
                timers[index].cancelled = true
                timers[index].work()
            }
        }

        var standing: Int { timers.filter { !$0.cancelled }.count }
        func update() { scratch.defaults.set(Date(), forKey: UpdateDefaults.attemptedAtKey) }
    }

    @Test func afterAnUpdateTheCardAppearsOnceAtAQuietMoment() {
        let stage = Stage()
        stage.update()
        let presenter = stage.presenter()
        presenter.inputMethodActivated(isBusy: { stage.busy })
        #expect(stage.shown == 0, "not at the instant of activation")
        #expect(stage.timers.last?.delay == WhatsNewPresenter.quietTime)
        stage.fire()
        #expect(stage.shown == 1)
        #expect(WhatsNew(defaults: stage.scratch.defaults).seenVersion == ReleaseVersion("1.2"))

        // Never again: not on later activations or pauses...
        for _ in 0..<5 {
            presenter.inputMethodActivated(isBusy: { false })
            presenter.quietMoment(isBusy: { false })
            stage.fire()
        }
        #expect(stage.shown == 1)
        // ...and not after the input method restarts.
        let restarted = stage.presenter()
        restarted.inputMethodActivated(isBusy: { false })
        stage.fire()
        #expect(stage.shown == 1)
        #expect(!restarted.isPending)
    }

    @Test func aNewInstallNeverSeesIt() {
        let stage = Stage()
        let presenter = stage.presenter()
        presenter.inputMethodActivated(isBusy: { false })
        // The input method then writes its own things, as it does on activation.
        stage.update()
        presenter.inputMethodActivated(isBusy: { false })
        presenter.quietMoment(isBusy: { false })
        stage.fire()
        #expect(stage.shown == 0)
        #expect(stage.timers.isEmpty, "nothing is even scheduled")
        let restarted = stage.presenter()
        restarted.inputMethodActivated(isBusy: { false })
        stage.fire()
        #expect(stage.shown == 0)
    }

    /// Mid-word, or mid-dictation, it waits. Each commit offers another pause.
    @Test func itWaitsWhileAWordIsBeingTyped() {
        let stage = Stage()
        stage.update()
        let presenter = stage.presenter()
        stage.busy = true
        presenter.inputMethodActivated(isBusy: { stage.busy })
        stage.fire()
        #expect(stage.shown == 0)
        #expect(presenter.isPending)
        #expect(WhatsNew(defaults: stage.scratch.defaults).seenVersion == nil, "not recorded until shown")

        // Word after word, typed without a pause: each commit restarts the wait.
        presenter.quietMoment(isBusy: { stage.busy })
        presenter.quietMoment(isBusy: { stage.busy })
        #expect(stage.standing == 1)
        stage.fire()
        #expect(stage.shown == 0)

        // A pause with nothing being typed.
        stage.busy = false
        presenter.quietMoment(isBusy: { stage.busy })
        stage.fire()
        #expect(stage.shown == 1)
    }

    @Test func itWaitsWhileTheInstallerOrUpdaterIsInFrontAndWhenTheFieldGoesAway() {
        let stage = Stage()
        stage.update()
        let presenter = stage.presenter()
        stage.blocked = true
        presenter.inputMethodActivated(isBusy: { false })
        stage.fire()
        #expect(stage.shown == 0 && presenter.isPending)

        stage.blocked = false
        presenter.inputMethodActivated(isBusy: { false })
        presenter.inputMethodDeactivated()
        #expect(stage.standing == 0)
        stage.fire()
        #expect(stage.shown == 0)

        presenter.inputMethodActivated(isBusy: { false })
        stage.fire()
        #expect(stage.shown == 1)
    }

    /// The decision is made once, from what was there at the first activation.
    @Test func theDecisionIsMadeOnTheFirstActivationOnly() {
        let stage = Stage()
        let presenter = stage.presenter()
        presenter.inputMethodActivated(isBusy: { false })
        #expect(!presenter.isPending)
        stage.scratch.defaults.removeObject(forKey: WhatsNew.seenVersionKey)
        stage.update()
        presenter.inputMethodActivated(isBusy: { false })
        #expect(!presenter.isPending)
    }

    /// The tests' own process is not the input method: the shared presenter reads
    /// and writes nothing here, so running the tests cannot touch a real install.
    @Test func theSharedPresenterIsInertOutsideTheInputMethod() {
        WhatsNewPresenter.shared.inputMethodActivated(isBusy: { false })
        #expect(!WhatsNewPresenter.shared.isPending)
    }

    @Test func theCardSitsInsideTheTopRightCornerOfTheScreen() {
        let visible = CGRect(x: 0, y: 40, width: 1440, height: 835)
        let frame = WhatsNewCardController.frame(size: CGSize(width: 340, height: 120), in: visible)
        #expect(visible.contains(frame))
        #expect(frame.maxX == visible.maxX - 16 && frame.maxY == visible.maxY - 16)
    }
}
