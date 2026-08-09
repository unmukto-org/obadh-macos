import Cocoa

/// The window the candidate bar lives in.
///
/// The input method process runs `LSBackgroundOnly`, so its activation policy is
/// `.prohibited`: it can put windows on screen but can never be activated. A
/// non-activating panel that refuses key and main status is what that leaves, and
/// it is also what we want — every keystroke has to keep reaching the host app's
/// text field and, through it, `ObadhInputController`.
final class CandidatePanel: NSPanel {
    let barView = CandidateBarView()

    /// Corner radius of the panel chrome. Matches a system menu.
    private static let cornerRadius: CGFloat = 9

    init() {
        super.init(
            contentRect: CGRect(x: 0, y: 0, width: 1, height: 1),
            styleMask: [.nonactivatingPanel, .borderless],
            backing: .buffered,
            defer: true
        )

        isFloatingPanel = true
        // Above ordinary and floating windows, which is where a menu sits.
        level = .popUpMenu
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        // canJoinAllSpaces so the bar follows the caret across spaces;
        // fullScreenAuxiliary so it shows over a full-screen app; stationary so
        // Mission Control does not drag it around; ignoresCycle to stay out of the
        // window cycle.
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]

        let backdrop = NSVisualEffectView()
        backdrop.material = .menu
        backdrop.blendingMode = .behindWindow
        backdrop.state = .active
        backdrop.wantsLayer = true
        backdrop.layer?.cornerRadius = Self.cornerRadius
        backdrop.layer?.masksToBounds = true
        backdrop.autoresizingMask = [.width, .height]

        barView.translatesAutoresizingMaskIntoConstraints = false
        backdrop.addSubview(barView)
        contentView = backdrop
        NSLayoutConstraint.activate([
            barView.leadingAnchor.constraint(equalTo: backdrop.leadingAnchor),
            barView.trailingAnchor.constraint(equalTo: backdrop.trailingAnchor),
            barView.topAnchor.constraint(equalTo: backdrop.topAnchor),
            barView.bottomAnchor.constraint(equalTo: backdrop.bottomAnchor),
        ])
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}
