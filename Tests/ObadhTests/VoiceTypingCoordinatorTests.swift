import Cocoa
import InputMethodKit
import Testing

/// A coordinator with everything around it faked: no microphone, no model, no
/// window, no timers. The clock and the modifier state are whatever the test says.
final class VoiceHarness: @unchecked Sendable {
    let scratch = ScratchDefaults()
    let client: VoiceFakeClient
    let host = FakeHost()
    let indicator = FakeIndicator()
    let permission: FakePermission
    private(set) var captures: [FakeCapture] = []
    private(set) var recognizers: [FakeRecognizer] = []
    var clock: TimeInterval = 100
    var flags: UInt = 0
    /// The system answers "no modifiers" whatever is down, as it does for an
    /// input method on a real Mac; only the key events carry them.
    var systemReportsNoModifiers = false
    var mouseDown = false
    var secure = false
    var modelPresent = true
    var system = SystemShortcuts.parse(symbolicHotKeys: nil)
    var captureError: Error?
    private(set) var coordinator: VoiceTypingCoordinator!

    /// `hold` is Right Option unless a test says otherwise, so the tests of a held
    /// modifier key and of the toggle each see one thing. Nil leaves both shortcuts
    /// as a new install has them: one chord for both. `enabled` nil stores nothing.
    init(text: String = "", enabled: Bool? = true, permission: VoiceMicrophonePermissionState = .granted,
         hold: VoiceShortcut? = .modifier(.rightOption)) {
        client = VoiceFakeClient(text: text)
        self.permission = FakePermission(permission)
        if let enabled { scratch.settings.isEnabled = enabled }
        if let hold { scratch.settings.setShortcut(hold, for: .hold) }
        let harness = self
        let unused = URL(fileURLWithPath: "/unused")
        coordinator = VoiceTypingCoordinator(environment: .init(
            settings: { harness.scratch.settings },
            systemShortcuts: { harness.system },
            permission: self.permission,
            makeCapture: {
                let capture = FakeCapture()
                capture.startError = harness.captureError
                harness.captures.append(capture)
                return capture
            },
            makeRecognizer: {
                let recognizer = FakeRecognizer()
                harness.recognizers.append(recognizer)
                return recognizer
            },
            modelConfiguration: {
                harness.modelPresent ? .init(paths: .init(encoder: unused, decoder: unused, joiner: unused,
                                                         tokens: unused, modelType: "fake")) : nil
            },
            isSecureInput: { harness.secure },
            modifierFlags: { harness.systemReportsNoModifiers ? 0 : harness.flags },
            isMouseDown: { harness.mouseDown },
            now: { harness.clock },
            indicator: indicator,
            usesTimers: false
        ))
    }

    var capture: FakeCapture { captures.last! }
    var recognizer: FakeRecognizer { recognizers.last! }

    @discardableResult
    func key(_ characters: String, _ keyCode: UInt16, flags: UInt = 0, isRepeat: Bool = false) -> VoiceTypingCoordinator.HandleResult {
        coordinator.handle(keyEvent(characters, keyCode: keyCode, flags: flags, isRepeat: isRepeat), client: client, host: host)
    }

    /// A press of the toggle, a moment after whatever came before: two presses at
    /// the same instant are a bouncing key, which is swallowed.
    @discardableResult
    func pressToggle() -> VoiceTypingCoordinator.HandleResult {
        clock += 0.2
        return key("v", Key.v, flags: Flag.leftControl | Flag.leftOption)
    }

    /// A modifier key goes down or up; the system-wide state follows.
    @discardableResult
    func modifier(_ keyCode: UInt16, _ flags: UInt) -> VoiceTypingCoordinator.HandleResult {
        self.flags = flags
        return coordinator.handle(modifierEvent(keyCode: keyCode, flags: flags), client: client, host: host)
    }

    func advance(_ seconds: TimeInterval) {
        clock += seconds
        coordinator.tickMachine()
        coordinator.checkDictation()
    }

    /// Right Option down and held past the delay.
    func holdRightOption() {
        modifier(Key.rightOption, Flag.rightOption)
        advance(VoiceShortcutMachine.defaultHoldDelay + 0.01)
    }

    func releaseRightOption() {
        modifier(Key.rightOption, 0)
    }

    /// Audio starts arriving, and the hop to the main queue lands.
    @MainActor func startAudio() async {
        capture.deliver()
        await drainMainQueue()
    }

    @MainActor func say(_ text: String, stable: String = "") async {
        recognizer.say(text, stable: stable)
        await drainMainQueue()
    }
}

@MainActor
struct VoiceTypingCoordinatorTests {
    // MARK: The switch

    @Test func offUntilTurnedOn() {
        let harness = VoiceHarness(enabled: false)
        #expect(!harness.coordinator.wantsModifierEvents)
        #expect(harness.pressToggle() == .notHandled)
        #expect(harness.modifier(Key.rightOption, Flag.rightOption) == .notHandled)
        harness.advance(1)
        #expect(harness.captures.isEmpty)
        #expect(harness.indicator.states.isEmpty)
    }

    @Test func turningItOnAndOffIsPickedUpOnTheNextRefresh() {
        let harness = VoiceHarness(enabled: false)
        harness.scratch.settings.isEnabled = true
        harness.coordinator.refreshShortcuts()
        #expect(harness.coordinator.wantsModifierEvents)
        #expect(harness.pressToggle() == .consumed)
        #expect(harness.coordinator.isDictating)

        // Turned off mid-dictation: it ends.
        harness.scratch.settings.isEnabled = false
        harness.coordinator.refreshShortcuts()
        #expect(!harness.coordinator.isDictating)
        #expect(!harness.capture.isRunning)
        #expect(harness.pressToggle() == .notHandled)
    }

    /// Modifier events are only asked for when a hold shortcut can use them.
    @Test func asksForModifierEventsOnlyWhenAHoldCanUseThem() {
        let harness = VoiceHarness()
        #expect(harness.coordinator.wantsModifierEvents)
        harness.scratch.settings.setShortcut(nil, for: .hold)
        harness.coordinator.refreshShortcuts()
        #expect(!harness.coordinator.wantsModifierEvents)
        // Still wanted during a dictation, whatever started it.
        harness.pressToggle()
        #expect(harness.coordinator.wantsModifierEvents)
    }

    // MARK: Toggle

