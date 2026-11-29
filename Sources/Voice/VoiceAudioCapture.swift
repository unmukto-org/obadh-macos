import Accelerate
import AVFoundation
import os

/// The microphone boundary. A protocol so the tests drive voice typing end to end
/// with audio from memory and never open a device.
protocol VoiceAudioCapturing: AnyObject {
    /// Called on the audio thread with 16 kHz mono samples. The buffer is reused
    /// for the next call: copy out of it, do not keep it.
    var onSamples: (@Sendable (UnsafeBufferPointer<Float>) -> Void)? { get set }
    /// Called on the audio thread with the loudness of each buffer, 0 to 1.
    var onLevel: (@Sendable (Float) -> Void)? { get set }
    /// Called on the main queue when the hardware changed and capture could not
    /// be brought back.
    var onFailure: (@Sendable (Error) -> Void)? { get set }
    /// Whether any buffer has arrived since the last start.
    var hasDelivered: Bool { get }
    /// Opens the microphone. Returns at once; `completion` is called, on any
    /// thread, with nil once audio is on its way or with why it is not.
    func start(_ completion: @escaping @Sendable (Error?) -> Void)
    /// Closes it. Returns at once.
    func stop()
}

/// Microphone to 16 kHz mono Float32, plus loudness for the listening indicator.
///
/// Adapted from obadh-ios's `VoiceAudioCapture`: the same tap, converter and
/// route-change handling, without the audio session (macOS has none) and without
/// the shared level page (there is no second process to show levels to).
///
/// Nothing is kept. Samples go to the recognizer's ring buffer, which holds the
/// current dictation in memory and is zeroed when it ends; no audio is ever
/// written to disk or sent anywhere.
///
/// Starting and stopping the hardware can take a while (a Bluetooth microphone
/// takes a second or more to come up), so both happen on a queue of their own,
/// never on the main thread: the input method answers every keystroke there, and
/// an app being typed into waits on that answer.
final class VoiceAudioCapture: VoiceAudioCapturing, @unchecked Sendable {
    enum CaptureError: Error {
        /// No input device, or one that reports no usable format.
        case noInput
        /// Started from a test run. The microphone is never opened by tests.
        case unavailableInTests
    }

    var onSamples: (@Sendable (UnsafeBufferPointer<Float>) -> Void)?
    var onLevel: (@Sendable (Float) -> Void)?
    var onFailure: (@Sendable (Error) -> Void)?

    private let log = Logger(subsystem: "org.unmukto.obadh", category: "voice")
    /// Everything that touches an engine runs here, in order. One queue for every
    /// capture: each dictation has its own engine, and the next one's must not be
    /// opening the hardware while the last one's is still closing it.
    private static let queue = DispatchQueue(label: "org.unmukto.obadh.voice.capture", qos: .userInitiated)
    private var queue: DispatchQueue { Self.queue }
    private let engine = AVAudioEngine()
    private let targetFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!
    private var converter: AVAudioConverter?
    /// Reused for every buffer, so the tap allocates nothing per buffer.
    private var converted: AVAudioPCMBuffer?
    private struct State {
        var hasDelivered = false
        var wantsRunning = false
        /// Buffers the converter refused or returned empty since the last start.
        var dropped = 0
    }
    private let lock = OSAllocatedUnfairLock(initialState: State())
    private var configurationObserver: NSObjectProtocol?

    var hasDelivered: Bool { lock.withLock { $0.hasDelivered } }

