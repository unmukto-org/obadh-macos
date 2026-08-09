import Foundation
import Testing

private final class FakeEngine: BanglaTypingEngine {
    var transliterations: [String: String] = [:]
    func transliterate(_ input: String) -> String { transliterations[input] ?? input }
    func compositionSuggestions(for romanInput: String, limit: Int) -> [String] { [] }
    func autosuggestSuggestions(for context: String, limit: Int) -> [String] { [] }
}

/// Arming a correction moves the bar's highlight, which is the whole mechanism: the
/// highlight already means "this is what space inserts", so what these guard is that
/// it never points somewhere the user cannot see or did not agree to.
struct AutoInsertArmingTests {
    /// The real মানুস → মানুষ case: a rare lexicon word beaten by a far commoner one
    /// through the consonant-confusion channel.
    private static let manush = DetailedCorrection(
        text: "মানুষ",
        source: DetailedCorrection.Source.consonantConfusion,
        editCost: 3,
        romanRepairCost: nil,
        frequency: 95_278
    )

    private func armedSession(
        candidates: [String] = ["মানুস", "মানুষ", "মানুশ"],
        corrections: [DetailedCorrection] = [manush],
        baselineFrequency: UInt64 = 49,
        isProtected: @escaping (String) -> Bool = { _ in false },
        moveSelectionBy: Int = 0
    ) -> CompositionSession {
        let engine = FakeEngine()
        engine.transliterations = ["manus": "মানুস"]
        let session = CompositionSession(engine: engine, candidateLimit: { 5 })
        for character in "manus" { session.append(character) }
        session.mergeCandidates(candidates, generation: session.generation)
        if moveSelectionBy != 0 { session.moveSelection(by: moveSelectionBy) }
        session.armAutoInsert(
            baselineFrequency: baselineFrequency,
            corrections: corrections,
            isProtected: isProtected
        )
        return session
    }

    @Test func highlightsTheCorrectionSoTheBarShowsWhatSpaceWillInsert() {
        let session = armedSession()
        #expect(session.selected == "মানুষ")
        #expect(session.armedCorrection == "মানুষ")
        // The underlined preview still shows what was actually typed.
        #expect(session.baseline == "মানুস")
    }

    @Test func commitsTheCorrection() {
        let session = armedSession()
        #expect(session.takeCommit() == "মানুষ")
    }

    /// One press of the left arrow is the whole escape hatch, so it has to work.
    @Test func theArrowKeysTakeItBack() {
        let session = armedSession()
        session.moveSelection(by: -1)
        #expect(session.selected == "মানুস")
        #expect(session.takeCommit() == "মানুস")
    }

    @Test func leavesAWordTheUserHasProtectedAlone() {
        let session = armedSession(isProtected: { $0 == "মানুস" })
        #expect(session.armedCorrection == nil)
        #expect(session.selected == "মানুস")
    }

    @Test func doesNotArmACorrectionTheUserHasProtectedAgainst() {
        let session = armedSession(isProtected: { $0 == "মানুষ" })
        #expect(session.armedCorrection == nil)
        #expect(session.selected == "মানুস")
    }

    /// A fetch can land after the user has already chosen. It must not move the
    /// highlight out from under them.
    @Test func neverOverridesAChoiceTheUserAlreadyMade() {
        let session = armedSession(moveSelectionBy: 2)
        #expect(session.armedCorrection == nil)
        #expect(session.selected == "মানুশ")
    }

    /// The highlight can only point at a row of the bar, so a correction the bar is
    /// not showing must not arm.
    @Test func willNotArmAWordTheBarIsNotShowing() {
        let session = armedSession(candidates: ["মানুস", "মানুশ"])
        #expect(session.armedCorrection == nil)
        #expect(session.selected == "মানুস")
    }

    /// The gate's own rules still apply. A correction too rare to trust must not fire
    /// even though everything else about it looks right.
    @Test func respectsTheGateOnAnUntrustworthyCorrection() {
        let rare = DetailedCorrection(
            text: "মানুষ",
            source: DetailedCorrection.Source.consonantConfusion,
            editCost: 3,
            romanRepairCost: nil,
            frequency: AutoInsertGate.correctionFrequencyFloor - 1
        )
        let session = armedSession(corrections: [rare])
        #expect(session.armedCorrection == nil)
    }

    /// A completion is not a typo fix, so it must never be inserted for the user.
    @Test func neverArmsACompletionChannel() {
        let completion = DetailedCorrection(
            text: "মানুষ",
            source: DetailedCorrection.Source.prefixCompletion,
            editCost: 1,
            romanRepairCost: nil,
            frequency: 95_278
        )
        let session = armedSession(corrections: [completion])
        #expect(session.armedCorrection == nil)
    }

    @Test func theNextKeystrokeDisarms() {
        let session = armedSession()
        #expect(session.armedCorrection != nil)
        session.append("h")
        #expect(session.armedCorrection == nil)
        #expect(session.selectedIndex == 0)
    }
}

/// Evidence-based word protection, ported from obadh-ios. A one-off typo must not
/// immunise itself, and a word the user insists on must stop being corrected.
@Suite(.serialized)
struct LearnedWordStoreTests {
    private func store(now: @escaping @Sendable () -> Date = { Date() }) -> LearnedWordStore {
        let defaults = UserDefaults(suiteName: "obadh.tests.learnedwords")!
        defaults.removePersistentDomain(forName: "obadh.tests.learnedwords")
        return LearnedWordStore(defaults: defaults, now: now)
    }

    @Test func anUnknownWordStartsUnprotected() {
        #expect(!store().isProtected("নাসসায়োম"))
    }

    @Test func takingBackACorrectionProtectsAtOnce() {
        let store = store()
        store.reinforce("নাসসায়োম", signal: .explicitKeep)
        #expect(store.isProtected("নাসসায়োম"))
    }

    /// The point of the weak signal: one typo must not protect itself.
    @Test func oneOrTwoOrdinaryUsesAreNotEnough() {
        let store = store()
        store.reinforce("ভুল", signal: .commit)
        #expect(!store.isProtected("ভুল"))
        store.reinforce("ভুল", signal: .commit)
        #expect(!store.isProtected("ভুল"))
    }

    @Test func threeOrdinaryUsesCrossTheLine() {
        let store = store()
        for _ in 0..<3 { store.reinforce("অবাধ", signal: .commit) }
        #expect(store.isProtected("অবাধ"))
    }

    /// Evidence decays, so a word left unused for long enough stops being protected
    /// and the store does not fill with words the user has moved on from.
    @Test func protectionFadesAfterMonthsOfDisuse() {
        let start = Date(timeIntervalSinceReferenceDate: 0)
        nonisolated(unsafe) var clock = start
        let store = store(now: { clock })
        store.reinforce("পুরনো", signal: .explicitKeep)
        #expect(store.isProtected("পুরনো"))

        // Two half-lives (30 days each) pulls an explicit keep back under threshold.
        clock = start.addingTimeInterval(61 * 24 * 60 * 60)
        #expect(!store.isProtected("পুরনো"))
    }

    @Test func clearingForgetsEverything() {
        let store = store()
        store.reinforce("শব্দ", signal: .explicitKeep)
        store.clear()
        #expect(!store.isProtected("শব্দ"))
        #expect(store.protectedWords().isEmpty)
    }
}
