import Cocoa

/// Starts the newly installed input method as soon as it is installed, rather than
/// leaving it for the next keystroke to start.
///
/// Installing replaces a running input method: the package's preinstall script
/// stops the old one, and until a new one is running there is no input method at
/// all. A text field created in that gap can stay detached from it even after it
/// comes back, typing plain Latin until its app is quit. Measured on macOS 26 with
/// Chrome: a tab opened while the input method was stopped typed Latin for good,
/// and the process never asked for it again. Started here, the gap is the second
/// it takes to launch, while the installer's or the updater's own window is in
/// front, and every app is told where the new one is at once: macOS's input method
/// agent hands the new endpoint to all of them as the input method registers it.
///
/// Started the way that agent starts it, through LaunchServices, and only when no
/// instance is running, so it can never make a second copy.
///
/// Main-thread code, shared by the installer and Obadh Updater.
@MainActor
enum InputMethodHandover {
    /// The input method processes running now. Taken before installing, so that
    /// afterwards a new one can be told from the old by process, never by guessing
    /// from times: the package keeps the build's file dates.
    static func runningProcesses() -> Set<pid_t> {
        Set(NSRunningApplication.runningApplications(withBundleIdentifier: ReleaseIdentity.inputMethodBundleIdentifier)
            .map(\.processIdentifier))
    }

    /// Waits for the processes that were running before the install to be gone,
    /// then starts the installed input method, unless something has started it
    /// already. Returns whether a new one is running at the end.
    ///
    /// Call it only after a successful install, and only when `previous` is not
    /// empty: starting an input method for someone who was not using it would serve
    /// nobody.
    static func startInstalled(replacing previous: Set<pid_t>) async -> Bool {
        // The preinstall script asks the old one to quit; it takes a moment.
        let stopDeadline = ContinuousClock.now + .seconds(5)
        while !runningProcesses().isDisjoint(with: previous), ContinuousClock.now < stopDeadline {
            try? await Task.sleep(for: .milliseconds(100))
        }
        let running = runningProcesses()
        guard running.isDisjoint(with: previous) else {
            // The old one is still running. Starting another now would only be
            // handed back the old one, and two would fight over its connection.
            NSLog("[Obadh] the previous input method did not stop; not starting the new one")
            return false
        }
        // Started by something else already, most likely an app typing.
        if !running.isEmpty { return true }

        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        configuration.addsToRecentItems = false
        configuration.promptsUserIfNeeded = false
        configuration.createsNewApplicationInstance = false
        do {
            try await NSWorkspace.shared.openApplication(
                at: URL(fileURLWithPath: ReleaseIdentity.inputMethodPath),
                configuration: configuration
            )
        } catch {
            NSLog("[Obadh] could not start the installed input method: \(error.localizedDescription)")
            return false
        }

        let startDeadline = ContinuousClock.now + .seconds(5)
        while runningProcesses().isEmpty, ContinuousClock.now < startDeadline {
            try? await Task.sleep(for: .milliseconds(100))
        }
        return !runningProcesses().isEmpty
    }
}