    @Test func theToggleStartsAndStopsADictation() async {
        let harness = VoiceHarness()
        #expect(harness.pressToggle() == .consumed)
        #expect(harness.coordinator.mode == .toggle)
        #expect(harness.capture.isRunning)
        #expect(harness.recognizer.loaded)
        #expect(harness.recognizer.dictationID != nil)
        // Not "Listening" until audio is actually arriving.
        #expect(harness.indicator.current == .starting)
        await harness.startAudio()
        #expect(harness.indicator.current == .listening)
        #expect(harness.recognizer.samples == 800)

        // Settled words are inserted; the word still forming is marked.
        await harness.say("আমি", stable: "")
        #expect(harness.client.committed == "")
        #expect(harness.client.marked == "আমি")
        await harness.say("আমি ভাত", stable: "আমি")
        #expect(harness.client.committed == "আমি")
        #expect(harness.client.marked == " ভাত")
        // A revision of the forming word rewrites only the marked text.
        await harness.say("আমি ভাল", stable: "আমি")
        #expect(harness.client.committed == "আমি")
        #expect(harness.client.marked == " ভাল")

        // Pressed again: the microphone runs on for the post-roll, then the final
        // text is committed.
        harness.recognizer.finalText = "আমি ভাত খাই"
        #expect(harness.pressToggle() == .consumed)
        #expect(harness.indicator.current == .finishing)
        #expect(harness.capture.isRunning)
        #expect(harness.recognizer.finishes == [true])
        harness.coordinator.completePostRoll()
        #expect(!harness.capture.isRunning)
        await drainMainQueue()

        #expect(harness.client.committed == "আমি ভাত খাই")
        #expect(harness.client.marked == "")
        #expect(!harness.coordinator.isDictating)
        #expect(harness.indicator.current == nil)
        // The model is released and its audio zeroed as soon as the text is final.
        #expect(harness.recognizer.unloaded)
    }

    @Test func aHeldDownToggleKeyDoesNotStopWhatItStarted() {
        let harness = VoiceHarness()
        harness.pressToggle()
        #expect(harness.key("v", Key.v, flags: Flag.control | Flag.option, isRepeat: true) == .consumed)
        #expect(harness.coordinator.isDictating)
        #expect(harness.recognizer.finishes.isEmpty)
    }

    @Test func whatWasBeingTypedIsCommittedFirst() async {
        let harness = VoiceHarness()
        harness.host.pendingText = "আমি "
        harness.pressToggle()
        #expect(harness.host.commits == 1)
        await harness.say("ভাত", stable: "ভাত")
        // The typed word ended in a space, so the dictation adds none.
        #expect(harness.client.committed == "আমি ভাত")
    }

    // MARK: Spacing

    @Test func dictatedTextGetsASpaceOnlyAfterAWord() async {
        let afterWord = VoiceHarness(text: "আগে")
        afterWord.pressToggle()
        await afterWord.say("আমি", stable: "আমি")
        #expect(afterWord.client.committed == "আগে আমি")

        let afterSpace = VoiceHarness(text: "আগে ")
        afterSpace.pressToggle()
        await afterSpace.say("আমি", stable: "আমি")
        #expect(afterSpace.client.committed == "আগে আমি")

        let empty = VoiceHarness()
        empty.pressToggle()
        await empty.say("আমি", stable: "আমি")
        #expect(empty.client.committed == "আমি")

        // A host that will not say what is before the caret gets no guessed space.
        let silent = VoiceHarness(text: "আগে")
        silent.client.reportsContext = false
        silent.pressToggle()
        await silent.say("আমি", stable: "আমি")
        #expect(silent.client.committed == "আগেআমি")
    }

    /// Dictated text ends without a space. The first word typed straight after it
    /// gets one, if the host confirms the caret is still there.
    @Test func theFirstWordTypedAfterADictationIsSpacedFromIt() async {
        let harness = VoiceHarness()
        harness.pressToggle()
        await harness.say("আমি ভাত", stable: "আমি ভাত")
        #expect(harness.key("k", 40) == .notHandled)
        #expect(harness.client.committed == "আমি ভাত")
        #expect(harness.coordinator.needsSpaceBeforeTypedWord("k", client: harness.client))
        // Asked once per key.
        #expect(!harness.coordinator.needsSpaceBeforeTypedWord("k", client: harness.client))
    }

