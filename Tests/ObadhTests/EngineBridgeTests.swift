import Foundation
import ObadhBridge
import Testing

private final class BundleToken {}

/// Builds records the way the engine packs them: little-endian, strings as
/// `[u32 byte_len][utf8]`.
private struct RecordWriter {
    var bytes: [UInt8] = []
    mutating func u8(_ value: UInt8) { bytes.append(value) }
    mutating func u16(_ value: UInt16) { withUnsafeBytes(of: value.littleEndian) { bytes += $0 } }
    mutating func u32(_ value: UInt32) { withUnsafeBytes(of: value.littleEndian) { bytes += $0 } }
    mutating func u64(_ value: UInt64) { withUnsafeBytes(of: value.littleEndian) { bytes += $0 } }
    mutating func f32(_ value: Float) { u32(value.bitPattern) }
    mutating func string(_ value: String) { u32(UInt32(value.utf8.count)); bytes += Array(value.utf8) }

    mutating func correction(_ text: String, source: UInt8, edit: UInt16, repair: UInt16, frequency: UInt64, confidence: UInt16) {
        string(text); u8(source); u16(edit); u16(repair); u64(frequency); u16(confidence)
    }

    mutating func item(_ text: String, flags: UInt8, index: UInt32, probability: Float) {
        string(text); u8(flags); u32(index)
        // The provenance fields the client does not read.
        u8(0); u16(0); u16(0xFFFF); u64(0); u16(0xFFFF)
        f32(probability)
    }
}

/// The decoding of the engine's ABI 4 records, without the engine.
struct EngineRecordTests {
    @Test func decodesARankedAnswerWithItsGateSection() {
        var record = RecordWriter()
        record.u32(3)
        record.u32(1) // probabilities present
        record.f32(0.125)
        record.item("মানুষ", flags: 0, index: 0, probability: 0.75)
        record.item("মানুস", flags: 1, index: 0xFFFF_FFFF, probability: 0.0625)
        record.item("মানস", flags: 2, index: 0xFFFF_FFFF, probability: 0.0625)
        record.u32(1)
        record.correction("মানুষ", source: 7, edit: 1, repair: 0xFFFF, frequency: 95_278, confidence: 0xFFFF)

        let ranked = EngineRecords.rank(record.bytes, gate: true)
        #expect(ranked.none == 0.125)
        #expect(!ranked.noRanker && !ranked.noLanguageModel && !ranked.rankerBoundElsewhere)
        #expect(ranked.items.map(\.text) == ["মানুষ", "মানুস", "মানস"])
        #expect(ranked.items.map(\.isLiteral) == [false, true, false])
        #expect(ranked.items.map(\.isProposed) == [false, false, true])
        #expect(ranked.items.map(\.generatorIndex) == [0, nil, nil])
        #expect(ranked.items.first?.probability == 0.75)
        // The literal is the marked text's, so the bar never lists it twice.
        #expect(ranked.displayTexts == ["মানুষ", "মানস"])
        #expect(ranked.gate == [DetailedCorrection(
            text: "মানুষ", source: 7, editCost: 1, romanRepairCost: nil, frequency: 95_278, confidence: nil)])
    }

    /// Without the ranker the engine answers in the generator's order and says so;
    /// the probabilities are absent rather than zero.
    @Test func decodesTheFlagsOfAnAnswerWithoutTheRanker() {
        var record = RecordWriter()
        record.u32(1)
        record.u32(4 | 8 | 2)
        record.f32(0)
        record.item("আমি", flags: 1, index: 0xFFFF_FFFF, probability: 0)
        record.u32(0)
        let ranked = EngineRecords.rank(record.bytes, gate: true)
        #expect(ranked.noRanker && ranked.noLanguageModel && ranked.rankerBoundElsewhere)
        #expect(ranked.none == nil)
        #expect(ranked.items.first?.probability == nil)
        #expect(ranked.displayTexts.isEmpty)
        #expect(ranked.gate.isEmpty)
    }

    /// A short or cut record decodes as far as it is whole, and never reads past
    /// its end.
    @Test func aTruncatedRecordKeepsWhatIsWhole() {
        var record = RecordWriter()
        record.u32(2)
        record.u32(0)
        record.f32(0)
        record.item("এক", flags: 0, index: 0, probability: 0)
        record.string("দুই")
        let ranked = EngineRecords.rank(record.bytes, gate: true)
        #expect(ranked.items.map(\.text) == ["এক"])
        #expect(EngineRecords.rank([], gate: true) == RankedCandidates())
        #expect(EngineRecords.rank([1, 0, 0], gate: true) == RankedCandidates())
    }

    @Test func decodesASmiley() {
        var exact = RecordWriter()
        exact.u8(1 | 2)
        let emoji = Array("🙂".utf8)
        exact.u8(UInt8(emoji.count))
        exact.bytes += emoji
        #expect(EngineRecords.smiley(exact.bytes) == SmileyMatch(exact: true, longer: true, emoji: "🙂"))
        // A prefix of a longer smiley carries no emoji.
        #expect(EngineRecords.smiley([2, 0]) == SmileyMatch(exact: false, longer: true, emoji: nil))
        #expect(EngineRecords.smiley([]) == .none)
    }

    @Test func decodesTheModelParts() {
        let all = ModelParts(bits: 1 | 2 | 4 | 8 | 16)
        #expect(all.lexicon && all.loanwords && all.transliteration && all.languageModel && all.ranker && all.wordEmoji)
        #expect(all.rankerOutcome == 0)
        // The ranker bound to other files: not loaded, outcome 10.
        let elsewhere = ModelParts(bits: 1 | 2 | 4 | (10 << 8))
        #expect(!elsewhere.ranker && elsewhere.languageModel)
        #expect(elsewhere.rankerOutcome == 10)
        #expect(ModelParts(bits: 17 << 8).rankerOutcome == 17)
    }
}

