import Foundation

/// The answers of the engine's C ABI (version 4), decoded from its packed
/// little-endian records (docs/design/engine-1.0.md, 10.1, in obadh_engine). Kept
/// free of the C module so the decoding is tested without the engine.

/// `obadh_session_rank`: every candidate once, best first in the learned order,
/// and the generator's own list for the auto-insert gate.
struct RankedCandidates: Equatable, Sendable {
    struct Item: Equatable, Sendable {
        let text: String
        /// The deterministic transliteration of the keys.
        let isLiteral: Bool
        /// Proposed by obadh-lm rather than offered by the generator.
        let isProposed: Bool
        /// The item's index in the generator's original order; nil when the
        /// generator did not offer it.
        let generatorIndex: UInt32?
        /// The calibrated probability that this is the intended word, when the
        /// model contributed; nil otherwise.
        let probability: Float?
    }

    var items: [Item] = []
    /// The probability that none of the items is meant, when the model contributed.
    var none: Float?
    /// The ranker is bound to other files than the ones opened (generator order).
    var rankerBoundElsewhere = false
    var noRanker = false
    var noLanguageModel = false
    /// The generator's corrections in its own order (the gate section).
    var gate: [DetailedCorrection] = []

    /// The candidates after the literal, in the order the bar shows them.
    var displayTexts: [String] {
        items.filter { !$0.isLiteral }.map(\.text)
    }
}

/// `obadh_smiley`: whether a whole token, as typed, is a smiley, and whether a
/// longer smiley starts with it.
struct SmileyMatch: Equatable, Sendable {
    var exact = false
    var longer = false
    /// The smiley's emoji, when `exact`.
    var emoji: String?

    static let none = SmileyMatch()
}

/// What `obadh_model_open` loaded (its `parts` bits). Every part but the lexicon is
/// optional: without the ranker or obadh-lm the bar keeps the generator's order,
/// and without the lexicon there is no model at all, only the literal (engine
/// invariant I4).
struct ModelParts: Equatable, Sendable {
    var lexicon = false
    var loanwords = false
    var transliteration = false
    var languageModel = false
    var ranker = false
    var wordEmoji = false
    /// The ranker's outcome code: 0 loaded, 17 not supplied, 8 unreadable,
    /// 9 invalid, 10 bound to other files.
    var rankerOutcome: UInt32 = 17

    init() {}

    init(bits: UInt32) {
        lexicon = true
        loanwords = bits & 1 != 0
        transliteration = bits & 2 != 0
        languageModel = bits & 4 != 0
        ranker = bits & 8 != 0
        wordEmoji = bits & 16 != 0
        rankerOutcome = (bits >> 8) & 0xFF
    }
}

/// The engine's bound on the keys of one word (`MAX_PREEDIT_SCALARS` and
/// `MAX_PREEDIT_BYTES` in its api.rs). Past it the keyed calls
/// (`obadh_transliterate_keys`, `obadh_model_detailed`, `obadh_session_rank`)
/// answer status 5 and nothing, so a longer word keeps its literal and gets no
/// ranking or correction.
enum PreeditBound {
    static let scalars = 64
    static let bytes = 256
    /// Status 5, input too long.
    static let tooLongStatus: UInt32 = 5

    static func contains(_ keys: String) -> Bool {
        keys.utf8.count <= bytes && keys.unicodeScalars.count <= scalars
    }

    /// The keys as `obadh_transliterate_keys` hands them to the transliterator: a
    /// single `q` after `t` or `T` is the khanda-ta escape (the engine's
    /// `engine_keys`), so `utqpol` reads `ut``pol`. The unbounded path applies it
    /// the same way, so a word past the bound gets the literal it would get within
    /// it.
    static func escaped(_ keys: String) -> String {
        let bytes = Array(keys.utf8)
        func hit(_ index: Int) -> Bool {
            (bytes[index] == UInt8(ascii: "t") || bytes[index] == UInt8(ascii: "T"))
                && index + 1 < bytes.count && bytes[index + 1] == UInt8(ascii: "q")
                && !(index + 2 < bytes.count && bytes[index + 2] == UInt8(ascii: "q"))
        }
        guard bytes.indices.contains(where: hit) else { return keys }
        var out: [UInt8] = []
        out.reserveCapacity(bytes.count + 2)
        var index = 0
        while index < bytes.count {
            if hit(index) {
                out.append(bytes[index])
                out.append(contentsOf: [UInt8(ascii: "`"), UInt8(ascii: "`")])
                index += 2
            } else {
                out.append(bytes[index])
                index += 1
            }
        }
        return String(decoding: out, as: UTF8.self)
    }
}

/// Little-endian decoding of the engine's packed records. Every read is
/// bounds-checked; a short or malformed record decodes as far as it is whole.
struct EngineRecordReader {
    private let bytes: [UInt8]
    private(set) var offset = 0

    init(_ bytes: [UInt8]) {
        self.bytes = bytes
    }

