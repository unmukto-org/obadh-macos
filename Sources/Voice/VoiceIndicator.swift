import Cocoa

/// Shows that the microphone is live, next to the caret.
///
/// One small panel, the same kind as the candidate bar and for the same reason:
/// the input method can never be activated, and nothing it shows may take a
/// keystroke from the app being typed into. While listening it shows a microphone
/// and a level meter that moves with the voice, in Obadh's own accent; otherwise a
/// short line of text. A problem is orange, with a struck-through microphone or a
/// lock, so it is told from listening by shape as well as colour.
/// macOS adds its own orange microphone dot in the menu bar, which this does not
/// replace.
///
/// Main-thread-confined, like the candidate bar's controller.
final class VoiceIndicatorController: VoiceIndicating, @unchecked Sendable {
    static let shared = VoiceIndicatorController()

    private var panel: VoiceIndicatorPanel?
    private var lastAnchor: CGRect?
    private var state: VoiceIndicatorState?

    private init() {}

    // The coordinator calls these from InputMethodKit's callbacks and from main
    // queue hops, which are the main thread but carry no actor annotation.
    // `assumeIsolated` states that, and traps if it is ever untrue.

    func show(_ state: VoiceIndicatorState, anchor: CGRect?) {
        MainActor.assumeIsolated {
            let panel = ensurePanel()
            if let anchor { lastAnchor = anchor }
            if self.state != state {
                self.state = state
                panel.indicatorView.state = state
                announce(state)
            }
            let size = panel.indicatorView.fittingSize
            panel.setFrame(Self.frame(size: size, anchor: anchor ?? lastAnchor), display: true)
            panel.orderFrontRegardless()
        }
    }

    func setLevel(_ level: Float) {
        MainActor.assumeIsolated {
            guard state == .listening else { return }
            panel?.indicatorView.level = CGFloat(level)
        }
    }

    func hide() {
        MainActor.assumeIsolated {
            state = nil
            lastAnchor = nil
            panel?.orderOut(nil)
        }
    }

    /// VoiceOver says what the indicator shows: that it is listening, and any
    /// notice.
    @MainActor private func announce(_ state: VoiceIndicatorState) {
        let text: String
        switch state {
        case .listening: text = "Listening"
        case .notice(let notice): text = notice.text
        case .starting, .finishing: return
        }
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [
            .announcement: text,
            .priority: NSAccessibilityPriorityLevel.high.rawValue,
        ])
    }

    /// Under the caret's line, as the candidate bar sits. A host that reports no
    /// caret still has to show that the microphone is on, so the indicator then
    /// goes to the bottom centre of the screen the pointer is on.
    @MainActor static func frame(size: CGSize, anchor: CGRect?) -> CGRect {
        let visibleFrames = NSScreen.screens.map(\.visibleFrame)
        if let anchor {
            return CandidatePlacement.frame(anchor: anchor, size: size, visibleFrames: visibleFrames, gap: 6)
        }
        let pointer = NSEvent.mouseLocation
        let screen = visibleFrames.first { $0.contains(pointer) } ?? NSScreen.main?.visibleFrame ?? .zero
        return fallbackFrame(size: size, in: screen)
    }

    nonisolated static func fallbackFrame(size: CGSize, in screen: CGRect) -> CGRect {
        CGRect(x: screen.midX - size.width / 2, y: screen.minY + 96, width: size.width, height: size.height)
    }

    @MainActor private func ensurePanel() -> VoiceIndicatorPanel {
        if let panel { return panel }
        let panel = VoiceIndicatorPanel()
        self.panel = panel
        return panel
    }
}

/// A capsule on the menu material, at the level of a menu, that never takes focus.
final class VoiceIndicatorPanel: NSPanel {
    let indicatorView = VoiceIndicatorView()

    init() {
        super.init(
            contentRect: CGRect(x: 0, y: 0, width: 1, height: 1),
            styleMask: [.nonactivatingPanel, .borderless],
            backing: .buffered,
            defer: true
        )
        isFloatingPanel = true
        level = .popUpMenu
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]

        let backdrop = NSVisualEffectView()
        backdrop.material = .menu
        backdrop.blendingMode = .behindWindow
        backdrop.state = .active
        backdrop.wantsLayer = true
        backdrop.layer?.cornerRadius = VoiceIndicatorView.height / 2
        backdrop.layer?.masksToBounds = true
        backdrop.autoresizingMask = [.width, .height]

