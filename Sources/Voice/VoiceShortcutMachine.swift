import Foundation

/// Turns the key events the input method receives into voice typing actions.
///
/// Pure: events and a clock in, actions out. It owns no timer and touches nothing,
/// so every path is unit-tested, including the ones that are awkward to produce by
/// hand (a release that never arrives, a key landing between press and start).
///
/// What it has to work with is what InputMethodKit delivers to the active input
/// method: key downs and modifier changes. There are no key ups. So:
/// - a toggle is a chord's key down;
/// - a hold on a lone modifier key starts once the key has stayed down, alone,
///   for `holdDelay`, and ends when that key comes up;
/// - a hold on a chord starts at its key down and ends when one of its modifiers
///   comes up, which is the only release of it that can be seen;
/// - when both shortcuts are the same chord, which is the default, the one press
///   does both. Listening starts at the key down either way, so no first syllable
///   waits on the decision. Modifiers let go within `tapWindow` make it a tap:
///   listening goes on until the next press. Still down after it, it is a hold:
///   letting go of a modifier ends it.
///
/// Any other key pressed while a modifier is held means the modifier was for that
/// key (⌥←, ⌥⌫, a chord), not for talking. Before the hold has started that just
/// cancels it. After, it ends the dictation at once, and in both cases the key is
/// left alone to do what it always does.
struct VoiceShortcutMachine {
    enum Action: Equatable {
        /// Start listening; stop when the hold ends.
        case startHold
        /// The hold's key came up: finish normally.
        case endHold
        /// Another key was pressed during the hold: stop now, that key comes first.
        case interruptHold
        /// The toggle shortcut: start, or stop if already listening.
        case toggle
        /// The press that just toggled has stayed down past `tapWindow`: the
        /// dictation it started is a hold from here on, and `endHold` follows when
        /// a modifier comes up. Nothing to do if that press stopped a dictation.
        case continueAsHold
    }

    struct KeyResult: Equatable {
        var actions: [Action] = []
        /// The key was a voice shortcut and must not reach the composition or the
        /// host.
        var consumed = false
    }

    /// How long a lone modifier key must stay down before it counts as a hold.
    /// Long enough that Option pressed on the way to ⌥← never switches the
    /// microphone on (the key of such a combination lands well inside it), short
    /// enough to be over before a person has drawn breath to speak.
    static let defaultHoldDelay: TimeInterval = 0.18

    /// The same, for a Command key. Command begins far more shortcuts than Option
    /// or Control, and some of them (⌘Tab, ⌘Space) are taken by macOS before an
    /// input method sees their key, so only the wait protects them. 0.4 s is the
    /// length macOS itself waits before it treats a key as held (the default delay
    /// before a key repeats).
    static let commandHoldDelay: TimeInterval = 0.4

    /// With one chord for both shortcuts: how long after the key down the chord's
    /// modifiers may stay down and the press still count as a tap. A chord pressed
    /// as a shortcut is let go within a quarter of a second or so; nobody says a
    /// word and lets go in less than this, so a real hold is never mistaken for a
    /// tap either. docs/voice-typing.md has the reasoning.
    static let defaultTapWindow: TimeInterval = 0.35

    var toggle: VoiceShortcut?
    var hold: VoiceShortcut?
    /// Nil follows the key: `commandHoldDelay` for a Command key, otherwise
    /// `defaultHoldDelay`.
    var holdDelay: TimeInterval?
    var tapWindow: TimeInterval = defaultTapWindow

    /// The wait before a lone modifier key counts as held.
    var effectiveHoldDelay: TimeInterval {
        if let holdDelay { return holdDelay }
        if case .modifier(let key)? = hold?.trigger, key.modifier == .command { return Self.commandHoldDelay }
        return Self.defaultHoldDelay
    }

    /// One chord is both shortcuts: tap it to start and stop, or hold it to talk.
    var isCombined: Bool {
        guard let toggle, let hold, case .chord = toggle.trigger else { return false }
        return toggle.trigger == hold.trigger
    }

