import Foundation

/// Runs one shell command as root, behind the standard macOS administrator prompt.
///
/// AppleScript's `do shell script … with administrator privileges` puts up the
/// system's own password dialog, drawn by SecurityAgent rather than by this app, and
/// runs the command as root once the user approves. The alternatives were both
/// worse for this: `SMAppService.daemon` sends the user to System Settings to
/// approve a background item, and a blessed helper would be a privileged process
/// that stays installed, for something that happens once per release.
///
/// Shared by the installer and the updater, so there is one implementation of the
/// quoting that stands between a path and a root shell.
///
/// `@MainActor` because `NSAppleScript` is not thread-safe and puts up a window.
@MainActor
enum Administrator {
    enum Failure: Error, Equatable {
        /// The password prompt was dismissed. A decision, not an error.
        case cancelled
        /// The command ran and exited non-zero, or could not be run at all. The
        /// status is the command's exit status when it ran.
        case failed(status: Int?, message: String)
    }

    /// Runs `command` with `/bin/sh` as root. `prompt` replaces the dialog's
    /// generic "wants to make changes" line with something that says what for.
    static func run(_ command: String, prompt: String? = nil) throws(Failure) {
        var source = "do shell script \(quotedForAppleScript(command))"
        if let prompt {
            source += " with prompt \(quotedForAppleScript(prompt))"
        }
        source += " with administrator privileges"
        guard let script = NSAppleScript(source: source) else {
            throw .failed(status: nil, message: "The command could not be prepared.")
        }
        var error: NSDictionary?
        script.executeAndReturnError(&error)
        guard let error else { return }
        let number = error[NSAppleScript.errorNumber] as? Int
        // -128 is the standard "user cancelled" code, which every AppleScript
        // authorization dialog returns when it is dismissed.
        if number == -128 { throw .cancelled }
        // For a command that ran, `do shell script` reports its exit status as the
        // error number and what it wrote to standard error as the message.
        throw .failed(status: number, message: error[NSAppleScript.errorMessage] as? String ?? "Unknown error.")
    }

    // MARK: - Quoting

    /// Single-quoted for the shell. Inside single quotes nothing is special except
    /// the closing quote, so each embedded one is closed, escaped and reopened, and no
    /// text can break out into another command.
    nonisolated static func quotedForShell(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: #"'\''"#) + "'"
    }

    /// Double-quoted for AppleScript, where backslash and double quote are the only
    /// characters with meaning inside a string literal.
    nonisolated static func quotedForAppleScript(_ text: String) -> String {
        "\"" + text
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }
}
