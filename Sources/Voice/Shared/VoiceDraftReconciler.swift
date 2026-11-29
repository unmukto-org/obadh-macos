import Foundation

/// Turns the app's transcript snapshots into document edits, keyboard side.
///
/// The document holds, right before the cursor, the dictation's committed text
/// (already appended, never touched again) followed by a small tentative tail
/// (usually the last word, which the recognizer may still revise). Each update
/// replaces only that tail with whatever became committed plus the new tail. So
/// text is deleted only within the tail, a word or two at most, and committed text
/// can never be lost to a host that answers late or shows only part of the field.
///
/// This type is pure: it decides what the tail should read. On macOS the tail is
/// the client's marked text, and `VoiceMarkedTextPlan` turns a step into one
/// insert and one marked-text update. (obadh-ios applies steps with
/// `VoiceDraftWriter`, which edits a document proxy and is not copied here.)
struct VoiceDraftReconciler: Equatable, Codable {
    struct Step: Equatable {
        /// The tentative tail as it reads in the document now.
        let currentText: String
        /// What should replace it: newly committed text, then the new tail.
        let desiredText: String
        /// The tentative part of `desiredText` (its suffix) that stays tracked.
        let retainedText: String
        /// Committed characters (of the rendered dictation) after this step.
        let committedAfter: Int
        /// The dictation is complete and fully in the document after this step.
        let completesDictation: Bool
    }

    private(set) var dictationID: String?
    /// Optional for compatibility with pending trips saved before field binding.
    private(set) var documentIdentifier: UUID?
    /// The end of what preceded the cursor at `begin` (at most
    /// `contextAnchorScalars`). iOS can hand the same field a new
    /// document identifier across the trip to the app (seen on iOS 27), so this
    /// recognizes the field by its text instead. Nil for trips saved before it.
    private(set) var contextAnchor: String?
    /// Same length as obadh-ios's `VoiceDraftWriter.anchorScalars`.
    static let contextAnchorScalars = 48
    /// Separator before the first word, decided at `begin` from what precedes the
    /// cursor.
    private(set) var leadingSeparator = ""
    /// Characters of the rendered dictation (separator + text) already committed
    /// into the document.
    private(set) var committed = 0
    /// The tentative text currently in the document after the committed text.
    private(set) var trackedText = ""

    var isActive: Bool { dictationID != nil }

    mutating func begin(dictationID: String, contextBefore: String?, documentIdentifier: UUID? = nil) {
        self = VoiceDraftReconciler()
        self.dictationID = dictationID
        self.documentIdentifier = documentIdentifier
        contextAnchor = String(String.UnicodeScalarView((contextBefore ?? "").unicodeScalars.suffix(Self.contextAnchorScalars)))
        leadingSeparator = Self.separator(after: contextBefore ?? "")
    }

    /// Whether the host's current field is the one the dictation began in: the
    /// same document identifier, or, when only the identifier changed, the same
    /// text before the cursor. Nothing is written while the user speaks, so the
    /// same field still reads exactly as it did at `begin`.
    func isSameDestination(documentIdentifier current: UUID?, contextBefore: String?) -> Bool {
        if documentIdentifier == nil || documentIdentifier == current { return true }
        guard let contextAnchor else { return false }
        let context = contextBefore ?? ""
        if contextAnchor.isEmpty { return context.isEmpty }
        return context.unicodeScalars.suffix(contextAnchor.unicodeScalars.count).elementsEqual(contextAnchor.unicodeScalars)
    }

    /// Adopts the host's new identifier once `isSameDestination` has matched the
    /// field by its text, so later edits are checked against it.
    mutating func rebind(documentIdentifier current: UUID?) {
        documentIdentifier = current
    }

    mutating func end() {
        self = VoiceDraftReconciler()
    }

    /// The edit a snapshot calls for, or nil when there is nothing to do.
    func step(for snapshot: VoiceSessionSnapshot) -> Step? {
        guard let dictationID, snapshot.dictationID == dictationID else { return nil }
        let transcript = snapshot.transcript
        let rendered = render(transcript.text)
        let stable = transcript.stableLength > 0 ? render(String(transcript.stableText)).count : 0
        // Committed text only grows; a snapshot that claims less is out of date.
        let committedAfter = max(stable, committed)
        let desired = String(rendered.dropFirst(committed))
        let retained = String(rendered.dropFirst(committedAfter))
        let completes = transcript.isFinal && (snapshot.phase == .ready || snapshot.phase == .idle)
        if desired == trackedText, committedAfter == committed, !completes {
            return nil
        }
        return Step(
            currentText: trackedText,
            desiredText: desired,
            retainedText: retained,
            committedAfter: committedAfter,
            completesDictation: completes
        )
    }

    /// Record that `step` was applied to the document.
    mutating func didApply(_ step: Step) {
        committed = step.committedAfter
        trackedText = step.retainedText
        assert(step.desiredText.hasSuffix(step.retainedText))
    }

    /// The tail could not be verified for a while: the document no longer shows it
    /// before the cursor, which almost always means the cursor moved or the host
    /// changed the field. Nothing is deleted. The newly committed text is written at
    /// the cursor, wherever it now is (dropping it would lose speech), and tracking
    /// restarts from there. Returns what to insert.
    mutating func fallbackInsertion(for step: Step) -> String {
        let newlyCommitted = String(step.desiredText.prefix(step.committedAfter - committed))
        committed = step.committedAfter
        trackedText = ""
        return newlyCommitted
    }

    private func render(_ text: String) -> String {
        guard !text.isEmpty else { return "" }
        // A mark tapped before any word closes what was already in the field.
        return VoicePunctuation.startsAttachedLeft(text) ? text : leadingSeparator + text
    }

    /// A space when the cursor follows a word; nothing at the start of the field or
    /// after whitespace.
    static func separator(after context: String) -> String {
        guard let last = context.last else { return "" }
        return last.isWhitespace || last.isNewline ? "" : " "
    }
}
