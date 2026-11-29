import Carbon.HIToolbox
import Cocoa
import InputMethodKit

/// Where the bundled speech model lives. It ships inside the input method; there
/// is no download. `manifest.json` beside the files lists their sizes and hashes,
/// which every build checks (scripts/verify-voice-model.sh).
enum VoiceModel {
    static let directory = "ObadhModels/voice/bn-streaming"

    /// The recognizer's files, or nil if any is missing from the bundle.
    static func configuration(in bundle: Bundle = .main) -> VoiceRecognitionPipeline.StreamingConfiguration? {
        guard let resources = bundle.resourceURL else { return nil }
        let folder = resources.appendingPathComponent(directory, isDirectory: true)
        let paths = SherpaStreamingRecognizer.Paths(
            encoder: folder.appendingPathComponent("encoder.int8.onnx"),
            decoder: folder.appendingPathComponent("decoder.onnx"),
            joiner: folder.appendingPathComponent("joiner.int8.onnx"),
            tokens: folder.appendingPathComponent("tokens.txt"),
            modelType: "zipformer2"
        )
        let files = [paths.encoder, paths.decoder, paths.joiner, paths.tokens]
        guard files.allSatisfy({ FileManager.default.fileExists(atPath: $0.path) }) else { return nil }
        return .init(paths: paths)
    }
}

/// The recognition boundary, as obadh-ios has it (`VoiceSessionDependencies`), so
/// the session can be driven in tests without a model.
protocol VoiceRecognizing: AnyObject, Sendable {
    var onTranscript: (@Sendable (String, VoiceTranscript) -> Void)? { get set }
    var onStreamingReady: (@Sendable (Bool) -> Void)? { get set }
    var onFinished: (@Sendable (String) -> Void)? { get set }
    var onVoiceActivity: (@Sendable () -> Void)? { get set }
    var onFailure: (@Sendable (String, VoiceSessionFailure) -> Void)? { get set }
    var onMarkAnchored: (@Sendable (String, Int, Int) -> Void)? { get set }
    func anchorMark(id: Int)
    func load(streaming: VoiceRecognitionPipeline.StreamingConfiguration)
    func begin(dictationID: String)
    func append(_ samples: UnsafeBufferPointer<Float>)
    func finish(postRoll: Bool)
    func cancel()
    func unload()
}

extension VoiceRecognitionPipeline: VoiceRecognizing {}

/// One reconciler step as the two calls an input method can make: text to insert
/// for good, and the marked (underlined) text to leave after it.
///
/// The committed words go in with `insertText`, which also replaces whatever was
/// marked. The tentative tail, usually the last word, is then set as marked text,
/// exactly as a word being typed is. The host owns the marked range, so unlike the
/// iOS keyboard there is nothing to find or verify before rewriting it.
struct VoiceMarkedTextPlan: Equatable {
    /// Newly committed text. Empty when nothing new is final.
    let insert: String
    /// The tentative tail that should be marked afterwards. May be empty.
    let marked: String

    init(_ step: VoiceDraftReconciler.Step) {
        let desired = step.desiredText
        let retained = step.retainedText
        if desired.hasSuffix(retained) {
            insert = String(desired.dropLast(retained.count))
            marked = retained
        } else {
            // Cannot happen (the reconciler builds one from the other), but never
            // drop speech if it does.
            insert = desired
            marked = ""
        }
    }
}

/// The punctuation keys that place a mark while dictating hands-free, in the way
/// obadh-ios's punctuation row does. The full stop gives the daari, as it does
/// when typing with Obadh.
enum VoiceKeyboardPunctuation {
    static func mark(for characters: String, placed: [String]) -> String? {
        switch characters {
        case ".", "|", "।": "।"
        case ",": ","
        case "?": "?"
        case "!": "!"
        case ";": ";"
        case ":": ":"
        case "-": "-"
        case "(": "("
        case ")": ")"
        case "\"", "“", "”": VoicePunctuation.Key.quote.mark(after: placed)
        case "…": "…"
        default: nil
        }
    }
}