    var remaining: Int { bytes.count - offset }

    mutating func u8() -> UInt8? {
        guard remaining >= 1 else { return nil }
        defer { offset += 1 }
        return bytes[offset]
    }

    mutating func u16() -> UInt16? {
        guard remaining >= 2 else { return nil }
        defer { offset += 2 }
        return UInt16(bytes[offset]) | UInt16(bytes[offset + 1]) << 8
    }

    mutating func u32() -> UInt32? {
        guard remaining >= 4 else { return nil }
        defer { offset += 4 }
        var value: UInt32 = 0
        for index in 0..<4 { value |= UInt32(bytes[offset + index]) << (8 * index) }
        return value
    }

    mutating func u64() -> UInt64? {
        guard remaining >= 8 else { return nil }
        defer { offset += 8 }
        var value: UInt64 = 0
        for index in 0..<8 { value |= UInt64(bytes[offset + index]) << (8 * index) }
        return value
    }

    mutating func f32() -> Float? {
        u32().map(Float.init(bitPattern:))
    }

    mutating func utf8(count: Int) -> String? {
        guard count >= 0, remaining >= count else { return nil }
        defer { offset += count }
        return String(decoding: bytes[offset..<offset + count], as: UTF8.self)
    }

    /// `[u32 byte_len][utf8]`
    mutating func string() -> String? {
        guard let length = u32() else { return nil }
        return utf8(count: Int(length))
    }

    /// `[u8 byte_len][utf8]`
    mutating func shortString() -> String? {
        guard let length = u8() else { return nil }
        return utf8(count: Int(length))
    }
}

enum EngineRecords {
    /// One `obadh_model_detailed` record: `[str text][u8 source][u16 edit_cost]
    /// [u16 roman_repair_cost][u64 frequency][u16 confidence]`.
    private static func correction(_ reader: inout EngineRecordReader) -> DetailedCorrection? {
        guard let text = reader.string(), let source = reader.u8(), let edit = reader.u16(),
              let repair = reader.u16(), let frequency = reader.u64(), let confidence = reader.u16()
        else { return nil }
        return DetailedCorrection(
            text: text, source: source, editCost: edit,
            romanRepairCost: repair == 0xFFFF ? nil : repair,
            frequency: frequency,
            confidence: confidence == 0xFFFF ? nil : confidence)
    }

    private static func corrections(_ reader: inout EngineRecordReader) -> [DetailedCorrection] {
        guard let count = reader.u32() else { return [] }
        var items: [DetailedCorrection] = []
        for _ in 0..<count {
            guard let item = correction(&reader) else { break }
            items.append(item)
        }
        return items
    }

    /// `obadh_model_detailed`: `[u32 count]` then the records above.
    static func detailedCorrections(_ bytes: [UInt8]) -> [DetailedCorrection] {
        var reader = EngineRecordReader(bytes)
        return corrections(&reader)
    }

    /// `obadh_session_rank`: `[u32 count][u32 flags][f32 none]`, then per item
    /// `[str text][u8 item_flags][u32 generator_index][u8 source][u16 edit_cost]
    /// [u16 roman_repair_cost][u64 frequency][u16 confidence][f32 probability]`,
    /// then with the gate mode the generator's list in the detailed layout.
    static func rank(_ bytes: [UInt8], gate: Bool) -> RankedCandidates {
        var reader = EngineRecordReader(bytes)
        var result = RankedCandidates()
        guard let count = reader.u32(), let flags = reader.u32(), let none = reader.f32() else { return result }
        let probabilities = flags & 1 != 0
        result.rankerBoundElsewhere = flags & 2 != 0
        result.noRanker = flags & 4 != 0
        result.noLanguageModel = flags & 8 != 0
        result.none = probabilities ? none : nil
        for _ in 0..<count {
            guard let text = reader.string(), let itemFlags = reader.u8(), let index = reader.u32(),
                  reader.u8() != nil, reader.u16() != nil, reader.u16() != nil, reader.u64() != nil,
                  reader.u16() != nil, let probability = reader.f32()
            else { return result }
            result.items.append(.init(
                text: text,
                isLiteral: itemFlags & 1 != 0,
                isProposed: itemFlags & 2 != 0,
                generatorIndex: index == 0xFFFF_FFFF ? nil : index,
                probability: probabilities ? probability : nil))
        }
        if gate { result.gate = corrections(&reader) }
        return result
    }

    /// `obadh_smiley`: `[u8 flags][u8 len]` then the emoji when exact.
    static func smiley(_ bytes: [UInt8]) -> SmileyMatch {
        var reader = EngineRecordReader(bytes)
        guard let flags = reader.u8() else { return .none }
        let exact = flags & 1 != 0
        let emoji = reader.shortString()
        return SmileyMatch(exact: exact, longer: flags & 2 != 0,
                           emoji: exact ? emoji.flatMap { $0.isEmpty ? nil : $0 } : nil)
    }
}
