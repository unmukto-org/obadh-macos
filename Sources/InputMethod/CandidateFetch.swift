import Foundation

/// What one keystroke's fetch brings back for the bar, computed off the main
/// thread on the candidate queue.
struct CandidateFetch: Sendable {
    /// What merges behind the literal: a smiley's typed form and emoji, then the
    /// engine's ranked candidates in its learned order.
    var candidates: [String] = []
    /// The literal's lexicon frequency, for the gate's frequency-ratio rule.
    var baselineFrequency: UInt64 = 0
    /// The generator's own list, in its order, for the auto-insert gate. Empty for
    /// a smiley: nothing is decided for one.
    var corrections: [DetailedCorrection] = []

    /// - Parameters:
    ///   - roman: the keys of the open word, as typed.
    ///   - baseline: their literal, as the marked text shows it.
    ///   - context: the committed text before the word (`CommittedContext`).
    ///   - limit: how many candidates to ask for, and the gate list's length.
    ///   - isWordLike: whether the keys hold a letter. Every correction channel
    ///     needs one, so a token without one costs a single smiley lookup.
    static func run(
        engine: ObadhBridgeClient,
        roman: String,
        baseline: String,
        context: String,
        limit: Int,
        isWordLike: Bool
    ) -> CandidateFetch {
        var fetch = CandidateFetch()
        // A smiley, as typed, offers its emoji right behind it: one more choice,
        // never a replacement (emoji decisions A and B).
        let smiley = engine.smiley(roman).emoji
        if let smiley { fetch.candidates = [roman, smiley] }
        // A word past the engine's bound on its keys is not ranked: the engine
        // answers nothing for it, and its literal stands alone.
        guard isWordLike, PreeditBound.contains(roman) else { return fetch }
        // One call: the bar's learned order and the generator's own order for the
        // gate, from the same generation.
        let ranked = engine.rank(committed: context, keys: roman, gateLimit: limit)
        fetch.candidates += ranked.displayTexts
        guard smiley == nil else { return fetch }
        fetch.corrections = ranked.gate
        fetch.baselineFrequency = baseline.isEmpty ? 0 : engine.frequency(of: baseline)
        return fetch
    }
}
