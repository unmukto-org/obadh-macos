import Cocoa
import InputMethodKit
import os

/// What voice typing needs from the input controller it is dictating into.
protocol VoiceTypingHost: AnyObject {
    /// Commit whatever is being typed, so dictated text starts after it.
    func commitForVoice(_ client: IMKTextInput)
}

/// Voice typing in the input method: the shortcuts, one dictation at a time, and
/// the text it writes.
///
/// It works only while Obadh is the active input source, because that is when
/// InputMethodKit hands it key events and a text client to write to. That costs
/// no permission beyond the microphone: there is no event tap, no Accessibility or
/// Input Monitoring access, and no global hotkey that another app could lose keys
/// to. docs/voice-typing.md sets out the trade.
///
/// The text goes in the way typed text does. Words the recognizer has settled on
/// are inserted; the word still forming is marked (underlined) and rewritten as it
/// changes. The policy for what is settled is obadh-ios's (`VoiceTranscriptBuilder`
/// and `VoiceDraftReconciler`, shared copies).
///
/// Main-thread-confined, like everything the controller touches. Recognition runs
/// on the pipeline's own queue and audio on the audio thread; both come back to
/// the main queue before touching any state here.
final class VoiceTypingCoordinator: @unchecked Sendable {
    nonisolated(unsafe) static var shared = VoiceTypingCoordinator(environment: .live)

    enum Mode: Equatable {
        /// Listening while the shortcut is held.
        case hold
        /// Listening until the shortcut, Return or Escape.
        case toggle
    }

    enum HandleResult: Equatable {
        /// A voice shortcut or a key the dictation used. Nothing else sees it.
        case consumed
        /// Not for typing (a modifier change). Goes back to the host untouched.
        case passThrough
        /// Not voice typing's key. The controller handles it as usual.
        case notHandled
    }

    /// Everything outside this class, so the tests can stand in for all of it.
    struct Environment {
        var settings: () -> VoiceSettings
        var systemShortcuts: () -> SystemShortcuts
        var permission: any VoiceMicrophonePermission
        var makeCapture: () -> any VoiceAudioCapturing
        var makeRecognizer: () -> any VoiceRecognizing
        var modelConfiguration: () -> VoiceRecognitionPipeline.StreamingConfiguration?
        var isSecureInput: () -> Bool
        /// The modifier keys down right now, system-wide.
        var modifierFlags: () -> UInt
        var isMouseDown: () -> Bool
        var now: () -> TimeInterval
        var indicator: any VoiceIndicating
        /// False in tests that step the clock themselves.
        var usesTimers = true

        nonisolated(unsafe) static let live = Environment(
            // This process's own preferences: the coordinator only ever runs in
            // the input method (and, in tests, in a process with none set).
            settings: { VoiceSettings(defaults: .standard) },
            systemShortcuts: { .current() },
            permission: SystemMicrophonePermission(),
            makeCapture: { VoiceAudioCapture() },
            makeRecognizer: { VoiceRecognitionPipeline() },
            modelConfiguration: { VoiceModel.configuration() },
            isSecureInput: { VoiceSecureInput.isOnInFrontmostApp },
            modifierFlags: { NSEvent.modifierFlags.rawValue },
            isMouseDown: { NSEvent.pressedMouseButtons != 0 },
            now: { ProcessInfo.processInfo.systemUptime },
            indicator: VoiceIndicatorController.shared
        )
    }

    /// How long capture runs on after a stop, for the end of the last word. The
    /// pipeline's post-roll plus a buffer's worth of margin.
    static let postRollDuration: TimeInterval = 0.5
    /// System shortcuts are read again at most this often.
    static let shortcutRefreshInterval: TimeInterval = 5
    /// A second press of a shortcut this soon after the last is the key's contacts
    /// bouncing, not a person: nobody presses a chord twice in a twentieth of a
    /// second. It is swallowed.
    static let bounceInterval: TimeInterval = 0.05
    /// The longest a dictation that has handed over to the next one (see
    /// `handOver`) may take to write its last words. Past this it ends with what
    /// it has. Nothing waits on it that can be seen: the next dictation is
    /// already listening, and has no text of its own this soon.
    static let handOverDeadline: TimeInterval = 0.4

    private let log = Logger(subsystem: "org.unmukto.obadh", category: "voice")
    private var environment: Environment
    private var machine = VoiceShortcutMachine()
    private(set) var shortcutStatus: VoiceShortcutStatus
    private var shortcutsReadAt: TimeInterval = -.infinity
    private var isEnabled = false

