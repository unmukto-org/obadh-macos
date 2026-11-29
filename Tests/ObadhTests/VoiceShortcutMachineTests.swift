import Foundation
import Testing

/// The shortcut state machines, with the clock stepped by hand.
struct VoiceShortcutMachineTests {
    typealias Action = VoiceShortcutMachine.Action

    private func machine(
        toggle: VoiceShortcut? = VoiceSettings.defaultToggleShortcut,
        hold: VoiceShortcut? = VoiceSettings.defaultHoldShortcut
    ) -> VoiceShortcutMachine {
        VoiceShortcutMachine(toggle: toggle, hold: hold)
    }

    private let delay = VoiceShortcutMachine.defaultHoldDelay

    // MARK: Toggle

    @Test func theToggleChordFiresOncePerPress() {
        var machine = machine()
        let press = machine.keyDown(keyCode: Key.v, flags: Flag.leftControl | Flag.leftOption, isRepeat: false)
        #expect(press == .init(actions: [.toggle], consumed: true))
        // Held down, the key repeats. That must not toggle again, and must not type.
        let repeated = machine.keyDown(keyCode: Key.v, flags: Flag.leftControl | Flag.leftOption, isRepeat: true)
        #expect(repeated == .init(actions: [], consumed: true))
        // Pressed again: stop.
        let again = machine.keyDown(keyCode: Key.v, flags: Flag.leftControl | Flag.leftOption, isRepeat: false)
        #expect(again == .init(actions: [.toggle], consumed: true))
    }

