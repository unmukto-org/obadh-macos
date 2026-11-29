import Darwin
import Foundation

/// Measures the recognizer in this binary, from audio files, with no microphone:
/// `Obadh --voice-benchmark <folder of 16 kHz mono WAV files> [clips]`.
///
/// It exists so the numbers in docs/voice-typing.md come from the shipped code
/// path (the bundled model, `VoiceRecognitionPipeline`, the same thread count) in
/// the input method's own executable rather than from a script beside it. It
/// prints and exits; it never registers or serves as an input method.
enum VoiceBenchmark {
    static func runIfRequested() {
        guard let index = CommandLine.arguments.firstIndex(of: "--voice-benchmark") else { return }
        let arguments = Array(CommandLine.arguments.dropFirst(index + 1))
        guard let folder = arguments.first else {
            print("usage: Obadh --voice-benchmark <folder of WAV files> [clips]")
            exit(2)
        }
        let limit = arguments.dropFirst().first.flatMap(Int.init) ?? 12
        exit(run(folder: URL(fileURLWithPath: folder), limit: limit) ? 0 : 1)
    }

    /// 16-bit PCM, mono, 16 kHz: the only format read. Nil for anything else.
    static func readWAV(_ url: URL) -> [Float]? {
        guard let data = try? Data(contentsOf: url), data.count > 44,
              data.prefix(4) == Data("RIFF".utf8), data[8..<12] == Data("WAVE".utf8) else { return nil }
        func integer<T: FixedWidthInteger>(_ offset: Int, _: T.Type) -> T {
            data.subdata(in: offset..<(offset + MemoryLayout<T>.size)).withUnsafeBytes { $0.loadUnaligned(as: T.self) }
        }
        var offset = 12
        var isSupported = false
        while offset + 8 <= data.count {
            let name = String(decoding: data[offset..<(offset + 4)], as: UTF8.self)
            let size = Int(integer(offset + 4, UInt32.self))
            let body = offset + 8
            if name == "fmt ", body + 16 <= data.count {
                isSupported = integer(body, UInt16.self) == 1 && integer(body + 2, UInt16.self) == 1
                    && integer(body + 4, UInt32.self) == 16_000 && integer(body + 14, UInt16.self) == 16
            } else if name == "data" {
                guard isSupported else { return nil }
                let end = min(data.count, body + size)
                return stride(from: body, to: end - 1, by: 2).map { Float(integer($0, Int16.self)) / 32_768 }
            }
            offset = body + size + (size & 1)
        }
        return nil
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

    private static func cpuSeconds() -> Double {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        func seconds(_ time: timeval) -> Double { Double(time.tv_sec) + Double(time.tv_usec) / 1_000_000 }
        return seconds(usage.ru_utime) + seconds(usage.ru_stime)
    }

    private final class Collector: @unchecked Sendable {
        let lock = NSLock()
        var firstTextAt: CFAbsoluteTime?
        var finalText = ""
        let finished = DispatchSemaphore(value: 0)
        let ready = DispatchSemaphore(value: 0)
    }

    /// One clip through a fresh pipeline, as one dictation is. `paced` feeds it at
    /// the speed a microphone would.
    private static func dictate(
        _ samples: [Float], configuration: VoiceRecognitionPipeline.StreamingConfiguration, paced: Bool
    ) -> (text: String, load: Double, firstText: Double?, finish: Double, wall: Double) {
        let pipeline = VoiceRecognitionPipeline()
        let collector = Collector()
        pipeline.onStreamingReady = { _ in collector.ready.signal() }
        pipeline.onTranscript = { _, transcript in
            collector.lock.withLock {
                if collector.firstTextAt == nil, !transcript.text.isEmpty { collector.firstTextAt = CFAbsoluteTimeGetCurrent() }
                collector.finalText = transcript.text
            }
        }
        pipeline.onFinished = { _ in collector.finished.signal() }
        pipeline.onFailure = { _, _ in collector.finished.signal() }

        let started = CFAbsoluteTimeGetCurrent()
        pipeline.begin(dictationID: "benchmark")
        pipeline.load(streaming: configuration)
        collector.ready.wait()
        let load = CFAbsoluteTimeGetCurrent() - started

        let feedStart = CFAbsoluteTimeGetCurrent()
        let chunk = 800   // 50 ms, what the microphone tap delivers
        var position = 0
        while position < samples.count {
            let end = min(samples.count, position + chunk)
            pipeline.append(Array(samples[position..<end]))
            position = end
            if paced {
                let due = feedStart + Double(position) / 16_000
                let wait = due - CFAbsoluteTimeGetCurrent()
                if wait > 0 { Thread.sleep(forTimeInterval: wait) }
            }
        }
        // What the microphone still records after a stop: the post-roll. The clips
        // end on their last syllable, and without it the last word is often lost
        // (measured: three of sixteen clips dropped their final word).
        pipeline.append([Float](repeating: 0, count: VoiceRecognitionPipeline.postRollSamples))
        let stopped = CFAbsoluteTimeGetCurrent()
        pipeline.finish(postRoll: false)
        collector.finished.wait()
        let done = CFAbsoluteTimeGetCurrent()
        pipeline.cancel()
        pipeline.unload()
        // Where speech starts in the clip, so "first text" is measured from the
        // first sound rather than from leading silence.
        let onset = Double(samples.firstIndex { abs($0) > 0.02 } ?? 0) / 16_000
        let first = collector.lock.withLock { collector.firstTextAt }.map { $0 - feedStart - (paced ? onset : 0) }
        return (collector.lock.withLock { collector.finalText }, load, first, done - stopped, done - feedStart)
    }

    private static func run(folder: URL, limit: Int) -> Bool {
        guard let configuration = VoiceModel.configuration(in: .main) else {
            print("The bundled speech model is missing from \(Bundle.main.bundlePath)")
            return false
        }
        let files = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "wav" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
            .prefix(limit)
        let clips = files.compactMap { url in readWAV(url).map { (url.lastPathComponent, $0) } }
        guard !clips.isEmpty else {
            print("No 16 kHz mono 16-bit WAV files in \(folder.path)")
            return false
        }
        let audio = clips.reduce(0.0) { $0 + Double($1.1.count) / 16_000 }
        func line(_ label: String, _ value: String) { print(label.padding(toLength: 34, withPad: " ", startingAt: 0) + value) }
        func median(_ values: [Double]) -> Double { values.sorted()[values.count / 2] }
        func format(_ value: Double, _ digits: Int = 2) -> String { String(format: "%.\(digits)f", value) }

        line("clips", "\(clips.count), \(format(audio, 1)) s of audio")
        let idle = footprint()
        line("memory, idle", "\(format(idle, 1)) MB")

        // As fast as it will go: how much faster than speech recognition runs.
        var loads: [Double] = []
        var loadedPeak = idle
        let fastCPU = cpuSeconds()
        let fastStart = CFAbsoluteTimeGetCurrent()
        for (_, samples) in clips {
            let result = dictate(samples, configuration: configuration, paced: false)
            loads.append(result.load)
            loadedPeak = max(loadedPeak, footprint())
        }
        let fastWall = CFAbsoluteTimeGetCurrent() - fastStart - loads.reduce(0, +)
        line("model load, first", "\(format(loads[0] * 1000, 0)) ms")
        line("model load, median of the rest", "\(format(median(Array(loads.dropFirst())) * 1000, 0)) ms")
        line("real-time factor (unpaced)", format(fastWall / audio, 3))
        line("CPU per second of audio (unpaced)", "\(format((cpuSeconds() - fastCPU) / audio * 1000, 0)) ms")

        // At the speed of speech: what the user would see and what it costs.
        var firsts: [Double] = []
        var finishes: [Double] = []
        var peak = idle
        let pacedCPU = cpuSeconds()
        let pacedStart = CFAbsoluteTimeGetCurrent()
        let sampler = DispatchSource.makeTimerSource(queue: .global())
        let peakLock = NSLock()
        sampler.schedule(deadline: .now(), repeating: 0.05)
        sampler.setEventHandler {
            let now = footprint()
            peakLock.withLock { peak = max(peak, now) }
        }
        sampler.resume()
        for (name, samples) in clips {
            let result = dictate(samples, configuration: configuration, paced: true)
            if let first = result.firstText { firsts.append(first) }
            finishes.append(result.finish)
            print("  \(name): \(result.text)")
        }
        sampler.cancel()
        let pacedWall = CFAbsoluteTimeGetCurrent() - pacedStart
        let pacedCost = cpuSeconds() - pacedCPU
        line("CPU while dictating", "\(format(pacedCost / pacedWall * 100, 1))% of one core (includes each load)")
        if !firsts.isEmpty {
            line("first text after speech starts", "median \(format(median(firsts) * 1000, 0)) ms, worst \(format((firsts.max() ?? 0) * 1000, 0)) ms")
        }
        line("stop to final text", "median \(format(median(finishes) * 1000, 0)) ms, worst \(format((finishes.max() ?? 0) * 1000, 0)) ms")
        line("memory, peak while dictating", "\(format(peakLock.withLock { peak }, 1)) MB (unpaced runs: \(format(loadedPeak, 1)) MB)")
        Thread.sleep(forTimeInterval: 0.5)
        line("memory, after unloading", "\(format(footprint(), 1)) MB")
        return true
    }
}
