import CryptoKit
import Foundation
import Testing

private final class BundleToken {}

/// The bundled speech model, and recognition from audio files through the real
/// pipeline. No microphone anywhere: audio comes from memory or from WAV files.
@Suite(.serialized)
struct VoicePipelineFileTests {
    private static let bundle = Bundle(for: BundleToken.self)

    /// Synthetic clips with references, kept outside the repository. The tests
    /// that need them are skipped when they are not on this machine.
    private static let clipFolder = URL(fileURLWithPath: NSHomeDirectory())
        .appendingPathComponent("Dev/obadh-voice-models/eval/tts200")
    private static var hasClips: Bool {
        FileManager.default.fileExists(atPath: clipFolder.appendingPathComponent("manifest.json").path)
    }

    private struct Clip: Decodable {
        let wav: String
        let ref: String
        let source: String
    }

    private static func clips(_ count: Int, source: String) throws -> [Clip] {
        let data = try Data(contentsOf: clipFolder.appendingPathComponent("manifest.json"))
        return Array(try JSONDecoder().decode([Clip].self, from: data).filter { $0.source == source }.prefix(count))
    }

    // MARK: The bundled model

    /// The same sizes and hashes obadh-ios pins in VoiceModelCatalog.json. The
    /// build checks them too; this keeps the manifest itself honest.
    private static let pinned: [String: (size: Int, sha256: String)] = [
        "encoder.int8.onnx": (26_214_060, "8457d3a60b2baf0cf98079f3480ef7f192f62b0f7c6312dd181f9cf36869449a"),
        "decoder.onnx": (2_093_080, "fc03e8ca154593b95748198a56de115d4e6048d97c41692f93dfefb05f3693b4"),
        "joiner.int8.onnx": (259_417, "2b2a22fbe5b79b0c900541f10cff1ac5518bd210e4c127cd647a31d8b286e25d"),
        "tokens.txt": (6_252, "6f3a4d64d7da07e7dd7f3fd679e07607be3ec149d1b807726dbb8bbcc80a9fe1"),
    ]

    @Test func theBundledModelIsTheOneTheManifestAndIOSPin() throws {
        let folder = try #require(Self.bundle.resourceURL).appendingPathComponent(VoiceModel.directory)
        let manifest = try JSONSerialization.jsonObject(
            with: Data(contentsOf: folder.appendingPathComponent("manifest.json"))) as? [String: Any]
        let files = try #require(manifest?["files"] as? [[String: Any]])
        #expect(files.count == Self.pinned.count)
        for entry in files {
            let path = try #require(entry["path"] as? String)
            let expected = try #require(Self.pinned[path])
            #expect(entry["size"] as? Int == expected.size)
            #expect(entry["sha256"] as? String == expected.sha256)
            let data = try Data(contentsOf: folder.appendingPathComponent(path))
            #expect(data.count == expected.size)
            let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            #expect(digest == expected.sha256, "\(path)")
        }
        // Apache-2.0 asks for the license and the notice of changes to travel with it.
        #expect(FileManager.default.fileExists(atPath: folder.appendingPathComponent("LICENSE.txt").path))
        let notice = try String(contentsOf: folder.appendingPathComponent("NOTICE.txt"), encoding: .utf8)
        #expect(notice.contains("vosk-model-small-streaming-bn"))
        #expect(notice.contains("Modified by Obadh"))
    }

    @Test func theModelIsFoundInTheBundle() throws {
        let configuration = try #require(VoiceModel.configuration(in: Self.bundle))
        #expect(configuration.paths.modelType == "zipformer2")
        #expect(configuration.paths.encoder.lastPathComponent == "encoder.int8.onnx")
        // A bundle without it reports nothing rather than paths to nowhere.
        #expect(VoiceModel.configuration(in: Bundle(for: NSObject.self)) == nil)
    }

    // MARK: Recognition

