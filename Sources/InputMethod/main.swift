import Cocoa
import InputMethodKit

// InputMethodKit entry point. Top-level code in `main.swift` runs on the main
// actor, which is where IMK controllers live.
//
// Only the copy in an Input Methods directory is the input method. The installer
// is a separate app (Sources/Installer) that carries this bundle inside it, so a
// copy anywhere else was launched by accident, most likely from inside the
// installer, and must not take the input method's connection name: a second
// process holding it leaves the instance Text Input Services owns unable to bind,
// and typing stops working until the stray process is gone.

/// The one place the installer puts the input method, and the only copy that may
/// run or register.
let isInstalledCopy =
    Bundle.main.bundleURL.resolvingSymlinksInPath().path == "/Library/Input Methods/Obadh.app"

// `--register`: tells Text Input Services about this bundle. Used by
// scripts/install-local.sh, which installs the bundle itself.
if CommandLine.arguments.contains("--register") {
    exit(isInstalledCopy && InputSourceInstaller.register() ? 0 : 1)
}

let isDuplicateLaunch: Bool = {
    guard let identifier = Bundle.main.bundleIdentifier else { return false }
    let ourProcess = ProcessInfo.processInfo.processIdentifier
    return NSRunningApplication.runningApplications(withBundleIdentifier: identifier).contains {
        $0.processIdentifier != ourProcess
    }
}()

// Not the installed copy, or the input method is already running (a double-click
// on the installed copy). Either way there is nothing useful to do, and taking the
// connection name would break typing.
if !isInstalledCopy || isDuplicateLaunch {
    exit(0)
}

// The server's name MUST match Info.plist's `InputMethodConnectionName`. Per
// current macOS guidance it is `$(PRODUCT_BUNDLE_IDENTIFIER)_Connection`, or the
// input method fails to load once the app is sandboxed.
guard let connectionName = Bundle.main.infoDictionary?["InputMethodConnectionName"] as? String else {
    NSLog("[Obadh] InputMethodConnectionName missing from Info.plist")
    exit(1)
}

// Retained for the process lifetime; IMK drives it through the Mach connection.
let server = IMKServer(name: connectionName, bundleIdentifier: Bundle.main.bundleIdentifier)
NSLog("[Obadh] input method server started on \(connectionName)")

_ = server
NSApplication.shared.run()
