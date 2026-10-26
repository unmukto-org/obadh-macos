import Cocoa

/// Starts Obadh Updater, the separate app inside this bundle that checks for and
/// installs updates.
///
/// This is all the input method does about updates. It never opens a connection
/// itself: it decides when a check is due, starts the updater to do it, and reads
/// back what the updater found so the menu and Settings can offer it.
///
/// Main-thread-confined, like `CandidateWindowController` and for the same reason:
/// it is reached from InputMethodKit callbacks, which carry no actor annotations
/// but are delivered on the main thread.
enum UpdaterLauncher {
    static var updaterURL: URL {
        Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/ObadhUpdater.app")
    }

    /// The version this process is running.
    static var runningVersion: ReleaseVersion? {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String).flatMap { ReleaseVersion($0) }
    }

    /// A newer release the last check found, if any.
    static var availableUpdate: ReleaseVersion? {
        UpdateDefaults.shared().offer(over: runningVersion)
    }

    /// Called whenever the input method is activated, which is often: on every
    /// switch between apps. Costs a preferences read unless a check is due, and a
    /// check is due at most once a day.
    static func checkIfDue(now: Date = Date()) {
        let defaults = UpdateDefaults.shared()
        guard defaults.automaticChecks,
              UpdateSchedule.isDue(now: now, checkedAt: defaults.checkedAt, attemptedAt: defaults.attemptedAt),
              !isRunning
        else { return }
        defaults.attemptedAt = now
        launch(arguments: ["--scheduled"], activates: false)
    }

    /// Opens the updater's window: from the menu, or from Settings. When it is
    /// already running this reopens it, which brings the window forward.
    static func showUpdater() {
        launch(arguments: [], activates: true)
    }

    private static var isRunning: Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: ReleaseIdentity.updaterBundleIdentifier).isEmpty
    }

    private static func launch(arguments: [String], activates: Bool) {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.arguments = arguments
        configuration.activates = activates
        configuration.addsToRecentItems = false
        configuration.promptsUserIfNeeded = false
        NSWorkspace.shared.openApplication(at: updaterURL, configuration: configuration) { _, error in
            if let error {
                NSLog("[Obadh] could not start the updater: \(error.localizedDescription)")
            }
        }
    }
}
