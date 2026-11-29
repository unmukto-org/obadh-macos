import Cocoa
import Foundation
import InputMethodKit
import Testing

/// A microphone played from memory that behaves like the real one where it
/// matters for races: it opens and closes on its own queue, a moment after it is
/// asked, and delivers buffers in real time from its own thread.
final class ReplayCapture: VoiceAudioCapturing, @unchecked Sendable {
    var onSamples: (@Sendable (UnsafeBufferPointer<Float>) -> Void)?
    var onLevel: (@Sendable (Float) -> Void)?
    var onFailure: (@Sendable (Error) -> Void)?

    /// What the microphone hears from the moment it opens; quiet after it ends.
    private let audio: [Float]
    private let queue = DispatchQueue(label: "org.unmukto.obadh.tests.replay-capture")
    private var timer: DispatchSourceTimer?
    private var position = 0
    private let lock = NSLock()
    private var delivered = false
    private var wantsRunning = false

    /// The built-in microphone's tap delivers 4096 frames at 44.1 kHz.
    static let bufferSamples = 1_486
    static let openDelay: TimeInterval = 0.14

    init(audio: [Float]) { self.audio = audio }

    var hasDelivered: Bool { lock.withLock { delivered } }

    func start(_ completion: @escaping @Sendable (Error?) -> Void) {
        lock.withLock { wantsRunning = true }
        queue.asyncAfter(deadline: .now() + Self.openDelay) { [self] in
            guard lock.withLock({ wantsRunning }) else {
                completion(nil)
                return
            }
            let timer = DispatchSource.makeTimerSource(queue: queue)
            let interval = Double(Self.bufferSamples) / 16_000
            timer.schedule(deadline: .now() + interval, repeating: interval, leeway: .milliseconds(2))
            timer.setEventHandler { [weak self] in self?.deliver() }
            self.timer = timer
            timer.resume()
            completion(nil)
        }
    }

    func stop() {
        lock.withLock { wantsRunning = false }
        queue.async { [self] in
            timer?.cancel()
            timer = nil
        }
    }

    private func deliver() {
        var buffer = [Float](repeating: 0, count: Self.bufferSamples)
        for index in 0..<Self.bufferSamples where position + index < audio.count {
            buffer[index] = audio[position + index]
        }
        position += Self.bufferSamples
        lock.withLock { delivered = true }
        buffer.withUnsafeBufferPointer { samples in
            onLevel?(VoiceAudioCapture.level(of: samples))
            onSamples?(samples)
        }
    }
}

/// The bundled model, showing its text a fixed time after it has it. How far a
/// recognizer's text runs behind the speech depends on the model and on how busy
/// the Mac is; this pins it, so "words heard but not yet shown" is the same on
/// every run. Everything else is the real recognizer, and the text a finished
/// phrase returns is never held back.
final class LaggingRecognizer: VoiceStreamingRecognizing, @unchecked Sendable {
    private let recognizer: SherpaStreamingRecognizer
    private let lag: TimeInterval
    private var history: [(at: TimeInterval, text: String)] = []

    init(_ recognizer: SherpaStreamingRecognizer, lag: TimeInterval) {
        self.recognizer = recognizer
        self.lag = lag
    }

    var text: String {
        let now = ProcessInfo.processInfo.systemUptime
        history.append((now, recognizer.text))
        return history.last { $0.at <= now - lag }?.text ?? ""
    }
    var isEndpoint: Bool { recognizer.isEndpoint }
    func accept(_ samples: UnsafeBufferPointer<Float>) { recognizer.accept(samples) }
    func reset() {
        recognizer.reset()
        history = []
    }
    func finishPhrase() -> String { recognizer.finishPhrase() }
}

/// The real coordinator, the real recognition pipeline and the bundled model, in
/// real time, with a microphone that is asynchronous the way the real one is.
final class VoiceRealTimeHarness: @unchecked Sendable {
    private final class BundleToken {}
    static let bundle = Bundle(for: BundleToken.self)
    static let clipFolder = URL(fileURLWithPath: NSHomeDirectory())
        .appendingPathComponent("Dev/obadh-voice-models/eval/tts200")
    static var hasClips: Bool {
        FileManager.default.fileExists(atPath: clipFolder.appendingPathComponent("tts_000.wav").path)
    }

    let scratch = ScratchDefaults()
    let client = VoiceFakeClient()
    let host = FakeHost()
    let indicator = FakeIndicator()
    /// What each dictation's microphone will hear, in order.
    var audio: [[Float]] = []
    private(set) var captures: [ReplayCapture] = []
    private(set) var coordinator: VoiceTypingCoordinator!

