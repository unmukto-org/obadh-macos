import Cocoa
import InputMethodKit

/// The per-client input controller. IMK instantiates one of these for each text
/// client (Notes, Safari, …) and drives it on the main thread. It owns the
/// composition state for that client; all engine state (handles, locks) lives in
/// the shared `ObadhBridgeClient`, so a controller staying thin is cheap to
/// create/destroy as the user switches input methods.
///
/// The deterministic transliteration is shown as marked (underlined) text and
/// committed on space/return. The candidate bar sits behind that: it offers the
/// engine's ranked candidates, but selection always starts on the deterministic
/// word, so typing that never touches an arrow key commits exactly that word unless
/// auto-insert armed a correction the bar shows.
///
/// Everything here runs on the main thread, because that is where IMK delivers
/// controller callbacks. InputMethodKit carries no actor annotations, so this is a
/// documented contract rather than one the compiler checks; the hops off the main
/// thread are the model's one-time open and the ranking fetch, which comes straight
/// back before it touches any state.
@objc(ObadhInputController)
final class ObadhInputController: IMKInputController {
    private let engine = ObadhBridgeClient.shared
    private lazy var session = CompositionSession(engine: engine)

    /// Ranking costs milliseconds per word, so it runs here rather than on the
    /// keystroke, and so does the model's one-time open. Serial, so fetches stay in
    /// order and at most one runs at a time.
    private static let candidateQueue = DispatchQueue(
        label: "org.unmukto.inputmethod.obadh.candidates",
        qos: .userInitiated
    )

    /// The last caret rect a host actually reported, reused when it stops answering
    /// mid-composition. Nothing is shown until a host answers at least once.
    private var lastCaretAnchor: CGRect?

    /// Words the user has shown they mean, which auto-insert must leave alone.
    private let learnedWords = LearnedWordStore()

    /// The committed text before the word being typed, read from the host when the
    /// word begins. The text before a word does not change while it is typed, so
    /// one read serves every keystroke of it.
    private var wordContext = ""

    private var notFound: NSRange { NSRange(location: NSNotFound, length: 0) }

    // MARK: Lifecycle

    override func activateServer(_ sender: Any!) {
        super.activateServer(sender)
        // Idempotent: opens the model files once, on the candidate queue, so the
        // first activation never waits on them. Typing needs no model (the marked
        // text comes from the keys alone), and every fetch queues behind the open.
        let engine = self.engine
        Self.candidateQueue.async { engine.openModel(in: .main) }
        // Before anything below writes to the preferences: whether this Obadh was
        // updated from one without voice typing is read from what an earlier
        // version left there. If so, the user is told once, at a pause.
        WhatsNewPresenter.shared.inputMethodActivated(isBusy: isBusyTyping)
        // At most once a day, and only a preferences read when not due. The check
        // itself runs in Obadh Updater, never in this process.
        UpdaterLauncher.checkIfDue()
        // Voice typing's settings, and its shortcuts checked against the system's
        // as they are now. Throttled; a preferences read when nothing changed.
        VoiceTypingCoordinator.shared.refreshShortcuts()
    }

    /// Key downs, as always, plus modifier changes while voice typing can use them:
    /// holding a modifier key to talk is seen only through these. With voice typing
    /// off this is exactly what InputMethodKit sends by default.
    override func recognizedEvents(_ sender: Any!) -> Int {
        var events: NSEvent.EventTypeMask = .keyDown
        if VoiceTypingCoordinator.shared.wantsModifierEvents { events.insert(.flagsChanged) }
        return Int(events.rawValue)
    }

    override func deactivateServer(_ sender: Any!) {
        // A dictation into this field ends with it, keeping what was heard.
        VoiceTypingCoordinator.shared.clientDidDeactivate(owner: self)
        WhatsNewPresenter.shared.inputMethodDeactivated()
        commitActive(sender)
        CandidateWindowController.shared.endComposition(owner: self)
        super.deactivateServer(sender)
    }

    /// A word is being typed or dictated in this field right now.
    private var isBusyTyping: () -> Bool {
        { [weak self] in
            guard let self else { return false }
            return self.session.isActive || self.session.heldWord != nil || VoiceTypingCoordinator.shared.isDictating
        }
    }