/// What the indicator can say. Control labels and messages are plain English.
enum VoiceIndicatorState: Equatable {
    /// The microphone is opening.
    case starting
    case listening
    /// Stopped; the last words are still being recognized.
    case finishing
    case notice(VoiceNotice)
}

enum VoiceNotice: Equatable {
    /// macOS is asking for the microphone.
    case requestingMicrophone
    /// Just allowed. The first dictation starts with the next press.
    case microphoneAllowed
    case microphoneDenied
    case noMicrophone
    case microphoneFailed
    case modelMissing
    case secureField
    case stoppedForSilence
    case tooMuchAudio

    var text: String {
        switch self {
        case .requestingMicrophone: "Allow the microphone to use voice typing"
        case .microphoneAllowed: "Microphone allowed. Press the shortcut again to talk."
        case .microphoneDenied: "Obadh cannot use the microphone. Click to open Privacy settings."
        case .noMicrophone: "No microphone found"
        case .microphoneFailed: "The microphone stopped working"
        case .modelMissing: "The speech model is missing. Reinstall Obadh."
        case .secureField: "Voice typing is off in password fields"
        case .stoppedForSilence: "Stopped listening"
        case .tooMuchAudio: "Voice typing fell behind and stopped"
        }
    }

    var isProblem: Bool {
        switch self {
        case .requestingMicrophone, .microphoneAllowed, .stoppedForSilence: false
        default: true
        }
    }

    /// A click on the indicator opens the Microphone list in Privacy & Security.
    var opensMicrophoneSettings: Bool { self == .microphoneDenied }

    /// How long it stays up. The request stays until macOS's prompt is answered.
    var duration: TimeInterval? {
        switch self {
        case .requestingMicrophone: nil
        case .stoppedForSilence: 1.5
        case .microphoneDenied: 6
        default: 4
        }
    }
}

protocol VoiceIndicating: AnyObject {
    /// `anchor` is the caret's line in screen coordinates, or nil when the host
    /// does not report one.
    func show(_ state: VoiceIndicatorState, anchor: CGRect?)
    func setLevel(_ level: Float)
    func hide()
}

/// The text just before the caret, as far as the host will say. Used to decide
/// whether dictated text needs a space in front of it.
enum VoiceClientContext {
    static let window = 48

    static func textBeforeCaret(in client: IMKTextInput) -> String? {
        let selection = client.selectedRange()
        guard selection.location != NSNotFound else { return nil }
        guard selection.location > 0 else { return "" }
        let length = min(window, selection.location)
        let range = NSRange(location: selection.location - length, length: length)
        if let text = client.attributedSubstring(from: range)?.string, !text.isEmpty { return text }
        var actual = NSRange(location: NSNotFound, length: 0)
        if let text = client.string(from: range, actualRange: &actual), !text.isEmpty { return text }
        return nil
    }
}

/// Whether the app being typed into has secure input on, which is what a password
/// field turns on.
///
/// macOS already keeps input methods out of a password field (it switches to a
/// plain keyboard layout there), so voice typing cannot normally be asked for in
/// one. This is the second check. Secure input is a session-wide switch that names
/// the process holding it, and some apps hold it while in the background (a
/// terminal with Secure Keyboard Entry, a password manager), so the switch alone
/// would turn voice typing off everywhere. It counts only when the holder is the
/// frontmost app. When the holder cannot be read, it is assumed to be.
enum VoiceSecureInput {
    static var isOnInFrontmostApp: Bool {
        guard IsSecureEventInputEnabled() else { return false }
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any],
              let holder = (session["kCGSSessionSecureInputPID"] as? NSNumber)?.int32Value,
              let frontmost = NSWorkspace.shared.frontmostApplication?.processIdentifier else { return true }
        return holder == frontmost
    }
}