    /// The dictation that has the microphone: starting, listening, or finishing
    /// the unhurried way. One at a time.
    private var dictation: Dictation?
    private var nextDictation = 0
    private var machineTimer: Timer?
    /// The modifier state carried by the last key event this input method was
    /// given. macOS can report no modifiers at all to a background process asked
    /// directly (an input method has no Input Monitoring permission), so the clock
    /// follows the events until the system has been seen to report a modifier.
    private var eventFlags: UInt = 0
    private var systemReportsModifiers = false
    private var watchdog: Timer?
    private var noticeTimer: Timer?
    private var isRequestingPermission = false
    /// The end of the last dictation's text, until the next key. See
    /// `needsSpaceBeforeTypedWord`.
    private var recentDictationTail: String?
    /// The same, for the key being handled right now.
    private var currentKeyTail: String?
    /// Where events last came from, which is where a hold that starts on the clock
    /// (no event comes with it) will dictate.
    private var lastClient: IMKTextInput?
    private weak var lastHost: VoiceTypingHost?
    /// When a voice shortcut's key last went down, to tell a bounce from a press.
    private var lastShortcutPressAt: TimeInterval?
    /// The dictation before `dictation`, when a press started the new one while
    /// the old one was still finishing: closed to audio, writing its last words.
    /// See `handOver`.
    private var closing: Dictation?

    private final class Dictation {
        let id: String
        /// A press of the combined shortcut starts as `.toggle` and becomes
        /// `.hold` if it is still down after the tap window.
        var mode: Mode
        let client: IMKTextInput
        let capture: any VoiceAudioCapturing
        let recognizer: any VoiceRecognizing
        var reconciler = VoiceDraftReconciler()
        var recognized = VoiceTranscript.empty
        var marks: [VoicePunctuation.Placed] = []
        var nextMarkID = 0
        var sequence: UInt64 = 0
        var isFinishing = false
        var isAudioFlowing = false
        var startedAt: TimeInterval
        var lastVoiceAt: TimeInterval
        var finishRequestedAt: TimeInterval?
        var captureStopped = false
        /// When the press that started it went down, for the log of a hold.
        var pressedAt: TimeInterval
        /// What asked it to stop, for the log.
        var stopReason = ""
        /// When it handed over to the next dictation, if it has.
        var handedOverAt: TimeInterval?
        /// Whether its text has a place in the document yet. A dictation that
        /// took over from one still writing has none until that one is done.
        var hasPlaceInText = false
        weak var owner: AnyObject?

        init(id: String, mode: Mode, client: IMKTextInput, owner: AnyObject,
             capture: any VoiceAudioCapturing, recognizer: any VoiceRecognizing, now: TimeInterval) {
            self.id = id
            self.mode = mode
            self.client = client
            self.owner = owner
            self.capture = capture
            self.recognizer = recognizer
            startedAt = now
            lastVoiceAt = now
            pressedAt = now
        }
    }

    init(environment: Environment) {
        self.environment = environment
        shortcutStatus = VoiceShortcutStatus.evaluate(toggle: nil, hold: nil, system: .none)
        refreshShortcuts(force: true)
    }

    // MARK: State for the controller and Settings

    var isDictating: Bool { dictation != nil }
    /// Turned on in Settings.
    var isAvailable: Bool { isEnabled }
    var mode: Mode? { dictation?.mode }

    /// Whether the input method should ask InputMethodKit for modifier-change
    /// events. Off with the feature, so a Mac that never uses voice typing gets
    /// exactly the events it always did.
    var wantsModifierEvents: Bool {
        isEnabled && (shortcutStatus.hold.usable != nil || isDictating)
    }

    /// Reads the settings and the system's shortcuts again and re-checks ours
    /// against them. Called when a text field becomes active and when Settings
    /// changes something, so a shortcut macOS has since taken is noticed within a
    /// moment, held back, and reported in Settings. The stored shortcut is never
    /// changed by this.
    func refreshShortcuts(force: Bool = false) {
        let now = environment.now()
        let settings = environment.settings()
        let wasEnabled = isEnabled
        isEnabled = settings.isEnabled
        let toggle = settings.shortcut(for: .toggle), hold = settings.shortcut(for: .hold)
        let changed = toggle != shortcutStatus.toggle.shortcut || hold != shortcutStatus.hold.shortcut
        guard force || changed || wasEnabled != isEnabled
                || now - shortcutsReadAt >= Self.shortcutRefreshInterval else { return }
        shortcutsReadAt = now
        let status = VoiceShortcutStatus.evaluate(toggle: toggle, hold: hold, system: environment.systemShortcuts())
        if status != shortcutStatus {
            for role in VoiceShortcutRole.allCases where status[role].conflicts != shortcutStatus[role].conflicts {
                let conflicts = status[role].conflicts.map(\.message).joined(separator: " ")
                log.notice("voice: \(role.rawValue, privacy: .public) shortcut \(conflicts.isEmpty ? "is free" : "conflicts: " + conflicts, privacy: .public)")
            }
        }
        shortcutStatus = status
        let usableToggle = isEnabled ? status.toggle.usable : nil
        let usableHold = isEnabled ? status.hold.usable : nil
        if machine.toggle != usableToggle || machine.hold != usableHold {
            machine.reset()
            machine.toggle = usableToggle
            machine.hold = usableHold
            scheduleMachineTimer()
        }
        if !isEnabled { finishNow(because: "voice typing was turned off") }
    }