    private enum State: Equatable {
        case idle
        /// The hold's modifier key is down; waiting out `holdDelay`.
        case pending(since: TimeInterval)
        /// Listening on a held modifier key.
        case holdingModifier
        /// Listening on a held chord.
        case holdingChord
        /// The combined chord was just pressed and its modifiers are still down.
        /// Tap or hold is not known yet.
        case undecided(since: TimeInterval)
        /// The modifier key is down but was used for something else. Nothing more
        /// happens until it comes up.
        case spent
    }

    private var state: State = .idle
    /// Whether the hold's modifier key is down, tracked for keyboards whose events
    /// carry no left/right bits.
    private var modifierKeyDown = false

    init(toggle: VoiceShortcut? = nil, hold: VoiceShortcut? = nil) {
        self.toggle = toggle
        self.hold = hold
    }

    /// Listening because of a hold right now.
    var isHolding: Bool { state == .holdingModifier || state == .holdingChord }

    /// When `tick` next needs calling, as an interval from `now`; nil when nothing
    /// is waiting on the clock.
    func tickInterval(at now: TimeInterval) -> TimeInterval? {
        switch state {
        case .pending(let since): max(0.005, since + effectiveHoldDelay - now)
        case .undecided(let since): max(0.005, since + tapWindow - now)
        // A release can go unseen (focus moved mid-hold), so a hold is also polled.
        case .holdingModifier, .holdingChord: 0.1
        case .idle, .spent: nil
        }
    }

    /// Whether this key down is one of the voice shortcuts' chords, whatever the
    /// machine would do with it right now. For telling a bounced key from a press.
    func isShortcutChord(keyCode: UInt16, flags: UInt) -> Bool {
        let modifiers = VoiceShortcut.Modifiers(cocoaFlags: flags)
        return [toggle, hold].contains { shortcut in
            guard case .chord(let code, let required)? = shortcut?.trigger else { return false }
            return code == keyCode && required == modifiers
        }
    }

    // MARK: Events

    /// A key down. `flags` is the event's raw modifier flags.
    mutating func keyDown(keyCode: UInt16, flags: UInt, isRepeat: Bool, at now: TimeInterval = 0) -> KeyResult {
        let modifiers = VoiceShortcut.Modifiers(cocoaFlags: flags)
        var result = KeyResult()

        func matches(_ shortcut: VoiceShortcut?) -> Bool {
            guard case .chord(let code, let required)? = shortcut?.trigger else { return false }
            return code == keyCode && required == modifiers
        }

        switch state {
        case .pending:
            // The modifier was on its way to this key. No dictation ever started.
            state = .spent
        case .holdingModifier:
            state = .spent
            result.actions.append(.interruptHold)
        case .holdingChord:
            if matches(hold) {
                // The chord's own key repeating, or pressed again with the
                // modifiers still down.
                result.consumed = true
                return result
            }
            state = .idle
            result.actions.append(.interruptHold)
        case .undecided:
            if matches(hold), isRepeat {
                // The chord's key repeating before the tap window is up.
                result.consumed = true
                return result
            }
            // Pressed again, or another key: the first press was a tap. A second
            // press toggles below; another key is the dictation's to deal with.
            state = .idle
        case .idle, .spent:
            break
        }

        if matches(toggle) {
            result.consumed = true
            if !isRepeat {
                result.actions.append(.toggle)
                if isCombined { state = .undecided(since: now) }
            }
        } else if matches(hold), state == .idle {
            result.consumed = true
            if !isRepeat {
                state = .holdingChord
                result.actions.append(.startHold)
            }
        }
        return result
    }