    override func commitComposition(_ sender: Any!) {
        VoiceTypingCoordinator.shared.commitDictation(owner: self)
        commitActive(sender)
    }

    // MARK: Menu

    /// The menu under the input source in the menu bar. One item: everything it
    /// could hold is in the settings window, and a duplicate toggle here would be a
    /// second place for the same switch to disagree with itself. A second item
    /// appears only while an update is waiting, which is the one thing worth
    /// interrupting that rule for: it is how someone who declined notifications
    /// still finds out.
    ///
    /// `Settings…` rather than `Preferences…` because that is what macOS has called
    /// it since Ventura, and because the system's own item three rows below in this
    /// same menu reads `Open Keyboard Settings…`. No icon: the only glyphs in that
    /// menu belong to the panels their items open.
    ///
    /// The action is IMK's own `showPreferences:`, which is the selector Text Input
    /// Services routes from this menu.
    override func menu() -> NSMenu! {
        let menu = NSMenu(title: "Obadh")
        let settings = NSMenuItem(
            title: "Settings…",
            action: #selector(showPreferences(_:)),
            keyEquivalent: ""
        )
        settings.target = self
        menu.addItem(settings)
        // Voice typing, while it is on: a way to start it that needs no shortcut,
        // and the one thing about its shortcuts worth interrupting for.
        let voice = VoiceTypingCoordinator.shared
        if voice.isAvailable {
            let item = NSMenuItem(
                title: voice.isDictating ? "Stop Voice Typing" : "Start Voice Typing",
                action: #selector(toggleVoiceTyping(_:)),
                keyEquivalent: ""
            )
            item.target = self
            menu.addItem(item)
            if voice.shortcutStatus.hasConflict {
                let conflict = NSMenuItem(
                    title: "Voice Shortcut Conflict…",
                    action: #selector(showPreferences(_:)),
                    keyEquivalent: ""
                )
                conflict.target = self
                menu.addItem(conflict)
            }
        }
        if let version = UpdaterLauncher.availableUpdate {
            let update = NSMenuItem(
                title: "Update Obadh to \(version)…",
                action: #selector(showUpdater(_:)),
                keyEquivalent: ""
            )
            update.target = self
            menu.addItem(update)
        }
        return menu
    }

    override func showPreferences(_ sender: Any!) {
        SettingsWindowController.shared.show()
    }

    @objc private func showUpdater(_ sender: Any?) {
        UpdaterLauncher.showUpdater()
    }

    @objc private func toggleVoiceTyping(_ sender: Any?) {
        guard let client = client() else { return }
        VoiceTypingCoordinator.shared.toggleFromMenu(client: client, host: self)
    }

    // MARK: Input

