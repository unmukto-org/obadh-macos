import CryptoKit
import Foundation
import ObadhBridge
import Testing

/// Resolves the test bundle, so the artifacts are found the same way the input
/// method finds them in `Obadh.app`.
private final class BundleToken {}

/// The bundled autocorrect artifacts, exercised across the real Swift↔C boundary.
/// These are what fills the candidate bar, so if they stop loading or stop
/// producing corrections the bar is silently empty and nothing else would say so.
@Suite(.serialized)
struct BundledArtifactTests {
    let engine = ObadhBridgeClient.shared
    let configuration: ObadhModelConfiguration

    init() {
        // Idempotent: opens the handles once, then no-ops on later instances.
        configuration = ObadhBridgeClient.shared.configureModels(in: Bundle(for: BundleToken.self))
    }

    @Test func autocorrectLoadsFromTheBundledArtifacts() {
        #expect(configuration.autocorrectAvailable)
    }

    /// Autosuggest is not bundled, and on macOS it is not going to be: next-word
    /// prediction is a phone-keyboard feature, and the artifact is 28 MB. This pins
    /// the absence so nobody adds it back by accident.
    @Test func autosuggestIsNotBundled() {
        #expect(!configuration.autosuggestAvailable)
    }

    /// The engine's content hash of `bn.fst`. Pinned so an engine bump that swaps
    /// the artifact fails here instead of quietly changing what the bar offers.
    /// The same value is pinned in obadh-ios, which ships the identical artifact.
    @Test func autocorrectArtifactMatchesThePinnedFingerprint() {
        #expect(engine.autocorrectFingerprint() == 16_395_964_778_339_222_933)
    }

    /// The learned transliteration channel (`translit.bin`), loaded into the
    /// autocorrect handle. Pinned for the same reason, to the value obadh-ios pins.
    @Test func transliterationModelMatchesThePinnedFingerprint() {
        #expect(engine.transliterationFingerprint() == 6_498_383_844_262_343_590,
                "translit fingerprint \(engine.transliterationFingerprint())")
    }

    /// The linked engine and its C ABI. The bridge record layout (the confidence
    /// field on every detailed record) depends on ABI v3.
    @Test func linkedEngineVersionAndABI() {
        #expect(obadh_abi_version() == 3)
        let count = obadh_engine_version(nil, 0)
        var bytes = [UInt8](repeating: 0, count: count)
        let written = bytes.withUnsafeMutableBufferPointer {
            obadh_engine_version($0.baseAddress, $0.count)
        }
        #expect(written == count)
        #expect(String(bytes: bytes, encoding: .utf8) == "0.10.0")
    }

    /// The loanword lexicon has no engine fingerprint, so its bytes are pinned
    /// instead. It changes with engine releases (0.9.5 added 74 pairs), and must be
    /// the copy released with the linked engine: this is the SHA-256 of
    /// obadh_engine v0.9.5's `docs/assets/autocorrect/en_bn_loanwords.fst`, which
    /// obadh-ios ships and pins too.
    @Test func loanwordArtifactMatchesTheEngineRelease() throws {
        let url = try #require(Bundle(for: BundleToken.self).url(
            forResource: "en_bn_loanwords",
            withExtension: "fst",
            subdirectory: "ObadhModels/autocorrect"
        ))
        let digest = SHA256.hash(data: try Data(contentsOf: url))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        #expect(hex == "2d92cda223dfa405ff9f1e8e3f72051cf99be510b94fee5702395f0dfd20bf4a")
    }

    @Test(arguments: [
        ("ami", "আমি"),
        ("bangla", "বাংলা"),
        ("sonkha1", "সনখা১"),
    ])
    func transliterates(roman: String, expected: String) {
        #expect(engine.transliterate(roman) == expected)
    }

    /// Baseline-first is what lets the bar put the deterministic word in slot 0
    /// and leave a hands-off commit unchanged.
    @Test func composeLeadsWithTheDeterministicBaseline() {
        let candidates = engine.compositionSuggestions(for: "manus", limit: 5)
        #expect(candidates.first == engine.transliterate("manus"))
        #expect(candidates.contains("মানুষ"))
        #expect(!candidates.contains(""))
    }

    /// More than one candidate is what makes the bar appear at all, so a typo the
    /// engine can fix has to produce at least two.
    @Test func aTypoProducesSomethingToChooseBetween() {
        #expect(engine.compositionSuggestions(for: "bondu", limit: 5).count > 1)
    }
}

/// The auto-insert gate against the real lexicon, rather than fabricated records.
///
/// These are the tests that catch an engine bump quietly changing what gets typed
/// for the user, and they are worth more than the unit tests around them: the gate's
/// thresholds are calibrated against these exact frequencies.
@Suite(.serialized)
struct AutoInsertGateAgainstRealArtifactsTests {
    let engine = ObadhBridgeClient.shared

    init() {
        _ = ObadhBridgeClient.shared.configureModels(in: Bundle(for: BundleToken.self))
    }

