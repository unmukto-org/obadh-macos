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

// `--voice-benchmark <folder>`: times the speech recognizer on audio files and
// exits. Before the installed-copy check on purpose, so a build can be measured
// without installing it; it never starts the input method server.
VoiceBenchmark.runIfRequested()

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

// SIGTERM is how the installer package's preinstall script stops this process
// before replacing it, and it is answered by quitting the ordinary way rather than
// dying on the signal. macOS counts an input method killed by a signal as a crash,
// and one that crashes too often recently is barred from launching for every app
// already running, which leaves those apps typing Latin until they are quit.
// Measured: four kills within about a minute and a half triggered it ("died too
// many times recently, macOS system will prohibit it to be launched"); a quit
// that exits normally was not counted at all.
signal(SIGTERM, SIG_IGN)
let terminationRequest = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
terminationRequest.setEventHandler { NSApp.terminate(nil) }
terminationRequest.resume()

NSApplication.shared.run()