    private final class Collector: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: [VoiceTranscript] = []
        private var storedFailure: VoiceSessionFailure?
        var transcripts: [VoiceTranscript] { lock.withLock { stored } }
        var failure: VoiceSessionFailure? { lock.withLock { storedFailure } }
        func add(_ transcript: VoiceTranscript) { lock.withLock { stored.append(transcript) } }
        func fail(_ failure: VoiceSessionFailure) { lock.withLock { storedFailure = failure } }
    }

    /// One dictation of `samples` through a fresh pipeline with the bundled model,
    /// fed in the 50 ms buffers the microphone tap delivers.
    private func dictate(_ samples: [Float]) async throws -> [VoiceTranscript] {
        let configuration = try #require(VoiceModel.configuration(in: Self.bundle))
        let pipeline = VoiceRecognitionPipeline()
        let collector = Collector()
        pipeline.onTranscript = { _, transcript in collector.add(transcript) }
        pipeline.onFailure = { _, failure in collector.fail(failure) }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            nonisolated(unsafe) var resumed = false
            let finish: @Sendable () -> Void = {
                guard !resumed else { return }
                resumed = true
                continuation.resume()
            }
            pipeline.onFinished = { _ in finish() }
            pipeline.onStreamingReady = { ready in if !ready { finish() } }
            pipeline.begin(dictationID: "test")
            pipeline.load(streaming: configuration)
            var position = 0
            while position < samples.count {
                let end = min(samples.count, position + 800)
                pipeline.append(Array(samples[position..<end]))
                position = end
            }
            // The post-roll a real stop records, here as silence.
            pipeline.append([Float](repeating: 0, count: VoiceRecognitionPipeline.postRollSamples))
            pipeline.finish(postRoll: false)
        }
        pipeline.cancel()
        pipeline.unload()
        #expect(collector.failure == nil)
        return collector.transcripts
    }

    /// The model loads from the bundle and the whole pipeline runs. Silence and a
    /// steady tone are not speech, and must not be turned into words.
    @Test func silenceAndATonePutNoWordsInTheText() async throws {
        let silence = try await dictate([Float](repeating: 0, count: 32_000))
        #expect(silence.last?.isFinal == true)
        #expect(silence.last?.text == "")

        let tone = (0..<32_000).map { 0.05 * sin(2 * Float.pi * 440 * Float($0) / 16_000) }
        let heard = try await dictate(tone)
        #expect(heard.last?.isFinal == true)
        #expect(VoiceTranscriptBuilder.words(heard.last?.text ?? "").count <= 1)
    }

    private static func normalized(_ text: String) -> [String] {
        let stripped = text.precomposedStringWithCanonicalMapping.unicodeScalars.filter {
            $0.value != 0x200C && $0.value != 0x200D
                && !CharacterSet.punctuationCharacters.contains($0) && !CharacterSet.symbols.contains($0)
                && $0.value != 0x0964
        }
        return String(String.UnicodeScalarView(stripped)).split(whereSeparator: { $0.isWhitespace }).map(String.init)
    }

    private static func wordErrors(_ reference: [String], _ hypothesis: [String]) -> Int {
        var row = Array(0...hypothesis.count)
        for (i, word) in reference.enumerated() {
            var previous = row[0]
            row[0] = i + 1
            for (j, other) in hypothesis.enumerated() {
                let current = row[j + 1]
                row[j + 1] = min(previous + (word == other ? 0 : 1), row[j] + 1, current + 1)
                previous = current
            }
        }
        return row[hypothesis.count]
    }

    /// Read sentences, decoded from WAV files with the bundled model exactly as a
    /// dictation is. The shipped model scores 22.3% word error on this set's 40
    /// Wikipedia sentences (obadh-ios docs/voice-typing.md); a build that breaks
    /// recognition (wrong model file, wrong features, a broken link of the
    /// runtime) lands far above the bound here.
    @Test(.enabled(if: VoicePipelineFileTests.hasClips))
    func decodesReadSentencesFromFiles() async throws {
        var errors = 0, words = 0
        for clip in try Self.clips(10, source: "dakshina") {
            let samples = try #require(VoiceBenchmark.readWAV(Self.clipFolder.appendingPathComponent(clip.wav)))
            let transcripts = try await dictate(samples)
            let final = try #require(transcripts.last)
            #expect(final.isFinal)
            #expect(final.stableLength == final.text.count)
            let reference = Self.normalized(clip.ref), hypothesis = Self.normalized(final.text)
            errors += Self.wordErrors(reference, hypothesis)
            words += reference.count
            #expect(!hypothesis.isEmpty, "\(clip.wav) decoded to nothing")
        }
        let rate = Double(errors) / Double(max(words, 1))
        #expect(rate < 0.40, "word error rate \(rate) over \(words) words")
    }

    /// What makes marked-text insertion safe: across every hypothesis of a real
    /// dictation, the committed part only ever grows at its end. Text the input
    /// method has inserted is never contradicted by a later hypothesis.
    @Test(.enabled(if: VoicePipelineFileTests.hasClips))
    func committedTextOnlyEverGrowsOnRealSpeech() async throws {
        for clip in try Self.clips(4, source: "banglatlit") + Self.clips(4, source: "dakshina") {
            let samples = try #require(VoiceBenchmark.readWAV(Self.clipFolder.appendingPathComponent(clip.wav)))
            var committed = ""
            var reconciler = VoiceDraftReconciler()
            reconciler.begin(dictationID: "test", contextBefore: "")
            var document = "", marked = ""
            for transcript in try await dictate(samples) {
                let stable = String(transcript.stableText)
                #expect(stable.hasPrefix(committed), "\(clip.wav): committed text changed")
                committed = stable
                // And through the reconciler into a document, the way the
                // coordinator applies it.
                let snapshot = VoiceSessionSnapshot(
                    seq: 0, phase: transcript.isFinal ? .idle : .listening, heartbeat: Date(),
                    dictationID: "test", transcript: transcript, failure: nil)
                guard let step = reconciler.step(for: snapshot) else { continue }
                let plan = VoiceMarkedTextPlan(step)
                document += plan.insert
                marked = plan.marked
                reconciler.didApply(step)
                #expect(document + marked == transcript.text)
            }
            #expect(marked == "")
            #expect(!document.isEmpty)
        }
    }

    // MARK: Speech the recognizer writes nothing for

    /// A recognizer that says what the test scripts for the audio it has had.
    private final class ScriptedRecognizer: VoiceStreamingRecognizing, @unchecked Sendable {
        private var samples = 0
        private let script: @Sendable (_ seconds: Double) -> String
        init(_ script: @escaping @Sendable (Double) -> String) { self.script = script }
        var text: String { script(Double(samples) / 16_000) }
        var isEndpoint: Bool { false }
        func accept(_ samples: UnsafeBufferPointer<Float>) { self.samples += samples.count }
        func reset() {}
        func finishPhrase() -> String { text }
    }

    private final class Reports: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: [VoiceRecognitionPipeline.UnrecognizedSpeech] = []
        var all: [VoiceRecognitionPipeline.UnrecognizedSpeech] { lock.withLock { stored } }
        func add(_ report: VoiceRecognitionPipeline.UnrecognizedSpeech) { lock.withLock { stored.append(report) } }
    }

    /// One dictation of `seconds` of a 200 Hz tone at `amplitude`, which the voice
    /// detector takes for voice when it is loud, through a pipeline whose
    /// recognizer follows `script`.
    private func unrecognized(seconds: Double, amplitude: Float,
                              script: @escaping @Sendable (Double) -> String) async -> [VoiceRecognitionPipeline.UnrecognizedSpeech] {
        let pipeline = VoiceRecognitionPipeline(makeRecognizer: { _ in ScriptedRecognizer(script) })
        let reports = Reports()
        pipeline.onUnrecognizedSpeech = { _, report in reports.add(report) }
        let unused = URL(fileURLWithPath: "/unused")
        let tone = (0..<Int(seconds * 16_000)).map { amplitude * sin(2 * Float.pi * 200 * Float($0) / 16_000) }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            pipeline.onFinished = { _ in continuation.resume() }
            pipeline.begin(dictationID: "test")
            pipeline.load(streaming: .init(paths: .init(encoder: unused, decoder: unused, joiner: unused,
                                                        tokens: unused, modelType: "fake")))
            pipeline.append(tone)
            pipeline.finish(postRoll: false)
        }
        pipeline.cancel()
        pipeline.unload()
        return reports.all
    }

    /// Speech-level audio for seconds and not a character: the pipeline says so,
    /// once, with numbers that describe the audio and none of the audio.
    @Test func speechThatProducesNoTextIsReportedOnce() async {
        let reports = await unrecognized(seconds: 10, amplitude: 0.15) { _ in "" }
        #expect(reports.count == 1)
        let report = reports.first
        #expect(abs((report?.speechSeconds ?? 0) - 4) < 0.2)
        #expect(report?.characters == 0)
        #expect(abs((report?.peak ?? 0) - 0.15) < 0.01)
        #expect(abs((report?.rms ?? 0) - 0.106) < 0.01)
        // And what reached the recognizer, to tell deaf from unfed.
        #expect((report?.samplesFed ?? 0) >= 64_000)
        #expect(abs((report?.fedRMS ?? 0) - 0.106) < 0.01)
        #expect(report?.isStopping == false)
        #expect(report?.stream.isFinished == false)
        // 200 Hz crosses zero 400 times a second.
        #expect(abs((report?.zeroCrossingRate ?? 0) - 0.025) < 0.005)
    }

    @Test func quietAndRecognizedSpeechAreNotReported() async {
        // A quiet room for ten seconds.
        let quiet = await unrecognized(seconds: 10, amplitude: 0.001) { _ in "" }
        #expect(quiet.isEmpty)
        // Speech the recognizer keeps up with: a new word every second.
        let words = await unrecognized(seconds: 10, amplitude: 0.15) { seconds in
            Array(repeating: "কথা", count: Int(seconds)).joined(separator: " ")
        }
        #expect(words.isEmpty)
    }

    /// The same when the text stops partway: one word, then speech and nothing.
    @Test func aRecognizerThatStopsWritingMidDictationIsReported() async {
        let reports = await unrecognized(seconds: 8, amplitude: 0.15) { seconds in seconds >= 1 ? "আমি" : "" }
        #expect(reports.count == 1)
        #expect(reports.first?.characters == "আমি".count)
        #expect((reports.first?.sinceTextSeconds ?? 0) >= 4)
    }

    @Test func readsOnlyTheWAVFormatTheRecognizerTakes() throws {
        func wav(rate: UInt32, channels: UInt16, bits: UInt16, samples: [Int16]) -> Data {
            var data = Data("RIFF".utf8)
            func append<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
            append(UInt32(36 + samples.count * 2))
            data.append(Data("WAVEfmt ".utf8))
            append(UInt32(16)); append(UInt16(1)); append(channels); append(rate)
            append(rate * UInt32(channels) * UInt32(bits / 8)); append(channels * (bits / 8)); append(bits)
            data.append(Data("data".utf8))
            append(UInt32(samples.count * 2))
            samples.forEach { append($0) }
            return data
        }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let good = folder.appendingPathComponent("good.wav")
        try wav(rate: 16_000, channels: 1, bits: 16, samples: [0, 16_384, -32_768]).write(to: good)
        #expect(VoiceBenchmark.readWAV(good) == [0, 0.5, -1])

        let stereo = folder.appendingPathComponent("stereo.wav")
        try wav(rate: 16_000, channels: 2, bits: 16, samples: [1, 2]).write(to: stereo)
        #expect(VoiceBenchmark.readWAV(stereo) == nil)
        let fast = folder.appendingPathComponent("fast.wav")
        try wav(rate: 44_100, channels: 1, bits: 16, samples: [1, 2]).write(to: fast)
        #expect(VoiceBenchmark.readWAV(fast) == nil)
        let junk = folder.appendingPathComponent("junk.wav")
        try Data("not audio".utf8).write(to: junk)
        #expect(VoiceBenchmark.readWAV(junk) == nil)
    }
}