    /// `textLag` shows the recognizer's text that much late (`LaggingRecognizer`).
    init(textLag: TimeInterval = 0) {
        scratch.settings.isEnabled = true
        scratch.settings.setShortcut(.modifier(.rightOption), for: .hold)
        let harness = self
        coordinator = VoiceTypingCoordinator(environment: .init(
            settings: { harness.scratch.settings },
            systemShortcuts: { SystemShortcuts.parse(symbolicHotKeys: nil) },
            permission: FakePermission(.granted),
            makeCapture: {
                let next = harness.captures.count
                let capture = ReplayCapture(audio: next < harness.audio.count ? harness.audio[next] : [])
                harness.captures.append(capture)
                return capture
            },
            makeRecognizer: {
                VoiceRecognitionPipeline(makeRecognizer: {
                    let recognizer = try SherpaStreamingRecognizer(paths: $0.paths)
                    return textLag > 0 ? LaggingRecognizer(recognizer, lag: textLag) : recognizer
                })
            },
            modelConfiguration: { VoiceModel.configuration(in: VoiceRealTimeHarness.bundle) },
            isSecureInput: { false },
            modifierFlags: { 0 },
            isMouseDown: { false },
            now: { ProcessInfo.processInfo.systemUptime },
            indicator: indicator
        ))
    }

    static func clip(_ name: String) throws -> [Float] {
        try #require(VoiceBenchmark.readWAV(clipFolder.appendingPathComponent(name)))
    }

    @MainActor func tapToggle() {
        let down = Flag.leftControl | Flag.leftOption
        _ = coordinator.handle(keyEvent("v", keyCode: Key.v, flags: down), client: client, host: host)
    }

    @MainActor func wait(_ seconds: TimeInterval) async {
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }

    /// Waits until `condition` holds, for at most `timeout`. True if it did.
    @MainActor func wait(upTo timeout: TimeInterval, until condition: () -> Bool) async -> Bool {
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        while ProcessInfo.processInfo.systemUptime < deadline {
            if condition() { return true }
            await wait(0.02)
        }
        return condition()
    }
}

/// Quick presses in a row, against the real coordinator, the real recognition
/// pipeline and the bundled model, in real time. The fakes answer on the caller's
/// thread; these keep every hop the input method really makes (the capture queue,
/// the recognition queue, the main queue, the post-roll timer), so a race between
/// one dictation ending and the next starting has somewhere to happen.
@Suite(.serialized)
@MainActor
struct VoiceRapidRestartTests {
    /// The report this suite was written for: taps in quick succession, then a
    /// dictation that listened to speech and wrote nothing. Whatever the gap
    /// between one dictation and the next, the next one writes what it hears.
    @Test(.enabled(if: VoiceRealTimeHarness.hasClips), arguments: [0.3, 0.87])
    func aDictationStartedSoonAfterTheLastOneStillWritesWhatItHears(gap: Double) async throws {
        let harness = VoiceRealTimeHarness()
        harness.audio = [try VoiceRealTimeHarness.clip("tts_002.wav"), try VoiceRealTimeHarness.clip("tts_000.wav")]

        harness.tapToggle()
        #expect(harness.coordinator.isDictating)
        await harness.wait(2.2)
        harness.tapToggle()   // stop
        await harness.wait(gap)
        let before = harness.client.text
        harness.tapToggle()   // start again
        #expect(harness.coordinator.isDictating)
        let heard = await harness.wait(upTo: 5) { harness.client.text.count > before.count + 8 }
        #expect(heard, "gap \(gap): nothing written after 5 s of speech")
        harness.tapToggle()
        let ended = await harness.wait(upTo: 3) { !harness.coordinator.isDictating }
        #expect(ended)
    }

    /// A second press while the first dictation is still finishing. A recognizer
    /// shows a word some time after it is said (here a fixed 0.6 s), so ending
    /// the old dictation on the spot drops the words it has heard and not yet
    /// shown. It keeps them, and the press still acts at once: the new dictation
    /// has the microphone on the same event, and writes what it hears after the
    /// old one's last word.
    @Test(.enabled(if: VoiceRealTimeHarness.hasClips))
    func aPressWhileTheLastDictationIsFinishingLosesNoneOfItsWords() async throws {
        let first = try VoiceRealTimeHarness.clip("tts_002.wav")
        let second = try VoiceRealTimeHarness.clip("tts_000.wav")
        // The stop comes just as the speaker finishes, as it does in use.
        let spoken = ReplayCapture.openDelay + Double(first.count) / 16_000 + 0.15

        // What the first dictation writes when nothing interrupts its ending.
        let alone = VoiceRealTimeHarness(textLag: 0.6)
        alone.audio = [first]
        alone.tapToggle()
        await alone.wait(spoken)
        alone.tapToggle()
        let aloneEnded = await alone.wait(upTo: 3) { !alone.coordinator.isDictating }
        #expect(aloneEnded)
        let whole = alone.client.text
        #expect(VoiceTranscriptBuilder.words(whole).count >= 3)

        let harness = VoiceRealTimeHarness(textLag: 0.6)
        harness.audio = [first, second]
        harness.tapToggle()
        await harness.wait(spoken)
        harness.tapToggle()   // stop
        await harness.wait(0.06)
        harness.tapToggle()   // start again, inside the post-roll
        #expect(harness.captures.count == 2, "the press takes the microphone at once")
        #expect(harness.coordinator.isDictating)
        let settled = await harness.wait(upTo: VoiceTypingCoordinator.handOverDeadline + 0.2) {
            harness.client.text == whole
        }
        #expect(settled, "the first dictation wrote \"\(harness.client.text)\" of \"\(whole)\"")

        let heard = await harness.wait(upTo: 5) { harness.client.text.count > whole.count + 8 }
        #expect(heard, "nothing written after 5 s of speech")
        #expect(harness.client.text.hasPrefix(whole + " "))
        harness.tapToggle()
        let ended = await harness.wait(upTo: 3) { !harness.coordinator.isDictating }
        #expect(ended)
    }

