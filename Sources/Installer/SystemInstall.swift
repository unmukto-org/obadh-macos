import Foundation

/// Installs, updates and uninstalls the input method in `/Library/Input Methods`,
/// which is where one available to every account on the Mac has to live.
///
/// The privileged work is done by AppleScript's `do shell script … with
/// administrator privileges`, which puts up the standard macOS admin prompt and
/// runs one shell script as root. The alternatives were both worse.
/// `SMAppService.daemon` needs the user to go approve a background item in System
/// Settings, which is more work than a password for something this rare.
/// `SMJobBless` means shipping, signing and version-matching a separate privileged
/// helper, for a copy and a delete.
///
/// `@MainActor` because `NSAppleScript` puts up a window.
@MainActor
enum SystemInstall {
    static let directoryPath = "/Library/Input Methods"
    static let destinationPath = directoryPath + "/Obadh.app"

    enum Failure: Error {
        /// The admin prompt was dismissed. Not an error worth shouting about.
        case cancelled
        case failed(String)
    }

    // MARK: - Versions

    struct Version: Comparable, CustomStringConvertible {
        let marketing: String
        let build: String

        var description: String { marketing }

        static func < (lhs: Version, rhs: Version) -> Bool {
            let order = lhs.marketing.compare(rhs.marketing, options: .numeric)
            if order != .orderedSame { return order == .orderedAscending }
            return lhs.build.compare(rhs.build, options: .numeric) == .orderedAscending
        }

        static func == (lhs: Version, rhs: Version) -> Bool {
            lhs.marketing.compare(rhs.marketing, options: .numeric) == .orderedSame
                && lhs.build.compare(rhs.build, options: .numeric) == .orderedSame
        }

        init?(bundleAt url: URL) {
            let plist = url.appendingPathComponent("Contents/Info.plist")
            guard let info = NSDictionary(contentsOf: plist),
                  let marketing = info["CFBundleShortVersionString"] as? String
            else { return nil }
            self.marketing = marketing
            self.build = info["CFBundleVersion"] as? String ?? "0"
        }
    }

    static var installedVersion: Version? {
        Version(bundleAt: URL(fileURLWithPath: destinationPath))
    }

    /// What this installer would install. The input method is inside the package, so
    /// its version is read from this app instead: both are built together, from one
    /// version number.
    static var bundledVersion: Version? {
        Version(bundleAt: Bundle.main.bundleURL)
    }

    // MARK: - Install and uninstall

    /// Install, update, reinstall or downgrade: whatever is there is replaced by the
    /// version this app carries.
    ///
    /// The work is done by an installer package and `/usr/sbin/installer`, which is
    /// how macOS expects software to reach a protected location. Writing into the
    /// installed bundle instead does not work: modifying an installed app bundle is
    /// refused even for root ("mkstempat: Operation not permitted", measured on
    /// macOS 26.3.1), which is why the earlier in-place update failed. The package
    /// replaces the bundle as a whole and its postinstall script registers the input
    /// method as root, the step System Settings depends on.
    static func install() throws {
        let package = try packageToInstall()
        let script = [
            "set -e",
            "PKG=\(quoted(package.path))",
            // -target / because the package carries its own install location.
            #"/usr/sbin/installer -pkg "$PKG" -target /"#,
        ].joined(separator: "\n")
        try runPrivileged(script)
    }

    /// Remove the input method for everyone on this Mac. Settings and learned words
    /// live in each user's preferences and are left alone, as an app's are when it
    /// is deleted, so installing again brings them back.
    static func uninstall() throws {
        let script = [
            "DEST=\(quoted(destinationPath))",
            #"if [ -L "$DEST" ]; then echo "$DEST is a symbolic link." >&2; exit 64; fi"#,
            "/usr/bin/pkill -x Obadh || true",
            #"/bin/rm -rf "$DEST""#,
            // So a later install is a fresh install rather than an upgrade of a
            // receipt for files that are gone.
            "/usr/sbin/pkgutil --forget \(quoted(packageIdentifier)) >/dev/null 2>&1 || true",
        ].joined(separator: "\n")
        try runPrivileged(script)
    }

