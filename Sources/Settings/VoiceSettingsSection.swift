import Cocoa
import SwiftUI

/// The state behind the Voice Typing section: the switch, both shortcuts, what
/// they collide with, and the microphone permission.
///
/// A shortcut is only ever stored from here, and only after it has been checked
/// against the other voice shortcut and against the system's shortcuts as they are
/// at that moment. One that collides is refused with the reason shown; what was
/// set before stays set.
@MainActor
final class VoiceSettingsModel: ObservableObject {
    @Published var isEnabled: Bool
    @Published private(set) var status: VoiceShortcutStatus
    @Published private(set) var recording: VoiceShortcutRole?
    /// Why the last attempt in the recorder was refused.
    @Published private(set) var refusal: String?
    @Published private(set) var microphone: VoiceMicrophonePermissionState

    private let settings: VoiceSettings
    private let system: () -> SystemShortcuts
    private let permission: any VoiceMicrophonePermission
    private let onChange: () -> Void
    private var capture = VoiceShortcutCapture()
    private var monitor: Any?

    init(
        settings: VoiceSettings = VoiceSettings(defaults: .standard),
        system: @escaping () -> SystemShortcuts = { .current() },
        permission: any VoiceMicrophonePermission = SystemMicrophonePermission(),
        onChange: @escaping () -> Void = { VoiceTypingCoordinator.shared.refreshShortcuts(force: true) }
    ) {
        self.settings = settings
        self.system = system
        self.permission = permission
        self.onChange = onChange
        isEnabled = settings.isEnabled
        status = VoiceShortcutStatus.evaluate(settings: settings, system: system())
        microphone = permission.state
    }

    /// Re-reads everything. Called when the window comes forward, which is when a
    /// change made in System Settings would first be seen here.
    func refresh() {
        isEnabled = settings.isEnabled
        status = VoiceShortcutStatus.evaluate(settings: settings, system: system())
        microphone = permission.state
    }

    func setEnabled(_ enabled: Bool) {
        settings.isEnabled = enabled
        isEnabled = enabled
        if !enabled { stopRecording() }
        onChange()
    }

    func isCustomized(_ role: VoiceShortcutRole) -> Bool { settings.isCustomized(role) }

    // MARK: Recording

    func startRecording(_ role: VoiceShortcutRole) {
        stopRecording()
        recording = role
        refusal = nil
        capture.reset()
        // The window is key, so its events can be read without any permission.
        // Returning nil keeps the keys from also acting on the window.
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { [weak self] event in
            guard let self else { return event }
            let handled = MainActor.assumeIsolated { self.record(event) }
            return handled ? nil : event
        }
    }

    func stopRecording() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        recording = nil
        refusal = nil
    }

    private func record(_ event: NSEvent) -> Bool {
        guard recording != nil else { return false }
        let flags = event.modifierFlags.rawValue
        switch event.type {
        case .keyDown:
            guard !event.isARepeat else { return true }
            apply(capture.keyDown(keyCode: event.keyCode, flags: flags, characters: event.charactersIgnoringModifiers))
            return true
        case .flagsChanged:
            apply(capture.flagsChanged(keyCode: event.keyCode, flags: flags))
            return false
        default:
            return false
        }
    }

    /// Internal so the tests can feed outcomes without a window.
    func apply(_ outcome: VoiceShortcutCapture.Outcome) {
        guard let role = recording else { return }
        switch outcome {
        case .nothing:
            break
        case .cancel:
            stopRecording()
        case .clear:
            settings.setShortcut(nil, for: role)
            commit()
        case .candidate(let shortcut):
            let conflicts = VoiceShortcutValidator.conflicts(for: shortcut, role: role, system: system())
            if let first = conflicts.first {
                // Refused. Nothing is stored and recording goes on.
                refusal = "\(shortcut.displayString): \(first.message)"
                return
            }
            settings.setShortcut(shortcut, for: role)
            commit()
        }
    }

    func resetToDefault(_ role: VoiceShortcutRole) {
        settings.resetShortcut(for: role)
        commit()
    }

    private func commit() {
        stopRecording()
        status = VoiceShortcutStatus.evaluate(settings: settings, system: system())
        onChange()
    }

    // MARK: Microphone

    func requestMicrophone() {
        guard permission.state == .undetermined else {
            openMicrophoneSettings()
            return
        }
        permission.request { [weak self] _ in
            Task { @MainActor in self?.microphone = self?.permission.state ?? .undetermined }
        }
    }

    func openMicrophoneSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
            NSWorkspace.shared.open(url)
        }
    }
}

