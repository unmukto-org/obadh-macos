import Cocoa

// The installer: the app on the disk image, named Obadh. It carries the input
// method in Contents/Helpers, installs, updates and uninstalls it, and turns it on
// for the user.

// Helper invocations. A process's view of the input source list is cached (see
// InputSourceInstaller), so the window asks a fresh copy of this executable
// instead, and reads the exit status. Each does one thing and exits.
let arguments = CommandLine.arguments
func helper(_ name: String) -> Bool { arguments.dropFirst().first == name }

if helper("--status") {
    exit(InputSourceInstaller.status.rawValue)
}
if helper("--select") {
    exit(InputSourceInstaller.select() ? 0 : 1)
}
if helper("--disable") {
    exit(InputSourceInstaller.disable() ? 0 : 1)
}

let application = NSApplication.shared
let onboarding = OnboardingWindowController()
onboarding.show()
application.run()