    @Test func noSpaceIsAddedBeforeAMarkOrAfterAnotherKeyOrElsewhere() async {
        // A mark attaches to the dictated word.
        let mark = VoiceHarness()
        mark.pressToggle()
        await mark.say("আমি", stable: "আমি")
        mark.key("x", 7)
        #expect(!mark.coordinator.needsSpaceBeforeTypedWord(".", client: mark.client))

        // Only the very next key counts.
        let later = VoiceHarness()
        later.pressToggle()
        await later.say("আমি", stable: "আমি")
        later.key("x", 7)
        later.key("y", 16)
        #expect(!later.coordinator.needsSpaceBeforeTypedWord("y", client: later.client))

        // The caret moved (the text before it is no longer the dictation).
        let moved = VoiceHarness()
        moved.pressToggle()
        await moved.say("আমি", stable: "আমি")
        moved.key("x", 7)
        moved.client.insertText(" অন্য", replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(!moved.coordinator.needsSpaceBeforeTypedWord("x", client: moved.client))

        // The host cannot say.
        let silent = VoiceHarness()
        silent.pressToggle()
        await silent.say("আমি", stable: "আমি")
        silent.key("x", 7)
        silent.client.reportsContext = false
        #expect(!silent.coordinator.needsSpaceBeforeTypedWord("x", client: silent.client))
    }

    // MARK: Keys during a hands-free dictation

    @Test func typingEndsTheDictationKeepingWhatWasHeard() async {
        let harness = VoiceHarness()
        harness.pressToggle()
        await harness.say("আমি ভাত", stable: "আমি")
        // Not consumed: the key goes on to be typed as usual.
        #expect(harness.key("k", 40) == .notHandled)
        #expect(harness.client.committed == "আমি ভাত")
        #expect(harness.client.marked == "")
        #expect(!harness.coordinator.isDictating)
        #expect(!harness.capture.isRunning)
        #expect(harness.recognizer.cancelled && harness.recognizer.unloaded)
        #expect(harness.indicator.current == nil)
    }

    @Test func aCommandShortcutEndsTheDictationAndPassesThrough() async {
        let harness = VoiceHarness()
        harness.pressToggle()
        await harness.say("আমি", stable: "")
        #expect(harness.key("s", 1, flags: Flag.command) == .notHandled)
        #expect(harness.client.committed == "আমি")
        #expect(!harness.coordinator.isDictating)
    }

    @Test func escapeDropsTheFormingWordAndKeepsTheRest() async {
        let harness = VoiceHarness()
        harness.pressToggle()
        await harness.say("আমি ভাত", stable: "আমি")
        #expect(harness.key("\u{1B}", Key.escape) == .consumed)
        #expect(harness.client.committed == "আমি")
        #expect(harness.client.marked == "")
        #expect(!harness.coordinator.isDictating)
        #expect(!harness.capture.isRunning)
    }

    @Test func returnFinishesLikeTheShortcut() async {
        let harness = VoiceHarness()
        harness.pressToggle()
        await harness.say("আমি", stable: "")
        harness.recognizer.finalText = "আমি ভাত"
        #expect(harness.key("\r", Key.returnKey) == .consumed)
        #expect(harness.recognizer.finishes == [true])
        harness.coordinator.completePostRoll()
        await drainMainQueue()
        // No newline went in: Return was the dictation's.
        #expect(harness.client.committed == "আমি ভাত")
    }

    @Test func punctuationKeysPlaceMarksAsOnIOS() async {
        let harness = VoiceHarness()
        harness.pressToggle()
        await harness.say("আমি ভাত খাই", stable: "আমি ভাত খাই")
        #expect(harness.client.committed == "আমি ভাত খাই")

        // The full stop gives the daari. Until the recognizer pins it after the
        // words spoken before it, it is pending and so still marked.
        #expect(harness.key(".", 47) == .consumed)
        #expect(harness.recognizer.anchors == [1])
        #expect(harness.client.committed == "আমি ভাত খাই")
        #expect(harness.client.marked == "।")
        harness.recognizer.onMarkAnchored?(harness.recognizer.dictationID!, 1, 3)
        await drainMainQueue()
        #expect(harness.client.committed == "আমি ভাত খাই।")
        #expect(harness.client.marked == "")

        // Speech goes on after the mark, with the right spacing.
        await harness.say("আমি ভাত খাই তুমি", stable: "আমি ভাত খাই")
        #expect(harness.client.text == "আমি ভাত খাই। তুমি")

        #expect(harness.key("?", 44, flags: Flag.shift) == .consumed)
        #expect(harness.client.text == "আমি ভাত খাই। তুমি?")
        #expect(harness.coordinator.isDictating)
    }

    @Test func backspaceTakesBackTheLastMark() async {
        let harness = VoiceHarness()
        harness.pressToggle()
        await harness.say("আমি", stable: "আমি")
        harness.key(",", 43)
        #expect(harness.client.text == "আমি,")
        #expect(harness.key("\u{7F}", Key.delete) == .consumed)
        #expect(harness.client.text == "আমি")
        #expect(harness.coordinator.isDictating)
        // With no mark left to take back, backspace is typing: the dictation ends
        // and the key goes to the host.
        #expect(harness.key("\u{7F}", Key.delete) == .notHandled)
        #expect(!harness.coordinator.isDictating)
    }

    @Test func aQuotationMarkOpensThenCloses() async {
        let harness = VoiceHarness()
        harness.pressToggle()
        harness.key("\"", 39, flags: Flag.shift)
        await harness.say("চলো", stable: "")
        harness.key("\"", 39, flags: Flag.shift)
        #expect(harness.client.text.contains("“"))
        #expect(harness.client.text.contains("”"))
    }

    // MARK: Hold

    @Test func holdingTheKeyDictatesUntilItIsReleased() async {
        let harness = VoiceHarness()
        #expect(harness.modifier(Key.rightOption, Flag.rightOption) == .passThrough)
        // Nothing yet: the key has not been down long enough to mean it.
        #expect(harness.captures.isEmpty)
        harness.advance(VoiceShortcutMachine.defaultHoldDelay + 0.01)
        #expect(harness.coordinator.mode == .hold)
        #expect(harness.capture.isRunning)
        await harness.startAudio()
        await harness.say("আমি", stable: "")

        harness.recognizer.finalText = "আমি ভাত"
        #expect(harness.modifier(Key.rightOption, 0) == .passThrough)
        #expect(harness.recognizer.finishes == [true])
        harness.coordinator.completePostRoll()
        await drainMainQueue()
        #expect(harness.client.committed == "আমি ভাত")
        #expect(!harness.coordinator.isDictating)
    }

    @Test func aTapOfTheHoldKeyNeverOpensTheMicrophone() {
        let harness = VoiceHarness()
        harness.modifier(Key.rightOption, Flag.rightOption)
        harness.clock += 0.05
        harness.modifier(Key.rightOption, 0)
        harness.advance(1)
        #expect(harness.captures.isEmpty)
        #expect(harness.indicator.states.isEmpty)
    }

    /// Option on the way to ⌥←: the arrow lands before the hold begins.
    @Test func anOptionCombinationNeverStartsADictation() {
        let harness = VoiceHarness()
        harness.modifier(Key.rightOption, Flag.rightOption)
        harness.clock += 0.06
        #expect(harness.key("\u{F702}", Key.left, flags: Flag.rightOption) == .notHandled)
        harness.advance(2)
        #expect(harness.captures.isEmpty)
        harness.modifier(Key.rightOption, 0)
        #expect(harness.captures.isEmpty)
    }

    /// A key during the hold: the dictation ends at once with what it has, and the
    /// key is not swallowed.
    @Test func aKeyDuringTheHoldEndsItCleanly() async {
        let harness = VoiceHarness()
        harness.holdRightOption()
        await harness.startAudio()
        await harness.say("আমি ভাত", stable: "আমি")
        #expect(harness.key("\u{7F}", Key.delete, flags: Flag.rightOption) == .notHandled)
        #expect(harness.client.committed == "আমি ভাত")
        #expect(harness.client.marked == "")
        #expect(!harness.coordinator.isDictating)
        #expect(!harness.capture.isRunning)
        // Letting go of Option afterwards does nothing more.
        harness.releaseRightOption()
        harness.advance(1)
        #expect(harness.captures.count == 1)
    }

    /// With nothing said, an interrupted hold leaves no trace in the text.
    @Test func anInterruptedHoldWithNothingHeardWritesNothing() async {
        let harness = VoiceHarness(text: "আগে")
        harness.holdRightOption()
        await harness.startAudio()
        harness.key("\u{F702}", Key.left, flags: Flag.rightOption)
        #expect(harness.client.text == "আগে")
        #expect(harness.client.calls.isEmpty)
    }

    /// The release went to another app. The clock sees the key is up.
    @Test func aLostReleaseStillEndsTheHold() async {
        let harness = VoiceHarness()
        harness.holdRightOption()
        harness.flags = 0
        harness.advance(0.1)
        #expect(harness.recognizer.finishes == [true])
    }

    @Test func aMouseButtonDownCancelsAPendingHold() {
        let harness = VoiceHarness()
        harness.mouseDown = true
        harness.holdRightOption()
        #expect(harness.captures.isEmpty)
    }

    /// The toggle is a separate dictation: holding the hold key during it changes
    /// nothing, and releasing it does not stop it.
    @Test func theHoldKeyDoesNothingDuringAHandsFreeDictation() {
        let harness = VoiceHarness()
        harness.pressToggle()
        harness.holdRightOption()
        harness.releaseRightOption()
        #expect(harness.coordinator.mode == .toggle)
        #expect(harness.captures.count == 1)
        #expect(harness.recognizer.finishes.isEmpty)
    }

    // MARK: One chord for both (a new install)

    private let chord = Flag.leftControl | Flag.leftOption

    /// ⌃⌥V down with both modifiers, as the events arrive.
    private func pressChord(_ harness: VoiceHarness) {
        harness.clock += 0.2
        harness.modifier(Key.leftControl, Flag.leftControl)
        harness.modifier(Key.leftOption, chord)
        #expect(harness.key("v", Key.v, flags: chord) == .consumed)
    }

    @Test func aNewInstallIsOnWithOneChord() {
        let harness = VoiceHarness(enabled: nil, hold: nil)
        #expect(harness.coordinator.isAvailable)
        #expect(harness.coordinator.wantsModifierEvents)
        #expect(harness.coordinator.shortcutStatus.combined == VoiceSettings.defaultToggleShortcut)
        #expect(!harness.coordinator.shortcutStatus.hasConflict)
    }

    /// The microphone opens and the indicator shows at the key down, whichever
    /// way the press turns out.
    @Test func thePressStartsListeningAtOnce() async {
        let harness = VoiceHarness(enabled: nil, hold: nil)
        pressChord(harness)
        #expect(harness.coordinator.isDictating)
        #expect(harness.capture.isRunning)
        #expect(harness.indicator.current == .starting)
        #expect(harness.client.calls.isEmpty, "the V is not typed")
    }

    @Test func aTapListensUntilTheNextTap() async {
        let harness = VoiceHarness(enabled: nil, hold: nil)
        pressChord(harness)
        harness.clock += 0.12
        harness.modifier(Key.leftOption, Flag.leftControl)
        harness.modifier(Key.leftControl, 0)
        harness.advance(1)
        #expect(harness.coordinator.mode == .toggle)
        #expect(harness.coordinator.isDictating, "letting go after a tap ends nothing")
        await harness.startAudio()
        await harness.say("আমি ভাত", stable: "আমি")
        // Hands-free, so a punctuation key places a mark.
        #expect(harness.key(".", 47) == .consumed)

        harness.recognizer.finalText = "আমি ভাত"
        pressChord(harness)
        #expect(harness.recognizer.finishes == [true])
        harness.coordinator.completePostRoll()
        await drainMainQueue()
        #expect(!harness.coordinator.isDictating)
        #expect(harness.client.committed.hasPrefix("আমি ভাত"))
        #expect(harness.captures.count == 1)
        // The stopping press held on is not a new hold.
        harness.advance(1)
        harness.modifier(Key.leftOption, Flag.leftControl)
        #expect(harness.captures.count == 1)
    }

    @Test(arguments: [Key.leftControl, Key.leftOption])
    func aHoldListensUntilEitherModifierIsLetGo(released: UInt16) async {
        let harness = VoiceHarness(enabled: nil, hold: nil)
        pressChord(harness)
        await harness.startAudio()
        harness.advance(VoiceShortcutMachine.defaultTapWindow + 0.01)
        #expect(harness.coordinator.mode == .hold)
        #expect(harness.captures.count == 1, "the same dictation, not a second one")
        await harness.say("আমি", stable: "")
        // V repeats while held: swallowed, and the dictation goes on.
        #expect(harness.key("v", Key.v, flags: chord, isRepeat: true) == .consumed)
        #expect(harness.key("v", Key.v, flags: chord, isRepeat: true) == .consumed)
        #expect(harness.coordinator.isDictating)
        // Held, so silence does not end it.
        harness.advance(VoiceSessionTiming.silenceEndsDictation + 1)
        #expect(harness.coordinator.isDictating)
        #expect(harness.client.text == "আমি")

        harness.recognizer.finalText = "আমি ভাত"
        harness.modifier(released, released == Key.leftControl ? Flag.leftOption : Flag.leftControl)
        #expect(harness.recognizer.finishes == [true], "the post-roll, as any hold ends")
        harness.coordinator.completePostRoll()
        await drainMainQueue()
        #expect(harness.client.committed == "আমি ভাত")
        #expect(!harness.coordinator.isDictating)
        harness.modifier(Key.leftControl, 0)
        harness.advance(1)
        #expect(harness.captures.count == 1)
    }

    /// The release that never arrives (focus moved): the poll ends the hold.
    @Test func aHeldChordsLostReleaseStillEndsIt() async {
        let harness = VoiceHarness(enabled: nil, hold: nil)
        pressChord(harness)
        harness.advance(VoiceShortcutMachine.defaultTapWindow + 0.01)
        #expect(harness.coordinator.mode == .hold)
        harness.flags = 0
        harness.advance(0.1)
        #expect(harness.recognizer.finishes == [true])
    }

    /// On a real Mac the input method is told of no modifiers when it asks: the
    /// hold is decided from the key events it was given.
    @Test func aHoldWorksWhenTheSystemReportsNoModifiers() async {
        let harness = VoiceHarness(enabled: nil, hold: nil)
        harness.systemReportsNoModifiers = true
        pressChord(harness)
        await harness.startAudio()
        harness.advance(VoiceShortcutMachine.defaultTapWindow + 0.01)
        #expect(harness.coordinator.mode == .hold)
        harness.advance(1)
        #expect(harness.coordinator.isDictating, "still held: no release event came")
        harness.modifier(Key.leftOption, Flag.leftControl)
        #expect(harness.recognizer.finishes == [true])
    }

    @Test func aTapIsStillATapWhenTheSystemReportsNoModifiers() async {
        let harness = VoiceHarness(enabled: nil, hold: nil)
        harness.systemReportsNoModifiers = true
        pressChord(harness)
        harness.modifier(Key.leftOption, Flag.leftControl)
        harness.modifier(Key.leftControl, 0)
        harness.advance(VoiceShortcutMachine.defaultTapWindow + 0.5)
        #expect(harness.coordinator.isDictating)
        #expect(harness.coordinator.mode != .hold)
        #expect(harness.recognizer.finishes.isEmpty)
    }

    @Test func aHeldModifierKeyWorksWhenTheSystemReportsNoModifiers() async {
        let harness = VoiceHarness()
        harness.systemReportsNoModifiers = true
        harness.holdRightOption()
        #expect(harness.coordinator.mode == .hold)
        harness.releaseRightOption()
        #expect(harness.recognizer.finishes == [true])
    }

    /// A key while the chord is held ends the dictation and is not swallowed.
    @Test func aKeyDuringAHeldChordEndsIt() async {
        let harness = VoiceHarness(enabled: nil, hold: nil)
        pressChord(harness)
        harness.advance(VoiceShortcutMachine.defaultTapWindow + 0.01)
        await harness.startAudio()
        await harness.say("আমি", stable: "")
        #expect(harness.key("a", Key.a, flags: chord) == .notHandled)
        #expect(!harness.coordinator.isDictating)
        #expect(harness.client.committed == "আমি")
    }

    /// Nothing asks for the microphone, opens it or shows anything until the
    /// shortcut is actually pressed: not turning the feature on, not a field
    /// becoming active, not the modifiers going down on their own.
    @Test func nothingTouchesTheMicrophoneUntilTheShortcutIsPressed() {
        let harness = VoiceHarness(enabled: nil, permission: .undetermined, hold: nil)
        harness.coordinator.refreshShortcuts(force: true)
        harness.modifier(Key.leftControl, Flag.leftControl)
        harness.modifier(Key.leftOption, chord)
        harness.advance(2)
        harness.modifier(Key.leftOption, Flag.leftControl)
        harness.modifier(Key.leftControl, 0)
        #expect(harness.key("a", Key.a) == .notHandled)
        #expect(harness.key("c", 8, flags: Flag.command) == .notHandled)
        harness.advance(2)
        #expect(harness.permission.requests == 0)
        #expect(harness.captures.isEmpty)
        #expect(harness.recognizers.isEmpty)
        #expect(harness.indicator.states.isEmpty)

        // The first press asks, and does not listen behind the prompt.
        pressChord(harness)
        #expect(harness.permission.requests == 1)
        #expect(harness.captures.isEmpty)
        #expect(harness.indicator.current == .notice(.requestingMicrophone))
        // Held on through the prompt: still nothing.
        harness.advance(1)
        #expect(harness.captures.isEmpty)
        #expect(!harness.coordinator.isDictating)
    }

    // MARK: Permission

    @Test func theFirstUseAsksForTheMicrophoneAndTheNextPressStarts() async {
        let harness = VoiceHarness(permission: .undetermined)
        #expect(harness.pressToggle() == .consumed)
        #expect(harness.permission.requests == 1)
        #expect(harness.indicator.current == .notice(.requestingMicrophone))
        #expect(harness.captures.isEmpty)
        // Pressing again while macOS is asking does not ask twice.
        harness.pressToggle()
        #expect(harness.permission.requests == 1)

        harness.permission.answer(true)
        await drainMainQueue()
        #expect(harness.indicator.current == .notice(.microphoneAllowed))
        #expect(harness.captures.isEmpty)

        harness.pressToggle()
        #expect(harness.coordinator.isDictating)
        #expect(harness.capture.isRunning)
    }

    @Test func aRefusedMicrophoneIsSaidAndNeverOpened() async {
        let harness = VoiceHarness(permission: .undetermined)
        harness.pressToggle()
        harness.permission.answer(false)
        await drainMainQueue()
        #expect(harness.indicator.current == .notice(.microphoneDenied))

        harness.pressToggle()
        #expect(harness.permission.requests == 1)
        #expect(harness.captures.isEmpty)
        #expect(harness.indicator.current == .notice(.microphoneDenied))
        #expect(VoiceNotice.microphoneDenied.opensMicrophoneSettings)
        // The next key clears the notice.
        harness.key("a", Key.a)
        #expect(harness.indicator.current == nil)
    }

    // MARK: Refusals and failures

    @Test func noVoiceTypingInAPasswordField() async {
        let harness = VoiceHarness()
        harness.secure = true
        #expect(harness.pressToggle() == .consumed)
        #expect(harness.captures.isEmpty)
        #expect(harness.indicator.current == .notice(.secureField))
        harness.holdRightOption()
        #expect(harness.captures.isEmpty)

        // A field that turns secure mid-dictation: stop, and write nothing more.
        harness.secure = false
        harness.pressToggle()
        await harness.say("গোপন", stable: "")
        harness.secure = true
        harness.advance(0.25)
        #expect(!harness.coordinator.isDictating)
        #expect(!harness.capture.isRunning)
        #expect(harness.client.text == "")
    }

    @Test func aMissingModelIsReported() {
        let harness = VoiceHarness()
        harness.modelPresent = false
        harness.pressToggle()
        #expect(harness.captures.isEmpty)
        #expect(harness.indicator.current == .notice(.modelMissing))
    }

    @Test func aMacWithNoMicrophoneIsReported() {
        let harness = VoiceHarness()
        harness.captureError = VoiceAudioCapture.CaptureError.noInput
        harness.pressToggle()
        #expect(!harness.coordinator.isDictating)
        #expect(harness.indicator.current == .notice(.noMicrophone))
        #expect(harness.recognizer.cancelled && harness.recognizer.unloaded)
    }

    @Test func aMicrophoneThatNeverDeliversIsReported() {
        let harness = VoiceHarness()
        harness.pressToggle()
        harness.advance(2)
        #expect(harness.coordinator.isDictating)
        harness.advance(1.5)
        #expect(!harness.coordinator.isDictating)
        #expect(harness.indicator.current == .notice(.microphoneFailed))
        #expect(!harness.capture.isRunning)
    }

    @Test func aMicrophoneThatFailsMidDictationKeepsTheText() async {
        let harness = VoiceHarness()
        harness.pressToggle()
        await harness.startAudio()
        await harness.say("আমি ভাত", stable: "আমি")
        harness.capture.onFailure?(VoiceAudioCapture.CaptureError.noInput)
        await drainMainQueue()
        #expect(harness.client.committed == "আমি ভাত")
        #expect(harness.indicator.current == .notice(.microphoneFailed))
    }

    @Test func fallingBehindTheAudioIsReportedAndKeepsTheText() async {
        let harness = VoiceHarness()
        harness.pressToggle()
        await harness.say("আমি ভাত", stable: "আমি")
        harness.recognizer.onFailure?(harness.recognizer.dictationID!, .audioOverflow)
        await drainMainQueue()
        #expect(harness.client.committed == "আমি ভাত")
        #expect(harness.indicator.current == .notice(.tooMuchAudio))
        #expect(!harness.capture.isRunning)
    }

    // MARK: Ending without the user

    @Test func eightSecondsOfSilenceEndAHandsFreeDictation() async {
        let harness = VoiceHarness()
        harness.pressToggle()
        await harness.startAudio()
        harness.advance(5)
        harness.recognizer.onVoiceActivity?()
        await drainMainQueue()
        harness.advance(5)
        #expect(harness.recognizer.finishes.isEmpty, "voice was heard five seconds ago")
        harness.advance(3.5)
        #expect(harness.recognizer.finishes == [true])
    }

    /// A held key says the user is still there, however long the pause.
    @Test func silenceDoesNotEndAHold() async {
        let harness = VoiceHarness()
        harness.holdRightOption()
        await harness.startAudio()
        harness.advance(30)
        #expect(harness.coordinator.isDictating)
        #expect(harness.recognizer.finishes.isEmpty)
    }

    @Test func aRecognizerThatNeverAnswersAStopIsNotWaitedOnForever() async {
        let harness = VoiceHarness()
        harness.pressToggle()
        await harness.startAudio()
        await harness.say("আমি ভাত", stable: "আমি")
        harness.pressToggle()
        harness.coordinator.completePostRoll()
        await drainMainQueue()
        #expect(harness.coordinator.isDictating, "no final text yet")
        harness.advance(VoiceSessionTiming.finishTimeout + 0.1)
        #expect(!harness.coordinator.isDictating)
        #expect(harness.client.committed == "আমি ভাত")
    }

    @Test func aKeyWhileFinishingEndsItAtOnce() async {
        let harness = VoiceHarness()
        harness.pressToggle()
        await harness.say("আমি", stable: "")
        harness.pressToggle()
        #expect(harness.key("k", 40) == .notHandled)
        #expect(harness.client.committed == "আমি")
        #expect(!harness.coordinator.isDictating)
    }

    /// Pressed again in the half second a stop takes. The press acts at once: the
    /// new dictation has the microphone on this very event. The old one is
    /// hurried, not cut: its microphone closes, its recognizer reads out its last
    /// words, and they are written before anything the new one hears.
    @Test func aNewPressWhileFinishingTakesOverAtOnceAndTheOldDictationKeepsItsLastWords() async {
        let harness = VoiceHarness()
        harness.pressToggle()
        await harness.say("আমি", stable: "")
        harness.pressToggle()
        let old = harness.recognizer, oldCapture = harness.capture
        #expect(old.finishes == [true])
        #expect(oldCapture.isRunning, "the post-roll is recording")

        // The recognizer still has the last word to report.
        old.finalText = "আমি ভাত"
        old.answersLater = true
        harness.pressToggle()
        #expect(old.finishes == [true, false], "told to end at the audio it has")
        #expect(!oldCapture.isRunning, "the old microphone is closed")
        #expect(harness.recognizers.count == 2, "the new dictation started on the press")
        #expect(harness.capture.isRunning)
        #expect(harness.coordinator.mode == .toggle)
        #expect(harness.indicator.current == .starting)
        #expect(!old.cancelled, "the old one is still writing")

        // The new one hears something first. It is held: the old text goes first.
        await harness.say("খাই", stable: "খাই")
        #expect(harness.client.committed == "")
        #expect(harness.client.marked == "আমি")

        old.answer()
        await drainMainQueue()
        #expect(old.unloaded)
        #expect(harness.client.committed == "আমি ভাত খাই", "the old words, then the new, spaced")
        #expect(harness.coordinator.isDictating)
        await harness.say("খাই না", stable: "খাই না")
        #expect(harness.client.committed == "আমি ভাত খাই না")
    }

    /// The same for a hold, which is let go and ends like any other.
    @Test func aNewHoldWhileFinishingTakesOverTheSameWay() async {
        let harness = VoiceHarness()
        harness.holdRightOption()
        await harness.say("আমি", stable: "")
        harness.releaseRightOption()
        let old = harness.recognizer
        old.finalText = "আমি"
        old.answersLater = true
        harness.holdRightOption()
        #expect(harness.recognizers.count == 2)
        #expect(harness.coordinator.mode == .hold)
        harness.releaseRightOption()
        #expect(harness.recognizer.finishes == [true])
        old.answer()
        await drainMainQueue()
        #expect(harness.client.committed == "আমি")
        #expect(harness.coordinator.isDictating, "the new one finishes in its own time")
    }

    /// The old dictation's time to write is bounded. A recognizer that does not
    /// answer is not waited on: it ends with what it has shown.
    @Test func aDictationThatHandedOverDoesNotHoldTheTextForLong() async {
        let harness = VoiceHarness()
        harness.pressToggle()
        await harness.say("আমি ভাত", stable: "আমি")
        harness.pressToggle()
        harness.pressToggle()
        await harness.say("খাই", stable: "খাই")
        harness.advance(VoiceTypingCoordinator.handOverDeadline - 0.05)
        #expect(harness.client.committed == "আমি")
        harness.advance(0.1)
        #expect(harness.client.committed == "আমি ভাত খাই")
        #expect(harness.recognizers[0].cancelled)
        #expect(harness.coordinator.isDictating)
        // The old recognizer answering now changes nothing.
        harness.recognizers[0].finalText = "অন্য"
        harness.recognizers[0].finish(postRoll: false)
        await drainMainQueue()
        #expect(harness.client.committed == "আমি ভাত খাই")
    }

    /// However fast the presses come, there are never more than two dictations:
    /// the one with the microphone and the one before it writing its last words.
    @Test func rapidPressesNeverStackMoreThanTwoDictations() async {
        let harness = VoiceHarness()
        for _ in 0..<12 {
            harness.pressToggle()   // start, or take over
            harness.recognizer.answersLater = true
            harness.pressToggle()   // stop
            let alive = harness.recognizers.filter { !$0.cancelled }.count
            #expect(alive <= 2)
        }
        harness.pressToggle()
        #expect(harness.recognizers.filter { !$0.cancelled }.count <= 2)
        #expect(harness.captures.filter { $0.isRunning }.count == 1)
        // A key ends everything, in order.
        await harness.say("শেষ", stable: "")
        #expect(harness.key("k", 40) == .notHandled)
        #expect(harness.recognizers.allSatisfy { $0.cancelled })
        #expect(harness.captures.allSatisfy { !$0.isRunning })
        #expect(harness.client.committed == "শেষ")
        #expect(!harness.coordinator.isDictating)
    }

    /// A key typed while only the old dictation is left writing: its words go in
    /// first.
    @Test func aKeyAfterAHandOverPutsTheOldWordsInFirst() async {
        let harness = VoiceHarness()
        harness.pressToggle()
        await harness.say("আমি", stable: "")
        harness.pressToggle()
        harness.recognizer.answersLater = true
        harness.pressToggle()
        #expect(harness.key("\u{1b}", 53) == .consumed)   // Escape ends the new one
        #expect(harness.client.committed == "আমি")
        #expect(!harness.coordinator.isDictating)
        #expect(harness.recognizers.allSatisfy { $0.cancelled })
    }

    /// A key whose contacts bounce sends a second key down within milliseconds.
    /// It is not a second press: the dictation it started keeps listening.
    @Test func aBouncedKeyIsNotASecondPress() async {
        let harness = VoiceHarness()
        harness.pressToggle()
        harness.clock += 0.02
        #expect(harness.key("v", Key.v, flags: Flag.leftControl | Flag.leftOption) == .consumed)
        #expect(harness.coordinator.isDictating)
        #expect(harness.recognizer.finishes.isEmpty, "the bounce stopped nothing")
        #expect(harness.client.calls.isEmpty, "and typed nothing")

        // A real second press, as fast as a hand can make one, still counts.
        harness.clock += VoiceTypingCoordinator.bounceInterval + 0.03
        #expect(harness.key("v", Key.v, flags: Flag.leftControl | Flag.leftOption) == .consumed)
        #expect(harness.recognizer.finishes == [true])

        // And the bounce of a stopping press does not start a new dictation.
        harness.clock += 0.01
        #expect(harness.key("v", Key.v, flags: Flag.leftControl | Flag.leftOption) == .consumed)
        #expect(harness.recognizers.count == 1)
    }

    // MARK: Focus

    @Test func leavingTheFieldEndsTheDictationKeepingTheText() async {
        let harness = VoiceHarness()
        harness.pressToggle()
        await harness.say("আমি ভাত", stable: "আমি")
        harness.coordinator.clientDidDeactivate(owner: harness.host)
        #expect(harness.client.committed == "আমি ভাত")
        #expect(harness.client.marked == "")
        #expect(!harness.coordinator.isDictating)
        #expect(!harness.capture.isRunning)
        #expect(harness.indicator.current == nil)
    }

    @Test func aCommitFromTheHostEndsTheDictation() async {
        let harness = VoiceHarness()
        harness.holdRightOption()
        await harness.say("আমি", stable: "")
        harness.coordinator.commitDictation(owner: harness.host)
        #expect(harness.client.committed == "আমি")
        #expect(!harness.coordinator.isDictating)
    }

    /// Another field's controller going away must not end this field's dictation.
    @Test func anotherFieldDeactivatingDoesNotEndTheDictation() {
        let harness = VoiceHarness()
        harness.pressToggle()
        harness.coordinator.commitDictation(owner: FakeHost())
        #expect(harness.coordinator.isDictating)
    }

    /// A hold that was pending when the field went away must not start later.
    @Test func aPendingHoldDoesNotSurviveLosingTheField() {
        let harness = VoiceHarness()
        harness.modifier(Key.rightOption, Flag.rightOption)
        harness.coordinator.clientDidDeactivate(owner: harness.host)
        harness.advance(1)
        #expect(harness.captures.isEmpty)
    }

    @Test func textFromAnEndedDictationIsIgnored() async {
        let harness = VoiceHarness()
        harness.pressToggle()
        await harness.say("আমি", stable: "")
        let old = harness.recognizer
        let oldID = old.dictationID!
        harness.key("\u{1B}", Key.escape)
        old.onTranscript?(oldID, VoiceTranscript(text: "পুরনো কথা", stableLength: 9, isFinal: true))
        old.onFinished?(oldID)
        await drainMainQueue()
        #expect(harness.client.text == "")

        // And it does not leak into the next one.
        harness.pressToggle()
        old.onTranscript?(oldID, VoiceTranscript(text: "পুরনো কথা", stableLength: 9, isFinal: false))
        await harness.say("নতুন", stable: "")
        #expect(harness.client.text == "নতুন")
    }

    // MARK: Conflicts

    /// macOS takes ⌃⌥V after it was set. Obadh stops acting on it, says so, and
    /// leaves the stored shortcut alone; when the conflict goes, it works again.
    @Test func aShortcutTheSystemTakesIsHeldBackNotLostOrFought() {
        let harness = VoiceHarness()
        harness.scratch.settings.setShortcut(VoiceSettings.defaultToggleShortcut, for: .toggle)
        let stored = harness.scratch.defaults.dictionary(forKey: VoiceSettings.toggleShortcutKey)! as NSDictionary

        harness.system = SystemShortcuts.parse(symbolicHotKeys: [
            "61": ["enabled": true, "value": ["parameters": [118, 9, 786_432], "type": "standard"]],
        ])
        harness.clock += VoiceTypingCoordinator.shortcutRefreshInterval + 1
        harness.coordinator.refreshShortcuts()

        #expect(harness.coordinator.shortcutStatus.hasConflict)
        #expect(harness.coordinator.shortcutStatus.toggle.conflicts
                == [.systemShortcut("Select next source in Input menu")])
        // Not consumed: the keys are the system's now.
        #expect(harness.pressToggle() == .notHandled)
        #expect(harness.captures.isEmpty)
        // The other shortcut is untouched and still works.
        harness.holdRightOption()
        #expect(harness.coordinator.mode == .hold)
        harness.key("\u{1B}", Key.escape)
        harness.releaseRightOption()
        // Nothing was written.
        #expect(harness.scratch.defaults.dictionary(forKey: VoiceSettings.toggleShortcutKey)! as NSDictionary == stored)

        // The user frees the keys in System Settings.
        harness.system = SystemShortcuts.parse(symbolicHotKeys: nil)
        harness.clock += VoiceTypingCoordinator.shortcutRefreshInterval + 1
        harness.coordinator.refreshShortcuts()
        #expect(!harness.coordinator.shortcutStatus.hasConflict)
        #expect(harness.pressToggle() == .consumed)
        #expect(harness.coordinator.mode == .toggle)
    }

