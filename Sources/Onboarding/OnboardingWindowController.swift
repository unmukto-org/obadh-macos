import Cocoa
import SwiftUI

/// Hosts the first-run window.
///
/// This runs in a process launched by the installer, NOT by Text Input Services,
/// and it deliberately never creates an `IMKServer`. Two processes holding the same
/// input method connection name leaves the one the system owns unable to bind, and
/// input stops working entirely. See `main.swift`.
final class OnboardingWindowController: NSObject, NSWindowDelegate {
    private var window: NSWindow?

    func show() {
        // .accessory rather than .prohibited: this window needs to be activated and
        // to take keystrokes, which a prohibited process can never do.
        NSApp.setActivationPolicy(.accessory)

        let hosting = NSHostingController(rootView: OnboardingView(onFinish: { NSApp.terminate(nil) }))
        let window = NSWindow(contentViewController: hosting)
        window.title = ""
        // The brand background runs edge to edge, so the title bar is transparent
        // and the content sits behind it. A titled window is still what gives the
        // close button and the drag behaviour people expect.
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

        // Deferred a pass: the activation policy does not take hold until the run
        // loop turns, so activating in the same pass leaves the window behind.
        DispatchQueue.main.async {
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
        }
    }

    func windowWillClose(_ notification: Notification) {
        NSApp.terminate(nil)
    }
}
