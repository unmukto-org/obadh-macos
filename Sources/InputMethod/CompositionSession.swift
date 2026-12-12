import Foundation

/// The active token and its candidates. Owns the Roman buffer, the deterministic
/// transliteration shown as marked text, the candidate list behind it, and which
/// candidate is selected.
///
/// Index 0 is ALWAYS the deterministic baseline, and selection resets to 0 on
/// every buffer change. A user who never touches the arrow keys therefore commits
/// exactly what the engine's deterministic core produces, unchanged by anything
/// here — the candidate bar can only add choices, never alter the default.
///
/// The split between synchronous and merged candidates mirrors obadh-ios's
/// `KeyboardComposer` so both clients behave the same: the literal of the keys
/// (`obadh_transliterate_keys`) is microseconds and runs inline on the keystroke,
/// while the engine's ranking costs milliseconds and is merged in later, off the
/// keystroke path. `generation` is bumped on every buffer change so a fetch that
/// lands after the buffer moved on is discarded rather than shown against the
/// wrong token.
final class CompositionSession {
    private let engine: BanglaTypingEngine
    /// Read fresh each time rather than captured, so changing it in Settings
    /// applies to the very next keystroke without reloading the input method.
    private let candidateLimit: () -> Int

    private(set) var roman = ""
    /// What the engine makes of the buffer, kept apart from the bar's order: the
    /// marked text and everything that asks "what did they type" read this, so
    /// promoting a loanword to the front of the bar cannot change either.
    private(set) var deterministic = ""
    /// What the bar shows. The deterministic transliteration first, then corrections,
    /// except when a loanword is promoted. Empty when nothing is composed.
    private(set) var candidates: [String] = []
    private(set) var selectedIndex = 0
    private(set) var generation = 0

    /// The correction auto-insert moved the highlight onto, if any. Kept so a commit
    /// can tell whether the user let a correction stand or chose their own spelling
    /// back, which is the difference between weak and strong evidence for
    /// `LearnedWordStore`.
    private(set) var armedCorrection: String?

    /// A word space committed that is not what was typed: an armed correction or a
    /// promoted loanword. It is held as marked text, with its space, until the next
    /// key, so that a backspace can still put back what was typed.
    ///
    /// Held rather than inserted because an input method cannot rewrite text once
    /// it is committed: hosts ignore the replacement range (measured in TextEdit,
    /// all three IMK paths). Text that is still marked is ours to replace, so the
    /// undo is done before the commit instead of after it.
    struct HeldWord: Equatable {
        /// What space put in: the correction or the loanword.
        let word: String
        /// The deterministic transliteration of what was typed, which is what a
        /// backspace restores.
        let typed: String
        /// The Roman behind it, for `isLearnable`.
        let typedRoman: String

        /// What the held marked text shows and what finalizing it inserts.
        var inserted: String { word + " " }
    }

    private(set) var heldWord: HeldWord?

    init(
        engine: BanglaTypingEngine,
        candidateLimit: @escaping () -> Int = { ObadhPreferences.candidateCount }
    ) {
        self.engine = engine
        self.candidateLimit = candidateLimit
    }

    var isActive: Bool { !roman.isEmpty }

    /// Whether the active token is a word, rather than punctuation or bare digits.
    ///
    /// Two things use this. The fetch skips the corrections and the word frequency
    /// for a token with no letters in it, since no correction channel applies to
    /// one (the bar still fetches for it, which is how `:)` gets its emoji), and
    /// nothing letter-less is ever learned as a personal word.
    ///
    /// It began as a correctness fix: engine 0.9.0 answered `,` `.` `?` `!` `-`
    /// `()` and a lone `1` with অং, অ, অঃ, অফ behind the baseline, because its
    /// edit-distance channel ran on every baseline and the shortest lexicon words
    /// sit inside the edit radius of a one-character token. Engine 0.9.1 gates that
    /// channel on the baseline containing a Bangla letter, so those tokens now come
    /// back with no corrections at all (obadh_engine#34, verified here). This stays
    /// as the cheaper path, not as a workaround.
    ///
    /// The engine declined to return the literal Roman itself, on the grounds that
    /// what to show is the client's call, so `romanAlternative` below does it here.
    var isWordLike: Bool { roman.contains(where: \.isLetter) }

    /// Whether committing `committed` for the token `roman` says anything about a
    /// word the user means, and so belongs in `LearnedWordStore`.
    ///
    /// Both sides must have a letter. A token without one is punctuation or digits.
    /// A commit without one is an emoji picked for an emoticon: `:D` has a letter,
    /// 😄 does not, and an emoji is not a spelling to protect. Committing the Roman
    /// itself (the English behind a loanword, or a literal like `xD`) is not a
    /// Bangla word either. Nor is anything that begins with a combining mark, which
    /// no Bangla word does: `:D` committed as typed is ঃড, and measured, testing
    /// emoticons put ঃড in the store at a score of 2.4.
    static func isLearnable(_ committed: String, typedRoman roman: String) -> Bool {
        roman.contains(where: \.isLetter)
            && committed.contains(where: \.isLetter)
            && committed != roman
            && !beginsWithCombiningMark(committed)
    }

