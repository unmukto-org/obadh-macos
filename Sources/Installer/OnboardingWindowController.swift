import Cocoa
import SwiftUI

/// Hosts the first-run window.
///
/// The installer is an ordinary app, with a Dock icon and a menu bar, so it quits
/// and closes the way any other app does.
final class OnboardingWindowController: NSObject, NSWindowDelegate {
    private var window: NSWindow?

    func show() {
        NSApp.setActivationPolicy(.regular)
        // Built in code because there is no storyboard. Without it Command-Q and
        // Command-W do nothing.
        NSApp.mainMenu = Self.makeMainMenu()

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

    private static func makeMainMenu() -> NSMenu {
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Hide Obadh", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Quit Obadh", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")

        let fileMenu = NSMenu(title: "File")
        fileMenu.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")

        let menu = NSMenu()
        for submenu in [appMenu, fileMenu] {
            let item = NSMenuItem()
            item.submenu = submenu
            menu.addItem(item)
        }
        return menu
    }

    func windowWillClose(_ notification: Notification) {
        NSApp.terminate(nil)
    }
}
