import Foundation
import ObadhBridge

/// Bridges Swift to the engine's C ABI (`obadh_engine`'s `cabi` feature: the
/// vendored `obadh.h`, ABI 4). The engine defines and owns every entry point; this
/// type only manages the opaque handles and marshals strings across the boundary.
///
/// Handles, and who may use them when:
/// - No handle: `obadh_transliterate_keys` (the literal of the keys) and
///   `obadh_smiley` are sessionless and need no model, so the keystroke path calls
///   them directly and takes no lock.
/// - `ObadhEngine`, for `obadh_transliterate`: a word's literal past the engine's
///   bound on its keys. Behind its own lock.
/// - One `ObadhModel` for every model file. It is immutable and thread-safe, so
///   model calls take no lock; it is opened once, off the main thread, and kept for
///   the process. obadh-lm is memory-mapped in place.
/// - The `ObadhSession`, which answers for one thread at a time, behind its own
///   lock. The input method calls it from its serial candidate queue; the lock
///   only guards misuse.
///
/// Do NOT collapse these locks into one: the keystroke path must never wait behind
/// a ranking. Only the one-time open takes two locks, the session's and then the
/// model's, and nothing takes them the other way round.
final class ObadhBridgeClient: BanglaTypingEngine, @unchecked Sendable {
    static let shared = ObadhBridgeClient()

    /// The directory of the model files in a bundle (scripts/fetch-models.sh).
    static let modelDirectory = (name: "engine", subdirectory: "ObadhModels")

    private let engineLock = NSLock()
    private let engineHandle: OpaquePointer?

    /// Guards the model pointer and what opening it found; the pointer is read on
    /// every model call, from any thread.
    private let modelLock = NSLock()
    private var modelHandle: OpaquePointer?
    private var openedParts = ModelParts()
    private var openedStatus: UInt32 = 0

    /// Guards the session, and the one-time open that creates it.
    private let sessionLock = NSLock()
    private var sessionHandle: OpaquePointer?
    private var modelOpened = false

    private init() {
        assert(obadh_abi_version() == 4, "ObadhBridge built against a different engine C ABI")
        engineHandle = obadh_engine_new()
    }

    deinit {
        // Never runs for the shared singleton, but keeps the handle lifecycle
        // correct if an instance is ever created and released.
        if let sessionHandle { obadh_session_free(sessionHandle) }
        if let modelHandle { obadh_model_free(modelHandle) }
        if let engineHandle { obadh_engine_free(engineHandle) }
    }

    // MARK: - Opening

    /// Opens the model directory once; later calls return what the first one
    /// loaded. Without a usable lexicon there is no model: typing still works, with
    /// the literal only. Reads every file, so call it off the main thread.
    @discardableResult
    func openModel(in bundle: Bundle) -> ModelParts {
        openModel(at: bundle.url(
            forResource: Self.modelDirectory.name,
            withExtension: nil,
            subdirectory: Self.modelDirectory.subdirectory
        ))
    }

    @discardableResult
    func openModel(at directory: URL?) -> ModelParts {
        sessionLock.lock()
        defer { sessionLock.unlock() }
        guard !modelOpened else { return parts }
        modelOpened = true
        var status: UInt32 = 8
        var bits: UInt32 = 0
        let opened = directory.flatMap { directory -> OpaquePointer? in
            let path = Array(directory.path.utf8)
            return path.withUnsafeBufferPointer { obadh_model_open($0.baseAddress, $0.count, &status, &bits) }
        }
        // No personal store: macOS keeps its own learned words (LearnedWordStore),
        // and the engine's ranking takes the cold path.
        sessionHandle = opened.flatMap { obadh_session_new($0, nil) }
        modelLock.lock()
        modelHandle = opened
        openedStatus = opened == nil ? status : 0
        openedParts = opened == nil ? ModelParts() : ModelParts(bits: bits)
        let result = openedParts
        modelLock.unlock()
        #if DEBUG
        print("[Obadh] engine \(Self.engineVersion), model fingerprint \(String(obadh_model_fingerprint(opened), radix: 16)), parts \(result), open status \(opened == nil ? status : 0)")
        #endif
        return result
    }

    /// What the open loaded; all false before it, or without a lexicon.
    var parts: ModelParts {
        modelLock.lock()
        defer { modelLock.unlock() }
        return openedParts
    }

    /// Why there is no model (8 unreadable, 9 invalid); 0 when there is one.
    var openStatus: UInt32 {
        modelLock.lock()
        defer { modelLock.unlock() }
        return openedStatus
    }

    private var model: OpaquePointer? {
        modelLock.lock()
        defer { modelLock.unlock() }
        return modelHandle
    }

    /// Identity of the whole opened set: a hash of every part's fingerprint and
    /// what loaded. Pin it in a test so a silent artifact swap on an engine bump
    /// fails loudly instead of changing suggestions unnoticed. 0 without a model.
    var modelFingerprint: UInt64 {
        obadh_model_fingerprint(model)
    }

    static var engineVersion: String {
        String(decoding: readBytes(capacity: 64) { obadh_engine_version($0, $1) }, as: UTF8.self)
    }

    // MARK: - Transliteration