    /// The system's shortcuts are not re-read on every activation, only after the
    /// interval, or at once when Obadh's own settings change.
    @Test func systemShortcutsAreReReadOnAnInterval() {
        let harness = VoiceHarness()
        harness.system = SystemShortcuts.parse(symbolicHotKeys: [
            "61": ["enabled": true, "value": ["parameters": [118, 9, 786_432], "type": "standard"]],
        ])
        harness.clock += 1
        harness.coordinator.refreshShortcuts()
        #expect(!harness.coordinator.shortcutStatus.hasConflict)
        harness.clock += VoiceTypingCoordinator.shortcutRefreshInterval
        harness.coordinator.refreshShortcuts()
        #expect(harness.coordinator.shortcutStatus.hasConflict)
    }

    @Test func aChangedShortcutTakesEffectAtOnce() {
        let harness = VoiceHarness()
        harness.scratch.settings.setShortcut(.chord(Key.d, [.control, .option], label: "D"), for: .toggle)
        harness.coordinator.refreshShortcuts()
        #expect(harness.pressToggle() == .notHandled)
        #expect(harness.key("d", Key.d, flags: Flag.control | Flag.option) == .consumed)
        #expect(harness.coordinator.isDictating)
    }

    // MARK: The input menu

    @Test func theMenuItemStartsAndStopsWithoutAShortcut() async {
        let harness = VoiceHarness()
        harness.scratch.settings.setShortcut(nil, for: .toggle)
        harness.scratch.settings.setShortcut(nil, for: .hold)
        harness.coordinator.refreshShortcuts()
        harness.coordinator.toggleFromMenu(client: harness.client, host: harness.host)
        #expect(harness.coordinator.mode == .toggle)
        harness.recognizer.finalText = "আমি"
        harness.coordinator.toggleFromMenu(client: harness.client, host: harness.host)
        harness.coordinator.completePostRoll()
        await drainMainQueue()
        #expect(harness.client.committed == "আমি")
    }
}

