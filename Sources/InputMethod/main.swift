import Cocoa
import InputMethodKit

// InputMethodKit entry point. Top-level code in `main.swift` runs on the main
// actor, which is where IMK controllers live.
//
// One bundle, two roles, chosen by where the bundle sits rather than by a launch
// argument. A copy in Downloads or on a disk image is the installer, and shows
// first-run setup. The copy in an Input Methods directory is the input method.
//
// This matters more than it looks. The connection name below is a single
// system-wide name, and a second process holding it leaves the instance Text Input
// Services owns unable to bind, which stops typing working entirely until the
// stray process is gone. A launch argument cannot prevent that, because a
// double-click in Finder carries no arguments. The bundle's own path can.
// Short-lived helper invocations, handled before anything else.
//
// These exist because a process's view of the input source list is cached: once
// this process has looked, it goes on seeing the old answer no matter what the
// system does. Measured directly: after the user approved the source, the running
// setup process still reported it missing and disabled, while a process launched a
// second later reported it present and enabled. So setup asks a fresh copy of
// itself instead of asking itself.
if CommandLine.arguments.contains("--register") {
    exit(InputSourceInstaller.register() ? 0 : 1)
}

// Exit 0 only if the source is enabled AND is now the selected one.
if CommandLine.arguments.contains("--select") {
    exit(InputSourceInstaller.selectIfEnabled() ? 0 : 1)
}

let isDuplicateLaunch: Bool = {
    guard let identifier = Bundle.main.bundleIdentifier else { return false }
    let ourPath = Bundle.main.bundleURL.resolvingSymlinksInPath().path
    let ourProcess = ProcessInfo.processInfo.processIdentifier
    return NSRunningApplication.runningApplications(withBundleIdentifier: identifier).contains {
        $0.processIdentifier != ourProcess
            && $0.bundleURL?.resolvingSymlinksInPath().path == ourPath
    }
}()

// The input method is already running from this exact bundle, so this launch is a
// user double-clicking it. Taking the connection name would break their typing;
// there is nothing useful to do, so do nothing.
if isDuplicateLaunch {
    exit(0)
}

if !SystemInstall.isInstalledCopy() || CommandLine.arguments.contains("--onboarding") {
    let application = NSApplication.shared
    let onboarding = OnboardingWindowController()
    onboarding.show()
    application.run()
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
