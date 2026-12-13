import Cocoa
import InputMethodKit
import Testing

private final class BundleToken {}

/// A host document: committed text, an insertion point, and marked text at it,
/// with the ways real hosts answer a read.
private final class DocumentClient: NSObject, IMKTextInput {
    enum Answer {
        /// The requested range, reported as such.
        case exact
        /// The requested text, with no range reported.
        case unreported
        /// More than was asked for: the requested range and everything after it.
        case pastTheEnd
        /// The requested text, reported shifted by this many units.
        case shifted(Int)
        /// Nothing from `string(from:actualRange:)`; only the attributed form.
        case attributedOnly
        case nothing
    }

    var document: String
    var caret: Int
    var marked = ""
    var answer: Answer = .exact
    var reportsSelection = true
    private(set) var reads = 0

    init(_ document: String, caret: Int? = nil) {
        self.document = document
        self.caret = caret ?? (document as NSString).length
    }

    private var text: NSString {
        let committed = document as NSString
        return (committed.substring(to: caret) + marked + committed.substring(from: caret)) as NSString
    }

    func selectedRange() -> NSRange {
        reportsSelection ? NSRange(location: caret + (marked as NSString).length, length: 0) : NSRange(location: NSNotFound, length: 0)
    }

    func markedRange() -> NSRange {
        marked.isEmpty ? NSRange(location: NSNotFound, length: 0) : NSRange(location: caret, length: (marked as NSString).length)
    }

    func string(from range: NSRange, actualRange: NSRangePointer!) -> String! {
        reads += 1
        switch answer {
        case .nothing, .attributedOnly:
            return nil
        case .exact:
            actualRange?.pointee = range
            return text.substring(with: range)
        case .unreported:
            return text.substring(with: range)
        case .pastTheEnd:
            let extended = NSRange(location: range.location, length: text.length - range.location)
            actualRange?.pointee = extended
            return text.substring(with: extended)
        case .shifted(let by):
            let shifted = NSRange(location: range.location + by, length: range.length)
            actualRange?.pointee = shifted
            return text.substring(with: shifted)
        }
    }

    func attributedSubstring(from range: NSRange) -> NSAttributedString! {
        guard case .attributedOnly = answer else { return nil }
        reads += 1
        return NSAttributedString(string: text.substring(with: range))
    }

    func insertText(_ string: Any!, replacementRange: NSRange) {
        let inserted = (string as? NSAttributedString)?.string ?? (string as? String) ?? ""
        let committed = document as NSString
        document = committed.substring(to: caret) + inserted + committed.substring(from: caret)
        caret += (inserted as NSString).length
        marked = ""
    }

    func setMarkedText(_ string: Any!, selectionRange: NSRange, replacementRange: NSRange) {
        marked = (string as? NSAttributedString)?.string ?? (string as? String) ?? ""
    }

    func length() -> Int { text.length }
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
    func bundleIdentifier() -> String! { "org.unmukto.tests.documentclient" }
    func windowLevel() -> CGWindowLevel { 0 }
    func supportsProperty(_ property: TSMDocumentPropertyTag) -> Bool { false }
    func uniqueClientIdentifierString() -> String! { "document" }
    func firstRect(forCharacterRange aRange: NSRange, actualRange: NSRangePointer!) -> NSRect { .zero }
}

/// The context a word is ranked in: the committed text before the insertion point,
/// as the host reports it, and nothing when the host gives none.
@MainActor
struct CommittedContextTests {
    @Test func noTextGivesNoContext() {
        #expect(CommittedContext.before(in: DocumentClient("")) == "")
        // At the very start of a document there is nothing before the word.
        #expect(CommittedContext.before(in: DocumentClient("আমি ভাত খাই", caret: 0)) == "")
    }

    @Test func aHostThatReportsNoInsertionPointGivesNoContext() {
        let client = DocumentClient("আমি ভাত ")
        client.reportsSelection = false
        #expect(CommittedContext.before(in: client) == "")
        #expect(client.reads == 0)
    }

