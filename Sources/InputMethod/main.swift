import Cocoa
import InputMethodKit

// InputMethodKit entry point. Top-level code in `main.swift` runs on the main
// actor, which is where IMK controllers live.
//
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