/// Reconciler steps as the two calls an input method can make.
struct VoiceMarkedTextPlanTests {
    private func snapshot(_ text: String, stable: String, final: Bool = false) -> VoiceSessionSnapshot {
        VoiceSessionSnapshot(
            seq: 1, phase: final ? .idle : .listening, heartbeat: Date(), dictationID: "d",
            transcript: VoiceTranscript(text: text, stableLength: stable.count, isFinal: final), failure: nil)
    }

    @Test func splitsAStepIntoCommittedTextAndMarkedTail() {
        var reconciler = VoiceDraftReconciler()
        reconciler.begin(dictationID: "d", contextBefore: "আগে")

        var step = reconciler.step(for: snapshot("আমি", stable: ""))!
        #expect(VoiceMarkedTextPlan(step) == VoiceMarkedTextPlan(step))
        #expect(VoiceMarkedTextPlan(step).insert == "")
        #expect(VoiceMarkedTextPlan(step).marked == " আমি")
        reconciler.didApply(step)

        step = reconciler.step(for: snapshot("আমি ভাত", stable: "আমি"))!
        #expect(VoiceMarkedTextPlan(step).insert == " আমি")
        #expect(VoiceMarkedTextPlan(step).marked == " ভাত")
        reconciler.didApply(step)

        // The tail revised, nothing newly committed: only the marked text changes.
        step = reconciler.step(for: snapshot("আমি ভাল", stable: "আমি"))!
        #expect(VoiceMarkedTextPlan(step).insert == "")
        #expect(VoiceMarkedTextPlan(step).marked == " ভাল")
        reconciler.didApply(step)

        // Final: everything is committed and nothing stays marked.
        step = reconciler.step(for: snapshot("আমি ভাত খাই", stable: "আমি ভাত খাই", final: true))!
        #expect(VoiceMarkedTextPlan(step).insert == " ভাত খাই")
        #expect(VoiceMarkedTextPlan(step).marked == "")
        #expect(step.completesDictation)
    }

