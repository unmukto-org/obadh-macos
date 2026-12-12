import CryptoKit
import Foundation
import ObadhBridge
import Testing

/// Resolves the test bundle, so the artifacts are found the same way the input
/// method finds them in `Obadh.app`.
private final class BundleToken {}

private let repositoryRoot = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

/// The bundled model files, exercised across the real Swift to C boundary. These
/// are what fill the candidate bar, so if they stop loading or stop producing
/// candidates the bar is silently empty and nothing else would say so.
@Suite(.serialized)
struct BundledArtifactTests {
    let engine = ObadhBridgeClient.shared
    let parts: ModelParts

    init() {
        // Idempotent: opens the model once, then returns what it loaded.
        parts = ObadhBridgeClient.shared.openModel(in: Bundle(for: BundleToken.self))
    }

    /// Every file the Mac bundles loads, and the ranker is bound to exactly these
    /// files: a ranker trained on another obadh-lm or lexicon would not load, and
    /// the bar would quietly fall back to the generator's order.
    @Test func everyBundledPartLoads() {
        #expect(engine.openStatus == 0)
        #expect(parts.lexicon)
        #expect(parts.loanwords)
        #expect(parts.transliteration)
        #expect(parts.languageModel)
        #expect(parts.ranker)
        #expect(parts.rankerOutcome == 0)
    }

    /// Word emoji come to macOS after engine 1.0 (emoji-1.0.md, decision D), and
    /// next words are not a macOS feature, so their file is not bundled. This pins
    /// the absence so nobody adds it back by accident.
    @Test func wordEmojiAreNotBundled() {
        #expect(!parts.wordEmoji)
        let directory = Bundle(for: BundleToken.self).url(
            forResource: ObadhBridgeClient.modelDirectory.name, withExtension: nil,
            subdirectory: ObadhBridgeClient.modelDirectory.subdirectory)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory?.path ?? "")) ?? []
        #expect(Set(names) == ["bn.fst", "en_bn_loanwords.fst", "translit.bin", "ranker.obrank", "obadh-lm.obnlm"])
    }

    /// Each bundled file is the one models.lock pins, byte for byte.
    @Test func bundledFilesMatchModelsLock() throws {
        let lock = try String(contentsOf: repositoryRoot.appendingPathComponent("models.lock"), encoding: .utf8)
        var pinned: [String: String] = [:]
        for line in lock.split(separator: "\n") where !line.hasPrefix("#") {
            let fields = line.split(whereSeparator: \.isWhitespace)
            if fields.count == 4 { pinned[String(fields[0])] = String(fields[2]) }
        }
        let directory = try #require(Bundle(for: BundleToken.self).url(
            forResource: ObadhBridgeClient.modelDirectory.name, withExtension: nil,
            subdirectory: ObadhBridgeClient.modelDirectory.subdirectory))
        for name in ["bn.fst", "en_bn_loanwords.fst", "translit.bin", "ranker.obrank", "obadh-lm.obnlm"] {
            let data = try Data(contentsOf: directory.appendingPathComponent(name))
            let hex = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            #expect(pinned[name] == hex, "\(name)")
        }
    }

    /// The engine's identity of the whole opened set. Pinned so an engine bump
    /// that swaps a file, or a file that stops loading, fails here instead of
    /// quietly changing what the bar offers.
    @Test func modelMatchesThePinnedFingerprint() {
        #expect(engine.modelFingerprint == Self.pinnedFingerprint,
                "model fingerprint \(String(engine.modelFingerprint, radix: 16))")
    }

    /// The set models.lock pins for engine 1.0.0, without bn_emoji.bin.
    static let pinnedFingerprint: UInt64 = 0x64e8_2285_a12b_5a06

    /// The linked engine and its C ABI. The record layouts the client decodes
    /// belong to ABI 4.
    @Test func linkedEngineVersionAndABI() {
        #expect(obadh_abi_version() == 4)
        #expect(ObadhBridgeClient.engineVersion == "1.0.0")
    }

    @Test(arguments: [
        ("ami", "আমি"),
        ("bangla", "বাংলা"),
        ("sonkha1", "সনখা১"),
    ])
    func transliterates(roman: String, expected: String) {
        #expect(engine.literal(forKeys: roman) == expected)
    }

    /// The ranking flags its literal, which is the very text the marked text shows,
    /// so the bar's first slot and the preview cannot disagree.
    @Test func rankFlagsTheLiteralTheMarkedTextShows() {
        let ranked = engine.rank(committed: "", keys: "manus", gateLimit: 6)
        let literal = ranked.items.filter(\.isLiteral)
        #expect(literal.map(\.text) == [engine.literal(forKeys: "manus")])
        #expect(ranked.displayTexts.contains("মানুষ"))
        #expect(!ranked.displayTexts.contains(""))
        #expect(!ranked.noRanker && !ranked.noLanguageModel && !ranked.rankerBoundElsewhere)
        #expect(ranked.none != nil, "probabilities come with the ranker")
    }

    /// The gate section is the generator's own list, in its order, as
    /// `obadh_model_detailed` gives it, whatever order the bar shows.
    @Test(arguments: ["manus", "bondu", "valo", "school", "ami"])
    func theGateReadsTheGeneratorsOwnOrder(roman: String) {
        let ranked = engine.rank(committed: "", keys: roman, gateLimit: 6)
        #expect(ranked.gate == engine.detailed(keys: roman, limit: 6))
    }

    /// More than one candidate is what makes the bar appear at all, so a typo the
    /// engine can fix has to produce at least one alternative.
    @Test func aTypoProducesSomethingToChooseBetween() {
        #expect(!engine.rank(committed: "", keys: "bondu", gateLimit: 6).displayTexts.isEmpty)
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
        ObadhBridgeClient.shared.openModel(in: Bundle(for: BundleToken.self))
    }

    /// What the composition would arm: the top correction that differs from the
    /// deterministic word, if the gate trusts it.
    private func firedCorrection(for roman: String) -> String? {
        let baseline = engine.literal(forKeys: roman)
        let baselineFrequency = engine.frequency(of: baseline)
        let corrections = engine.detailed(keys: roman, limit: 6)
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
        let baseline = engine.literal(forKeys: roman)
        let records = engine.detailed(keys: roman, limit: 6).map {
            "\($0.text)/s\($0.source)/e\($0.editCost)/f\($0.frequency)/c\($0.confidence.map(String.init) ?? "-")"
        }
        return "baseline \(baseline) f\(engine.frequency(of: baseline)); \(records)"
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
        let baseline = engine.literal(forKeys: roman)
        let detailed = engine.detailed(keys: roman, limit: 8)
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
        let detailed = engine.detailed(keys: roman, limit: 8)
        #expect(!detailed.contains { $0.source == DetailedCorrection.Source.transliteration })
    }

    /// A common word must never be overridden by any of its own candidates, the
    /// learned channel's included.
    @Test(arguments: ["amar", "tumi", "kemon", "bangla", "korchi", "ami"])
    func gateHoldsForCommonBaselines(roman: String) {
        let baseline = engine.literal(forKeys: roman)
        let baselineFrequency = engine.frequency(of: baseline)
        #expect(baselineFrequency > 0)
        for candidate in engine.detailed(keys: roman, limit: 5) where candidate.text != baseline {
            #expect(!AutoInsertGate.shouldAutoInsert(
                baselineFrequency: baselineFrequency,
                correction: candidate,
                isProtected: false
            ), "\(roman): \(candidate.text)/\(candidate.source)/\(candidate.confidence.map(String.init) ?? "-")")
        }
    }
}