    /// The literal for the keys as typed (`obadh_transliterate_keys`): the same
    /// text `obadh_session_rank` returns as its literal, so the marked text and the
    /// bar cannot disagree. Needs no model and takes no lock.
    ///
    /// Any length: past `PreeditBound` the bounded call answers nothing (status 5),
    /// and the same text comes from `obadh_transliterate`, with the khanda-ta
    /// escape applied first, as the bounded call applies it.
    func literal(forKeys keys: String) -> String {
        if PreeditBound.contains(keys) {
            var keys = keys
            var status: UInt32 = 0
            let literal = keys.withUTF8 { input in
                String(decoding: Self.readBytes { out, cap in
                    obadh_transliterate_keys(input.baseAddress, input.count, out, cap, &status)
                }, as: UTF8.self)
            }
            if status != PreeditBound.tooLongStatus { return literal }
        }
        return transliterate(PreeditBound.escaped(keys))
    }

    /// Free text, escapes as given (`obadh_transliterate`).
    func transliterate(_ text: String) -> String {
        engineLock.lock()
        defer { engineLock.unlock() }
        guard let engineHandle else { return "" }
        var text = text
        return text.withUTF8 { input in
            String(decoding: Self.readBytes { out, cap in
                obadh_transliterate(engineHandle, input.baseAddress, input.count, out, cap)
            }, as: UTF8.self)
        }
    }

    /// Whether the whole token, as typed, is a smiley (`obadh_smiley`, strict: the
    /// keys are matched exactly as typed). Needs no model.
    func smiley(_ keys: String) -> SmileyMatch {
        guard !keys.isEmpty else { return .none }
        var keys = keys
        return keys.withUTF8 { input in
            EngineRecords.smiley(Self.readBytes(capacity: Int(OBADH_SMILEY_MAX_BYTES)) { out, cap in
                obadh_smiley(input.baseAddress, input.count, 0, out, cap, nil)
            })
        }
    }

    // MARK: - Model

    /// The generator's corrections in its own order (`obadh_model_detailed`), cut
    /// to `limit` (1 to 8). The same list `rank` returns as its gate section.
    func detailed(keys: String, limit: Int) -> [DetailedCorrection] {
        guard let model, !keys.isEmpty else { return [] }
        var keys = keys
        let limit = UInt32(min(8, max(1, limit)))
        return keys.withUTF8 { input in
            EngineRecords.detailedCorrections(Self.readBytes { out, cap in
                obadh_model_detailed(model, input.baseAddress, input.count, limit, out, cap, nil)
            })
        }
    }

    /// Lexicon frequency of `word` (0 if it is not an entry). Presence is `> 0`;
    /// no entry is stored with frequency 0. The baseline signal of the auto-insert
    /// gate's frequency-ratio rule.
    func frequency(of word: String) -> UInt64 {
        guard let model, !word.isEmpty else { return 0 }
        var word = word
        return word.withUTF8 { obadh_model_frequency(model, $0.baseAddress, $0.count) }
    }

    /// Whether `word` is an exact entry in the lexicon (`bn.fst`).
    func isLexiconWord(_ word: String) -> Bool {
        frequency(of: word) > 0
    }

    // MARK: - Session

    /// The candidates for the word being typed, best first in the engine's learned
    /// order, with the generator's own list (at `gateLimit`, 1 to 8) for the
    /// auto-insert gate, computed from the same generation.
    ///
    /// `committed` is the text before the word, as the host reports it; the engine
    /// reads its last 4096 bytes without cutting a word. Empty keys, keys past
    /// `PreeditBound`, or no model: an empty answer.
    func rank(committed: String, keys: String, gateLimit: Int) -> RankedCandidates {
        guard !keys.isEmpty else { return RankedCandidates() }
        var committed = committed
        var keys = keys
        let gateLimit = UInt32(min(8, max(1, gateLimit)))
        let now = UInt64(max(0, Date().timeIntervalSince1970))
        sessionLock.lock()
        defer { sessionLock.unlock() }
        guard let sessionHandle else { return RankedCandidates() }
        return committed.withUTF8 { context in
            keys.withUTF8 { input in
                EngineRecords.rank(Self.readBytes { out, cap in
                    obadh_session_rank(sessionHandle, context.baseAddress, context.count,
                                       input.baseAddress, input.count, now, 1, gateLimit, out, cap, nil)
                }, gate: true)
            }
        }
    }

    // MARK: - Marshalling

    /// Calls a size-reporting C writer with a stack buffer, and once more with an
    /// exact one only when the result does not fit. The ABI returns the required
    /// length and copies only when capacity is sufficient, so this is a single
    /// crossing with no heap allocation in the common case.
    private static func readBytes(
        capacity: Int = 4096,
        _ write: (UnsafeMutablePointer<UInt8>?, Int) -> Int
    ) -> [UInt8] {
        withUnsafeTemporaryAllocation(of: UInt8.self, capacity: capacity) { scratch -> [UInt8] in
            let required = write(scratch.baseAddress, scratch.count)
            guard required > 0 else { return [] }
            if required <= scratch.count {
                return Array(UnsafeBufferPointer(start: scratch.baseAddress, count: required))
            }
            return withUnsafeTemporaryAllocation(of: UInt8.self, capacity: required) { large -> [UInt8] in
                let written = write(large.baseAddress, large.count)
                guard written == required else { return [] }
                return Array(UnsafeBufferPointer(start: large.baseAddress, count: written))
            }
        }
    }
}