    // MARK: Events

    /// Every key down and modifier change the controller receives comes here
    /// first.
    func handle(_ event: NSEvent, client: IMKTextInput, host: VoiceTypingHost) -> HandleResult {
        guard isEnabled || dictation != nil || closing != nil else { return .notHandled }
        lastClient = client
        lastHost = host
        if event.type == .flagsChanged || event.type == .keyDown {
            eventFlags = event.modifierFlags.rawValue
        }
        switch event.type {
        case .flagsChanged:
            let actions = machine.flagsChanged(
                keyCode: event.keyCode, flags: event.modifierFlags.rawValue, at: environment.now())
            perform(actions, client: client, host: host)
            scheduleMachineTimer()
            return .passThrough

        case .keyDown:
            if !event.isARepeat,
               machine.isShortcutChord(keyCode: event.keyCode, flags: event.modifierFlags.rawValue) {
                let now = environment.now()
                if let last = lastShortcutPressAt, now - last < Self.bounceInterval {
                    log.notice("voice: ignored a second press \(Int(((now - last) * 1000).rounded()), privacy: .public) ms after the last (key bounce)")
                    return .consumed
                }
                lastShortcutPressAt = now
            }
            // Any key ends a notice, and ends the claim on the last dictation's text.
            dismissNotice()
            currentKeyTail = recentDictationTail
            recentDictationTail = nil

            let result = machine.keyDown(
                keyCode: event.keyCode, flags: event.modifierFlags.rawValue, isRepeat: event.isARepeat,
                at: environment.now())
            perform(result.actions, client: client, host: host)
            scheduleMachineTimer()
            var outcome = HandleResult.notHandled
            if result.consumed {
                outcome = .consumed
            } else if dictation != nil || closing != nil {
                outcome = handleKeyWhileDictating(event)
            }
            // A dictation this very key ended: its text is what the key follows.
            if let ended = recentDictationTail {
                currentKeyTail = ended
                recentDictationTail = nil
            }
            return outcome

        default:
            return .notHandled
        }
    }

    /// The input menu's Start/Stop Voice Typing item: the toggle, without a key.
    func toggleFromMenu(client: IMKTextInput, host: VoiceTypingHost) {
        refreshShortcuts()
        guard isEnabled || dictation != nil else { return }
        perform([.toggle], client: client, host: host)
    }

    /// Whether a word about to be typed needs a space put before it: only when it
    /// directly follows dictated text, which ends without one (as on iOS, so a mark
    /// typed next attaches to it). Typed words bring their space after them, so
    /// without this the first one would be glued on. The host has to confirm the
    /// caret is still right after that text; if it cannot say, nothing is added.
    func needsSpaceBeforeTypedWord(_ character: Character, client: IMKTextInput) -> Bool {
        guard let tail = currentKeyTail else { return false }
        currentKeyTail = nil
        guard character.isLetter || character.isNumber,
              let context = VoiceClientContext.textBeforeCaret(in: client) else { return false }
        return context.hasSuffix(tail)
    }

    /// The controller is committing (the host asked, or focus is leaving): whatever
    /// has been heard goes in now and the dictation ends.
    func commitDictation(owner: AnyObject) {
        guard dictation?.owner === owner || closing?.owner === owner else { return }
        finishNow(because: "the text field committed or lost focus")
    }

    /// The controller's text field is going away.
    func clientDidDeactivate(owner: AnyObject) {
        commitDictation(owner: owner)
        if lastHost === owner {
            lastClient = nil
            lastHost = nil
        }
        machine.reset()
        scheduleMachineTimer()
        // A notice belongs to the field it was shown for, except the one that is
        // waiting on macOS's own prompt, which takes focus to show itself.
        if !isRequestingPermission { dismissNotice() }
    }

