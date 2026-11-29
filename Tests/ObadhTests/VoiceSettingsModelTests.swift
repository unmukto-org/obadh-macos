import Cocoa
import InputMethodKit
import Testing

/// The recorder in Settings: what it stores, and what it refuses to.
@MainActor
struct VoiceSettingsModelTests {
    private final class Changes: @unchecked Sendable { var count = 0 }

    private func model(
        _ scratch: ScratchDefaults,
        system: SystemShortcuts = .parse(symbolicHotKeys: nil),
        changes: Changes = Changes()
    ) -> VoiceSettingsModel {
        VoiceSettingsModel(settings: scratch.settings, system: { system },
                           permission: FakePermission(.granted), onChange: { changes.count += 1 })
    }

    @Test func theSwitchIsStoredAndAnnounced() {
        let scratch = ScratchDefaults(), changes = Changes()
        let model = model(scratch, changes: changes)
        #expect(model.isEnabled, "on until turned off")
        model.setEnabled(false)
        #expect(!scratch.settings.isEnabled)
        #expect(changes.count == 1)
        model.setEnabled(true)
        #expect(scratch.settings.isEnabled)
        #expect(changes.count == 2)
    }

    @Test func aFreeShortcutIsStoredAndRecordingEnds() {
        let scratch = ScratchDefaults(), changes = Changes()
        let model = model(scratch, changes: changes)
        model.startRecording(.toggle)
        #expect(model.recording == .toggle)
        model.apply(.candidate(.chord(Key.d, [.control, .option], label: "D")))
        #expect(model.recording == nil)
        #expect(model.refusal == nil)
        #expect(scratch.settings.shortcut(for: .toggle) == .chord(Key.d, [.control, .option]))
        #expect(model.status.toggle.shortcut == .chord(Key.d, [.control, .option]))
        #expect(changes.count == 1)
    }

    /// The owner's rule: a shortcut that collides is never saved. The reason is
    /// shown, recording stays open for another try, and what was set stays set.
    @Test(arguments: [
        VoiceShortcut.chord(8, [.command], label: "C"),                 // ⌘C
        VoiceShortcut.chord(Key.space, [.control]),                     // previous input source
        VoiceShortcut.chord(Key.space, [.control, .option]),            // next input source
        VoiceShortcut.chord(Key.a, []),                                 // a typing key
        VoiceShortcut.chord(Key.a, [.control], label: "A"),             // text editing
        VoiceShortcut.modifier(.rightOption),                           // a toggle needs a key
    ])
    func aCollidingShortcutIsRefusedAndNothingIsStored(candidate: VoiceShortcut) {
        let scratch = ScratchDefaults(), changes = Changes()
        let model = model(scratch, changes: changes)
        model.startRecording(.toggle)
        model.apply(.candidate(candidate))
        #expect(model.recording == .toggle, "still recording")
        #expect(model.refusal?.hasPrefix(candidate.displayString) == true)
        #expect(!scratch.settings.isCustomized(.toggle))
        #expect(scratch.settings.shortcut(for: .toggle) == VoiceSettings.defaultToggleShortcut)
        #expect(changes.count == 0)
        // A good one after a refused one goes in.
        model.apply(.candidate(.chord(Key.d, [.control, .option])))
        #expect(model.recording == nil && model.refusal == nil)
        #expect(scratch.settings.shortcut(for: .toggle) == .chord(Key.d, [.control, .option]))
    }

    /// The same chord for both is the default arrangement, and can be recorded.
    @Test func theSameChordCanBeRecordedForBoth() {
        let scratch = ScratchDefaults()
        scratch.settings.setShortcut(.chord(Key.d, [.control, .option]), for: .hold)
        let model = model(scratch)
        #expect(model.status.combined == nil)
        model.startRecording(.toggle)
        model.apply(.candidate(.chord(Key.d, [.control, .option])))
        #expect(model.refusal == nil && model.recording == nil)
        #expect(scratch.settings.shortcut(for: .toggle) == .chord(Key.d, [.control, .option]))
        #expect(model.status.combined == .chord(Key.d, [.control, .option]))
    }

    /// A lone modifier key is still there for whoever wants one to hold.
    @Test func aLoneModifierKeyCanStillBeRecordedForHold() {
        let scratch = ScratchDefaults()
        let model = model(scratch)
        #expect(model.status.combined == VoiceSettings.defaultToggleShortcut)
        model.startRecording(.hold)
        model.apply(.candidate(.modifier(.rightOption)))
        #expect(model.refusal == nil)
        #expect(scratch.settings.shortcut(for: .hold) == .modifier(.rightOption))
        #expect(model.status.combined == nil)
    }

