import Cocoa

/// Owns the one candidate panel.
///
/// IMK makes an `ObadhInputController` per text client, but only one is composing
/// at a time, so a single shared panel avoids a stack of stale windows as the user
/// moves between apps. The current composer is held weakly as `owner`; hides from
/// anyone else are ignored, so a controller being torn down cannot pull the panel
/// out from under the one that has taken over.
///
/// The panel is built on first use. A user whose autocorrect artifacts are missing,
/// or who only ever types words with no alternatives, never allocates a window.
///
/// Main-thread-confined, not thread-safe. InputMethodKit carries no actor
/// annotations, so its controller callbacks cannot be `@MainActor` overrides and
/// this cannot be a `@MainActor` type reached from them; the confinement rests on
/// IMK delivering those callbacks on the main thread, which is the only place
/// anything here is touched.
final class CandidateWindowController {
    nonisolated(unsafe) static let shared = CandidateWindowController()

    private var panel: CandidatePanel?
    private weak var owner: AnyObject?
    private var onSelect: ((Int) -> Void)?

    /// Set by dragging the grip. Holds the panel where it was dropped until the
    /// composition ends, then the next word goes back to following the caret.
    private var isPinned = false
    private var lastAnchor: CGRect?

    private init() {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(screenParametersChanged),
            name: NSApplication.didChangeScreenParametersNotification,
            object: nil
        )
    }

    // MARK: Presentation

    func show(
        candidates: [String],
        selectedIndex: Int,
        anchor: CGRect,
        owner: AnyObject,
        onSelect: @escaping (Int) -> Void
    ) {
        // Nothing to choose between: the marked text already shows the baseline,
        // so a one-cell bar would only repeat it. Turned off in Settings counts the
        // same way, and is checked here as well as at the fetch so a bar already on
        // screen when the setting flips cannot linger.
        guard ObadhPreferences.candidateBarEnabled, candidates.count > 1 else {
            hide(owner: owner)
            return
        }

        self.owner = owner
        self.onSelect = onSelect
        lastAnchor = anchor

        let panel = ensurePanel()
        panel.barView.candidates = candidates
        panel.barView.selectedIndex = selectedIndex

        let size = panel.barView.fittingBarSize
        guard size.width > 0, size.height > 0 else {
            hide(owner: owner)
            return
        }

        panel.setFrame(frame(for: size, anchor: anchor, current: panel.frame), display: true)
        panel.orderFrontRegardless()
    }

    func hide(owner: AnyObject) {
        guard self.owner == nil || self.owner === owner else { return }
        panel?.orderOut(nil)
        self.owner = nil
        onSelect = nil
        lastAnchor = nil
    }

    /// The composition ended (committed, cleared, or the client went away), so the
    /// panel goes away and any drag the user made is released.
    func endComposition(owner: AnyObject) {
        guard self.owner == nil || self.owner === owner else { return }
        isPinned = false
        hide(owner: owner)
    }

    // MARK: Geometry

    /// Keeps the dropped bottom-left corner while pinned, so a bar that grows or
    /// shrinks as candidates change stays anchored where the user put it.
    private func frame(for size: CGSize, anchor: CGRect, current: CGRect) -> CGRect {
        guard !isPinned else {
            return CGRect(origin: current.origin, size: size)
        }
        return CandidatePlacement.frame(
            anchor: anchor,
            size: size,
            visibleFrames: NSScreen.screens.map(\.visibleFrame)
        )
    }

    @objc private func screenParametersChanged() {
        // A display was added, removed, or resized. A pinned panel may now be
        // sitting on a display that no longer exists, so re-place it either way.
        guard let panel, panel.isVisible, let lastAnchor else { return }
        isPinned = false
        panel.setFrame(frame(for: panel.barView.fittingBarSize, anchor: lastAnchor, current: panel.frame), display: true)
    }

    // MARK: Panel

    private func ensurePanel() -> CandidatePanel {
        if let panel { return panel }
        let panel = CandidatePanel()
        panel.barView.onSelect = { [weak self] index in
            self?.onSelect?(index)
        }
        panel.barView.onDragFinished = { [weak self] in
            self?.isPinned = true
        }
        self.panel = panel
        return panel
    }
}
