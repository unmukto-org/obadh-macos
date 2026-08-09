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
/// `KeyboardComposer` so both clients behave the same: `transliterate` is ~0.001 ms
/// and runs inline on the keystroke, while one autocorrect traversal costs
/// milliseconds and is merged in later, off the keystroke path. `generation` is
/// bumped on every buffer change so a fetch that lands after the buffer moved on
/// is discarded rather than shown against the wrong token.
final class CompositionSession {
    private let engine: BanglaTypingEngine
    /// Read fresh each time rather than captured, so changing it in Settings
    /// applies to the very next keystroke without reloading the input method.
    private let candidateLimit: () -> Int

    private(set) var roman = ""
    /// Deterministic baseline first, then corrections. Empty when nothing is composed.
    private(set) var candidates: [String] = []
    private(set) var selectedIndex = 0
    private(set) var generation = 0

    init(
        engine: BanglaTypingEngine,
        candidateLimit: @escaping () -> Int = { ObadhPreferences.candidateCount }
    ) {
        self.engine = engine
        self.candidateLimit = candidateLimit
    }

    var isActive: Bool { !roman.isEmpty }

    /// What the marked text shows: always the deterministic transliteration, never
    /// the selected candidate, so the inline preview matches the engine and the bar
    /// is where alternatives live.
    var baseline: String { candidates.first ?? "" }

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

    /// Takes the text to insert and resets. Returns nil when nothing is composed.
    func takeCommit() -> String? {
        guard isActive else { return nil }
        let committed = selected
        clear()
        return committed
    }

    func clear() {
        roman.removeAll(keepingCapacity: true)
        candidates.removeAll(keepingCapacity: true)
        selectedIndex = 0
        generation &+= 1
    }

    private func refreshDeterministic() {
        generation &+= 1
        selectedIndex = 0
        guard isActive else {
            candidates.removeAll(keepingCapacity: true)
            return
        }
        let deterministic = engine.transliterate(roman)
        candidates = deterministic.isEmpty ? [] : [deterministic]
    }

    // MARK: Candidates

    /// Merges an autocorrect fetch behind the deterministic baseline. Dropped if the
    /// buffer moved on since the fetch was issued.
    func mergeCandidates(_ fetched: [String], generation: Int) {
        guard generation == self.generation, isActive, let deterministic = candidates.first else { return }

        var merged: [String] = [deterministic]
        var seen: Set<String> = [deterministic]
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

    // MARK: Selection

    func moveSelection(by delta: Int) {
        selectedIndex = CandidateSelection.moved(from: selectedIndex, by: delta, count: candidates.count)
    }

    func select(_ index: Int) {
        guard candidates.indices.contains(index) else { return }
        selectedIndex = index
    }
}
