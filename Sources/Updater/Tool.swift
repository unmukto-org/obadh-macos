import Foundation

/// Runs a system tool and collects what it printed.
///
/// Always by absolute path, with a fixed minimal environment and no standard input,
/// so nothing inherited from whoever started this process (a `PATH`, a
/// `DYLD_` variable, a terminal) changes which program runs or how. That matters
/// most in the root step, but it is the same everywhere.
///
/// Synchronous: call it off the main thread.
enum Tool {
    struct Result: Sendable {
        let status: Int32
        /// Standard output and standard error together, in the order written.
        let output: String
        let timedOut: Bool
    }

    static let environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LANG": "en_US.UTF-8"]

    /// Output beyond this is dropped. Every tool used here prints a few kilobytes at
    /// most; a megabyte is a runaway, not a result.
    static let outputLimit = 1 << 20

    static func run(_ path: String, _ arguments: [String], timeout: TimeInterval) -> Result {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe

        do {
            try process.run()
        } catch {
            return Result(status: -1, output: "\(path) could not be started: \(error.localizedDescription)", timedOut: false)
        }

        // The pipe is read on a queue at this thread's own priority, so waiting for
        // it is never a wait on lower-priority work.
        let collected = Collected()
        let priority = DispatchQoS.QoSClass(rawValue: qos_class_self()) ?? .default
        DispatchQueue.global(qos: priority).async {
            let handle = pipe.fileHandleForReading
            while case let chunk = handle.availableData, !chunk.isEmpty {
                collected.append(chunk, limit: outputLimit)
            }
            collected.finish()
        }

        // Polled rather than waited on, for the same reason.
        let deadline = Date().addingTimeInterval(timeout)
        var timedOut = false
        while process.isRunning {
            if Date() >= deadline {
                timedOut = true
                process.terminate()
                let grace = Date().addingTimeInterval(5)
                while process.isRunning, Date() < grace { usleep(10_000) }
                if process.isRunning { kill(process.processIdentifier, SIGKILL) }
                break
            }
            usleep(10_000)
        }
        process.waitUntilExit()
        // The pipe drains once the process exits; wait for the end of it so no
        // output is lost, but never forever.
        collected.waitUntilFinished(timeout: 5)
        return Result(status: process.terminationStatus, output: collected.text, timedOut: timedOut)
    }

    /// Output gathered by the reading queue.
    private final class Collected: @unchecked Sendable {
        private let lock = NSLock()
        private var data = Data()
        private let done = DispatchSemaphore(value: 0)

        func append(_ chunk: Data, limit: Int) {
            lock.withLock {
                let room = max(0, limit - data.count)
                data.append(chunk.prefix(room))
            }
        }

        func finish() { done.signal() }

        func waitUntilFinished(timeout: TimeInterval) {
            _ = done.wait(timeout: .now() + timeout)
        }

        var text: String {
            lock.withLock { String(decoding: data, as: UTF8.self) }
        }
    }
}