    @Test func aHostThatAnswersNothingGivesNoContext() {
        let client = DocumentClient("আমি ভাত ")
        client.answer = .nothing
        #expect(CommittedContext.before(in: client) == "")
    }

    @Test func aShortContextIsTheWholeTextBeforeTheWord() {
        #expect(CommittedContext.before(in: DocumentClient("আমি ভাত ")) == "আমি ভাত ")
    }

    /// The text after the insertion point is never part of it.
    @Test func textAfterTheInsertionPointIsLeftOut() {
        let document = "আমি ভাত খাই"
        let client = DocumentClient(document, caret: ("আমি " as NSString).length)
        #expect(CommittedContext.before(in: client) == "আমি ")
        // Nor when the host answers with more than was asked for.
        client.answer = .pastTheEnd
        #expect(CommittedContext.before(in: client) == "আমি ")
    }

    /// On macOS the marked text is apart from the committed text: the context ends
    /// where it starts.
    @Test func markedTextIsNotContext() {
        let client = DocumentClient("আমি ভাত ")
        client.marked = "খা"
        #expect(CommittedContext.before(in: client) == "আমি ভাত ")
    }

    /// A long document gives its last 4098 UTF-16 units, which always cover the
    /// 4096 bytes the engine reads; the engine decides where its window starts.
    @Test func aLongContextIsCutToTheRead() {
        let document = String(repeating: "আমার সোনার বাংলা ", count: 1_000)
        let context = CommittedContext.before(in: DocumentClient(document))
        let units = document as NSString
        #expect((context as NSString).length == CommittedContext.readLimit)
        #expect(context == units.substring(from: units.length - CommittedContext.readLimit))
        #expect(context.utf8.count > 4_096)
    }

    /// A read that starts inside an emoji's surrogate pair drops its broken half;
    /// an emoji inside the context is kept whole.
    @Test func anEmojiCutByTheReadIsDropped() {
        let tail = String(repeating: "a", count: CommittedContext.readLimit - 1)
        let document = "শুরু 😀" + tail
        let context = CommittedContext.before(in: DocumentClient(document))
        #expect(context == tail)
        #expect(CommittedContext.before(in: DocumentClient("ভালো 😀 ")) == "ভালো 😀 ")
        let requested = NSRange(location: 1, length: tail.utf16.count + 1)
        let expanded = NSRange(location: 0, length: tail.utf16.count + 2)
        #expect(CommittedContext.clipped("😀\(tail)" as NSString, requested: requested, actual: expanded) == tail)
    }

    /// A host that reports another range than the one asked for: only the part
    /// before the insertion point counts.
    @Test func aShiftedAnswerKeepsOnlyWhatLiesBeforeTheInsertionPoint() {
        let client = DocumentClient("আমি ভাত খাই", caret: ("আমি ভাত " as NSString).length)
        client.answer = .shifted(2)
        // Starts past the requested start and ends past the insertion point: the
        // two units it skipped are simply not there.
        #expect(CommittedContext.before(in: client) == "ি ভাত ")
        client.answer = .unreported
        #expect(CommittedContext.before(in: client) == "আমি ভাত ")
    }

    @Test func aHostThatAnswersOnlyTheAttributedFormStillGivesContext() {
        let client = DocumentClient("আমি ভাত ")
        client.answer = .attributedOnly
        #expect(CommittedContext.before(in: client) == "আমি ভাত ")
    }

