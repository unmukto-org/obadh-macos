import Cocoa

// Obadh Updater: the only part of Obadh that uses the network.
//
// It lives inside the input method's bundle, in Contents/Helpers, so it is
// installed, updated and removed with it, and only root can change it. It is a
// separate process from the input method on purpose: the process that sees every
// keystroke never opens a connection, and this one never sees a keystroke.

let arguments = Array(CommandLine.arguments.dropFirst())

switch arguments.first {
case RootInstall.argument:
    // As root, from the administrator prompt. No app, no window.
    exit(RootInstall.main(Array(arguments.dropFirst())))

case InputSourceCheck.argument:
    // A fresh process's view of the input source list. See InputSourceCheck.
    exit(InputSourceInstaller.status.rawValue)

default:
    // One updater per user session. A second launch through LaunchServices would
    // be routed to the running one as a reopen, so this only catches one started
    // some other way.
    let others = NSRunningApplication.runningApplications(withBundleIdentifier: ReleaseIdentity.updaterBundleIdentifier)
        .filter { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }
    if let running = others.first {
        running.activate()
        exit(0)
    }

    let mode: UpdaterApp.Mode = arguments.first == UpdaterApp.scheduledArgument ? .scheduled : .interactive
    let application = NSApplication.shared
    let delegate = UpdaterApp(mode: mode)
    application.delegate = delegate
    application.setActivationPolicy(.accessory)
    application.run()
}