    /// A modifier key went down or up. `keyCode` is that key; `flags` is the raw
    /// modifier state after the change.
    mutating func flagsChanged(keyCode: UInt16, flags: UInt, at now: TimeInterval) -> [Action] {
        let modifiers = VoiceShortcut.Modifiers(cocoaFlags: flags)

        switch hold?.trigger {
        case .modifier(let key)?:
            var wasDown = modifierKeyDown
            if keyCode == key.keyCode {
                modifierKeyDown = Self.isDown(key, flags: flags, wasDown: wasDown)
                if modifierKeyDown, wasDown {
                    // Down, and it was thought to be down already: its release was
                    // never delivered. This is a new press.
                    wasDown = false
                    state = .idle
                }
            } else if flags & key.cocoaFlag == 0 {
                modifierKeyDown = false
            } else if VoiceShortcut.ModifierKey(keyCode: keyCode) == nil {
                // An event that does not say which key moved. The flags still do,
                // through the side bits when they are there, and otherwise only as
                // far as "an Option key is down".
                modifierKeyDown = Self.hasSideBits(flags)
                    ? flags & (key.deviceFlag ?? key.cocoaFlag) != 0
                    : true
            } else if Self.hasSideBits(flags), let bit = key.deviceFlag {
                // Another modifier key moved. The side bits say whether ours is
                // still down, which catches a release that was never delivered.
                modifierKeyDown = flags & bit != 0
            }

            if modifierKeyDown, !wasDown {
                // Only a press on its own arms a hold. With another modifier
                // already down it is the start of a chord.
                state = (state == .idle && modifiers == key.modifier) ? .pending(since: now) : .spent
                return []
            }
            if !modifierKeyDown, wasDown {
                let ended = state == .holdingModifier
                state = .idle
                return ended ? [.endHold] : []
            }
            if case .pending = state, modifiers != key.modifier {
                // A second modifier joined before the hold began: a chord.
                state = .spent
            }
            return []

        case .chord(_, let required)?:
            if state == .holdingChord, !modifiers.isSuperset(of: required) {
                state = .idle
                return [.endHold]
            }
            if case .undecided = state, !modifiers.isSuperset(of: required) {
                // Let go inside the tap window: a tap. Listening goes on.
                state = .idle
            }
            return []

        case nil:
            return []
        }
    }

    /// The clock moved. `flags` is the modifier state right now and `mouseDown`
    /// whether a mouse button is pressed, both read from the system rather than
    /// from events, which is what catches a release that was never delivered.
    mutating func tick(at now: TimeInterval, flags: UInt, mouseDown: Bool) -> [Action] {
        let modifiers = VoiceShortcut.Modifiers(cocoaFlags: flags)
        switch (state, hold?.trigger) {
        case (.pending(let since), .modifier(let key)?):
            guard flags & key.cocoaFlag != 0 else {
                state = .idle
                modifierKeyDown = false
                return []
            }
            guard now - since >= effectiveHoldDelay - 0.001 else { return [] }
            // A click with the modifier down (⌥-click, ⌥-drag) is not a hold.
            guard !mouseDown, modifiers == key.modifier else {
                state = .spent
                return []
            }
            state = .holdingModifier
            return [.startHold]

        case (.holdingModifier, .modifier(let key)?):
            guard flags & key.cocoaFlag == 0 else { return [] }
            state = .idle
            modifierKeyDown = false
            return [.endHold]

        case (.holdingChord, .chord(_, let required)?):
            guard !modifiers.isSuperset(of: required) else { return [] }
            state = .idle
            return [.endHold]

        case (.undecided(let since), .chord(_, let required)?):
            guard modifiers.isSuperset(of: required) else {
                // The release was not delivered, but it happened: a tap.
                state = .idle
                return []
            }
            guard now - since >= tapWindow - 0.001 else { return [] }
            state = .holdingChord
            return [.continueAsHold]

        default:
            return []
        }
    }

    /// The text field went away, or the shortcuts changed. Whatever was held is
    /// forgotten; the caller ends any dictation itself.
    mutating func reset() {
        state = .idle
        modifierKeyDown = false
    }

    /// Whether `key` is down after a modifier change on it. The device bits answer
    /// directly when the event has them. Without them, the shared flag being clear
    /// means up; set, the key has toggled, since the event was about this key.
    private static func isDown(_ key: VoiceShortcut.ModifierKey, flags: UInt, wasDown: Bool) -> Bool {
        guard flags & key.cocoaFlag != 0 else { return false }
        if hasSideBits(flags), let bit = key.deviceFlag {
            return flags & bit != 0
        }
        return !wasDown
    }

    /// Whether the flags carry IOKit's left/right bits at all.
    private static func hasSideBits(_ flags: UInt) -> Bool {
        flags & (0x1 | 0x2 | 0x4 | 0x8 | 0x10 | 0x20 | 0x40 | 0x2000) != 0
    }
}