/// The engine's bound on a word's keys: 64 scalars or 256 bytes. Past it the keyed
/// calls answer status 5 and nothing, and the Mac keeps the literal through
/// `obadh_transliterate`, with no ranking.
@Suite(.serialized)
struct PreeditBoundTests {
    let engine = ObadhBridgeClient.shared

    init() {
        ObadhBridgeClient.shared.openModel(in: Bundle(for: BundleToken.self))
    }

    /// The khanda-ta escape the bounded call applies, as the engine's own test
    /// table states it (`engine_keys` in its generator.rs).
    @Test(arguments: [
        ("", ""), ("utqpol", "ut``pol"), ("Tq", "T``"), ("tq", "t``"), ("tqq", "tqq"), ("tQ", "tQ"),
        ("qt", "qt"), ("tqtq", "t``t``"), ("tqqtq", "tqqt``"), ("আtqবা", "আt``বা"), ("kotha", "kotha"),
    ])
    func escapesKhandaTaAsTheEngineDoes(keys: String, escaped: String) {
        #expect(PreeditBound.escaped(keys) == escaped)
    }

    @Test func theBoundIsSixtyFourScalars() {
        #expect(PreeditBound.contains(String(repeating: "a", count: 64)))
        #expect(!PreeditBound.contains(String(repeating: "a", count: 65)))
        // Four bytes a scalar at most, so 64 scalars are 256 bytes at most.
        #expect(PreeditBound.contains(String(repeating: "😀", count: 64)))
        #expect(!PreeditBound.contains(String(repeating: "😀", count: 65)))
    }

    private static func rawKeysLiteral(_ keys: String) -> (literal: String, status: UInt32) {
        var keys = keys
        var status: UInt32 = 0
        var buffer = [UInt8](repeating: 0, count: 4096)
        let length = keys.withUTF8 { input in
            obadh_transliterate_keys(input.baseAddress, input.count, &buffer, buffer.count, &status)
        }
        return (String(decoding: buffer.prefix(length), as: UTF8.self), status)
    }

    private static func letters(_ count: Int) -> String {
        String(String(repeating: "amaderbangla", count: count / 12 + 1).prefix(count))
    }

    /// The ABI itself: within the bound the literal and status 0; past it status
    /// 5 and an empty answer.
    @Test(arguments: [64, 65, 100, 300])
    func theKeyedCallAnswersNothingPastTheBound(count: Int) {
        let (literal, status) = Self.rawKeysLiteral(Self.letters(count))
        if count <= PreeditBound.scalars {
            #expect(status == 0)
            #expect(!literal.isEmpty)
        } else {
            #expect(status == PreeditBound.tooLongStatus)
            #expect(literal.isEmpty)
        }
    }

    /// The literal still works past the bound, through `obadh_transliterate`, and
    /// it is the very text the bounded call gives for the same keys within it.
    @Test(arguments: [65, 100, 300])
    func theLiteralWorksPastTheBound(count: Int) {
        let keys = Self.letters(count)
        let literal = engine.literal(forKeys: keys)
        #expect(!literal.isEmpty)
        #expect(literal == engine.transliterate(keys))
        // Its first 64 keys give the same text as the bounded call does for them.
        let head = String(keys.prefix(64))
        #expect(engine.literal(forKeys: head) == Self.rawKeysLiteral(head).literal)
        // And with the khanda-ta escape past the bound, as within it.
        let khandaTa = String(repeating: "a", count: count - 3) + "utq"
        #expect(engine.literal(forKeys: khandaTa) == engine.transliterate(PreeditBound.escaped(khandaTa)))
        #expect(engine.literal(forKeys: khandaTa).hasSuffix("ৎ"))
    }

    /// No ranking past the bound: the fetch brings nothing, so the bar holds the
    /// literal alone and nothing can be armed. The engine itself answers nothing
    /// there either.
    @Test(arguments: [65, 100, 300])
    func noRankPastTheBound(count: Int) {
        let keys = Self.letters(count)
        let fetch = CandidateFetch.run(engine: engine, roman: keys, baseline: engine.literal(forKeys: keys),
                                       context: "", limit: 6, isWordLike: true)
        #expect(fetch.candidates.isEmpty)
        #expect(fetch.corrections.isEmpty)
        #expect(engine.rank(committed: "", keys: keys, gateLimit: 6).items.isEmpty)
        #expect(engine.detailed(keys: keys, limit: 6).isEmpty)

        let session = CompositionSession(engine: engine, candidateLimit: { 5 })
        for character in keys { session.append(character) }
        session.mergeCandidates(fetch.candidates, generation: session.generation)
        #expect(session.candidates == [engine.literal(forKeys: keys)])
        #expect(session.markedText == engine.literal(forKeys: keys))
        #expect(session.takeCommit() == engine.literal(forKeys: keys))
    }

    /// Backspace back inside the bound ranks again.
    @Test func backInsideTheBoundRanksAgain() {
        let keys = "bangla" + String(repeating: "a", count: 59)
        #expect(!PreeditBound.contains(keys))
        let within = String(keys.dropLast())
        #expect(PreeditBound.contains(within))
        let fetch = CandidateFetch.run(engine: engine, roman: within, baseline: engine.literal(forKeys: within),
                                       context: "", limit: 6, isWordLike: true)
        #expect(engine.rank(committed: "", keys: within, gateLimit: 6).items.contains { $0.isLiteral })
        #expect(fetch.candidates == engine.rank(committed: "", keys: within, gateLimit: 6).displayTexts)
    }
}