    @Test func theToggleNeedsExactlyItsModifiers() {
        var machine = machine()
        for flags in [0, Flag.control, Flag.option, Flag.control | Flag.option | Flag.shift,
                      Flag.control | Flag.option | Flag.command, Flag.command] {
            #expect(machine.keyDown(keyCode: Key.v, flags: flags, isRepeat: false) == .init())
        }
        #expect(machine.keyDown(keyCode: Key.d, flags: Flag.control | Flag.option, isRepeat: false) == .init())
        // Caps Lock on, or Fn down, does not change what the chord is.
        #expect(machine.keyDown(keyCode: Key.v, flags: Flag.control | Flag.option | 0x10000 | 0x800000, isRepeat: false)
                == .init(actions: [.toggle], consumed: true))
    }

    @Test func noShortcutsMeansNothingHappens() {
        var machine = machine(toggle: nil, hold: nil)
        #expect(machine.keyDown(keyCode: Key.v, flags: Flag.control | Flag.option, isRepeat: false) == .init())
        #expect(machine.flagsChanged(keyCode: Key.rightOption, flags: Flag.rightOption, at: 0).isEmpty)
        #expect(machine.tick(at: 1, flags: Flag.rightOption, mouseDown: false).isEmpty)
        #expect(machine.tickInterval(at: 0) == nil)
    }

    // MARK: Hold on a lone modifier key

    @Test func holdingTheKeyStartsAfterTheDelayAndReleasingStops() {
        var machine = machine()
        #expect(machine.flagsChanged(keyCode: Key.rightOption, flags: Flag.rightOption, at: 10).isEmpty)
        #expect(!machine.isHolding)
        // The machine asks to be woken when the delay is up.
        #expect(abs((machine.tickInterval(at: 10) ?? 0) - delay) < 0.001)
        #expect(machine.tick(at: 10 + delay / 2, flags: Flag.rightOption, mouseDown: false).isEmpty)
        #expect(machine.tick(at: 10 + delay, flags: Flag.rightOption, mouseDown: false) == [.startHold])
        #expect(machine.isHolding)
        // While held it keeps polling, in case the release is never delivered.
        #expect(machine.tickInterval(at: 11) == 0.1)
        #expect(machine.tick(at: 11, flags: Flag.rightOption, mouseDown: false).isEmpty)
        #expect(machine.flagsChanged(keyCode: Key.rightOption, flags: 0, at: 12) == [.endHold])
        #expect(!machine.isHolding)
        #expect(machine.tickInterval(at: 12) == nil)
    }

    /// A tap is not a hold: the microphone never opens.
    @Test func aTapOfTheKeyDoesNothing() {
        var machine = machine()
        #expect(machine.flagsChanged(keyCode: Key.rightOption, flags: Flag.rightOption, at: 0).isEmpty)
        #expect(machine.flagsChanged(keyCode: Key.rightOption, flags: 0, at: 0.08).isEmpty)
        #expect(machine.tick(at: 1, flags: 0, mouseDown: false).isEmpty)
        #expect(machine.tickInterval(at: 1) == nil)
    }

    /// Option on the way to ⌥←: the arrow lands before the hold begins, so no
    /// dictation ever starts and the arrow is left alone.
    @Test func aKeyBeforeTheHoldBeginsCancelsItAndPassesThrough() {
        var machine = machine()
        _ = machine.flagsChanged(keyCode: Key.rightOption, flags: Flag.rightOption, at: 0)
        let arrow = machine.keyDown(keyCode: Key.left, flags: Flag.rightOption, isRepeat: false)
        #expect(arrow == .init(actions: [], consumed: false))
        // However long Option then stays down, nothing starts.
        #expect(machine.tick(at: 5, flags: Flag.rightOption, mouseDown: false).isEmpty)
        #expect(machine.tickInterval(at: 5) == nil)
        #expect(machine.keyDown(keyCode: Key.left, flags: Flag.rightOption, isRepeat: true) == .init())
        #expect(machine.flagsChanged(keyCode: Key.rightOption, flags: 0, at: 6).isEmpty)
        // And the next press is a fresh one.
        _ = machine.flagsChanged(keyCode: Key.rightOption, flags: Flag.rightOption, at: 7)
        #expect(machine.tick(at: 7 + delay, flags: Flag.rightOption, mouseDown: false) == [.startHold])
    }

    /// A key during the hold ends the dictation at once and is not swallowed, so
    /// an Option combination still does what it does.
    @Test func aKeyDuringTheHoldInterruptsItAndPassesThrough() {
        var machine = machine()
        _ = machine.flagsChanged(keyCode: Key.rightOption, flags: Flag.rightOption, at: 0)
        #expect(machine.tick(at: delay, flags: Flag.rightOption, mouseDown: false) == [.startHold])
        let key = machine.keyDown(keyCode: Key.delete, flags: Flag.rightOption, isRepeat: false)
        #expect(key == .init(actions: [.interruptHold], consumed: false))
        #expect(!machine.isHolding)
        // The release that follows ends nothing a second time.
        #expect(machine.flagsChanged(keyCode: Key.rightOption, flags: 0, at: 2).isEmpty)
        #expect(machine.tick(at: 3, flags: 0, mouseDown: false).isEmpty)
    }

    /// Pressing the toggle chord with the hold key as its Option: the V cancels the
    /// pending hold and the chord still fires.
    @Test func theToggleChordWorksWhenItsOptionIsTheHoldKey() {
        var machine = machine()
        _ = machine.flagsChanged(keyCode: Key.leftControl, flags: Flag.leftControl, at: 0)
        // Control was already down, so Right Option does not arm a hold.
        #expect(machine.flagsChanged(keyCode: Key.rightOption, flags: Flag.leftControl | Flag.rightOption, at: 0.05).isEmpty)
        #expect(machine.tick(at: 1, flags: Flag.leftControl | Flag.rightOption, mouseDown: false).isEmpty)
        let press = machine.keyDown(keyCode: Key.v, flags: Flag.leftControl | Flag.rightOption, isRepeat: false)
        #expect(press == .init(actions: [.toggle], consumed: true))
        #expect(machine.flagsChanged(keyCode: Key.rightOption, flags: Flag.leftControl, at: 1.2).isEmpty)
        #expect(machine.flagsChanged(keyCode: Key.leftControl, flags: 0, at: 1.3).isEmpty)
    }

    /// The other order: Right Option first, then Control. A second modifier before
    /// the hold begins makes it a chord, not a hold.
    @Test func aSecondModifierBeforeTheHoldBeginsCancelsIt() {
        var machine = machine()
        _ = machine.flagsChanged(keyCode: Key.rightOption, flags: Flag.rightOption, at: 0)
        _ = machine.flagsChanged(keyCode: Key.leftControl, flags: Flag.rightOption | Flag.leftControl, at: 0.05)
        #expect(machine.tick(at: 1, flags: Flag.rightOption | Flag.leftControl, mouseDown: false).isEmpty)
        #expect(machine.keyDown(keyCode: Key.v, flags: Flag.rightOption | Flag.leftControl, isRepeat: false)
                == .init(actions: [.toggle], consumed: true))
    }

    /// The same, when the second modifier arrives without a modifier event the
    /// machine sees first (the clock finds it down).
    @Test func otherModifiersDownWhenTheDelayEndsCancelTheHold() {
        var machine = machine()
        _ = machine.flagsChanged(keyCode: Key.rightOption, flags: Flag.rightOption, at: 0)
        #expect(machine.tick(at: delay, flags: Flag.rightOption | Flag.shift, mouseDown: false).isEmpty)
        #expect(machine.tick(at: 1, flags: Flag.rightOption, mouseDown: false).isEmpty)
    }

    /// Once listening, another modifier does not end the hold; only the key coming
    /// up, or a real key, does.
    @Test func aModifierDuringTheHoldDoesNotEndIt() {
        var machine = machine()
        _ = machine.flagsChanged(keyCode: Key.rightOption, flags: Flag.rightOption, at: 0)
        _ = machine.tick(at: delay, flags: Flag.rightOption, mouseDown: false)
        #expect(machine.flagsChanged(keyCode: Key.leftShift, flags: Flag.rightOption | Flag.leftShift, at: 1).isEmpty)
        #expect(machine.flagsChanged(keyCode: Key.leftShift, flags: Flag.rightOption, at: 1.1).isEmpty)
        #expect(machine.isHolding)
        #expect(machine.flagsChanged(keyCode: Key.rightOption, flags: 0, at: 2) == [.endHold])
    }

    /// Option-click and Option-drag are not holds.
    @Test func aMouseButtonDownWhenTheDelayEndsCancelsTheHold() {
        var machine = machine()
        _ = machine.flagsChanged(keyCode: Key.rightOption, flags: Flag.rightOption, at: 0)
        #expect(machine.tick(at: delay, flags: Flag.rightOption, mouseDown: true).isEmpty)
        #expect(machine.tick(at: 2, flags: Flag.rightOption, mouseDown: false).isEmpty)
        #expect(machine.flagsChanged(keyCode: Key.rightOption, flags: 0, at: 3).isEmpty)
    }

    /// The left key is a different key: it neither starts nor ends the hold.
    @Test func theOtherSidesKeyIsNotTheHoldKey() {
        var machine = machine()
        #expect(machine.flagsChanged(keyCode: Key.leftOption, flags: Flag.leftOption, at: 0).isEmpty)
        #expect(machine.tick(at: 1, flags: Flag.leftOption, mouseDown: false).isEmpty)
        #expect(machine.tickInterval(at: 1) == nil)
        _ = machine.flagsChanged(keyCode: Key.leftOption, flags: 0, at: 1.5)

        // Holding with the right key, then pressing and releasing the left one.
        _ = machine.flagsChanged(keyCode: Key.rightOption, flags: Flag.rightOption, at: 2)
        _ = machine.tick(at: 2 + delay, flags: Flag.rightOption, mouseDown: false)
        #expect(machine.isHolding)
        let both = Flag.rightOption | Flag.leftOption
        #expect(machine.flagsChanged(keyCode: Key.leftOption, flags: both, at: 3).isEmpty)
        #expect(machine.flagsChanged(keyCode: Key.leftOption, flags: Flag.rightOption, at: 3.2).isEmpty)
        #expect(machine.isHolding)
        // The right key comes up while the left is still down: the Option flag stays
        // set, and only the side bits say which key it was.
        _ = machine.flagsChanged(keyCode: Key.leftOption, flags: both, at: 3.4)
        #expect(machine.flagsChanged(keyCode: Key.rightOption, flags: Flag.leftOption, at: 4) == [.endHold])
    }

    /// Focus moved mid-hold and the release went to another app. The clock notices
    /// that the key is no longer down.
    @Test func aReleaseThatIsNeverDeliveredIsNoticedByTheClock() {
        var machine = machine()
        _ = machine.flagsChanged(keyCode: Key.rightOption, flags: Flag.rightOption, at: 0)
        _ = machine.tick(at: delay, flags: Flag.rightOption, mouseDown: false)
        #expect(machine.isHolding)
        #expect(machine.tick(at: 1, flags: 0, mouseDown: false) == [.endHold])
        #expect(!machine.isHolding)
        // And one lost before the hold began simply never starts.
        _ = machine.flagsChanged(keyCode: Key.rightOption, flags: Flag.rightOption, at: 2)
        #expect(machine.tick(at: 2 + delay, flags: 0, mouseDown: false).isEmpty)
        #expect(machine.tickInterval(at: 3) == nil)
    }

    /// After a lost release, the next press is a press, not a release.
    @Test func aPressAfterALostReleaseStartsANewHold() {
        var machine = machine()
        _ = machine.flagsChanged(keyCode: Key.rightOption, flags: Flag.rightOption, at: 0)
        _ = machine.keyDown(keyCode: Key.left, flags: Flag.rightOption, isRepeat: false)   // spent
        // The release is never seen. The key is pressed again.
        #expect(machine.flagsChanged(keyCode: Key.rightOption, flags: Flag.rightOption, at: 5).isEmpty)
        #expect(machine.tick(at: 5 + delay, flags: Flag.rightOption, mouseDown: false) == [.startHold])
    }

    /// A keyboard whose events carry no left/right bits: the key code of the
    /// modifier event still says which key moved.
    @Test func worksWithoutSideBitsInTheFlags() {
        var machine = machine()
        #expect(machine.flagsChanged(keyCode: Key.rightOption, flags: Flag.option, at: 0).isEmpty)
        #expect(machine.tick(at: delay, flags: Flag.option, mouseDown: false) == [.startHold])
        #expect(machine.flagsChanged(keyCode: Key.rightOption, flags: 0, at: 1) == [.endHold])
    }

    /// A host that delivers modifier changes without the key's code. The side bits
    /// in the flags still say which Option key it is.
    @Test func worksWithoutAKeyCodeWhenTheFlagsHaveSideBits() {
        var machine = machine()
        #expect(machine.flagsChanged(keyCode: 0, flags: Flag.leftOption, at: 0).isEmpty)
        #expect(machine.tick(at: 1, flags: Flag.leftOption, mouseDown: false).isEmpty, "the left key is not the shortcut")
        _ = machine.flagsChanged(keyCode: 0, flags: 0, at: 1.5)

        #expect(machine.flagsChanged(keyCode: 0, flags: Flag.rightOption, at: 2).isEmpty)
        #expect(machine.tick(at: 2 + delay, flags: Flag.rightOption, mouseDown: false) == [.startHold])
        #expect(machine.flagsChanged(keyCode: 0, flags: 0, at: 3) == [.endHold])
    }

    /// With neither a key code nor side bits, either Option key holds. Less exact,
    /// but hold to talk still works.
    @Test func worksWithNeitherAKeyCodeNorSideBits() {
        var machine = machine()
        #expect(machine.flagsChanged(keyCode: 0, flags: Flag.option, at: 0).isEmpty)
        #expect(machine.tick(at: delay, flags: Flag.option, mouseDown: false) == [.startHold])
        #expect(machine.flagsChanged(keyCode: 0, flags: 0, at: 1) == [.endHold])
    }

    @Test func resetForgetsAHoldInProgress() {
        var machine = machine()
        _ = machine.flagsChanged(keyCode: Key.rightOption, flags: Flag.rightOption, at: 0)
        _ = machine.tick(at: delay, flags: Flag.rightOption, mouseDown: false)
        machine.reset()
        #expect(!machine.isHolding)
        #expect(machine.tickInterval(at: 1) == nil)
        // The release that arrives later ends nothing.
        #expect(machine.flagsChanged(keyCode: Key.rightOption, flags: 0, at: 1).isEmpty)
    }

    // MARK: Hold on a chord

    private var chordHold: VoiceShortcutMachine {
        machine(hold: .chord(Key.d, [.control, .option]))
    }

    /// A chord starts at its key down, with no delay. There is no key up to see, so
    /// it ends when one of its modifiers comes up.
    @Test func aChordHoldStartsAtOnceAndEndsWhenAModifierIsReleased() {
        var machine = chordHold
        let flags = Flag.leftControl | Flag.leftOption
        _ = machine.flagsChanged(keyCode: Key.leftControl, flags: Flag.leftControl, at: 0)
        _ = machine.flagsChanged(keyCode: Key.leftOption, flags: flags, at: 0.1)
        #expect(machine.keyDown(keyCode: Key.d, flags: flags, isRepeat: false) == .init(actions: [.startHold], consumed: true))
        #expect(machine.isHolding)
        // The key repeats while held: swallowed, nothing more.
        #expect(machine.keyDown(keyCode: Key.d, flags: flags, isRepeat: true) == .init(actions: [], consumed: true))
        #expect(machine.keyDown(keyCode: Key.d, flags: flags, isRepeat: false) == .init(actions: [], consumed: true))
        #expect(machine.tick(at: 1, flags: flags, mouseDown: false).isEmpty)
        #expect(machine.flagsChanged(keyCode: Key.leftOption, flags: Flag.leftControl, at: 2) == [.endHold])
        #expect(!machine.isHolding)
        #expect(machine.flagsChanged(keyCode: Key.leftControl, flags: 0, at: 2.1).isEmpty)
    }

    @Test func anotherKeyDuringAChordHoldInterruptsIt() {
        var machine = chordHold
        let flags = Flag.leftControl | Flag.leftOption
        _ = machine.keyDown(keyCode: Key.d, flags: flags, isRepeat: false)
        #expect(machine.keyDown(keyCode: Key.a, flags: flags, isRepeat: false) == .init(actions: [.interruptHold], consumed: false))
        #expect(!machine.isHolding)
    }

    /// The toggle pressed during a chord hold: the hold is interrupted, then the
    /// toggle acts.
    @Test func theToggleDuringAChordHoldInterruptsThenToggles() {
        var machine = chordHold
        let flags = Flag.leftControl | Flag.leftOption
        _ = machine.keyDown(keyCode: Key.d, flags: flags, isRepeat: false)
        #expect(machine.keyDown(keyCode: Key.v, flags: flags, isRepeat: false)
                == .init(actions: [.interruptHold, .toggle], consumed: true))
    }

    @Test func aChordHoldsLostReleaseIsNoticedByTheClock() {
        var machine = chordHold
        _ = machine.keyDown(keyCode: Key.d, flags: Flag.control | Flag.option, isRepeat: false)
        #expect(machine.tick(at: 1, flags: Flag.control | Flag.option | Flag.shift, mouseDown: false).isEmpty)
        #expect(machine.tick(at: 2, flags: Flag.control, mouseDown: false) == [.endHold])
    }

    @Test func aRepeatingChordKeyDoesNotStartAHold() {
        var machine = chordHold
        // The first event seen is already a repeat (the field got focus mid-press).
        #expect(machine.keyDown(keyCode: Key.d, flags: Flag.control | Flag.option, isRepeat: true)
                == .init(actions: [], consumed: true))
        #expect(!machine.isHolding)
    }
}