    init() {
        // macOS stops the engine and changes the hardware format when the input
        // device changes (AirPods connecting, a headset unplugged). The tap and
        // converter are built for the old format, so without this every later
        // buffer fails to convert and is silently dropped.
        configurationObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
        ) { [weak self] _ in
            self?.handleConfigurationChange()
        }
    }

    deinit {
        if let configurationObserver { NotificationCenter.default.removeObserver(configurationObserver) }
    }

    func start(_ completion: @escaping @Sendable (Error?) -> Void) {
        // A hard stop, whatever the caller is: automated tests must never record.
        guard NSClassFromString("XCTestCase") == nil else {
            completion(CaptureError.unavailableInTests)
            return
        }
        lock.withLock { $0.wantsRunning = true }
        queue.async { [self] in
            // Stopped again before the hardware was even asked for.
            guard lock.withLock({ $0.wantsRunning }) else {
                completion(nil)
                return
            }
            do {
                if !engine.isRunning { try installAndStart() }
                completion(nil)
            } catch {
                lock.withLock { $0.wantsRunning = false }
                completion(error)
            }
        }
    }

    func stop() {
        lock.withLock { $0.wantsRunning = false }
        queue.async { [self] in
            engine.inputNode.removeTap(onBus: 0)
            if engine.isRunning { engine.stop() }
            let dropped = lock.withLock { $0.dropped }
            if dropped > 0 {
                log.notice("voice: capture dropped \(dropped, privacy: .public) buffers it could not convert")
            }
        }
    }

    private func handleConfigurationChange() {
        queue.async { [self] in
            guard lock.withLock({ $0.wantsRunning }) else { return }
            log.notice("voice: audio configuration changed; rebuilding capture")
            do {
                engine.inputNode.removeTap(onBus: 0)
                engine.stop()
                // Drop the graph's cached formats so the rebuilt tap sees the
                // current hardware.
                engine.reset()
                try installAndStart()
            } catch {
                log.error("voice: capture restart failed: \(String(describing: error), privacy: .public)")
                lock.withLock { $0.wantsRunning = false }
                let onFailure = self.onFailure
                DispatchQueue.main.async { onFailure?(error) }
            }
        }
    }

    private func installAndStart() throws {
        let input = engine.inputNode
        let hardware = input.inputFormat(forBus: 0)
        guard hardware.sampleRate > 0, hardware.channelCount > 0 else { throw CaptureError.noInput }
        // The converter is built from the first real buffer (see `handle`), so it
        // always matches what the hardware actually delivers.
        converter = nil
        converted = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: 16_000 / 2)
        // About 50 ms: small enough that text and the indicator feel immediate.
        let frames = AVAudioFrameCount(hardware.sampleRate * 0.05)
        input.removeTap(onBus: 0)
        // `format: nil` taps in the node's own format. A format that no longer
        // matches the hardware raises an Objective-C exception; nil cannot mismatch.
        input.installTap(onBus: 0, bufferSize: frames, format: nil) { [weak self] buffer, _ in
            self?.handle(buffer)
        }
        engine.prepare()
        try engine.start()
        lock.withLock {
            $0.hasDelivered = false
            $0.dropped = 0
        }
        log.notice("voice: capture started at \(hardware.sampleRate, privacy: .public) Hz")
    }

    private func handle(_ buffer: AVAudioPCMBuffer) {
        guard let output = converted else { return }
        if converter?.inputFormat != buffer.format {
            converter = AVAudioConverter(from: buffer.format, to: targetFormat)
        }
        guard let converter else { return }
        output.frameLength = 0
        var supplied = false
        var error: NSError?
        converter.convert(to: output, error: &error) { _, status in
            if supplied {
                status.pointee = .noDataNow
                return nil
            }
            supplied = true
            status.pointee = .haveData
            return buffer
        }
        guard error == nil, let channel = output.floatChannelData?[0], output.frameLength > 0 else {
            lock.withLock { $0.dropped += 1 }
            return
        }
        let isFirst = lock.withLock { state in
            defer { state.hasDelivered = true }
            return !state.hasDelivered
        }
        if isFirst {
            // What the hardware really delivers, which is not always what the
            // input node said before it started.
            log.notice("voice: first buffer \(buffer.frameLength, privacy: .public) frames at \(buffer.format.sampleRate, privacy: .public) Hz, \(buffer.format.channelCount, privacy: .public) ch, to \(output.frameLength, privacy: .public) samples")
        }
        let samples = UnsafeBufferPointer(start: channel, count: Int(output.frameLength))
        if let onLevel { onLevel(Self.level(of: samples)) }
        onSamples?(samples)
    }

    /// Loudness, 0 to 1: -55 dBFS (a quiet room) to -12 dBFS (close speech), eased.
    /// The same mapping obadh-ios uses for its voice light.
    static func level(of samples: UnsafeBufferPointer<Float>) -> Float {
        guard let base = samples.baseAddress, !samples.isEmpty else { return 0 }
        var rms: Float = 0
        vDSP_rmsqv(base, 1, &rms, vDSP_Length(samples.count))
        let decibels = 20 * log10(max(rms, 1e-7))
        let linear = min(max((decibels + 55) / 43, 0), 1)
        return linear * linear * (3 - 2 * linear)
    }
}

/// The microphone permission, as macOS records it for the input method.
protocol VoiceMicrophonePermission {
    var state: VoiceMicrophonePermissionState { get }
    /// Puts up macOS's prompt. Called only when `state` is `.undetermined`.
    func request(_ completion: @escaping @Sendable (Bool) -> Void)
}

enum VoiceMicrophonePermissionState: Equatable {
    case granted, undetermined, denied
}

struct SystemMicrophonePermission: VoiceMicrophonePermission {
    var state: VoiceMicrophonePermissionState {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: .granted
        case .notDetermined: .undetermined
        default: .denied
        }
    }

    func request(_ completion: @escaping @Sendable (Bool) -> Void) {
        AVCaptureDevice.requestAccess(for: .audio) { granted in
            DispatchQueue.main.async { completion(granted) }
        }
    }
}