/// The Voice Typing section of the settings pane.
struct VoiceSettingsSection: View {
    @ObservedObject var model: VoiceSettingsModel

    var body: some View {
        Section {
            Toggle("Voice typing", isOn: Binding(get: { model.isEnabled }, set: { model.setEnabled($0) }))

            if model.isEnabled {
                shortcutRow(.hold)
                shortcutRow(.toggle)

                if let hint = usageHint {
                    Text(hint)
                        .foregroundStyle(.secondary)
                        .font(.callout)
                }

                if let refusal = model.refusal {
                    Label(refusal, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .font(.callout)
                }
                ForEach(conflictLines, id: \.self) { line in
                    Label(line, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .font(.callout)
                }

                LabeledContent("How it works") {
                    Button("Show…") { VoiceTutorialWindowController.shared.show() }
                }

                LabeledContent("Microphone") {
                    switch model.microphone {
                    case .granted:
                        Text("Allowed").foregroundStyle(.secondary)
                    case .undetermined:
                        Button("Allow…") { model.requestMicrophone() }
                    case .denied:
                        Button("Open Privacy Settings…") { model.openMicrophoneSettings() }
                    }
                }
            }
        } header: {
            Text("Voice Typing")
        } footer: {
            Text("Speak Bangla and Obadh types it, while Obadh is the selected input source. Speech is recognized on this Mac. Audio is never saved or sent.")
        }
    }

    private func shortcutRow(_ role: VoiceShortcutRole) -> some View {
        LabeledContent(role.title) {
            HStack(spacing: 8) {
                if model.recording == role {
                    Text(role == .hold ? "Press a key or shortcut" : "Press a shortcut")
                        .foregroundStyle(.secondary)
                    Button("Cancel") { model.stopRecording() }
                } else {
                    if model.isCustomized(role) {
                        Button("Reset") { model.resetToDefault(role) }
                            .buttonStyle(.link)
                    }
                    Button { model.startRecording(role) } label: {
                        ShortcutKeycaps(shortcut: model.status[role].shortcut)
                    }
                    .help("Click, then press the new shortcut. Delete removes it.")
                    .accessibilityLabel("\(role.title): \(model.status[role].shortcut?.displayString ?? "none"). Click to change.")
                }
            }
        }
    }

    /// How the shortcuts are used, in one line. With one chord for both, which is
    /// how Obadh ships, the two rows above show the same keys, and this says why.
    private var usageHint: String? {
        VoiceTutorialCopy.usage(model.status)
    }

    /// A shortcut that was fine when it was set and collides now, because
    /// something else has since taken those keys. It is kept, held back, and said
    /// here, rather than changed or dropped.
    private var conflictLines: [String] {
        VoiceShortcutRole.allCases.compactMap { role in
            let item = model.status[role]
            guard let shortcut = item.shortcut, let conflict = item.conflicts.first else { return nil }
            return "\(shortcut.displayString) is paused. \(conflict.message) Choose another, or turn that one off in System Settings."
        }
    }
}

/// A shortcut drawn as keycaps, the way System Settings shows one.
struct ShortcutKeycaps: View {
    let shortcut: VoiceShortcut?

    var body: some View {
        if let shortcut {
            HStack(spacing: 3) {
                ForEach(Array(shortcut.keycaps.enumerated()), id: \.offset) { _, cap in
                    Text(cap)
                        .font(.system(size: 12, weight: .medium))
                        .padding(.horizontal, 5)
                        .frame(minWidth: 20, minHeight: 20)
                        .background(RoundedRectangle(cornerRadius: 5).fill(.quaternary))
                }
            }
        } else {
            Text("None").foregroundStyle(.secondary)
        }
    }
}