    @Test func clippingTakesOnlyAnAnswerItCanPlace() {
        let requested = NSRange(location: 10, length: 4)
        let unknown = NSRange(location: NSNotFound, length: 0)
        #expect(CommittedContext.clipped("abcd", requested: requested, actual: unknown) == "abcd")
        // Without a reported range, a shorter or longer answer cannot be placed.
        #expect(CommittedContext.clipped("abc", requested: requested, actual: unknown) == "")
        #expect(CommittedContext.clipped("abcde", requested: requested, actual: unknown) == "")
        // An answer that ends before the insertion point is not the context.
        #expect(CommittedContext.clipped("abcd", requested: requested, actual: NSRange(location: 8, length: 4)) == "")
        // One that starts after it, likewise.
        #expect(CommittedContext.clipped("abcd", requested: requested, actual: NSRange(location: 15, length: 4)) == "")
        #expect(CommittedContext.clipped("abcd", requested: requested, actual: NSRange(location: 10, length: 3)) == "")
        #expect(CommittedContext.clipped("abcd", requested: requested, actual: NSRange(location: Int.max - 1, length: 4)) == "")
        #expect(CommittedContext.clipped("abcdef", requested: requested, actual: NSRange(location: 10, length: 6)) == "abcd")
    }
}

/// The context as the input method reads it while typing: once when a word
/// begins, never with the bar off, and the engine ranks with whatever it is.
@MainActor
@Suite(.serialized)
struct ControllerContextTests {
    private static let keys = [ObadhPreferences.candidateBarEnabledKey, ObadhPreferences.autoInsertEnabledKey]

    init() {
        ObadhBridgeClient.shared.openModel(in: Bundle(for: BundleToken.self))
    }

    private func withBar(_ enabled: Bool, _ body: () throws -> Void) rethrows {
        let defaults = UserDefaults.standard
        let saved = Self.keys.map { defaults.object(forKey: $0) }
        defaults.set(enabled, forKey: ObadhPreferences.candidateBarEnabledKey)
        defer {
            for (key, value) in zip(Self.keys, saved) {
                if let value { defaults.set(value, forKey: key) } else { defaults.removeObject(forKey: key) }
            }
        }
        try body()
    }

    private func key(_ characters: String, keyCode: UInt16 = 0) -> NSEvent {
        NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
            context: nil, characters: characters, charactersIgnoringModifiers: characters,
            isARepeat: false, keyCode: keyCode
        )!
    }

    @Test func theContextIsReadOnceAWord() {
        withBar(true) {
            let client = DocumentClient("আমি ")
            let controller: ObadhInputController = ObadhInputController(server: nil, delegate: nil, client: nil)
            for character in "vat" { _ = controller.handle(key(String(character)), client: client) }
            #expect(client.reads == 1)
            _ = controller.handle(key(" ", keyCode: 49), client: client)
            for character in "khai" { _ = controller.handle(key(String(character)), client: client) }
            #expect(client.reads == 2)
            _ = controller.handle(key("\u{1B}", keyCode: 53), client: client)
        }
    }

    @Test func withTheBarOffTheHostIsNeverAsked() {
        withBar(false) {
            let client = DocumentClient("আমি ")
            let controller: ObadhInputController = ObadhInputController(server: nil, delegate: nil, client: nil)
            for character in "vat" { _ = controller.handle(key(String(character)), client: client) }
            _ = controller.handle(key(" ", keyCode: 49), client: client)
            #expect(client.reads == 0)
            #expect(client.document == "আমি ভাত ")
        }
    }

    /// Whatever the context, the literal stays first and the gate list is the
    /// generator's: context moves only the bar's order after the literal.
    @Test(arguments: [
        "",
        "আমি ",
        String(repeating: "আমার সোনার বাংলা ", count: 1_000),
        "ভালো 😀 ",
        "😀",
    ])
    func rankingTakesAnyContext(context: String) {
        let engine = ObadhBridgeClient.shared
        let ranked = engine.rank(committed: context, keys: "valo", gateLimit: 6)
        #expect(ranked.items.filter(\.isLiteral).map(\.text) == [engine.literal(forKeys: "valo")])
        #expect(ranked.displayTexts.contains("ভালো"))
        #expect(ranked.gate == engine.detailed(keys: "valo", limit: 6))
    }
}