    /// Presses as fast as a hand can make them, twenty in a row. There are never
    /// more than two recognizers in memory, the cost of the overlap is measured
    /// and printed, and the dictation left at the end works.
    @Test(.enabled(if: VoiceRealTimeHarness.hasClips))
    func rapidPressesNeverLoadMoreThanTwoRecognizers() async throws {
        let speech = try VoiceRealTimeHarness.clip("tts_000.wav")
        let harness = VoiceRealTimeHarness()
        harness.audio = Array(repeating: speech, count: 11)
        // Let recognizers freed by earlier tests go, then count from here.
        _ = await harness.wait(upTo: 2) { VoiceRecognitionPipeline.loadedRecognizers.loaded == 0 }
        let meter = ResourceMeter()
        var mostLoaded = 0
        for _ in 0..<20 {
            harness.tapToggle()
            for _ in 0..<4 {
                await harness.wait(0.03)
                mostLoaded = max(mostLoaded, VoiceRecognitionPipeline.loadedRecognizers.loaded)
            }
        }
        let cost = meter.stop()
        #expect(mostLoaded <= VoiceRecognitionPipeline.maximumLoadedRecognizers)
        #expect(harness.captures.count == 10)
        print("RAPID 20 presses 120 ms apart: most recognizers loaded \(mostLoaded); footprint \(cost.baselineMB) MB before, \(cost.peakMB) MB peak; CPU \(cost.cpuSeconds) s over \(cost.wallSeconds) s")

        // An even number of presses: the last one stopped. One more dictates.
        _ = await harness.wait(upTo: 3) { !harness.coordinator.isDictating }
        let before = harness.client.text
        harness.tapToggle()
        let heard = await harness.wait(upTo: 5) { harness.client.text.count > before.count + 8 }
        #expect(heard, "nothing written after the burst")
        harness.tapToggle()
        let ended = await harness.wait(upTo: 3) { !harness.coordinator.isDictating }
        #expect(ended)
        let freed = await harness.wait(upTo: 2) { VoiceRecognitionPipeline.loadedRecognizers.loaded == 0 }
        #expect(freed, "every recognizer is freed when its dictation ends")
    }
}

/// Memory footprint and CPU time of this process over a stretch of a test.
final class ResourceMeter: @unchecked Sendable {
    struct Cost {
        let baselineMB: Double, peakMB: Double, cpuSeconds: Double, wallSeconds: Double
    }
    private let lock = NSLock()
    private var peak: Double
    private let baseline: Double
    private let cpuStart = ResourceMeter.cpu()
    private let wallStart = ProcessInfo.processInfo.systemUptime
    private let timer: DispatchSourceTimer

    init() {
        baseline = Self.footprint()
        peak = baseline
        timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
        timer.schedule(deadline: .now(), repeating: .milliseconds(5))
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            let now = Self.footprint()
            self.lock.withLock { self.peak = max(self.peak, now) }
        }
        timer.resume()
    }

    func stop() -> Cost {
        timer.cancel()
        func round1(_ value: Double) -> Double { (value * 10).rounded() / 10 }
        return Cost(baselineMB: round1(baseline), peakMB: round1(lock.withLock { peak }),
                    cpuSeconds: round1(Self.cpu() - cpuStart),
                    wallSeconds: round1(ProcessInfo.processInfo.systemUptime - wallStart))
    }

    private static func footprint() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : 0
    }

    private static func cpu() -> Double {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        func seconds(_ time: timeval) -> Double { Double(time.tv_sec) + Double(time.tv_usec) / 1_000_000 }
        return seconds(usage.ru_utime) + seconds(usage.ru_stime)
    }
}
