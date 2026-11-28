import Cocoa
import InputMethodKit
import Testing

private final class BundleToken {}

/// A text field as the input method sees one: committed text and marked text, as
/// IMK's calls leave them. It never reports a caret, so the candidate bar is never
/// drawn and the test stays off screen.
private final class FakeClient: NSObject, IMKTextInput {
    private(set) var committed = ""
    private(set) var marked = ""
    var text: String { committed + marked }

    func insertText(_ string: Any!, replacementRange: NSRange) {
        committed += Self.plain(string)
        marked = ""
    }

    func setMarkedText(_ string: Any!, selectionRange: NSRange, replacementRange: NSRange) {
        marked = Self.plain(string)
    }

    private static func plain(_ value: Any?) -> String {
        (value as? NSAttributedString)?.string ?? (value as? String) ?? ""
    }

    func selectedRange() -> NSRange { NSRange(location: (text as NSString).length, length: 0) }
    func markedRange() -> NSRange {
        marked.isEmpty
            ? NSRange(location: NSNotFound, length: 0)
            : NSRange(location: (committed as NSString).length, length: (marked as NSString).length)
    }
    func attributedSubstring(from range: NSRange) -> NSAttributedString! { NSAttributedString(string: "") }
    func length() -> Int { (text as NSString).length }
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
    func bundleIdentifier() -> String! { "org.unmukto.tests.fakeclient" }
    func windowLevel() -> CGWindowLevel { 0 }
    func supportsProperty(_ property: TSMDocumentPropertyTag) -> Bool { false }
    func uniqueClientIdentifierString() -> String! { "fake" }
    func string(from range: NSRange, actualRange: NSRangePointer!) -> String! { "" }
    func firstRect(forCharacterRange aRange: NSRange, actualRange: NSRangePointer!) -> NSRect { .zero }
}

/// Space on a word auto-insert changed holds it as marked text, and the next
/// backspace puts back what was typed, the macOS form of obadh-ios's commit undo.
/// Driven through the real controller, engine and lexicon, with the defaults
/// (auto-insert on, the bar on) as a first run has them.
@MainActor
@Suite(.serialized)
struct HeldWordTests {
    private let store = LearnedWordStore()
    private static let keys = [
        ObadhPreferences.autoInsertEnabledKey,
        ObadhPreferences.candidateBarEnabledKey,
        ObadhPreferences.candidateCountKey,
        "learnedWords",
    ]

    init() {
        _ = ObadhBridgeClient.shared.configureModels(in: Bundle(for: BundleToken.self))
    }

    /// Runs `body` on first-run settings and an empty learned store, and puts back
    /// whatever was stored before.
    private func withDefaults(_ body: () async throws -> Void) async rethrows {
        let defaults = UserDefaults.standard
        let saved = Self.keys.map { defaults.object(forKey: $0) }
        Self.keys.forEach { defaults.removeObject(forKey: $0) }
        defer {
            for (key, value) in zip(Self.keys, saved) {
                if let value { defaults.set(value, forKey: key) } else { defaults.removeObject(forKey: key) }
            }
        }
        try await body()
    }

    private func key(_ characters: String, keyCode: UInt16 = 0) -> NSEvent {
        NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
            context: nil, characters: characters, charactersIgnoringModifiers: characters,
            isARepeat: false, keyCode: keyCode
        )!
    }

    private func type(_ roman: String, into controller: ObadhInputController, _ client: FakeClient) {
        for character in roman { #expect(controller.handle(key(String(character)), client: client)) }
    }

    private func space(_ controller: ObadhInputController, _ client: FakeClient) -> Bool {
        controller.handle(key(" ", keyCode: 49), client: client)
    }

    private func backspace(_ controller: ObadhInputController, _ client: FakeClient) -> Bool {
        controller.handle(key("\u{7F}", keyCode: 51), client: client)
    }

    /// Waits for the background fetch to land, which is what arms a correction.
    private func settle() async throws {
        try await Task.sleep(for: .milliseconds(150))
    }

    private func makeController() -> ObadhInputController {
        // No client proxy: IMK accepts only its own, so the fake is passed per key, as
        // IMK passes the sender to `handle(_:client:)`.
        ObadhInputController(server: nil, delegate: nil, client: nil)
    }

    @Test func autoInsertIsOnByDefault() async {
        await withDefaults {
            #expect(ObadhPreferences.autoInsertEnabled)
            #expect(ObadhPreferences.autoInsertActive)
            // A stored choice is kept, and the bar is still required.
            UserDefaults.standard.set(false, forKey: ObadhPreferences.autoInsertEnabledKey)
            #expect(!ObadhPreferences.autoInsertActive)
            UserDefaults.standard.set(true, forKey: ObadhPreferences.autoInsertEnabledKey)
            UserDefaults.standard.set(false, forKey: ObadhPreferences.candidateBarEnabledKey)
            #expect(!ObadhPreferences.autoInsertActive)
        }
    }

    @Test func backspaceRightAfterACorrectionRestoresTheTypedWord() async throws {
        try await withDefaults {
            let client = FakeClient()
            let controller = makeController()
            type("valo", into: controller, client)
            #expect(client.marked == "ভাল")
            try await settle()

            #expect(space(controller, client))
            // Held: the correction and its space are still marked, nothing committed.
            #expect(client.committed == "")
            #expect(client.marked == "ভালো ")

            #expect(backspace(controller, client))
            #expect(client.text == "ভাল", "Backspace right after a correction restores the typed word")
            #expect(client.marked == "")
            // Only the first backspace undoes; the next is the host's.
            #expect(!backspace(controller, client))

            // And the typed spelling is kept from auto-insert from now on.
            let deadline = Date().addingTimeInterval(2)
            while !store.isProtected("ভাল") && Date() < deadline {
                try await Task.sleep(for: .milliseconds(10))
            }
            #expect(store.isProtected("ভাল"))
            type("valo", into: controller, client)
            try await settle()
            #expect(space(controller, client))
            #expect(client.text == "ভালভাল ")
        }
    }

    /// Any other key keeps the held word: it is inserted, space and all, and the
    /// key then does what it always does.
    @Test func theNextWordKeepsTheCorrection() async throws {
        try await withDefaults {
            let client = FakeClient()
            let controller = makeController()
            type("valo", into: controller, client)
            try await settle()
            #expect(space(controller, client))
            type("ami", into: controller, client)
            #expect(client.committed == "ভালো ")
            #expect(client.marked == "আমি")
            #expect(space(controller, client))
            #expect(client.text == "ভালো আমি ")
        }
    }

    /// A focus change or a click commits the composition through
    /// `commitComposition`, which must not lose a held word.
    @Test func committingTheCompositionKeepsAHeldWord() async throws {
        try await withDefaults {
            let client = FakeClient()
            let controller = makeController()
            type("valo", into: controller, client)
            try await settle()
            #expect(space(controller, client))
            controller.commitComposition(client)
            #expect(client.committed == "ভালো ")
            #expect(client.marked == "")
        }
    }

    /// A word space does not change commits at once, as it always has.
    @Test func anUnchangedWordCommitsAtOnce() async throws {
        try await withDefaults {
            let client = FakeClient()
            let controller = makeController()
            type("ami", into: controller, client)
            try await settle()
            #expect(space(controller, client))
            #expect(client.committed == "আমি ")
            #expect(client.marked == "")
            #expect(!backspace(controller, client))
        }
    }
}