    /// Committed text never shrinks, whatever a late hypothesis claims.
    @Test func anOutOfDateHypothesisCannotTakeBackCommittedText() {
        var reconciler = VoiceDraftReconciler()
        reconciler.begin(dictationID: "d", contextBefore: "")
        var step = reconciler.step(for: snapshot("আমি ভাত খাই", stable: "আমি ভাত"))!
        reconciler.didApply(step)
        // The same text with less of it settled: nothing to do, and nothing undone.
        #expect(reconciler.step(for: snapshot("আমি ভাত খাই", stable: "আমি")) == nil)
        // With a revised tail, only the tail is rewritten.
        step = reconciler.step(for: snapshot("আমি ভাত খাব", stable: "আমি"))!
        #expect(VoiceMarkedTextPlan(step).insert == "")
        #expect(VoiceMarkedTextPlan(step).marked == " খাব")
        #expect(step.committedAfter == "আমি ভাত".count)
    }

    @Test func aRepeatedHypothesisIsNoStepAtAll() {
        var reconciler = VoiceDraftReconciler()
        reconciler.begin(dictationID: "d", contextBefore: "")
        let step = reconciler.step(for: snapshot("আমি", stable: ""))!
        reconciler.didApply(step)
        #expect(reconciler.step(for: snapshot("আমি", stable: "")) == nil)
        // Another dictation's text is not ours to write.
        var foreign = snapshot("অন্য", stable: "")
        foreign.dictationID = "other"
        #expect(reconciler.step(for: foreign) == nil)
    }