    override func handle(_ event: NSEvent!, client sender: Any!) -> Bool {
        guard let event, let client = sender as? IMKTextInput else { return false }

        // Voice typing sees every event first: its shortcuts, and while it is
        // listening, the keys that punctuate or end the dictation.
        switch VoiceTypingCoordinator.shared.handle(event, client: client, host: self) {
        case .consumed: return true
        case .passThrough: return false
        case .notHandled: break
        }
        guard event.type == .keyDown else { return false }

        // A word space changed is still held as marked text (see `HeldWord`). A
        // plain backspace puts back what was typed; any other key keeps the word
        // and then does what it always does.
        if session.heldWord != nil {
            if event.keyCode == 51,
               event.modifierFlags.intersection([.command, .control, .option]).isEmpty {
                undoHeldWord(client)
                return true
            }
            releaseHeldWord(into: client)
        }

        // Control-N / Control-P step through candidates, as they do in the system
        // input methods. Checked before the shortcut flush below, which every other
        // Command/Control combo takes.
        if event.modifierFlags.intersection([.command, .control, .option]) == .control,
           session.candidates.count > 1,
           let character = event.charactersIgnoringModifiers?.lowercased(),
           character == "n" || character == "p" {
            moveSelection(by: character == "n" ? 1 : -1, client: client)
            return true
        }

        // Command/Control combos are shortcuts — flush and let them through.
        if !event.modifierFlags.intersection([.command, .control]).isEmpty {
            commit(into: client)
            return false
        }

        switch event.keyCode {
        case 51: // backspace
            guard session.isActive else { return false }
            session.deleteBackward()
            refresh(client)
            return true

        case 53: // escape
            guard session.isActive else { return false }
            clear(client)
            return true

        case 123, 124, 125, 126: // left, right, down, up
            guard session.isActive else { return false }
            // While there is something to choose between, the arrows belong to the
            // candidate bar. Left/up step back, right/down step forward, so both the
            // horizontal reading of the bar and the vertical habit from other input
            // methods work.
            guard session.candidates.count > 1 else {
                // Nothing to choose between, so the arrow is the host's. Commit
                // first: leaving marked text behind while the host moves its caret
                // strands the composition away from the cursor.
                commit(into: client)
                return false
            }
            let backward = event.keyCode == 123 || event.keyCode == 126
            moveSelection(by: backward ? -1 : 1, client: client)
            return true

        case 48: // tab
            guard session.isActive else { return false }
            guard session.candidates.count > 1 else {
                commit(into: client)
                return false
            }
            moveSelection(by: event.modifierFlags.contains(.shift) ? -1 : 1, client: client)
            return true

        case 49, 36, 76: // space, return, keypad-enter
            guard session.isActive else { return false }
            if event.keyCode == 49, holdChangedWord(client) { return true }
            commit(into: client, trailing: event.keyCode == 49 ? " " : "\n")
            return true

        default:
            // The whole token feeds the engine, which owns the entire scheme — letters,
            // digits, and the symbol keys (. : , ` ^ $) — and passes through whatever it
            // doesn't map, so committed output matches the web playground exactly.
            // This is also why the number keys do not pick candidates: `sonkha1`
            // transliterates to সনখা১, so a digit is input, not a selection.
            // Whitespace commits the token (space/return are handled above); anything
            // that isn't a single character flushes and passes through.
            guard let scalar = event.characters?.unicodeScalars.first,
                  event.characters?.count == 1,
                  !CharacterSet.whitespacesAndNewlines.contains(scalar) else {
                if session.isActive { commit(into: client) }
                return false
            }
            if !session.isActive {
                if VoiceTypingCoordinator.shared.needsSpaceBeforeTypedWord(Character(scalar), client: client) {
                    // The first word typed straight after dictated text.
                    client.insertText(" ", replacementRange: notFound)
                }
                // Only with the bar on, which is the only thing a context is for:
                // with it off there is no fetch, and no reason to ask the host.
                wordContext = ObadhPreferences.candidateBarEnabled ? CommittedContext.before(in: client) : ""
            }
            session.append(Character(scalar))
            refresh(client)
            return true
        }
    }

    // MARK: Composition

    /// Marked text plus the candidate bar, after any change to the buffer.
    ///
    /// The bar is deliberately NOT touched here. Synchronously there is only ever
    /// the deterministic word, so updating now would hide the bar and the fetch
    /// would show it again a few milliseconds later. Ordering a window out and back
    /// in cannot be synchronised to a frame, so that pair costs at least one frame
    /// of absence and reads as a flash on every keystroke. Letting the previous
    /// candidates stand until the new ones arrive gives the bar exactly one change
    /// per keystroke, and the stale spell is shorter than a frame.
    ///
    /// The marked text is still updated immediately: that is the inline preview,
    /// and it has to track the keystroke.
    private func refresh(_ client: IMKTextInput) {
        updateMarkedText(client)
        guard session.isActive else {
            CandidateWindowController.shared.endComposition(owner: self)
            return
        }
        guard session.isWordLike || ObadhPreferences.candidateBarEnabled else {
            // With the bar off there is no fetch for a token with no letters in it.
            // The session has already put the Roman literal beside the baseline
            // where the engine changed it (2011 beside ২০১১), so show that now
            // rather than waiting on a fetch that is not coming.
            presentCandidates(client)
            return
        }
        // With the bar on, letterless tokens are fetched like words, because that
        // is where an emoticon's emoji comes from (`:)` gives 😃). The literal is
        // kept through the merge, so it still arrives, in the fetch's single update.
        requestCandidates()
    }

    private func updateMarkedText(_ client: IMKTextInput) {
        // The marked text shows the deterministic word, never the selected
        // candidate: the inline preview is what the engine produces, and the bar is
        // where the alternatives live. (Or the Roman, when the word would begin with
        // a combining mark; see `markedText`.)
        mark(session.markedText, in: client)
    }

