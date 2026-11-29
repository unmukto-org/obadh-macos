import Cocoa
import InputMethodKit

/// A text field as voice typing sees one: committed text, marked text, and an
/// answer to "what is before the caret", which decides the leading space.
final class VoiceFakeClient: NSObject, IMKTextInput {
    private(set) var committed: String
    private(set) var marked = ""
    /// Every call, in order, for tests that care how the text got there.
    private(set) var calls: [String] = []
    /// False for a host that will not say what is before the caret.
    var reportsContext = true

    init(text: String = "") { committed = text }

    var text: String { committed + marked }

    func insertText(_ string: Any!, replacementRange: NSRange) {
        let inserted = Self.plain(string)
        committed += inserted
        marked = ""
        calls.append("insert(\(inserted))")
    }

    func setMarkedText(_ string: Any!, selectionRange: NSRange, replacementRange: NSRange) {
        marked = Self.plain(string)
        calls.append("mark(\(marked))")
    }

    private static func plain(_ value: Any?) -> String {
        (value as? NSAttributedString)?.string ?? (value as? String) ?? ""
    }

    func selectedRange() -> NSRange {
        reportsContext ? NSRange(location: (committed as NSString).length, length: 0)
                       : NSRange(location: NSNotFound, length: 0)
    }
    func markedRange() -> NSRange {
        marked.isEmpty
            ? NSRange(location: NSNotFound, length: 0)
            : NSRange(location: (committed as NSString).length, length: (marked as NSString).length)
    }
    func attributedSubstring(from range: NSRange) -> NSAttributedString! {
        guard reportsContext, range.location != NSNotFound,
              NSMaxRange(range) <= (text as NSString).length else { return nil }
        return NSAttributedString(string: (text as NSString).substring(with: range))
    }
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
    func bundleIdentifier() -> String! { "org.unmukto.tests.voiceclient" }
    func windowLevel() -> CGWindowLevel { 0 }
    func supportsProperty(_ property: TSMDocumentPropertyTag) -> Bool { false }
    func uniqueClientIdentifierString() -> String! { "voice-fake" }
    func string(from range: NSRange, actualRange: NSRangePointer!) -> String! { nil }
    func firstRect(forCharacterRange aRange: NSRange, actualRange: NSRangePointer!) -> NSRect { .zero }
}

/// A microphone that is never a microphone.
final class FakeCapture: VoiceAudioCapturing, @unchecked Sendable {
    var onSamples: (@Sendable (UnsafeBufferPointer<Float>) -> Void)?
    var onLevel: (@Sendable (Float) -> Void)?
    var onFailure: (@Sendable (Error) -> Void)?
    var hasDelivered = false
    var startError: Error?
    private(set) var isRunning = false
    private(set) var starts = 0
    private(set) var stops = 0

    /// Answers at once, on the caller's thread, so a test sees the outcome
    /// without waiting.
    func start(_ completion: @escaping @Sendable (Error?) -> Void) {
        if let startError {
            completion(startError)
            return
        }
        starts += 1
        isRunning = true
        completion(nil)
    }

    func stop() {
        stops += 1
        isRunning = false
    }

    /// One buffer of audio arriving.
    func deliver(level: Float = 0.5) {
        hasDelivered = true
        onLevel?(level)
        let samples = [Float](repeating: 0, count: 800)
        samples.withUnsafeBufferPointer { onSamples?($0) }
    }
}

/// A recognizer the test scripts: it says what the test tells it to.
final class FakeRecognizer: VoiceRecognizing, @unchecked Sendable {
    var onTranscript: (@Sendable (String, VoiceTranscript) -> Void)?
    var onStreamingReady: (@Sendable (Bool) -> Void)?
    var onFinished: (@Sendable (String) -> Void)?
    var onVoiceActivity: (@Sendable () -> Void)?
    var onFailure: (@Sendable (String, VoiceSessionFailure) -> Void)?
    var onMarkAnchored: (@Sendable (String, Int, Int) -> Void)?