    /// A closing mark first attaches to what is already in the field; an opening
    /// one is spaced from it. obadh-ios's rule, unchanged.
    @Test func aLeadingMarkAttachesTheWayItDoesOnIOS() {
        var closing = VoiceDraftReconciler()
        closing.begin(dictationID: "d", contextBefore: "আমি ভাত খাই")
        #expect(closing.step(for: snapshot("। তুমি", stable: "। তুমি", final: true))?.desiredText == "। তুমি")

        var opening = VoiceDraftReconciler()
        opening.begin(dictationID: "d", contextBefore: "সে বলল")
        #expect(opening.step(for: snapshot("“চলো”", stable: "“চলো”", final: true))?.desiredText == " “চলো”")
    }

    /// With no caret reported, the indicator still has to be somewhere visible.
    @Test func theIndicatorFallsBackToTheBottomCentreOfTheScreen() {
        let screen = CGRect(x: 0, y: 40, width: 1440, height: 860)
        let frame = VoiceIndicatorController.fallbackFrame(size: CGSize(width: 120, height: 28), in: screen)
        #expect(frame.midX == screen.midX)
        #expect(frame.minY == screen.minY + 96)
        #expect(screen.contains(frame))
    }

    @Test func noticesReadAsPlainSentencesAndOnlyOneOpensSettings() {
        let all: [VoiceNotice] = [.requestingMicrophone, .microphoneAllowed, .microphoneDenied, .noMicrophone,
                                  .microphoneFailed, .modelMissing, .secureField, .stoppedForSilence, .tooMuchAudio]
        for notice in all {
            #expect(!notice.text.isEmpty)
            #expect(notice.text.allSatisfy { $0.isASCII }, "control text is plain English: \(notice.text)")
        }
        #expect(all.filter(\.opensMicrophoneSettings) == [.microphoneDenied])
        #expect(VoiceNotice.requestingMicrophone.duration == nil, "it stays until macOS's prompt is answered")
    }