    // MARK: - The package

    static let packageIdentifier = "org.unmukto.inputmethod.obadh"

    /// The installer package this app carries.
    static var bundledPackageURL: URL {
        Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/Obadh.pkg")
    }

    /// The package, once it is known to be ours. Checked BEFORE the password prompt,
    /// so nothing unsigned or from anyone else is ever handed to `installer` with
    /// administrator rights.
    ///
    /// A development build carries an unsigned package, and is allowed to install it
    /// only because it is itself not a released build: a released installer is signed
    /// with the Developer ID certificate, and requires a package signed with it too.
    private static func packageToInstall() throws -> URL {
        let package = bundledPackageURL
        guard FileManager.default.fileExists(atPath: package.path) else {
            throw Failure.failed("The installer package is missing from this copy of the app.")
        }
        if packageIsSignedByUs(package) { return package }
        guard !isReleaseBuild else {
            throw Failure.failed("The installer package is not signed by \(teamIdentifier).")
        }
        InputSourceInstaller.log.notice("install: unsigned package in a development build")
        return package
    }

    private static func packageIsSignedByUs(_ package: URL) -> Bool {
        let output = run("/usr/sbin/pkgutil", ["--check-signature", package.path])
        return output.contains("Developer ID Installer: ") && output.contains("(\(teamIdentifier))")
    }

    /// Whether this installer is the released build, which is the one signed with the
    /// Developer ID Application certificate.
    private static var isReleaseBuild: Bool {
        run("/usr/bin/codesign", ["-dvv", Bundle.main.bundleURL.path])
            .contains("Authority=Developer ID Application: ")
    }

    private static let teamIdentifier = "YRBZTPZS42"

    /// Runs a tool and returns everything it printed, on both streams.
    private static func run(_ tool: String, _ arguments: [String]) -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        do {
            try process.run()
        } catch {
            return ""
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }

    private static func runPrivileged(_ script: String) throws {
        let source = "do shell script \(quotedForAppleScript(script)) with administrator privileges"
        guard let appleScript = NSAppleScript(source: source) else {
            throw Failure.failed("The install script could not be prepared.")
        }
        var error: NSDictionary?
        appleScript.executeAndReturnError(&error)
        guard let error else { return }
        // -128 is the standard "user cancelled" code, which every AppleScript
        // authorization dialog returns when it is dismissed.
        if (error[NSAppleScript.errorNumber] as? Int) == -128 {
            throw Failure.cancelled
        }
        throw Failure.failed(error[NSAppleScript.errorMessage] as? String ?? "Unknown error.")
    }

    // MARK: - Quoting

    /// Single-quoted for the shell, with embedded single quotes closed and reopened,
    /// so a path containing quotes or spaces cannot break out into another command.
    private static func quoted(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: #"'\''"#) + "'"
    }

    private static func quotedForAppleScript(_ text: String) -> String {
        "\"" + text
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }
}

/// Runs a fresh copy of this executable with one helper argument (see `main.swift`)
/// and returns its exit status, or nil if it could not start or did not finish in
/// time. The timeout matters: one hung helper must not hang setup.
enum Helper {
    static func run(_ argument: String, timeout: Duration = .seconds(15)) async -> Int32? {
        guard let executable = Bundle.main.executableURL else { return nil }
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = executable
                process.arguments = [argument]
                do {
                    try process.run()
                } catch {
                    continuation.resume(returning: nil)
                    return
                }
                let finished = DispatchSemaphore(value: 0)
                process.terminationHandler = { _ in finished.signal() }
                let seconds = Double(timeout.components.seconds)
                if finished.wait(timeout: .now() + seconds) == .timedOut {
                    process.terminate()
                    continuation.resume(returning: nil)
                } else {
                    continuation.resume(returning: process.terminationStatus)
                }
            }
        }
    }

    static func status() async -> InputSourceInstaller.Status? {
        guard let code = await run("--status") else { return nil }
        return InputSourceInstaller.Status(rawValue: code)
    }

    static func succeeds(_ argument: String) async -> Bool {
        await run(argument) == 0
    }
}
