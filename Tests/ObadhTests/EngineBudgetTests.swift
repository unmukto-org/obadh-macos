import Cocoa
import Darwin
import InputMethodKit
import ObadhBridge
import Testing

private final class BundleToken {}

#if DEBUG
private let isReleaseBuild = false
#else
private let isReleaseBuild = true
#endif

/// A host document that grows as the input method types into it.
private final class TypingClient: NSObject, IMKTextInput {
    var committed = ""
    var marked = ""

    func insertText(_ string: Any!, replacementRange: NSRange) {
        committed += (string as? NSAttributedString)?.string ?? (string as? String) ?? ""
        marked = ""
    }
    func setMarkedText(_ string: Any!, selectionRange: NSRange, replacementRange: NSRange) {
        marked = (string as? NSAttributedString)?.string ?? (string as? String) ?? ""
    }
    func selectedRange() -> NSRange { NSRange(location: ((committed + marked) as NSString).length, length: 0) }
    func markedRange() -> NSRange {
        marked.isEmpty ? NSRange(location: NSNotFound, length: 0)
            : NSRange(location: (committed as NSString).length, length: (marked as NSString).length)
    }
    func string(from range: NSRange, actualRange: NSRangePointer!) -> String! {
        let text = (committed + marked) as NSString
        guard NSMaxRange(range) <= text.length else { return nil }
        actualRange?.pointee = range
        return text.substring(with: range)
    }
    func attributedSubstring(from range: NSRange) -> NSAttributedString! { nil }
    func length() -> Int { ((committed + marked) as NSString).length }
    func characterIndex(for point: NSPoint, tracking mappingMode: IMKLocationToOffsetMappingMode,
                        inMarkedRange: UnsafeMutablePointer<ObjCBool>!) -> Int { 0 }
    func attributes(forCharacterIndex index: Int, lineHeightRectangle lineRect: UnsafeMutablePointer<NSRect>!) -> [AnyHashable: Any]! {
        lineRect?.pointee = .zero
        return [:]
    }
    func validAttributesForMarkedText() -> [Any]! { [] }
    func overrideKeyboard(withKeyboardNamed keyboardUniqueName: String!) {}
    func selectMode(_ modeIdentifier: String!) {}
    func supportsUnicode() -> Bool { true }
    func bundleIdentifier() -> String! { "org.unmukto.tests.budget" }
    func windowLevel() -> CGWindowLevel { 0 }
    func supportsProperty(_ property: TSMDocumentPropertyTag) -> Bool { false }
    func uniqueClientIdentifierString() -> String! { "budget" }
    func firstRect(forCharacterRange aRange: NSRange, actualRange: NSRangePointer!) -> NSRect { .zero }
}

/// The engine design's budgets (engine-1.0.md, 11.11), measured on this Mac:
/// letter p99 at most 8 ms of main-thread work, space p99 at most 16 ms, cold open
/// at most 150 ms, footprint growth at most 20 MB. Timings mean something only in
/// an optimized build, so the suite runs only in Release:
///
///     xcodebuild test -scheme Obadh -configuration Release \
///       -only-testing:ObadhTests/EngineBudgetTests
///
/// The ranking runs on the candidate queue, never on the main thread, so it is
/// reported apart from the main-thread budgets.
@MainActor
@Suite(.serialized, .enabled(if: isReleaseBuild, "timings mean something only in a Release build"))
struct EngineBudgetTests {
    static let corpus = """
        ami tomake onek bhalobashi amar sonar bangla ami tomay bhalobasi ajke abohawa khub \
        sundor tumi kemon acho ami bhalo achi kal amra dhaka jabo boi pora amar shokh ei \
        kajta kalker moddhe shesh korte hobe manus valo bondu school computer amader desher \
        manush khub porishrami ki korcho ekhon bristi porche cha khabe office theke fire eshe \
        ranna korbo shubho noboborsho
        """.split(separator: " ").map(String.init)

