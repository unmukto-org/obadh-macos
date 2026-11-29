import Cocoa
import SwiftUI

/// Opens the settings window, and handles the one thing that makes a settings
/// window awkward in an input method.
///
/// The process runs `LSBackgroundOnly`, so its activation policy is `.prohibited`.
/// That is what keeps the candidate bar from ever stealing focus from the app being
/// typed into, but a `.prohibited` process cannot be activated at all: a window it
/// opens never becomes key and never receives a keystroke or a click. Measured
/// directly, and note it only behaves this way inside a real bundle: as a loose
/// executable the window stays unfocused either way.
///
/// So the policy is raised to `.accessory` for exactly as long as the window is
/// open, and dropped back when it closes.
final class SettingsWindowController: NSObject, NSWindowDelegate {
    nonisolated(unsafe) static let shared = SettingsWindowController()

    private var window: NSWindow?
    private var isOpen = false

    private override init() { super.init() }

    func show() {
        let window = self.window ?? makeWindow()
        if !isOpen {
            isOpen = true
            InputMethodWindows.opened()
        }
        // The policy change does not take hold until the run loop turns, so
        // activating in the same pass leaves the window behind everything.
        DispatchQueue.main.async {
            // `activate()` alone is not enough here: the click that got us here was
            // delivered to TextInputMenuAgent, not to this process, so as far as
            // macOS is concerned nothing has asked for this app to come forward.
            // Measured: the window opens but stays behind the frontmost app.
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
        }
    }

    func windowWillClose(_ notification: Notification) {
        // Back to a process that cannot be activated, so the candidate bar goes back
        // to being unable to take focus from whatever is being typed into. (Unless
        // the tutorial window is still open; `InputMethodWindows` keeps count.)
        isOpen = false
        InputMethodWindows.closed()
    }

    private func makeWindow() -> NSWindow {
        let window = NSWindow(contentViewController: NSHostingController(rootView: SettingsView()))
        window.title = "Obadh Settings"
        window.styleMask = [.titled, .closable]
        // Kept across openings: rebuilding it would lose the position the user
        // dragged it to, and closing a settings window is not disposing of it.
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()
        self.window = window
        return window
    }
}
