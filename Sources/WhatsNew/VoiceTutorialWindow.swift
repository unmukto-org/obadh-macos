import Cocoa
import SwiftUI

/// The voice typing tutorial in a window of the input method's own: the animation
/// the installer shows, the switch, and the way to Settings for the shortcuts.
///
/// Opened from the card shown after an update and from Settings. It is an ordinary
/// window that takes focus, which is right here: it only ever opens on a click.
@MainActor
final class VoiceTutorialWindowController: NSObject, NSWindowDelegate {
    static let shared = VoiceTutorialWindowController()

    private var window: NSWindow?

    private override init() { super.init() }

    func show() {
        // Rebuilt each time, so it shows the shortcuts as they are now and the
        // animation starts from its beginning.
        window?.close()
        let window = NSWindow(contentViewController: NSHostingController(
            rootView: VoiceTutorialPane(onDone: { [weak self] in self?.window?.close() })
        ))
        window.title = "Voice Typing"
        window.styleMask = [.titled, .closable]
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()
        self.window = window
        InputMethodWindows.opened()
        DispatchQueue.main.async {
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
        }
    }

    func windowWillClose(_ notification: Notification) {
        window = nil
        InputMethodWindows.closed()
    }
}

/// The input method's windows that take focus: Settings and the tutorial.
///
/// The process is `.prohibited` so that nothing it shows can take focus from the
/// app being typed into (see `SettingsWindowController`). It is raised to
/// `.accessory` while one of these is open and dropped back when the last closes.
enum InputMethodWindows {
    nonisolated(unsafe) private static var open = 0

    static func opened() {
        MainActor.assumeIsolated {
            open += 1
            NSApp.setActivationPolicy(.accessory)
        }
    }

    static func closed() {
        MainActor.assumeIsolated {
            open = max(0, open - 1)
            if open == 0 { NSApp.setActivationPolicy(.prohibited) }
        }
    }
}

struct VoiceTutorialPane: View {
    var onDone: () -> Void

    @State private var status = VoiceShortcutStatus.evaluate(
        settings: VoiceSettings(defaults: .standard), system: .current())
    @State private var isEnabled = VoiceSettings(defaults: .standard).isEnabled

    var body: some View {
        VStack(spacing: 0) {
            VoiceTutorialView(status: status)

            Text("Speak Bangla and Obadh types it, while Obadh is the selected input source. \(usage)")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 16)

            Divider().padding(.vertical, 16)

            HStack {
                Toggle("Voice typing", isOn: $isEnabled)
                    .toggleStyle(.switch)
                    .tint(.obadhTeal)
                Spacer()
                Button("Change Shortcut…") {
                    onDone()
                    SettingsWindowController.shared.show()
                }
                Button("Done", action: onDone)
                    .keyboardShortcut(.defaultAction)
            }
            .onChange(of: isEnabled) { _, enabled in
                VoiceSettings(defaults: .standard).isEnabled = enabled
                VoiceTypingCoordinator.shared.refreshShortcuts(force: true)
            }
        }
        .padding(24)
        .frame(width: 440)
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
            status = VoiceShortcutStatus.evaluate(settings: VoiceSettings(defaults: .standard), system: .current())
            isEnabled = VoiceSettings(defaults: .standard).isEnabled
        }
    }

    private var usage: String {
        VoiceTutorialCopy.usage(status) ?? "Start Voice Typing from Obadh's menu in the menu bar."
    }
}