    private func mark(_ text: String, in client: IMKTextInput) {
        guard !text.isEmpty else {
            client.setMarkedText("", selectionRange: NSRange(location: 0, length: 0), replacementRange: notFound)
            return
        }
        let marked = NSAttributedString(string: text, attributes: [
            .underlineStyle: NSUnderlineStyle.single.rawValue
        ])
        client.setMarkedText(
            marked,
            selectionRange: NSRange(location: text.utf16.count, length: 0),
            replacementRange: notFound
        )
    }

    private func moveSelection(by delta: Int, client: IMKTextInput) {
        session.moveSelection(by: delta)
        presentCandidates(client)
    }

    private func commitActive(_ sender: Any!) {
        guard let client = sender as? IMKTextInput else { return }
        commit(into: client)
    }

    private func commit(into client: IMKTextInput, trailing: String = "") {
        // A held word goes in first, so a focus change or a shortcut never loses it.
        releaseHeldWord(into: client)
        let typed = session.baseline
        let wasArmed = session.armedCorrection != nil
        // What they typed in Roman, so committing it as itself (the English behind a
        // promoted loanword, or a literal like 2011) is not mistaken for a Bangla
        // word worth learning.
        // Captured before the commit clears it. Punctuation and bare digits are not
        // words and must not enter the learned store: measured, committing a comma
        // three times put "," in it and pushed it over the protection threshold,
        // which then shows up in the Learned words count in Settings. Nor must an
        // emoji picked for an emoticon. `isLearnable` holds all three rules.
        let typedRoman = session.roman
        guard let committed = session.takeCommit() else {
            if !trailing.isEmpty { client.insertText(trailing, replacementRange: notFound) }
            return
        }
        let inserted = committed + trailing
        client.insertText(inserted, replacementRange: notFound)

        // Letting a correction stand teaches nothing, but choosing your own spelling
        // back over one that was offered is the strong signal: it is the user saying
        // "no, I meant this". The arrow keys before space are one place word
        // protection is earned; backspace on a held word is the other.
        if CompositionSession.isLearnable(committed, typedRoman: typedRoman) {
            learn(committed, keep: wasArmed && committed == typed)
        }
        CandidateWindowController.shared.endComposition(owner: self)
        WhatsNewPresenter.shared.quietMoment(isBusy: isBusyTyping)
    }


    // MARK: Held word

    /// Space on a word auto-insert changed: show it, with its space, as marked text
    /// rather than committing it, so the next backspace can still take it back.
    /// False when space should commit as usual.
    private func holdChangedWord(_ client: IMKTextInput) -> Bool {
        guard let held = session.holdChangedWord() else { return false }
        mark(held.inserted, in: client)
        CandidateWindowController.shared.endComposition(owner: self)
        return true
    }

    /// The user kept the word: insert it, with its space, as an ordinary commit.
    private func releaseHeldWord(into client: IMKTextInput) {
        guard let held = session.takeHeldWord() else { return }
        client.insertText(held.inserted, replacementRange: notFound)
        if CompositionSession.isLearnable(held.word, typedRoman: held.typedRoman) {
            learn(held.word, keep: false)
        }
    }

    /// Backspace right after space changed a word: what was typed goes in instead,
    /// without the space, as a native undo leaves it, and that spelling is kept from
    /// auto-insert from now on. Only this first backspace undoes; the next one is
    /// the host's.
    private func undoHeldWord(_ client: IMKTextInput) {
        guard let held = session.takeHeldWord() else { return }
        client.insertText(held.typed, replacementRange: notFound)
        if CompositionSession.isLearnable(held.typed, typedRoman: held.typedRoman) {
            learn(held.typed, keep: true)
        }
    }

    /// Record that the user meant this word, so auto-insert stops correcting it.
    ///
    /// Off the main thread: `isLexiconWord` reads the lexicon, which is opened on
    /// the candidate queue, and the space key must not wait on it.
    private func learn(_ word: String, keep: Bool) {
        guard !word.isEmpty else { return }
        let engine = self.engine
        let store = learnedWords
        Self.candidateQueue.async {
            if keep {
                // An explicit rejection always protects, whether or not the lexicon
                // knows the word. obadh-ios gates both signals behind isLexiconWord,
                // which quietly loses this case: মানুস IS a lexicon entry, and rare
                // lexicon entries are exactly what the frequency-ratio rule corrects,
                // so "leave my spelling alone" has to be honoured for them too.
                // Verified: without this, rejecting মানুস protected nothing.
                store.reinforce(word, signal: .explicitKeep)
                return
            }
            // The weak signal is only worth recording for words the lexicon does not
            // know, or the store fills up with words that were never at risk.
            guard !engine.isLexiconWord(word) else { return }
            store.reinforce(word, signal: .commit)
        }
    }

