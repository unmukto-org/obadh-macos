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

    /// The input method, carried inside this app.
    ///
    /// It is a separate bundle so that macOS names the two differently. The Allow
    /// prompt reads "Allow <requesting app> to enable <input source>", and both names
    /// come from `CFBundleName`, so while one bundle did both jobs the prompt said
    /// বাংলা (অবাধ) twice. The installer is named Obadh; the input method keeps its
    /// Bangla name, which is also what the input menu shows.
    static var bundledInputMethodURL: URL {
        Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/Obadh.app")
    }

    /// What a signature has to satisfy before it is installed: Apple-issued, ours,
    /// and the input method rather than any other bundle.
    private static let requirement =
        #"anchor apple generic and identifier "org.unmukto.inputmethod.obadh" and certificate leaf[subject.OU] = "YRBZTPZS42""#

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

    static var bundledVersion: Version? {
        Version(bundleAt: bundledInputMethodURL)
    }

    // MARK: - Install and uninstall

    /// Install, update, reinstall or downgrade: whatever is there is replaced by the
    /// input method this app carries.
    ///
    /// An existing install is updated IN PLACE, keeping the bundle's directory and
    /// syncing the files inside it, never deleted and copied fresh. Deleting the
    /// registered bundle and recreating it made Text Input Services drop the input
    /// source (gone from the enabled list while still listed as selected, every key
    /// swallowed) until it was added again by hand. Measured in development; syncing
    /// in place kept it working.
    static func install() throws {
        let source = bundledInputMethodURL.path
        let script = [
            "set -e",
            "umask 022",
            "DIR=\(quoted(directoryPath))",
            "DEST=\(quoted(destinationPath))",
            "SRC=\(quoted(source))",
            // The directory holds code that sees everything anyone types, so it is
            // root's and nobody else's, whatever state it was left in.
            #"/bin/mkdir -p "$DIR""#,
            #"/usr/sbin/chown root:wheel "$DIR""#,
            #"/bin/chmod 755 "$DIR""#,
            #"if [ -L "$DEST" ]; then echo "$DEST is a symbolic link." >&2; exit 64; fi"#,
            // Nothing is touched unless what is about to be installed is ours.
            #"/usr/bin/codesign --verify --strict -R=\#(quoted(requirement)) "$SRC""#,
            // Stopped before the files change, so it does not go on serving from a
            // half-replaced bundle, and again after, since Text Input Services
            // relaunches it on the next keystroke. It relaunches from the new files.
            "/usr/bin/pkill -x Obadh || true",
            #"if [ -d "$DEST" ]; then /usr/bin/rsync -a --delete "$SRC/" "$DEST/"; else /usr/bin/ditto "$SRC" "$DEST"; fi"#,
            // ditto and rsync keep the owner of the source, which on a disk image
            // is the user who mounted it.
            #"/usr/sbin/chown -R root:wheel "$DEST""#,
            #"/bin/chmod -R go-w "$DEST""#,
            // A downloaded disk image marks everything on it as quarantined, and
            // the copy carries the mark over. The signature was checked above and
            // the input method carries its own notarization ticket; Installer.app
            // does not quarantine what a package installs either.
            #"/usr/bin/xattr -dr com.apple.quarantine "$DEST" 2>/dev/null || true"#,
            #"/usr/bin/codesign --verify --strict --deep "$DEST""#,
            "/usr/bin/pkill -x Obadh || true",
            // Register AS ROOT, in the logged-in user's session. The Allow prompt is
            // drawn by the Keyboard pane of System Settings, which looks the source
            // up in the system-wide cache, /System/Library/Caches/
            // com.apple.IntlDataCache.le.kbdx, and only a registration made as root
            // updates that. Registered only as the user, the pane cannot find the
            // source, logs "Invalid value on inputSourceToBeEnabled", and the prompt
            // never appears. Measured on a clean macOS 26.6 VM: user registration,
            // no prompt, every time; root registration, then the same user request,
            // prompt at once. The enable request itself stays with the user.
            #"CONSOLE_UID=$(/usr/bin/stat -f %u /dev/console)"#,
            #"/bin/launchctl asuser "$CONSOLE_UID" "$DEST/Contents/MacOS/Obadh" --register || echo "system registration failed" >&2"#,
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
        ].joined(separator: "\n")
        try runPrivileged(script)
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