    private func perform(_ actions: [VoiceShortcutMachine.Action], client: IMKTextInput, host: VoiceTypingHost) {
        for action in actions {
            switch action {
            case .startHold:
                // Pressed again while the last dictation is still finishing: that
                // one hands over, so this press is neither a dead key nor the end
                // of its last word.
                if dictation?.isFinishing == true { handOver() }
                if dictation == nil { start(.hold, client: client, host: host) }
            case .endHold:
                if let dictation, dictation.mode == .hold, !dictation.isFinishing {
                    let held = environment.now() - dictation.pressedAt
                    log.notice("voice: \(dictation.id, privacy: .public): the held shortcut was let go \(held, format: .fixed(precision: 2), privacy: .public) s after it was pressed")
                    finish(because: "the shortcut was let go")
                }
            case .interruptHold:
                if dictation?.mode == .hold { finishNow(because: "a key was pressed during the hold") }
            case .toggle:
                if let dictation, !dictation.isFinishing {
                    finish(because: "the shortcut")
                } else {
                    if dictation != nil { handOver() }
                    start(.toggle, client: client, host: host)
                }
            case .continueAsHold:
                // The press that started this dictation is being held: from here
                // it ends when the shortcut is let go. A press that stopped one
                // leaves nothing to convert.
                if let dictation, dictation.mode == .toggle, !dictation.isFinishing {
                    dictation.mode = .hold
                    let held = environment.now() - dictation.pressedAt
                    log.notice("voice: \(dictation.id, privacy: .public): the shortcut is held (down for \(held, format: .fixed(precision: 2), privacy: .public) s, past the \(self.machine.tapWindow, format: .fixed(precision: 2), privacy: .public) s tap window); listening until it is let go")
                }
            }
        }
    }

    // MARK: A press while the last dictation is finishing