    private static func footprint() -> Int64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? Int64(info.phys_footprint) : 0
    }

    private static func milliseconds(_ body: () -> Void) -> Double {
        let start = DispatchTime.now().uptimeNanoseconds
        body()
        return Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
    }

    private static func summary(_ samples: [Double]) -> String {
        let sorted = samples.sorted()
        func at(_ q: Double) -> Double { sorted[min(sorted.count - 1, Int(Double(sorted.count) * q))] }
        return String(format: "n=%d p50=%.3f p99=%.3f max=%.3f ms", sorted.count, at(0.5), at(0.99), sorted.last ?? 0)
    }

    private static func p99(_ samples: [Double]) -> Double {
        let sorted = samples.sorted()
        return sorted[min(sorted.count - 1, Int(Double(sorted.count) * 0.99))]
    }

    private static var modelDirectory: URL? {
        Bundle(for: BundleToken.self).url(
            forResource: ObadhBridgeClient.modelDirectory.name, withExtension: nil,
            subdirectory: ObadhBridgeClient.modelDirectory.subdirectory)
    }

    /// Opening the model and ranking with it, on a handle of its own: the open's
    /// time, the first ranking's (which pages the files in), and the footprint the
    /// open and a typing session's worth of ranking add.
    @Test func openAndFootprint() throws {
        let directory = try #require(Self.modelDirectory)
        let before = Self.footprint()
        var model: OpaquePointer?
        let path = Array(directory.path.utf8)
        let open = Self.milliseconds {
            model = path.withUnsafeBufferPointer { obadh_model_open($0.baseAddress, $0.count, nil, nil) }
        }
        let opened = try #require(model)
        defer { obadh_model_free(opened) }
        let afterOpen = Self.footprint()
        let session = try #require(obadh_session_new(opened, nil))
        defer { obadh_session_free(session) }
        var buffer = [UInt8](repeating: 0, count: 65_536)
        func rank(_ context: String, _ keys: String) {
            var context = context
            var keys = keys
            context.withUTF8 { committed in
                keys.withUTF8 { input in
                    _ = obadh_session_rank(session, committed.baseAddress, committed.count, input.baseAddress, input.count,
                                           0, 1, 6, &buffer, buffer.count, nil)
                }
            }
        }
        let first = Self.milliseconds { rank("", "ami") }
        var context = ""
        for word in Self.corpus {
            for end in word.indices { rank(context, String(word[...end])) }
            context += word + " "
        }
        let afterRanking = Self.footprint()
        let growth = Double(afterRanking - before) / 1_048_576
        print(String(format: "OBADH-BUDGET open %.1f ms, first rank %.1f ms, footprint +%.1f MB after open, +%.1f MB after ranking",
                     open, first, Double(afterOpen - before) / 1_048_576, growth))
        #expect(open <= 150)
        #expect(growth <= 20)
    }

    /// The main thread's work for each key, through the real controller, typing
    /// into a document that grows: the literal, the marked text, the context read
    /// at a word's start and the fetch's dispatch. Then the merge of each fetch
    /// into the composition, which is the main thread's other work for a letter,
    /// and the fetch itself on a background queue, as the candidate queue runs it.
    @Test func typing() async throws {
        let engine = ObadhBridgeClient.shared
        engine.openModel(in: Bundle(for: BundleToken.self))
        let defaults = UserDefaults.standard
        let keys = [ObadhPreferences.candidateBarEnabledKey, ObadhPreferences.autoInsertEnabledKey, "learnedWords"]
        let saved = keys.map { defaults.object(forKey: $0) }
        keys.forEach { defaults.removeObject(forKey: $0) }
        defer {
            for (key, value) in zip(keys, saved) {
                if let value { defaults.set(value, forKey: key) } else { defaults.removeObject(forKey: key) }
            }
        }

        func key(_ characters: String, keyCode: UInt16 = 0) -> NSEvent {
            NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
                             context: nil, characters: characters, charactersIgnoringModifiers: characters,
                             isARepeat: false, keyCode: keyCode)!
        }

        var letters: [Double] = []
        var spaces: [Double] = []
        let client = TypingClient()
        let controller: ObadhInputController = ObadhInputController(server: nil, delegate: nil, client: nil)
        for _ in 0..<3 {
            for word in Self.corpus {
                for character in word {
                    let event = key(String(character))
                    letters.append(Self.milliseconds { _ = controller.handle(event, client: client) })
                    // A fast typist's pace, so the fetches land between keys.
                    try await Task.sleep(for: .milliseconds(40))
                }
                let space = key(" ", keyCode: 49)
                spaces.append(Self.milliseconds { _ = controller.handle(space, client: client) })
                try await Task.sleep(for: .milliseconds(40))
            }
        }

        // The fetch and the merge, word by word with the context as typed.
        var fetches: [Double] = []
        var ranks: [Double] = []
        var merges: [Double] = []
        var context = ""
        for word in Self.corpus {
            let session = CompositionSession(engine: engine, candidateLimit: { 5 })
            for character in word {
                session.append(character)
                let roman = session.roman, baseline = session.baseline
                let limit = session.fetchLimit, isWordLike = session.isWordLike
                let wordContext = context
                var fetch = CandidateFetch()
                var fetchTime = 0.0
                var rankTime = 0.0
                DispatchQueue.global(qos: .userInitiated).sync {
                    fetchTime = Self.milliseconds {
                        fetch = CandidateFetch.run(engine: engine, roman: roman, baseline: baseline,
                                                   context: wordContext, limit: limit, isWordLike: isWordLike)
                    }
                    rankTime = Self.milliseconds { _ = engine.rank(committed: wordContext, keys: roman, gateLimit: limit) }
                }
                fetches.append(fetchTime)
                ranks.append(rankTime)
                let generation = session.generation
                merges.append(Self.milliseconds {
                    session.mergeCandidates(fetch.candidates, generation: generation)
                    session.applyCorrections(baselineFrequency: fetch.baselineFrequency, corrections: fetch.corrections,
                                             allowsTypoCorrection: true, isProtected: { _ in false })
                })
            }
            context += (session.takeCommit() ?? "") + " "
        }
        let perLetter = zip(letters.prefix(merges.count), merges).map { $0 + $1 }

        print("OBADH-BUDGET letter handle \(Self.summary(letters))")
        print("OBADH-BUDGET letter merge \(Self.summary(merges))")
        print("OBADH-BUDGET letter main thread (handle + merge) \(Self.summary(perLetter))")
        print("OBADH-BUDGET space handle \(Self.summary(spaces))")
        print("OBADH-BUDGET fetch off the main thread \(Self.summary(fetches))")
        print("OBADH-BUDGET rank alone off the main thread \(Self.summary(ranks))")
        #expect(Self.p99(letters) + Self.p99(merges) <= 8)
        #expect(Self.p99(spaces) <= 16)
    }
}