    @Test func keyboardPunctuationMapsToTheMarksIOSOffers() {
        #expect(VoiceKeyboardPunctuation.mark(for: ".", placed: []) == "।")
        #expect(VoiceKeyboardPunctuation.mark(for: ",", placed: []) == ",")
        #expect(VoiceKeyboardPunctuation.mark(for: "?", placed: []) == "?")
        #expect(VoiceKeyboardPunctuation.mark(for: "\"", placed: []) == "“")
        #expect(VoiceKeyboardPunctuation.mark(for: "\"", placed: ["“"]) == "”")
        #expect(VoiceKeyboardPunctuation.mark(for: "k", placed: []) == nil)
        #expect(VoiceKeyboardPunctuation.mark(for: " ", placed: []) == nil)
        for mark in [".", ",", "?", "!", ";", ":", "-", "(", ")"] {
            let placed = VoiceKeyboardPunctuation.mark(for: mark, placed: [])
            #expect(placed.map(VoicePunctuation.isMark) == true)
        }
    }

    /// The streaming text is the only reading on macOS (there is no second pass),
    /// so the arbiter's choice is the draft, normalized.
    @Test func theArbiterKeepsTheStreamingDraftWhenThereIsNoSecondPass() {
        #expect(VoicePhraseArbiter.choose(streaming: "  আমি   ভাত খাই ", refined: nil) == "আমি ভাত খাই")
        #expect(VoicePhraseArbiter.choose(streaming: "আমি ভাত খাই", refined: "আমি") == "আমি ভাত খাই")
    }
}