    private func clear(_ client: IMKTextInput) {
        session.clear()
        client.setMarkedText("", selectionRange: NSRange(location: 0, length: 0), replacementRange: notFound)
        CandidateWindowController.shared.endComposition(owner: self)
    }

    // MARK: Candidates

    private func presentCandidates(_ client: IMKTextInput) {
        // Nothing to choose between, so there is no bar to place. Bail before the
        // caret query, which is a round trip to the host app on every keystroke.
        guard session.candidates.count > 1 else {
            CandidateWindowController.shared.hide(owner: self)
            return
        }
        if let anchor = CaretAnchor.rect(for: client) { lastCaretAnchor = anchor }
        // No host has told us where the caret is, so there is nowhere honest to put
        // the bar. Better to show nothing than to park it in a screen corner.
        guard let anchor = lastCaretAnchor else {
            CandidateWindowController.shared.hide(owner: self)
            return
        }
        CandidateWindowController.shared.show(
            candidates: session.candidates,
            selectedIndex: session.selectedIndex,
            anchor: anchor,
            owner: self
        ) { [weak self] index in
            self?.selectFromBar(index, client: client)
        }
    }

    private func selectFromBar(_ index: Int, client: IMKTextInput) {
        session.select(index)
        commit(into: client)
    }

    /// Fetches the ranked candidates off the keystroke path. The result is merged
    /// only if the buffer has not moved on, so a slow fetch cannot show candidates
    /// for a token the user has already finished.
    private func requestCandidates() {
        // Turned off in Settings, so skip the ranking entirely rather than fetching
        // candidates for a bar that will not be shown.
        guard ObadhPreferences.candidateBarEnabled else { return }
        let roman = session.roman
        let generation = session.generation
        let limit = session.fetchLimit
        let baseline = session.baseline
        let context = wordContext
        let isWordLike = session.isWordLike
        // The typo gate is behind the Settings toggle; loanword promotion is not, so
        // the corrections themselves are fetched whenever the bar is on.
        let allowsTypoCorrection = ObadhPreferences.autoInsertActive
        let engine = self.engine
        // IMK confines this controller to the main thread, and the only touch of it
        // below is back on the main queue, so handing the reference across is safe.
        nonisolated(unsafe) let controller = self

        Self.candidateQueue.async {
            let fetch = CandidateFetch.run(
                engine: engine, roman: roman, baseline: baseline,
                context: context, limit: limit, isWordLike: isWordLike
            )
            DispatchQueue.main.async {
                controller.mergeCandidates(
                    fetch.candidates,
                    generation: generation,
                    baselineFrequency: fetch.baselineFrequency,
                    corrections: fetch.corrections,
                    allowsTypoCorrection: allowsTypoCorrection
                )
            }
        }
    }

    /// The single point where the bar changes during a composition. An empty fetch
    /// is not skipped: it is how the bar learns there is nothing left to offer and
    /// takes itself down, rather than sitting there showing the previous word's
    /// candidates.
    private func mergeCandidates(
        _ fetched: [String],
        generation: Int,
        baselineFrequency: UInt64,
        corrections: [DetailedCorrection],
        allowsTypoCorrection: Bool
    ) {
        guard generation == session.generation, session.isActive else { return }
        session.mergeCandidates(fetched, generation: generation)
        if !corrections.isEmpty {
            session.applyCorrections(
                baselineFrequency: baselineFrequency,
                corrections: corrections,
                allowsTypoCorrection: allowsTypoCorrection,
                isProtected: { learnedWords.isProtected($0) }
            )
        }
        guard let client = client() else { return }
        presentCandidates(client)
    }
}

extension ObadhInputController: VoiceTypingHost {
    /// Dictated text starts after whatever was being typed, held word included.
    func commitForVoice(_ client: IMKTextInput) {
        commit(into: client)
    }
}
