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
        corrections: [DetailedCorrection] = [Self.manush],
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
        session.applyCorrections(
            baselineFrequency: baselineFrequency,
            corrections: corrections,
            allowsTypoCorrection: true,
            isProtected: isProtected
        )
        return session
    }

    /// `a` is আ and `ab` is আব as typed, and `Nar` is ণার on purpose; a
    /// confident correction arms nothing for them.
    @Test(arguments: [("a", "আ", "এ", false), ("ab", "আব", "এবং", false), ("abr", "আবর", "আবার", true), ("Nar", "ণার", "নার", false)])
    func neverArmsAOneOrTwoLetterWord(roman: String, baseline: String, correction: String, arms: Bool) {
        let engine = FakeEngine()
        engine.transliterations = [roman: baseline]
        let session = CompositionSession(engine: engine, candidateLimit: { 5 })
        for character in roman { session.append(character) }
        session.mergeCandidates([baseline, correction], generation: session.generation)
        session.applyCorrections(
            baselineFrequency: 0,
            corrections: [DetailedCorrection(
                text: correction, source: DetailedCorrection.Source.transliteration,
                editCost: 0, romanRepairCost: nil, frequency: 50_000, confidence: 990
            )],
            allowsTypoCorrection: true,
            isProtected: { _ in false }
        )
        #expect(session.armedCorrection == (arms ? correction : nil))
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

    /// The Settings toggle. Typo correction waits on it; loanword promotion does
    /// not, which is what `LoanwordPromotionTests` covers.
    @Test func armsNothingWhenAutocorrectIsOff() {
        let engine = FakeEngine()
        engine.transliterations = ["manus": "মানুস"]
        let session = CompositionSession(engine: engine, candidateLimit: { 5 })
        for character in "manus" { session.append(character) }
        session.mergeCandidates(["মানুস", "মানুষ"], generation: session.generation)
        session.applyCorrections(
            baselineFrequency: 49,
            corrections: [Self.manush],
            allowsTypoCorrection: false,
            isProtected: { _ in false }
        )
        #expect(session.armedCorrection == nil)
        #expect(session.selected == "মানুস")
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

    /// Space on an armed correction holds it, so backspace can still restore the
    /// typed word.
    @Test func spaceHoldsAnArmedCorrection() {
        let session = armedSession()
        let held = session.holdChangedWord()
        #expect(held == CompositionSession.HeldWord(word: "মানুষ", typed: "মানুস", typedRoman: "manus"))
        #expect(held?.inserted == "মানুষ ")
        #expect(!session.isActive)
        #expect(session.heldWord == held)
        #expect(session.takeHeldWord() == held)
        #expect(session.heldWord == nil)
    }

    /// Taking the correction back with the arrow keys is a choice, and a choice
    /// commits at once.
    @Test func aWordTheUserChoseIsNotHeld() {
        let session = armedSession()
        session.moveSelection(by: -1)
        #expect(session.holdChangedWord() == nil)
        #expect(session.isActive)
        #expect(session.takeCommit() == "মানুস")
    }

    @Test func nothingIsHeldWithoutAnArmedCorrection() {
        let session = armedSession(isProtected: { $0 == "মানুস" })
        #expect(session.holdChangedWord() == nil)
        #expect(session.heldWord == nil)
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

/// An English word typed in Roman is not a typo to be corrected: it is a word with
/// a Bangla spelling, and the pair the user chooses between is that spelling and
/// the English itself. Transliterating it letter by letter (`school` to সছঅল) is
/// the one thing they never mean, so it goes behind both.
struct LoanwordPromotionTests {
    /// The real `school` case, as the engine reports it: matched exactly on the
    /// Roman side (repair cost 0), a common word, against a baseline that is not a
    /// word at all. Its Bangla-side edit cost of 6 is why the typo gate never fired.
    private static let school = DetailedCorrection(
        text: "স্কুল",
        source: DetailedCorrection.Source.englishLoanwordExact,
        editCost: 6,
        romanRepairCost: 0,
        frequency: 48_129
    )

    private func session(
        corrections: [DetailedCorrection] = [school],
        baselineFrequency: UInt64 = 0,
        isProtected: @escaping (String) -> Bool = { _ in false }
    ) -> CompositionSession {
        let engine = FakeEngine()
        engine.transliterations = ["school": "সছঅল"]
        let session = CompositionSession(engine: engine, candidateLimit: { 5 })
        for character in "school" { session.append(character) }
        session.mergeCandidates(["সছঅল", "স্কুল", "এসেছিল"], generation: session.generation)
        session.applyCorrections(
            baselineFrequency: baselineFrequency,
            corrections: corrections,
            allowsTypoCorrection: true,
            isProtected: isProtected
        )
        return session
    }

    @Test func putsTheBanglaFirstAndTheEnglishSecond() {
        let bar = session().candidates
        #expect(bar.first == "স্কুল")
        #expect(bar.dropFirst().first == "school")
    }

    /// A promoted loanword is a changed word too, so space holds it.
    @Test func spaceHoldsThePromotedLoanword() {
        let held = session().holdChangedWord()
        #expect(held?.word == "স্কুল")
        #expect(held?.typed == "সছঅল")
    }

    @Test func spaceInsertsTheBangla() {
        let composed = session()
        #expect(composed.selected == "স্কুল")
        #expect(composed.takeCommit() == "স্কুল")
    }

    /// One press of the right arrow is how the English itself is typed, with no
    /// switch of input source.
    @Test func theArrowKeysReachTheEnglish() {
        let composed = session()
        composed.moveSelection(by: 1)
        #expect(composed.takeCommit() == "school")
    }

    /// Nothing is taken away: the engine's own output is still there to choose.
    @Test func keepsTheDeterministicTransliteration() {
        let composed = session()
        #expect(composed.candidates.contains("সছঅল"))
        // And it stays the underlined preview, so the inline text still matches the
        // engine while the bar offers the word.
        #expect(composed.baseline == "সছঅল")
    }

    @Test func leavesAWordTheUserHasProtectedAlone() {
        let composed = session(isProtected: { $0 == "স্কুল" })
        #expect(composed.candidates.first == "সছঅল")
        #expect(composed.armedCorrection == nil)
    }

    /// A Roman spelling that is itself a common Bangla word is not overridden: the
    /// same frequency-ratio rule the typo gate uses.
    @Test func leavesACommonBaselineAlone() {
        let composed = session(baselineFrequency: 40_000)
        #expect(composed.candidates.first == "সছঅল")
        #expect(composed.armedCorrection == nil)
    }

    /// Fuzzy loanword matches are guesses, not the word typed, so they stay where
    /// the engine ranked them.
    @Test func promotesOnlyExactMatches() {
        let fuzzy = DetailedCorrection(
            text: "স্কুল",
            source: DetailedCorrection.Source.englishLoanwordFuzzy,
            editCost: 6,
            romanRepairCost: 1,
            frequency: 48_129
        )
        let composed = session(corrections: [fuzzy])
        #expect(composed.candidates.first == "সছঅল")
        #expect(composed.armedCorrection == nil)
    }
}

/// The learned transliteration channel (source 12) is judged on its own calibrated
/// confidence rather than edit costs, with the same thresholds as obadh-ios.
struct TransliterationGateTests {
    private func record(confidence: UInt16?, frequency: UInt64 = 21_081) -> DetailedCorrection {
        DetailedCorrection(
            text: "বন্ধু",
            source: DetailedCorrection.Source.transliteration,
            editCost: 0,
            romanRepairCost: nil,
            frequency: frequency,
            confidence: confidence
        )
    }

    @Test func firesAtTheConfidenceFloorWhateverTheBaseline() {
        #expect(AutoInsertGate.shouldAutoInsert(baselineFrequency: 7_005, correction: record(confidence: 900), isProtected: false))
        #expect(AutoInsertGate.shouldAutoInsert(baselineFrequency: 0, correction: record(confidence: 1000), isProtected: false))
    }

    /// Below the floor the rare-baseline rule applies, which is what keeps
    /// bondu (বন্দু 25 to বন্ধু 21081) firing.
    @Test func belowTheFloorFallsBackToTheRareBaselineRule() {
        #expect(AutoInsertGate.shouldAutoInsert(baselineFrequency: 25, correction: record(confidence: 600), isProtected: false))
        // Not rare enough.
        #expect(!AutoInsertGate.shouldAutoInsert(baselineFrequency: 1_000, correction: record(confidence: 600), isProtected: false))
        // The ratio rule needs a lexicon baseline; an unknown baseline is not enough.
        #expect(!AutoInsertGate.shouldAutoInsert(baselineFrequency: 0, correction: record(confidence: 600), isProtected: false))
        // The channel must still prefer the word.
        #expect(!AutoInsertGate.shouldAutoInsert(baselineFrequency: 25, correction: record(confidence: 499), isProtected: false))
        #expect(!AutoInsertGate.shouldAutoInsert(baselineFrequency: 25, correction: record(confidence: nil), isProtected: false))
    }

    @Test func neverFiresOnAProtectedWord() {
        #expect(!AutoInsertGate.shouldAutoInsert(baselineFrequency: 0, correction: record(confidence: 1000), isProtected: true))
    }

    /// ABI v3 appends `[u16 confidence]` to every record, 0xFFFF meaning none.
    @Test func parsesTheConfidenceField() {
        func le16(_ value: UInt16) -> [UInt8] { [UInt8(value & 0xFF), UInt8(value >> 8)] }
        func le32(_ value: UInt32) -> [UInt8] { (0..<4).map { UInt8((value >> (8 * $0)) & 0xFF) } }
        func le64(_ value: UInt64) -> [UInt8] { (0..<8).map { UInt8((value >> (8 * UInt64($0))) & 0xFF) } }
        func entry(_ text: String, source: UInt8, confidence: UInt16) -> [UInt8] {
            let utf8 = Array(text.utf8)
            return le32(UInt32(utf8.count)) + utf8 + [source] + le16(1) + le16(0xFFFF) + le64(42) + le16(confidence)
        }
        let bytes = le32(2) + entry("ভালো", source: 12, confidence: 944) + entry("ভাল", source: 1, confidence: 0xFFFF)
        let parsed = ObadhBridgeClient.parseDetailedCorrections(bytes)
        #expect(parsed.count == 2)
        #expect(parsed.first?.text == "ভালো")
        #expect(parsed.first?.confidence == 944)
        #expect(parsed.first?.romanRepairCost == nil)
        #expect(parsed.last?.source == 1)
        #expect(parsed.last?.confidence == nil)
        #expect(parsed.last?.frequency == 42)
    }
}