    private static func beginsWithCombiningMark(_ text: String) -> Bool {
        guard let first = text.unicodeScalars.first else { return false }
        return combiningMarks.contains(first.properties.generalCategory)
    }

    /// The deterministic transliteration: what a commit inserts unless the bar's
    /// selection moved, and what everything that asks "what did they type" reads.
    var baseline: String { deterministic }

    /// What the marked text shows: the deterministic transliteration, never the
    /// selected candidate, so the inline preview matches the engine and the bar is
    /// where alternatives live.
    ///
    /// Except when the transliteration begins with a combining mark, which is what
    /// a token starting with `:` `^` `qq` or `ng` gives (ঃ ঁ ং), and so every
    /// emoticon with eyes. Marked text that begins with a mark is broken in Chrome's
    /// rich editors (Reddit, Gmail, any contenteditable): the mark joins the space
    /// before it into one grapheme, the composition range snaps past it, and every
    /// update and the commit leave it behind. Measured on Chrome: `ami :D` committed
    /// as typed gave আমি ঃঃড, and picking 😄 gave আমি ঃ😄. A textarea was unaffected.
    /// The Roman shows instead: it is what was typed, it is what iOS previews for an
    /// emoticon, and if a host ever keeps the marked text itself, that is the text
    /// it keeps. Commit still inserts the baseline, as the bar shows.
    var markedText: String {
        Self.beginsWithCombiningMark(deterministic) ? roman : deterministic
    }

    private static let combiningMarks: Set<Unicode.GeneralCategory> = [
        .nonspacingMark, .spacingMark, .enclosingMark,
    ]

    /// The Roman the user typed, offered as a candidate when the engine turned it
    /// into something else and it is not a word.
    ///
    /// This is the only way to type a Latin digit, a colon or a dollar sign without
    /// switching input source. Measured against the engine: 14 non-letter characters
    /// transform (`$` `.` `:` `^` and `0`-`9`), the other 28 pass through untouched.
    /// So `10:30` becomes ১০:৩০ and `$5` becomes ৳৫ with no way back, while `,` `?`
    /// `-` `!` come out as themselves and have nothing worth offering. (Engine 0.9.2
    /// keeps a colon between digits literal, so a clock time only changes its digits
    /// now; the literal is still the only route to Latin ones.)
    ///
    /// Word-like tokens are excluded on purpose. Nobody wants Latin `amar` offered
    /// beside আমার, and a literal there would push a real correction out of the bar.
    /// (A smiley with a letter in it, `:D`, still gets its literal: the fetch puts it
    /// ahead of the smiley's emoji.)
    private var romanAlternative: String? {
        guard !isWordLike, !roman.isEmpty else { return nil }
        return deterministic == roman ? nil : roman
    }

    /// What committing right now inserts.
    var selected: String {
        candidates.indices.contains(selectedIndex) ? candidates[selectedIndex] : baseline
    }

    /// One extra over what is shown, so the deterministic entry never crowds a
    /// correction out of the bar.
    var fetchLimit: Int { candidateLimit() + 1 }

    // MARK: Buffer

    func append(_ character: Character) {
        roman.append(character)
        refreshDeterministic()
    }

    @discardableResult
    func deleteBackward() -> Bool {
        guard isActive else { return false }
        roman.removeLast()
        refreshDeterministic()
        return true
    }

    /// Space, when what it commits is not what was typed: holds the word instead of
    /// committing it (see `HeldWord`) and resets the composition. Returns nil, and
    /// changes nothing, when space would commit the typed word or one the user
    /// chose themselves, which commit as usual.
    func holdChangedWord() -> HeldWord? {
        guard isActive, !deterministic.isEmpty,
              let armed = armedCorrection, armed != deterministic,
              selected == armed else { return nil }
        let held = HeldWord(word: armed, typed: deterministic, typedRoman: roman)
        clear()
        heldWord = held
        return held
    }

    /// Takes the held word, whether it is about to be inserted as it is or undone.
    func takeHeldWord() -> HeldWord? {
        defer { heldWord = nil }
        return heldWord
    }

    /// Takes the text to insert and resets. Returns nil when nothing is composed.
    func takeCommit() -> String? {
        guard isActive else { return nil }
        let committed = selected
        clear()
        return committed
    }

    func clear() {
        roman.removeAll(keepingCapacity: true)
        deterministic.removeAll(keepingCapacity: true)
        candidates.removeAll(keepingCapacity: true)
        selectedIndex = 0
        armedCorrection = nil
        generation &+= 1
    }

