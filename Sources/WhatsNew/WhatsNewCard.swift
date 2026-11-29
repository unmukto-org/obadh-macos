import Cocoa
import SwiftUI

/// The card that says voice typing is new: what it is, how to start it with the
/// shortcuts as they are set, and where to see more, change the shortcut or turn it
/// off.
///
/// A panel of the same kind as the candidate bar and the voice indicator: it can
/// never become key, so it takes no keystroke and no focus from the app being typed
/// into. It sits in the top right corner of the screen being worked on until it is
/// closed or one of its buttons is used.
final class WhatsNewCardController: @unchecked Sendable {
    static let shared = WhatsNewCardController()

    private var panel: NSPanel?

    private init() {}

    /// Whether Obadh's installer or updater is the app in front.
    static var isSetupInFront: Bool {
        guard let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier else { return false }
        return front == ReleaseIdentity.updaterBundleIdentifier || front == "org.unmukto.obadh.installer"
    }

    func show() {
        MainActor.assumeIsolated {
            let status = VoiceShortcutStatus.evaluate(settings: VoiceSettings(defaults: .standard), system: .current())
            let version = UpdaterLauncher.runningVersion?.description ?? ""
            let view = WhatsNewCardView(
                version: version,
                usage: VoiceTutorialCopy.usage(status) ?? "Start Voice Typing from Obadh's menu in the menu bar.",
                onShow: { [weak self] in
                    self?.close()
                    MainActor.assumeIsolated { VoiceTutorialWindowController.shared.show() }
                },
                onSettings: { [weak self] in
                    self?.close()
                    MainActor.assumeIsolated { SettingsWindowController.shared.show() }
                },
                onClose: { [weak self] in self?.close() }
            )
            let hosting = NSHostingView(rootView: view)
            let size = hosting.fittingSize

            let panel = NSPanel(
                contentRect: CGRect(origin: .zero, size: size),
                styleMask: [.nonactivatingPanel, .borderless],
                backing: .buffered,
                defer: true
            )
            panel.isFloatingPanel = true
            panel.level = .statusBar
            panel.hidesOnDeactivate = false
            panel.isReleasedWhenClosed = false
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = true
            panel.becomesKeyOnlyIfNeeded = true
            panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
            panel.contentView = hosting
            panel.setFrame(Self.frame(size: size), display: true)
            self.panel?.orderOut(nil)
            self.panel = panel
            panel.orderFrontRegardless()
            NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [
                .announcement: "Voice typing is new in Obadh. \(view.usage)",
                .priority: NSAccessibilityPriorityLevel.medium.rawValue,
            ])
        }
    }

    func close() {
        MainActor.assumeIsolated {
            panel?.orderOut(nil)
            panel = nil
        }
    }

    /// Top right of the screen the pointer is on, inside the menu bar and Dock.
    @MainActor private static func frame(size: CGSize) -> CGRect {
        let pointer = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(pointer) } ?? NSScreen.main
        return frame(size: size, in: screen?.visibleFrame ?? .zero)
    }

    nonisolated static func frame(size: CGSize, in visible: CGRect) -> CGRect {
        CGRect(x: visible.maxX - size.width - 16, y: visible.maxY - size.height - 16,
               width: size.width, height: size.height)
    }
}

struct WhatsNewCardView: View {
    let version: String
    let usage: String
    var onShow: () -> Void
    var onSettings: () -> Void
    var onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "mic.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Color.obadhAccent)
                    .frame(width: 30, height: 30)
                    .background(Circle().fill(Color.obadhTeal.opacity(0.16)))
                VStack(alignment: .leading, spacing: 3) {
                    Text(version.isEmpty ? "New in Obadh: voice typing" : "New in Obadh \(version): voice typing")
                        .font(.system(size: 13, weight: .semibold))
                    Text("Speak Bangla and Obadh types it. \(usage)")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.secondary)
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close")
            }
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                Button("Settings…", action: onSettings)
                Button("See How It Works", action: onShow)
                    .buttonStyle(.borderedProminent)
                    .tint(.obadhDeep)
            }
            .controlSize(.small)
        }
        .padding(14)
        .frame(width: 340)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.obadhTeal.opacity(0.30), lineWidth: 1)
        )
    }
}
