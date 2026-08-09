import Foundation

/// Copies the app into `/Library/Input Methods`, which is where an input method
/// available to every account on the Mac has to live.
///
/// The copy is done by AppleScript's `do shell script … with administrator
/// privileges`, which puts up the standard macOS admin prompt and runs the command
/// as root. Verified: a file it creates in `/Library` is owned by root, so the
/// escalation is real.
///
/// The alternatives were both worse. `SMAppService.daemon` needs the user to go
/// approve a background item in System Settings, which is more work than a password
/// for something that happens once. `SMJobBless` means shipping, signing and
/// version-matching a separate privileged helper, for one `ditto`.
/// `@MainActor` because `NSAppleScript` puts up a window, and for consistency with
/// `InputSourceInstaller`, which must be on the main queue.
@MainActor
enum SystemInstall {
    static let directory = "/Library/Input Methods"
    static var destinationURL: URL { URL(fileURLWithPath: directory).appendingPathComponent("Obadh.app") }

    /// Whether this running copy IS the installed input method, rather than one
    /// sitting in Downloads or on a disk image.
    ///
    /// The bundle's own location decides the role, which is sturdier than a launch
    /// argument: a stray double-click carries no arguments, and the copy that Text
    /// Input Services launches is always the installed one.
    static func isInstalledCopy(bundleURL: URL = Bundle.main.bundleURL) -> Bool {
        let path = bundleURL.resolvingSymlinksInPath().path
        let userDirectory = (NSHomeDirectory() as NSString).appendingPathComponent("Library/Input Methods")
        return path.hasPrefix(directory + "/") || path.hasPrefix(userDirectory + "/")
    }

    enum Failure: Error {
        /// The admin prompt was dismissed. Not an error worth shouting about.
        case cancelled
        case failed(String)
    }

    /// Replace any existing install with this bundle. `ditto` rather than `cp` so
    /// the bundle's structure and extended attributes survive, and the old copy is
    /// removed first so a file the new build drops cannot linger.
    static func install(from source: URL = Bundle.main.bundleURL) throws {
        let command = [
            // Stop the running input method BEFORE replacing the bundle underneath
            // it. Measured: without this it keeps serving from a half-replaced copy
            // and every key comes out as plain Latin until it is killed. Text Input
            // Services relaunches it from the new bundle on the next keystroke.
            "/usr/bin/pkill -f \(quotedForShell(destinationURL.path)) || true",
            "/bin/mkdir -p \(quotedForShell(directory))",
            "/bin/rm -rf \(quotedForShell(destinationURL.path))",
            "/usr/bin/ditto \(quotedForShell(source.path)) \(quotedForShell(destinationURL.path))",
        ].joined(separator: " && ")

        let script = "do shell script \(quotedForAppleScript(command)) with administrator privileges"

        var error: NSDictionary?
        _ = NSAppleScript(source: script)?.executeAndReturnError(&error)

        if let error {
            // -128 is the standard "user cancelled" code, which every AppleScript
            // authorization dialog returns when it is dismissed.
            if (error[NSAppleScript.errorNumber] as? Int) == -128 {
                throw Failure.cancelled
            }
            throw Failure.failed(error[NSAppleScript.errorMessage] as? String ?? "\(error)")
        }
    }

    /// Ask a freshly launched copy of this app whether the input source is enabled
    /// and now selected.
    ///
    /// It has to be a new process. A process's view of the input source list is
    /// cached: after the user approves, the process that asked first goes on
    /// reporting the source missing and disabled indefinitely, while a process
    /// started a second later reports the truth. Measured, with logging, on a real
    /// approval.
    static func isSelectedByFreshProcess() async -> Bool {
        let executable = Bundle.main.bundleURL
            .appendingPathComponent("Contents/MacOS/Obadh")
        guard FileManager.default.isExecutableFile(atPath: executable.path) else { return false }

        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = executable
                process.arguments = ["--select"]
                do {
                    try process.run()
                    process.waitUntilExit()
                    continuation.resume(returning: process.terminationStatus == 0)
                } catch {
                    continuation.resume(returning: false)
                }
            }
        }
    }

    // MARK: - Quoting

    /// Single-quoted for the shell, with embedded single quotes closed and reopened,
    /// so a path containing quotes or spaces cannot break out into another command.
    private static func quotedForShell(_ path: String) -> String {
        "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private static func quotedForAppleScript(_ command: String) -> String {
        let escaped = command
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return "\"" + escaped + "\""
    }
}
