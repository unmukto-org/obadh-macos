import Foundation

/// The parts of obadh-ios's `VoiceSessionProtocol.swift` and
/// `VoiceSessionDependencies.swift` that the shared voice sources need. On iOS
/// those files are also the wire format between the keyboard and the app; on macOS
/// recognition and insertion are one process, so only the types remain.
enum VoiceSessionPhase: String, Codable, Sendable {
    /// Not dictating.
    case idle
    /// The microphone is starting and the model is loading. Audio is buffered.
    case starting
    /// Running, not dictating. (Unused on macOS, kept for the shared reconciler.)
    case ready
    /// Dictating: audio feeds the recognizer.
    case listening
    /// Dictation stopped; the last audio is still being recognized.
    case finishing
}

struct VoiceSessionSnapshot: Codable, Equatable, Sendable {
    var seq: UInt64
    var phase: VoiceSessionPhase
    var heartbeat: Date
    /// The dictation the transcript belongs to.
    var dictationID: String?
    var transcript: VoiceTranscript
    var failure: VoiceSessionFailure?
}

enum VoiceSessionFailure: String, Codable, Sendable {
    case microphonePermissionDenied
    case noStreamingModel
    case audioEngineFailed
    case interrupted
    case audioOverflow
    case finishTimedOut
    case deliveryUnavailable
}

enum VoiceSessionTiming {
    /// The longest a stop waits for the last audio to be recognized before
    /// settling for the text already shown.
    static let finishTimeout: TimeInterval = 4.0
    /// Dictation ends by itself after this long without voice in the audio.
    static let silenceEndsDictation: TimeInterval = 8.0
}

/// The recognizer boundary, injectable in tests without a model.
protocol VoiceStreamingRecognizing: AnyObject, Sendable {
    var text: String { get }
    var isEndpoint: Bool { get }
    func accept(_ samples: UnsafeBufferPointer<Float>)
    func reset()
    func finishPhrase() -> String
}

extension SherpaStreamingRecognizer: VoiceStreamingRecognizing {}
