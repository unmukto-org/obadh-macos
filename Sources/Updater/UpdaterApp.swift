import Cocoa
import SwiftUI
import UserNotifications

/// The updater as an app: a background agent, with no Dock icon, that shows one
/// window when there is something to show.
///
/// It is started three ways, and all three end up in the same window:
/// - by the input method, at most once a day, with `--scheduled`: check quietly and
///   post a notification if there is a new release;
/// - by clicking that notification, which launches it without arguments if it has
///   already quit;
/// - from Obadh's menu or Settings, which open it, or reopen it if it is running.
@MainActor
final class UpdaterApp: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate, NSWindowDelegate {
    enum Mode { case interactive, scheduled }

    static let scheduledArgument = "--scheduled"

    private let mode: Mode
    private let model = UpdateModel()
    private var window: NSWindow?

    init(mode: Mode) {
        self.mode = mode
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        // Before launch finishes, so a click on a notification that launched this
        // process is delivered here and not dropped.
        UNUserNotificationCenter.current().delegate = self
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        switch mode {
        case .interactive:
            showWindow()
        case .scheduled:
            Task { await runScheduledCheck() }
        }
    }

    /// Opened again while running, from the menu or Settings.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        showWindow()
        return false
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    // MARK: - Scheduled check

    /// Ends the process when it is done, unless a window was opened meanwhile. A
    /// hard limit stops it from lingering if the network never answers.
    private func runScheduledCheck() async {
        let deadline = Task {
            try? await Task.sleep(for: .seconds(180))
            if !Task.isCancelled { self.quitIfIdle() }
        }
        if let release = await UpdateModel.backgroundCheck(), await Notifier.announce(release) {
            UpdateDefaults.shared().notifiedVersion = release.version
        }
        deadline.cancel()
        quitIfIdle()
    }

    private func quitIfIdle() {
        guard window?.isVisible != true else { return }
        NSApp.terminate(nil)
    }

    // MARK: - Window

    func showWindow() {
        let window = self.window ?? makeWindow()
        // A fresh window checks; one already showing, or a check or install already
        // running (a notification clicked while launching, the menu used twice),
        // is brought forward as it is.
        if !window.isVisible, !model.isBusy {
            model.check()
        }
        // Deferred a pass: activating in the same pass as a launch or a policy
        // change leaves the window behind the frontmost app.
        DispatchQueue.main.async {
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
        }
    }

    private func makeWindow() -> NSWindow {
        let view = UpdateView(model: model, onClose: { [weak self] in self?.window?.close() })
        let window = NSWindow(contentViewController: NSHostingController(rootView: view))
        window.title = "Obadh Updater"
        // Edge to edge, like the installer: a titled window for the close button and
        // dragging, with the title bar out of the way.
        window.styleMask = [.titled, .closable, .fullSizeContentView]
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isMovableByWindowBackground = true
        window.backgroundColor = .clear
        window.isOpaque = false
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()
        self.window = window
        return window
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        // The password prompt is up, or the installer is running: closing now would
        // leave the user not knowing whether it worked.
        if case .installing = model.phase { return false }
        return true
    }

    // MARK: - Notifications

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            didReceive response: UNNotificationResponse) async {
        await MainActor.run { self.showWindow() }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .list]
    }
}

/// The one notification the updater posts: a release is ready.
enum Notifier {
    /// Posts it. True only if it was posted: permission granted and the request
    /// accepted.
    static func announce(_ release: Release) async -> Bool {
        let center = UNUserNotificationCenter.current()
        // Asked the first time there is something worth saying, not at install:
        // a prompt about notifications with nothing to notify is noise. Declined,
        // the update is still offered in Obadh's menu and in Settings.
        guard (try? await center.requestAuthorization(options: [.alert])) == true else {
            updateLog.notice("notification: not permitted")
            return false
        }
        // One at a time: a newer release replaces the announcement of an older one.
        center.removeAllDeliveredNotifications()
        let content = UNMutableNotificationContent()
        content.title = "Obadh \(release.version) is available"
        content.body = "Click to update."
        let request = UNNotificationRequest(identifier: "update-\(release.version)", content: content, trigger: nil)
        do {
            try await center.add(request)
            updateLog.notice("notification: posted for \(release.version.description, privacy: .public)")
            return true
        } catch {
            updateLog.error("notification: not posted: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    /// Takes back any announcement: nothing is waiting any more.
    static func withdrawAll() async {
        let center = UNUserNotificationCenter.current()
        center.removeAllDeliveredNotifications()
        center.removeAllPendingNotificationRequests()
    }
}