    @Test func aUsersOwnAppShortcutIsRefused() {
        let scratch = ScratchDefaults()
        let system = SystemShortcuts.parse(symbolicHotKeys: nil, keyEquivalents: [("Notes", ["Strikethrough": "^~d"])])
        let model = model(scratch, system: system)
        model.startRecording(.toggle)
        model.apply(.candidate(.chord(Key.d, [.control, .option], label: "D")))
        #expect(model.refusal == "⌃⌥D: That is your shortcut for Strikethrough in Notes.")
        #expect(!scratch.settings.isCustomized(.toggle))
    }

    @Test func escapeKeepsWhatWasSetAndDeleteClearsIt() {
        let scratch = ScratchDefaults()
        let model = model(scratch)
        model.startRecording(.hold)
        model.apply(.cancel)
        #expect(model.recording == nil)
        #expect(scratch.settings.shortcut(for: .hold) == VoiceSettings.defaultHoldShortcut)

        model.startRecording(.hold)
        model.apply(.clear)
        #expect(scratch.settings.shortcut(for: .hold) == nil)
        #expect(model.status.hold.shortcut == nil)

        model.resetToDefault(.hold)
        #expect(scratch.settings.shortcut(for: .hold) == VoiceSettings.defaultHoldShortcut)
        #expect(!model.isCustomized(.hold))
    }

    @Test func outcomesOutsideARecordingAreIgnored() {
        let scratch = ScratchDefaults()
        let model = model(scratch)
        model.apply(.candidate(.chord(Key.d, [.control, .option])))
        model.apply(.clear)
        #expect(!scratch.settings.isCustomized(.toggle))
        #expect(!scratch.settings.isCustomized(.hold))
    }

    /// A shortcut set earlier that macOS has since taken shows as a conflict when
    /// the window next comes forward, and is still what is stored.
    @Test func aLaterSystemChangeShowsAsAConflictOnRefresh() {
        let scratch = ScratchDefaults()
        final class System: @unchecked Sendable { var value = SystemShortcuts.parse(symbolicHotKeys: nil) }
        let system = System()
        let model = VoiceSettingsModel(settings: scratch.settings, system: { system.value },
                                       permission: FakePermission(.granted), onChange: {})
        #expect(!model.status.hasConflict)
        system.value = SystemShortcuts.parse(symbolicHotKeys: [
            "61": ["enabled": true, "value": ["parameters": [118, 9, 786_432], "type": "standard"]],
        ])
        model.refresh()
        #expect(model.status.toggle.conflicts == [.systemShortcut("Select next source in Input menu")])
        #expect(model.status.toggle.shortcut == VoiceSettings.defaultToggleShortcut)
        #expect(!scratch.settings.isCustomized(.toggle))
    }
}

/// Voice typing through the real input controller, with the coordinator's
/// surroundings faked. Each test runs start to finish without suspending, because
/// the coordinator the controller reaches is shared with every other suite.
@MainActor
@Suite(.serialized)
struct VoiceControllerIntegrationTests {
    private final class BundleToken {}

    private func withCoordinator(_ harness: VoiceHarness, _ body: () -> Void) {
        let previous = VoiceTypingCoordinator.shared
        VoiceTypingCoordinator.shared = harness.coordinator
        defer { VoiceTypingCoordinator.shared = previous }
        body()
    }

    private func makeController() -> ObadhInputController {
        _ = ObadhBridgeClient.shared.configureModels(in: Bundle(for: BundleToken.self))
        return ObadhInputController(server: nil, delegate: nil, client: nil)
    }

    /// With voice typing off the input method asks for key downs only, exactly as
    /// before the feature existed.
    @Test func modifierEventsAreRequestedOnlyWhileVoiceTypingCanUseThem() {
        let keyDown = Int(NSEvent.EventTypeMask.keyDown.rawValue)
        let both = Int(NSEvent.EventTypeMask.keyDown.rawValue | NSEvent.EventTypeMask.flagsChanged.rawValue)
        let controller = makeController()
        withCoordinator(VoiceHarness(enabled: false)) {
            #expect(controller.recognizedEvents(nil) == keyDown)
        }
        withCoordinator(VoiceHarness(enabled: true)) {
            #expect(controller.recognizedEvents(nil) == both)
        }
    }