    /// What the composition would arm: the top correction that differs from the
    /// deterministic word, if the gate trusts it.
    private func firedCorrection(for roman: String) -> String? {
        let baseline = engine.transliterate(roman)
        let baselineFrequency = engine.wordFrequency(baseline)
        let corrections = engine.detailedCorrections(for: roman, limit: 6)
        guard let top = corrections.first(where: { $0.text != baseline }) else { return nil }
        return AutoInsertGate.shouldAutoInsert(
            baselineFrequency: baselineFrequency,
            correction: top,
            isProtected: false
        ) ? top.text : nil
    }

    /// মানুস and মানুশ are themselves rare lexicon entries, so these pass only
    /// because of the frequency-ratio rule, not because the typed word is unknown.
    @Test(arguments: [
        ("manus", "মানুষ"),
        ("manush", "মানুষ"),
        ("bondu", "বন্ধু"),
        ("shundor", "সুন্দর"),
    ])
    func correctsAClearTypo(roman: String, expected: String) {
        #expect(firedCorrection(for: roman) == expected)
    }

    /// The property that matters most: a word already spelled correctly is never
    /// replaced, however common one of its neighbours is. আমার sits next to আবার
    /// (frequency 91581) and must survive it.
    @Test(arguments: ["ami", "amar", "bangla", "boi", "tumi", "kotha", "desh", "bondhu", "sundor"])
    func leavesACorrectlySpelledWordAlone(roman: String) {
        #expect(firedCorrection(for: roman) == nil, "\(roman): \(describe(roman))")
    }

    /// The one correctly spelled word on that list the learned channel does
    /// rewrite, pinned so the change is visible. ভাল (frequency 7005) is a real
    /// spelling, but the channel prefers the modern ভালো (116866) at confidence 915,
    /// above the 900 floor; the frequency-ratio rule alone (17x, under 50x) would
    /// have left it. obadh-ios applies the same gate, so it does the same.
    @Test func theLearnedChannelPrefersTheModernSpellingOfBhalo() {
        #expect(firedCorrection(for: "bhalo") == "ভালো", "\(describe("bhalo"))")
    }

    private func describe(_ roman: String) -> String {
        let baseline = engine.transliterate(roman)
        let records = engine.detailedCorrections(for: roman, limit: 6).map {
            "\($0.text)/s\($0.source)/e\($0.editCost)/f\($0.frequency)/c\($0.confidence.map(String.init) ?? "-")"
        }
        return "baseline \(baseline) f\(engine.wordFrequency(baseline)); \(records)"
    }

    /// Casual spellings the rule-based channels missed, measured as the costliest
    /// misses on the engine's open romanization benchmark. The learned channel
    /// (source 12) offers them with enough confidence for space to insert them.
    /// banhla was a pinned gap before the channel (a two-cost key slip, above the
    /// repair ceiling); the channel fixes it.
    @Test(arguments: [
        ("valo", "ভালো"),
        ("plz", "প্লিজ"),
        ("jonno", "জন্য"),
        ("bondu", "বন্ধু"),
        ("banhla", "বাংলা"),
        ("manus", "মানুষ"),
    ])
    func learnedChannelCorrectsCasualSpellings(roman: String, expected: String) {
        let baseline = engine.transliterate(roman)
        let detailed = engine.detailedCorrections(for: roman, limit: 8)
        let top = detailed.first { $0.text != baseline }
        #expect(top?.text == expected,
                "\(roman): \(detailed.map { "\($0.text)/\($0.source)/\($0.confidence.map(String.init) ?? "-")" })")
        #expect(top?.source == DetailedCorrection.Source.transliteration)
        #expect(firedCorrection(for: roman) == expected)
    }

    /// Deliberate Obadh spellings (a capital after the first letter, digits,
    /// symbols) never reach the learned channel, so they are never rewritten.
    @Test(arguments: ["TrYak", "kSh", "praNer", "12", ","])
    func deliberateInputNeverReachesTheLearnedChannel(roman: String) {
        let detailed = engine.detailedCorrections(for: roman, limit: 8)
        #expect(!detailed.contains { $0.source == DetailedCorrection.Source.transliteration })
    }

    /// A common word must never be overridden by any of its own candidates, the
    /// learned channel's included.
    @Test(arguments: ["amar", "tumi", "kemon", "bangla", "korchi", "ami"])
    func gateHoldsForCommonBaselines(roman: String) {
        let baseline = engine.transliterate(roman)
        let baselineFrequency = engine.wordFrequency(baseline)
        #expect(baselineFrequency > 0)
        for candidate in engine.detailedCorrections(for: roman, limit: 5) where candidate.text != baseline {
            #expect(!AutoInsertGate.shouldAutoInsert(
                baselineFrequency: baselineFrequency,
                correction: candidate,
                isProtected: false
            ), "\(roman): \(candidate.text)/\(candidate.source)/\(candidate.confidence.map(String.init) ?? "-")")
        }
    }
}