/// What the recorder in Settings makes of the events it sees.
struct VoiceShortcutCaptureTests {
    typealias Outcome = VoiceShortcutCapture.Outcome

    @Test func capturesAChordAtItsKeyDown() {
        var capture = VoiceShortcutCapture()
        #expect(capture.flagsChanged(keyCode: Key.leftControl, flags: Flag.leftControl) == .nothing)
        #expect(capture.flagsChanged(keyCode: Key.leftOption, flags: Flag.leftControl | Flag.leftOption) == .nothing)
        let outcome = capture.keyDown(keyCode: Key.v, flags: Flag.leftControl | Flag.leftOption, characters: "v")
        #expect(outcome == .candidate(.chord(Key.v, [.control, .option])))
        if case .candidate(let shortcut) = outcome { #expect(shortcut.keyLabel == "V") }
        // Releasing the modifiers afterwards records nothing more.
        #expect(capture.flagsChanged(keyCode: Key.leftOption, flags: Flag.leftControl) == .nothing)
        #expect(capture.flagsChanged(keyCode: Key.leftControl, flags: 0) == .nothing)
    }

    @Test func capturesALoneModifierKeyWhenItComesBackUp() {
        var capture = VoiceShortcutCapture()
        #expect(capture.flagsChanged(keyCode: Key.rightOption, flags: Flag.rightOption) == .nothing)
        #expect(capture.flagsChanged(keyCode: Key.rightOption, flags: 0) == .candidate(.modifier(.rightOption)))
    }

    /// Control pressed on the way to a chord, then let go without a key: that was
    /// not "Control alone".
    @Test func aModifierJoinedByAnotherIsNotALoneKey() {
        var capture = VoiceShortcutCapture()
        _ = capture.flagsChanged(keyCode: Key.leftControl, flags: Flag.leftControl)
        _ = capture.flagsChanged(keyCode: Key.leftOption, flags: Flag.leftControl | Flag.leftOption)
        #expect(capture.flagsChanged(keyCode: Key.leftOption, flags: Flag.leftControl) == .nothing)
        #expect(capture.flagsChanged(keyCode: Key.leftControl, flags: 0) == .nothing)
        // A clean press afterwards is captured.
        _ = capture.flagsChanged(keyCode: Key.leftControl, flags: Flag.leftControl)
        #expect(capture.flagsChanged(keyCode: Key.leftControl, flags: 0) == .candidate(.modifier(.leftControl)))
    }

    @Test func escapeCancelsAndDeleteClears() {
        var capture = VoiceShortcutCapture()
        #expect(capture.keyDown(keyCode: Key.escape, flags: 0, characters: "\u{1B}") == .cancel)
        #expect(capture.keyDown(keyCode: Key.delete, flags: 0, characters: "\u{7F}") == .clear)
        // With a modifier they are ordinary chords to judge.
        #expect(capture.keyDown(keyCode: Key.escape, flags: Flag.control | Flag.option, characters: "\u{1B}")
                == .candidate(.chord(Key.escape, [.control, .option])))
    }

    @Test func aPlainKeyIsOfferedSoTheValidatorCanSayWhyNot() {
        var capture = VoiceShortcutCapture()
        let outcome = capture.keyDown(keyCode: Key.a, flags: 0, characters: "a")
        #expect(outcome == .candidate(.chord(Key.a, [])))
        guard case .candidate(let shortcut) = outcome else { return }
        #expect(VoiceShortcutValidator.conflicts(for: shortcut, role: .toggle, other: nil, system: .none) == [.typingKey])
    }

    @Test func keysThatPrintNothingGetNoLabel() {
        var capture = VoiceShortcutCapture()
        guard case .candidate(let space) = capture.keyDown(keyCode: Key.space, flags: Flag.control | Flag.command, characters: " "),
              case .candidate(let arrow) = capture.keyDown(keyCode: Key.left, flags: Flag.control | Flag.option, characters: "\u{F702}")
        else {
            Issue.record("expected candidates")
            return
        }
        #expect(space.keyLabel == nil)
        #expect(arrow.keyLabel == nil)
        #expect(space.displayString == "⌃⌘Space")
        #expect(arrow.displayString == "⌃⌥←")
    }
}