    @Test func aModifierChangeIsNeverSwallowed() {
        let harness = VoiceHarness()
        let controller = makeController()
        withCoordinator(harness) {
            #expect(!controller.handle(modifierEvent(keyCode: Key.rightOption, flags: Flag.rightOption), client: harness.client))
            #expect(!controller.handle(modifierEvent(keyCode: Key.rightOption, flags: 0), client: harness.client))
        }
        // And with voice typing off it is not even looked at.
        let off = VoiceHarness(enabled: false)
        withCoordinator(off) {
            #expect(!controller.handle(modifierEvent(keyCode: Key.rightOption, flags: Flag.rightOption), client: off.client))
        }
    }

    /// The word being typed is committed before the dictation starts, and the
    /// shortcut itself types nothing.
    @Test func theShortcutCommitsTheWordBeingTypedAndStartsListening() {
        let harness = VoiceHarness()
        let controller = makeController()
        withCoordinator(harness) {
            for character in "ami" {
                #expect(controller.handle(keyEvent(String(character), keyCode: 0), client: harness.client))
            }
            #expect(harness.client.marked == "আমি")
            let toggle = keyEvent("v", keyCode: Key.v, flags: Flag.leftControl | Flag.leftOption)
            #expect(controller.handle(toggle, client: harness.client))
            #expect(harness.client.committed == "আমি")
            #expect(harness.client.marked == "")
            #expect(harness.coordinator.isDictating)

            // Typing a letter ends the dictation and the letter is typed as usual.
            harness.coordinator.received(
                VoiceTranscript(text: "ভাত", stableLength: 0, isFinal: false), for: harness.recognizer.dictationID!)
            #expect(harness.client.text == "আমি ভাত")
            #expect(controller.handle(keyEvent("k", keyCode: 40), client: harness.client))
            #expect(!harness.coordinator.isDictating)
            // The dictated word is committed, and the typed one is spaced from it.
            #expect(harness.client.committed == "আমি ভাত ")
            #expect(harness.client.marked == "ক")
        }
    }

    @Test func deactivatingTheFieldEndsItsDictation() {
        let harness = VoiceHarness()
        let controller = makeController()
        withCoordinator(harness) {
            let toggle = keyEvent("v", keyCode: Key.v, flags: Flag.control | Flag.option)
            #expect(controller.handle(toggle, client: harness.client))
            harness.coordinator.received(
                VoiceTranscript(text: "আমি", stableLength: 0, isFinal: false), for: harness.recognizer.dictationID!)
            controller.deactivateServer(harness.client)
            #expect(!harness.coordinator.isDictating)
            #expect(harness.client.committed == "আমি")
            #expect(!harness.capture.isRunning)
        }
    }

    /// With voice typing off, the shortcut keys are ordinary keys.
    @Test func withVoiceTypingOffTheShortcutIsAnOrdinaryKey() {
        let harness = VoiceHarness(enabled: false)
        let controller = makeController()
        withCoordinator(harness) {
            let toggle = keyEvent("v", keyCode: Key.v, flags: Flag.control | Flag.option)
            // A Control combination: flushed and passed to the host, as ever.
            #expect(!controller.handle(toggle, client: harness.client))
            #expect(harness.captures.isEmpty)
        }
    }

    @Test func theInputMenuOffersVoiceTypingOnlyWhileItIsOn() {
        let controller = makeController()
        withCoordinator(VoiceHarness(enabled: false)) {
            #expect(controller.menu().items.map(\.title) == ["Settings…"])
        }
        let harness = VoiceHarness()
        withCoordinator(harness) {
            #expect(controller.menu().items.map(\.title) == ["Settings…", "Start Voice Typing"])
            harness.pressToggle()
            #expect(controller.menu().items.map(\.title) == ["Settings…", "Stop Voice Typing"])
        }
        let conflicted = VoiceHarness()
        conflicted.scratch.settings.setShortcut(.chord(Key.space, [.control, .option]), for: .toggle)
        conflicted.coordinator.refreshShortcuts()
        withCoordinator(conflicted) {
            #expect(controller.menu().items.map(\.title)
                    == ["Settings…", "Start Voice Typing", "Voice Shortcut Conflict…"])
        }
    }
}