    private(set) var dictationID: String?
    private(set) var loaded = false
    private(set) var cancelled = false
    private(set) var unloaded = false
    private(set) var finishes: [Bool] = []
    private(set) var anchors: [Int] = []
    private(set) var samples = 0
    /// What a finish will report as the final text. Nil: do not answer.
    var finalText: String?
    /// True: a finish is answered only when the test calls `answer`, the way the
    /// pipeline answers a moment later from its own queue.
    var answersLater = false

    func anchorMark(id: Int) { anchors.append(id) }
    func load(streaming: VoiceRecognitionPipeline.StreamingConfiguration) { loaded = true }
    func begin(dictationID: String) { self.dictationID = dictationID }
    func append(_ samples: UnsafeBufferPointer<Float>) { self.samples += samples.count }
    func cancel() { cancelled = true }
    func unload() { unloaded = true }

    func finish(postRoll: Bool) {
        finishes.append(postRoll)
        // Like the pipeline: with post-roll it waits for more audio, and answers
        // once told there will be none.
        guard !postRoll, !answersLater else { return }
        answer()
    }

    /// The final text, and word that the dictation is over.
    func answer() {
        guard !cancelled, let finalText, let dictationID else { return }
        onTranscript?(dictationID, VoiceTranscript(text: finalText, stableLength: finalText.count, isFinal: true))
        onFinished?(dictationID)
    }

    /// A hypothesis: `stable` words settled, the rest still forming.
    func say(_ text: String, stable: String = "") {
        guard let dictationID else { return }
        onTranscript?(dictationID, VoiceTranscript(text: text, stableLength: stable.count, isFinal: false))
    }
}

final class FakeIndicator: VoiceIndicating {
    private(set) var states: [VoiceIndicatorState] = []
    private(set) var isVisible = false
    private(set) var level: Float = 0

    var current: VoiceIndicatorState? { isVisible ? states.last : nil }
    var notices: [VoiceNotice] {
        states.compactMap { if case .notice(let notice) = $0 { notice } else { nil } }
    }

    func show(_ state: VoiceIndicatorState, anchor: CGRect?) {
        if states.last != state || !isVisible { states.append(state) }
        isVisible = true
    }
    func setLevel(_ level: Float) { self.level = level }
    func hide() { isVisible = false }
}

final class FakePermission: VoiceMicrophonePermission, @unchecked Sendable {
    var state: VoiceMicrophonePermissionState
    private(set) var requests = 0
    private var pending: (@Sendable (Bool) -> Void)?

    init(_ state: VoiceMicrophonePermissionState) { self.state = state }

    func request(_ completion: @escaping @Sendable (Bool) -> Void) {
        requests += 1
        pending = completion
    }

    /// The user answers macOS's prompt.
    func answer(_ granted: Bool) {
        state = granted ? .granted : .denied
        pending?(granted)
        pending = nil
    }
}

final class FakeHost: VoiceTypingHost {
    private(set) var commits = 0
    /// Text "being typed" that the host commits when voice typing starts.
    var pendingText = ""

    func commitForVoice(_ client: IMKTextInput) {
        commits += 1
        if !pendingText.isEmpty {
            client.insertText(pendingText, replacementRange: NSRange(location: NSNotFound, length: 0))
            pendingText = ""
        }
    }
}

func keyEvent(_ characters: String, keyCode: UInt16, flags: UInt = 0, isRepeat: Bool = false) -> NSEvent {
    NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: NSEvent.ModifierFlags(rawValue: flags), timestamp: 0,
        windowNumber: 0, context: nil, characters: characters, charactersIgnoringModifiers: characters,
        isARepeat: isRepeat, keyCode: keyCode
    )!
}

func modifierEvent(keyCode: UInt16, flags: UInt) -> NSEvent {
    NSEvent.keyEvent(
        with: .flagsChanged, location: .zero, modifierFlags: NSEvent.ModifierFlags(rawValue: flags), timestamp: 0,
        windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "",
        isARepeat: false, keyCode: keyCode
    )!
}

/// Lets the work the coordinator hopped to the main queue run.
@MainActor
func drainMainQueue() async {
    for _ in 0..<3 {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
    }
}