        indicatorView.translatesAutoresizingMaskIntoConstraints = false
        backdrop.addSubview(indicatorView)
        contentView = backdrop
        NSLayoutConstraint.activate([
            indicatorView.leadingAnchor.constraint(equalTo: backdrop.leadingAnchor),
            indicatorView.trailingAnchor.constraint(equalTo: backdrop.trailingAnchor),
            indicatorView.topAnchor.constraint(equalTo: backdrop.topAnchor),
            indicatorView.bottomAnchor.constraint(equalTo: backdrop.bottomAnchor),
        ])
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// The capsule's contents: a microphone glyph, then either a level meter and
/// "Listening" or one line of text.
final class VoiceIndicatorView: NSView {
    static let height: CGFloat = 28
    private static let inset: CGFloat = 10
    private static let spacing: CGFloat = 7
    private static let barCount = 5
    private static let barWidth: CGFloat = 3
    private static let barGap: CGFloat = 2
    private static let font = NSFont.systemFont(ofSize: 12.5, weight: .medium)

    var state: VoiceIndicatorState = .starting {
        didSet {
            if state != .listening { level = 0 }
            invalidateIntrinsicContentSize()
            needsDisplay = true
        }
    }

    /// 0 to 1. Smoothed here, so the meter falls back gently between words.
    var level: CGFloat = 0 {
        didSet {
            shown = level > shown ? level : shown + (level - shown) * 0.35
            needsDisplay = true
        }
    }
    private var shown: CGFloat = 0

    private var text: String {
        switch state {
        case .starting: "Starting…"
        case .listening: "Listening"
        case .finishing: "Finishing…"
        case .notice(let notice): notice.text
        }
    }

    private var symbolName: String {
        switch state {
        case .notice(let notice) where notice.isProblem:
            notice == .secureField ? "lock.fill" : "mic.slash.fill"
        default: "mic.fill"
        }
    }

    private var tint: NSColor {
        switch state {
        // Obadh's accent, not red: red by a caret reads as an error, and macOS
        // already shows its own orange dot for the live microphone.
        case .listening: BrandPalette.accent
        case .notice(let notice) where notice.isProblem: .systemOrange
        default: .secondaryLabelColor
        }
    }

    private var meterWidth: CGFloat {
        state == .listening
            ? CGFloat(Self.barCount) * Self.barWidth + CGFloat(Self.barCount - 1) * Self.barGap + Self.spacing
            : 0
    }

    private var textSize: CGSize {
        (text as NSString).size(withAttributes: [.font: Self.font])
    }

    override var isFlipped: Bool { false }

    // The accent is one colour in light and another in dark.
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override var intrinsicContentSize: NSSize { fittingSize }

    override var fittingSize: NSSize {
        let glyph: CGFloat = 14
        let width = Self.inset + glyph + Self.spacing + meterWidth + ceil(textSize.width) + Self.inset + 2
        return NSSize(width: width, height: Self.height)
    }

    override func draw(_ dirtyRect: NSRect) {
        var x = Self.inset
        let middle = bounds.midY

        let configuration = NSImage.SymbolConfiguration(pointSize: 12, weight: .semibold)
            .applying(.init(paletteColors: [tint]))
        if let image = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)?
            .withSymbolConfiguration(configuration) {
            let size = image.size
            image.draw(in: CGRect(x: x + (14 - size.width) / 2, y: middle - size.height / 2,
                                  width: size.width, height: size.height))
        }
        x += 14 + Self.spacing

        if state == .listening {
            // Tallest in the middle, so it reads as a voice rather than a gauge.
            let shape: [CGFloat] = [0.45, 0.75, 1, 0.75, 0.45]
            tint.setFill()
            for index in 0..<Self.barCount {
                let height = max(3, 3 + (Self.height - 14) * shown * shape[index])
                let bar = CGRect(x: x, y: middle - height / 2, width: Self.barWidth, height: height)
                NSBezierPath(roundedRect: bar, xRadius: Self.barWidth / 2, yRadius: Self.barWidth / 2).fill()
                x += Self.barWidth + Self.barGap
            }
            x += Self.spacing - Self.barGap
        }

        let size = textSize
        (text as NSString).draw(
            at: CGPoint(x: x, y: middle - size.height / 2),
            withAttributes: [.font: Self.font, .foregroundColor: NSColor.labelColor]
        )
    }

    // A click on the "no microphone access" notice opens the place to fix it.
    override func mouseDown(with event: NSEvent) {
        guard case .notice(let notice) = state, notice.opensMicrophoneSettings,
              let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")
        else { return }
        NSWorkspace.shared.open(url)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func accessibilityRole() -> NSAccessibility.Role? { .staticText }
    override func accessibilityLabel() -> String? { text }
    override func isAccessibilityElement() -> Bool { true }
}