    /// A press wants a new dictation while the last one is still finishing (its
    /// post-roll is recording, or the recognizer is reading its last audio).
    ///
    /// Every press acts at once, so nothing is queued and nothing is dropped. The
    /// old dictation gives up the microphone here and now: its capture closes and
    /// its recognizer is told to end at the audio it has, which it does in a few
    /// milliseconds, last words included. It stays alive as `closing` only to
    /// write them. The caller then starts the new dictation on this same event.
    ///
    /// The two never share anything. Each has its own capture and recognizer and
    /// is told apart by its id; the hardware is closed and opened in order (see
    /// `VoiceAudioCapture`); and the document is written in order, because the
    /// new dictation has no place in the text until the old one has ended (see
    /// `giveText`). That last wait is the only one, and it cannot be seen: a new
    /// dictation has nothing to write while its microphone and model come up.
    private func handOver() {
        guard let old = dictation, old.isFinishing else { return }
        // One at a time: the one before that has had its moment.
        if let closing { end(closing, commitTail: true) }
        endPostRoll(for: old.id)
        old.handedOverAt = environment.now()
        dictation = nil
        closing = old
        log.notice("voice: \(old.id, privacy: .public) hands over to a new press; it has the audio so far to write out")
        guard environment.usesTimers else { return }
        let id = old.id
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.handOverDeadline) { [weak self] in
            self?.endClosing(id, ifPast: Self.handOverDeadline)
        }
    }

    /// The closing dictation has had its time to write its last words.
    private func endClosing(_ id: String, ifPast deadline: TimeInterval) {
        guard let closing, closing.id == id, let since = closing.handedOverAt,
              environment.now() - since >= deadline - 0.001 else { return }
        log.notice("voice: \(closing.id, privacy: .public) had not written its last words \(Int(deadline * 1000), privacy: .public) ms after handing over; ended as it stands")
        end(closing, commitTail: true)
    }

    /// Gives a dictation its place in the document: what is before the caret now
    /// is what its text follows. For a dictation that took over from another,
    /// this is the moment the other one ends.
    private func giveText(to dictation: Dictation) {
        guard !dictation.hasPlaceInText else { return }
        dictation.hasPlaceInText = true
        dictation.reconciler.begin(dictationID: dictation.id,
                                   contextBefore: VoiceClientContext.textBeforeCaret(in: dictation.client))
    }

    private func find(_ id: String) -> Dictation? {
        if let dictation, dictation.id == id { return dictation }
        if let closing, closing.id == id { return closing }
        return nil
    }

    /// A key that is not a voice shortcut, during a dictation.
    private func handleKeyWhileDictating(_ event: NSEvent) -> HandleResult {
        guard let dictation else {
            // Only a dictation writing its last words: they go in before the key.
            finishNow(because: "a key was pressed")
            return .notHandled
        }
        let modifiers = event.modifierFlags.intersection([.command, .control, .option])
        if modifiers.isEmpty {
            switch event.keyCode {
            case 53: // escape: drop the word still forming, keep what is in
                cancel(because: "Escape")
                return .consumed
            case 36, 76: // return, enter: done
                finish(because: "Return")
                return .consumed
            case 51: // backspace takes back the last mark, if there is one
                if !dictation.marks.isEmpty, !dictation.isFinishing {
                    dictation.marks.removeLast()
                    applyTranscript(of: dictation)
                    return .consumed
                }
            default:
                if dictation.mode == .toggle, !dictation.isFinishing,
                   let characters = event.characters,
                   let mark = VoiceKeyboardPunctuation.mark(for: characters, placed: dictation.marks.map(\.mark)) {
                    place(mark)
                    return .consumed
                }
            }
        }
        // Anything else is typing or a shortcut: the dictation ends here, with what
        // it has, and the key goes on to do what it always does.
        finishNow(because: "a key was pressed")
        return .notHandled
    }

    // MARK: Starting

    private func start(_ mode: Mode, client: IMKTextInput, host: VoiceTypingHost) {
        guard dictation == nil, !isRequestingPermission else { return }
        let anchor = CaretAnchor.rect(for: client)

        // A password field. macOS normally switches away from an input method
        // there, so this is a second lock on the same door.
        guard !environment.isSecureInput() else {
            show(.secureField, anchor: anchor)
            return
        }
        guard let configuration = environment.modelConfiguration() else {
            log.error("voice: the bundled speech model is missing")
            show(.modelMissing, anchor: anchor)
            return
        }

        switch environment.permission.state {
        case .granted:
            break
        case .denied:
            show(.microphoneDenied, anchor: anchor)
            return
        case .undetermined:
            // macOS puts up its prompt, which takes focus from the text field, so
            // the dictation cannot simply continue behind it. Once the answer is
            // in, the next press starts it.
            isRequestingPermission = true
            show(.requestingMicrophone, anchor: anchor)
            machine.reset()
            environment.permission.request { [weak self] granted in
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.isRequestingPermission = false
                    self.log.notice("voice: microphone \(granted ? "allowed" : "refused", privacy: .public)")
                    self.show(granted ? .microphoneAllowed : .microphoneDenied, anchor: nil)
                }
            }
            return
        }

        host.commitForVoice(client)

        nextDictation += 1
        let id = "dictation-\(nextDictation)"
        let capture = environment.makeCapture()
        let recognizer = environment.makeRecognizer()
        let dictation = Dictation(id: id, mode: mode, client: client, owner: host,
                                  capture: capture, recognizer: recognizer, now: environment.now())
        // Its text follows what is in the document now, unless the dictation
        // before it is still writing: then it follows that, once it is done.
        if closing == nil { giveText(to: dictation) }
        if mode == .hold, case .modifier? = machine.hold?.trigger {
            // A lone modifier key starts listening only once it has stayed down.
            dictation.pressedAt -= machine.effectiveHoldDelay
        }

        recognizer.onTranscript = { [weak self] id, transcript in
            DispatchQueue.main.async { self?.received(transcript, for: id) }
        }
        recognizer.onMarkAnchored = { [weak self] id, markID, afterWord in
            DispatchQueue.main.async { self?.anchored(markID, afterWord: afterWord, for: id) }
        }
        recognizer.onVoiceActivity = { [weak self] in
            DispatchQueue.main.async { self?.heardVoice(for: id) }
        }
        recognizer.onFinished = { [weak self] id in
            DispatchQueue.main.async { self?.recognizerFinished(id) }
        }
        recognizer.onFailure = { [weak self] id, failure in
            DispatchQueue.main.async { self?.recognizerFailed(failure, for: id) }
        }
        recognizer.onStreamingReady = { [weak self] ready in
            guard !ready else { return }
            DispatchQueue.main.async { self?.recognizerFailed(.noStreamingModel, for: id) }
        }
        capture.onSamples = { [weak recognizer] samples in recognizer?.append(samples) }
        capture.onLevel = { [weak self] level in
            DispatchQueue.main.async { self?.level(level, for: id) }
        }
        capture.onFailure = { [weak self] _ in
            DispatchQueue.main.async { self?.captureFailed(for: id) }
        }

        // The dictation's span is taken before the microphone opens and the model
        // loads, so everything from the first buffer on belongs to it.
        recognizer.begin(dictationID: id)
        recognizer.load(streaming: configuration)

        self.dictation = dictation
        dismissNotice()
        environment.indicator.show(.starting, anchor: anchor)
        startWatchdog()
        log.notice("voice: dictation started (\(mode == .hold ? "hold" : "toggle", privacy: .public)) as \(id, privacy: .public)")

        // The hardware is opened off the main thread (see `VoiceAudioCapture`), so
        // the answer usually comes back later. If the dictation has ended by then,
        // its `stop` is already queued behind this start.
        capture.start { [weak self] error in
            if Thread.isMainThread {
                self?.captureStarted(error, for: id)
            } else {
                DispatchQueue.main.async { self?.captureStarted(error, for: id) }
            }
        }
    }

    private func captureStarted(_ error: Error?, for id: String) {
        guard let error, let dictation = find(id) else { return }
        log.error("voice: capture did not start: \(String(describing: error), privacy: .public)")
        dictation.stopReason = "the microphone did not start"
        guard dictation === self.dictation else {
            end(dictation, commitTail: true)
            return
        }
        let anchor = CaretAnchor.rect(for: dictation.client)
        let noInput = (error as? VoiceAudioCapture.CaptureError) == .noInput
        end(dictation, commitTail: true)
        show(noInput ? .noMicrophone : .microphoneFailed, anchor: anchor)
    }

    // MARK: Recognition callbacks (main queue)

    /// A hypothesis from the recognizer. Internal so a test that must not suspend
    /// can hand one over directly.
    func received(_ transcript: VoiceTranscript, for id: String) {
        guard let dictation = find(id) else { return }
        dictation.recognized = transcript
        applyTranscript(of: dictation)
    }

    private func anchored(_ markID: Int, afterWord: Int, for id: String) {
        guard let dictation = find(id),
              let index = dictation.marks.firstIndex(where: { $0.id == markID }) else { return }
        dictation.marks[index].afterWord = afterWord
        applyTranscript(of: dictation)
    }

    private func heardVoice(for id: String) {
        guard let dictation, dictation.id == id else { return }
        dictation.lastVoiceAt = environment.now()
    }

    private func level(_ level: Float, for id: String) {
        guard let dictation, dictation.id == id else { return }
        if !dictation.isAudioFlowing {
            // The first buffer: only now is "Listening" true.
            dictation.isAudioFlowing = true
            dictation.lastVoiceAt = environment.now()
            if !dictation.isFinishing {
                environment.indicator.show(.listening, anchor: CaretAnchor.rect(for: dictation.client))
            }
        }
        environment.indicator.setLevel(level)
    }

    private func recognizerFinished(_ id: String) {
        guard let dictation = find(id) else { return }
        // The final transcript was published before this and is already in.
        end(dictation, commitTail: true)
    }

    private func recognizerFailed(_ failure: VoiceSessionFailure, for id: String) {
        guard let dictation = find(id) else { return }
        log.error("voice: recognition failed: \(failure.rawValue, privacy: .public)")
        dictation.stopReason = "recognition failed"
        guard dictation === self.dictation else {
            // The indicator is the next dictation's by now.
            end(dictation, commitTail: true)
            return
        }
        let anchor = CaretAnchor.rect(for: dictation.client)
        end(dictation, commitTail: true)
        show(failure == .audioOverflow ? .tooMuchAudio : .modelMissing, anchor: anchor)
    }

    private func captureFailed(for id: String) {
        guard let dictation, dictation.id == id else { return }
        let anchor = CaretAnchor.rect(for: dictation.client)
        dictation.stopReason = "the microphone failed"
        end(dictation, commitTail: true)
        show(.microphoneFailed, anchor: anchor)
    }

    // MARK: Text

    /// Writes a dictation's current transcript into its client: newly settled
    /// words are inserted, the tentative tail is marked. A dictation with no
    /// place in the text yet (the one before it is still writing) keeps what it
    /// has until it is given one.
    private func applyTranscript(of dictation: Dictation) {
        guard dictation.hasPlaceInText else { return }
        let merged = VoicePunctuation.merge(dictation.recognized, marks: dictation.marks)
        dictation.sequence += 1
        let snapshot = VoiceSessionSnapshot(
            seq: dictation.sequence,
            phase: merged.isFinal ? .idle : .listening,
            heartbeat: Date(),
            dictationID: dictation.id,
            transcript: merged,
            failure: nil
        )
        guard let step = dictation.reconciler.step(for: snapshot) else { return }
        let plan = VoiceMarkedTextPlan(step)
        let client = dictation.client
        if !plan.insert.isEmpty {
            client.insertText(plan.insert, replacementRange: Self.notFound)
        }
        if !plan.marked.isEmpty || (plan.insert.isEmpty && !step.currentText.isEmpty) {
            Self.mark(plan.marked, in: client)
        }
        dictation.reconciler.didApply(step)
        if dictation === self.dictation, !dictation.isFinishing, dictation.isAudioFlowing {
            // Keep the indicator with the text as it grows and wraps.
            environment.indicator.show(.listening, anchor: CaretAnchor.rect(for: client))
        }
    }

    private func place(_ mark: String) {
        guard let dictation else { return }
        dictation.nextMarkID += 1
        dictation.marks.append(.init(id: dictation.nextMarkID, mark: mark, afterWord: nil))
        // Pinned once the words spoken before it have been recognized.
        dictation.recognizer.anchorMark(id: dictation.nextMarkID)
        applyTranscript(of: dictation)
    }

    private static let notFound = NSRange(location: NSNotFound, length: 0)

    private static func mark(_ text: String, in client: IMKTextInput) {
        guard !text.isEmpty else {
            client.setMarkedText("", selectionRange: NSRange(location: 0, length: 0), replacementRange: notFound)
            return
        }
        // The tail keeps the space that separates it from the committed words (the
        // reconciler counts it as part of the tail). Only the word is underlined.
        let marked = NSMutableAttributedString(string: text)
        let leading = text.prefix(while: { $0.isWhitespace }).utf16.count
        marked.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue,
                            range: NSRange(location: leading, length: text.utf16.count - leading))
        client.setMarkedText(marked, selectionRange: NSRange(location: text.utf16.count, length: 0),
                             replacementRange: notFound)
    }

    // MARK: Ending

    /// Stop, the unhurried way: the microphone runs on for the post-roll so the
    /// last word is whole, the recognizer reads to the end, and the final text is
    /// committed when it reports back.
    private func finish(because reason: String) {
        guard let dictation, !dictation.isFinishing else { return }
        dictation.isFinishing = true
        dictation.stopReason = reason
        dictation.finishRequestedAt = environment.now()
        dictation.recognizer.finish(postRoll: true)
        environment.indicator.show(.finishing, anchor: CaretAnchor.rect(for: dictation.client))
        guard environment.usesTimers else { return }
        let id = dictation.id
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.postRollDuration) { [weak self] in
            self?.endPostRoll(for: id)
        }
    }

    /// Ends the post-roll now. For tests, which run without timers.
    func completePostRoll() {
        if let dictation { endPostRoll(for: dictation.id) }
    }

    /// The post-roll is over: close the microphone, and let the recognizer end at
    /// the audio it has rather than wait for more.
    private func endPostRoll(for id: String) {
        guard let dictation = find(id), !dictation.captureStopped else { return }
        dictation.captureStopped = true
        dictation.capture.stop()
        dictation.recognizer.finish(postRoll: false)
    }

    /// Stop at once, keeping everything heard: the tentative word is committed as
    /// it stands. For a key pressed mid-dictation, a commit from the host, or focus
    /// leaving, none of which can wait on the recognizer.
    private func finishNow(because reason: String) {
        guard let dictation else {
            if let closing { end(closing, commitTail: true) }
            return
        }
        dictation.stopReason = reason
        end(dictation, commitTail: true)
    }

    /// Escape: stop and drop the word still forming. Words already inserted stay;
    /// they are ordinary text by now.
    private func cancel(because reason: String) {
        guard let dictation else { return }
        dictation.stopReason = reason
        end(dictation, commitTail: false)
    }

    /// The one place a dictation ends, whichever of the two it is.
    private func end(_ dictation: Dictation, commitTail: Bool) {
        let isClosing = dictation === closing
        guard isClosing || dictation === self.dictation else { return }
        if isClosing {
            closing = nil
        } else {
            // The dictation before it writes first.
            if let closing { end(closing, commitTail: true) }
            self.dictation = nil
        }
        if self.dictation == nil {
            watchdog?.invalidate()
            watchdog = nil
        }
        if !dictation.captureStopped {
            dictation.captureStopped = true
            dictation.capture.stop()
        }
        dictation.recognizer.cancel()
        // Frees the model and zeroes the audio still in memory.
        dictation.recognizer.unload()

        let tail = dictation.reconciler.trackedText
        if !tail.isEmpty {
            if commitTail {
                dictation.client.insertText(tail, replacementRange: Self.notFound)
            } else {
                Self.mark("", in: dictation.client)
            }
        }
        let merged = VoicePunctuation.merge(dictation.recognized, marks: dictation.marks).text
        let written = !dictation.hasPlaceInText ? "" : commitTail ? merged : String(merged.dropLast(tail.count))
        dictation.reconciler.end()
        log.notice("voice: dictation ended after \(self.environment.now() - dictation.startedAt, format: .fixed(precision: 1), privacy: .public)s (\(dictation.stopReason, privacy: .public)), \(written.count, privacy: .public) characters written, \(dictation.id, privacy: .public)")

        if let next = self.dictation {
            // The one that took over: its text follows from here, and whatever
            // it has heard meanwhile goes in now.
            giveText(to: next)
            applyTranscript(of: next)
        } else {
            recentDictationTail = written.isEmpty ? nil : String(written.suffix(12))
            if !isClosing || !isShowingNotice { environment.indicator.hide() }
        }
    }

    // MARK: Clock

    private func scheduleMachineTimer() {
        machineTimer?.invalidate()
        machineTimer = nil
        guard environment.usesTimers, let interval = machine.tickInterval(at: environment.now()) else { return }
        let timer = Timer(timeInterval: interval, repeats: false) { [weak self] _ in
            self?.tickMachine()
        }
        RunLoop.main.add(timer, forMode: .common)
        machineTimer = timer
    }

    /// Steps the shortcut machine's clock. Internal so tests can step it by hand.
    func tickMachine() {
        let actions = machine.tick(
            at: environment.now(), flags: currentModifierFlags(), mouseDown: environment.isMouseDown())
        if !actions.isEmpty {
            // No event came with this, so it acts on the dictation's own client,
            // or, to start one, on the client the hold was pressed in.
            if let dictation, let host = dictation.owner as? VoiceTypingHost {
                perform(actions, client: dictation.client, host: host)
            } else if let client = lastClient, let host = lastHost {
                perform(actions, client: client, host: host)
            }
        }
        scheduleMachineTimer()
    }

    /// The modifiers down now: the system's answer when it gives real ones,
    /// otherwise what the last key event said. The events are complete while
    /// this input method has the field; a release it never sees ends with the
    /// field (deactivation resets the machine).
    private func currentModifierFlags() -> UInt {
        let polled = environment.modifierFlags()
        let modifiers = NSEvent.ModifierFlags([.command, .control, .option, .shift]).rawValue
        if !systemReportsModifiers, polled & modifiers != 0 {
            systemReportsModifiers = true
        }
        return systemReportsModifiers ? polled : eventFlags
    }

    private func startWatchdog() {
        watchdog?.invalidate()
        guard environment.usesTimers else { return }
        let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            self?.checkDictation()
        }
        RunLoop.main.add(timer, forMode: .common)
        watchdog = timer
    }

    /// Ends a dictation nothing else will: silence, a microphone that never
    /// delivered, a finish the recognizer did not answer, a field that became
    /// secure. Internal so tests can step it by hand.
    func checkDictation() {
        if let closing { endClosing(closing.id, ifPast: Self.handOverDeadline) }
        guard let dictation else { return }
        let now = environment.now()
        if environment.isSecureInput() {
            cancel(because: "the field became secure")
            return
        }
        if let requested = dictation.finishRequestedAt {
            if now - requested > VoiceSessionTiming.finishTimeout {
                finishNow(because: "the recognizer did not answer the stop")
            }
            return
        }
        if !dictation.isAudioFlowing {
            if now - dictation.startedAt > 3 {
                let anchor = CaretAnchor.rect(for: dictation.client)
                dictation.stopReason = "the microphone delivered nothing"
                end(dictation, commitTail: true)
                show(.microphoneFailed, anchor: anchor)
            }
            return
        }
        // Hands-free only: a held key says the user is still there.
        if dictation.mode == .toggle, now - dictation.lastVoiceAt > VoiceSessionTiming.silenceEndsDictation {
            log.notice("voice: silence ended the dictation")
            finish(because: "silence")
        }
    }

    // MARK: Notices

    private func show(_ notice: VoiceNotice, anchor: CGRect?) {
        noticeTimer?.invalidate()
        noticeTimer = nil
        environment.indicator.show(.notice(notice), anchor: anchor)
        isShowingNotice = true
        guard environment.usesTimers, let duration = notice.duration else { return }
        let timer = Timer(timeInterval: duration, repeats: false) { [weak self] _ in
            self?.dismissNotice()
        }
        RunLoop.main.add(timer, forMode: .common)
        noticeTimer = timer
    }

    private var isShowingNotice = false

    private func dismissNotice() {
        guard isShowingNotice, !isRequestingPermission else { return }
        isShowingNotice = false
        noticeTimer?.invalidate()
        noticeTimer = nil
        if dictation == nil { environment.indicator.hide() }
    }
}
