import Foundation
import Testing

private final class BundleToken {}

/// Loanword promotion against the real engine and the bundled lexicon, since what
/// makes it safe is the engine's own provenance: an exact match on the Roman side
/// (repair cost 0) for a common word, over a baseline that is not a word.
@Suite(.serialized)
struct LoanwordIntegrationTests {
    let engine = ObadhBridgeClient.shared

    init() {
        ObadhBridgeClient.shared.openModel(in: Bundle(for: BundleToken.self))
    }

    /// Composes `roman` the way `ObadhInputController` does: the synchronous
    /// literal first, then the fetch merged in behind it.
    private func compose(_ roman: String) -> CompositionSession {
        let session = CompositionSession(engine: engine, candidateLimit: { 5 })
        for character in roman { session.append(character) }
        let fetch = CandidateFetch.run(
            engine: engine, roman: roman, baseline: session.baseline, context: "",
            limit: session.fetchLimit, isWordLike: session.isWordLike
        )
        session.mergeCandidates(fetch.candidates, generation: session.generation)
        session.applyCorrections(
            baselineFrequency: fetch.baselineFrequency,
            corrections: fetch.corrections,
            // As it is with autocorrect turned off: the loanword is still offered.
            allowsTypoCorrection: false,
            isProtected: { _ in false }
        )
        return session
    }

    @Test(arguments: [
        ("school", "স্কুল"),
        ("office", "অফিস"),
        ("computer", "কম্পিউটার"),
        ("doctor", "ডাক্তার"),
        ("hospital", "হাসপাতাল"),
    ])
    func typingAnEnglishWordOffersItsBanglaSpellingThenTheEnglish(roman: String, bangla: String) {
        let session = compose(roman)
        #expect(session.candidates.first == bangla)
        #expect(session.candidates.dropFirst().first == roman)
        #expect(session.selected == bangla)
    }

    /// The engine matches the English word whatever its case, so the promotion has
    /// to hold for the capitalisation people actually type, and the second candidate
    /// keeps exactly what they typed.
    @Test(arguments: ["School", "SCHOOL", "ScHoOl"])
    func matchesTheEnglishWordInAnyCase(roman: String) {
        let session = compose(roman)
        #expect(session.candidates.first == "স্কুল")
        #expect(session.candidates.dropFirst().first == roman)
    }

    /// Bangla typed as Bangla is untouched: the deterministic transliteration stays
    /// first, and nothing offers the Roman back.
    @Test(arguments: ["amar", "bangla", "likhchi"])
    func leavesOrdinaryBanglaAlone(roman: String) {
        let session = compose(roman)
        #expect(session.candidates.first == engine.literal(forKeys: roman))
        #expect(!session.candidates.contains(roman))
    }
}