    private func refreshDeterministic() {
        generation &+= 1
        selectedIndex = 0
        // The buffer changed, so any armed correction was for the old word. It is
        // re-resolved when this keystroke's fetch lands.
        armedCorrection = nil
        guard isActive else {
            // Backspace emptied the buffer. The marked text is drawn from
            // `deterministic`, so leaving it set re-marks the last letter instead of
            // clearing it, and the next backspace, no longer ours, reaches the host
            // as a literal \u{08} committed in its place.
            deterministic.removeAll(keepingCapacity: true)
            candidates.removeAll(keepingCapacity: true)
            return
        }
        deterministic = engine.literal(forKeys: roman)
        candidates = deterministic.isEmpty ? [] : [deterministic]
        if let literal = romanAlternative {
            candidates.append(literal)
        }
    }

    // MARK: Candidates

    /// Merges a fetch (a smiley's literal and emoji, then the engine's ranked
    /// candidates in its order) behind the deterministic baseline. Dropped if the
    /// buffer moved on since the fetch was issued.
    func mergeCandidates(_ fetched: [String], generation: Int) {
        guard generation == self.generation, isActive, !deterministic.isEmpty else { return }

        // The Roman literal stays where the keystroke put it. A fetch for `10:30`
        // returns only ১০:৩০, so rebuilding from the fetch alone would take away
        // the one way to type Latin digits.
        var merged: [String] = [deterministic]
        if let literal = romanAlternative { merged.append(literal) }
        var seen = Set(merged)
        for text in fetched where !text.isEmpty {
            guard seen.insert(text).inserted else { continue }
            merged.append(text)
            if merged.count == candidateLimit() { break }
        }

        // Selection is by text, not index: the user may have stepped off the
        // baseline in the milliseconds the fetch took, and the merge must not move
        // the highlight out from under them.
        let previouslySelected = candidates.indices.contains(selectedIndex) ? candidates[selectedIndex] : nil
        candidates = merged
        selectedIndex = previouslySelected.flatMap { merged.firstIndex(of: $0) } ?? 0
    }

    // MARK: Auto-insert

    /// Take the fetch's corrections into account: promote an English word to the
    /// front of the bar, or move the highlight onto a correction the gate trusts,
    /// so the bar shows what space is about to insert.
    ///
    /// `allowsTypoCorrection` is the Settings toggle. It gates the typo gate only:
    /// an English word spelled in Bangla is not a correction of a mistake, so it is
    /// offered whenever the bar is on.
    ///
    /// The highlight is the whole mechanism: it already means "this is what commits",
    /// so arming a correction is nothing more than pointing it somewhere else, and
    /// the user takes it back with one press of the left arrow.
    ///
    /// Two things it will not do. It never moves a highlight the user has already
    /// moved, so a fetch landing late cannot pull the choice out from under them.
    /// And it only ever arms a word the bar is actually showing, so the highlight
    /// can never point at something invisible.
    func applyCorrections(
        baselineFrequency: UInt64,
        corrections: [DetailedCorrection],
        allowsTypoCorrection: Bool,
        isProtected: (String) -> Bool
    ) {
        armedCorrection = nil
        guard selectedIndex == 0, !deterministic.isEmpty else { return }
        let baseline = deterministic
        guard !isProtected(baseline) else { return }

        // An English word typed in Roman goes to the front of the bar, with the
        // English itself right behind it, because that is the pair the user is
        // choosing between: `school` means স্কুল or the word school, and never
        // সছঅল, which is what transliterating it letter by letter produces.
        if let loanword = corrections.first,
           AutoInsertGate.isTrustedLoanword(
               loanword,
               baselineFrequency: baselineFrequency,
               isProtected: isProtected(loanword.text)
           ) {
            promote(loanword.text)
            return
        }

        guard allowsTypoCorrection else { return }
        guard AutoInsertGate.allowsCorrection(ofTyped: roman) else { return }
        guard let top = corrections.first(where: { $0.text != baseline }) else { return }
        guard AutoInsertGate.shouldAutoInsert(
            baselineFrequency: baselineFrequency,
            correction: top,
            isProtected: isProtected(top.text)
        ) else { return }
        guard let index = candidates.firstIndex(of: top.text) else { return }

        selectedIndex = index
        armedCorrection = top.text
    }

    /// Puts `text` first, the Roman the user typed second, and everything the bar
    /// already had after them, the deterministic transliteration included: nothing
    /// is taken away, it is the order that changes.
    private func promote(_ text: String) {
        var promoted = [text, roman]
        var seen = Set(promoted)
        for candidate in candidates where seen.insert(candidate).inserted {
            promoted.append(candidate)
        }
        candidates = Array(promoted.prefix(max(candidateLimit(), 2)))
        selectedIndex = 0
        armedCorrection = text
    }

    // MARK: Selection

    func moveSelection(by delta: Int) {
        selectedIndex = CandidateSelection.moved(from: selectedIndex, by: delta, count: candidates.count)
    }

    func select(_ index: Int) {
        guard candidates.indices.contains(index) else { return }
        selectedIndex = index
    }
}
