import Cocoa

/// The horizontal candidate bar: the deterministic word first, then corrections,
/// laid left to right behind a drag grip.
///
/// The grip exists because the bar is sized tightly around its cells, so there is
/// no background left to drag by. Without it, `isMovableByWindowBackground` would
/// take every click meant for a candidate.
final class CandidateBarView: NSView {
    var candidates: [String] = [] {
        didSet {
            guard candidates != oldValue else { return }
            layOut()
        }
    }

    var selectedIndex = 0 {
        didSet {
            guard selectedIndex != oldValue else { return }
            needsDisplay = true
        }
    }

    /// Fires when a candidate is clicked.
    var onSelect: ((Int) -> Void)?
    /// Fires when a drag by the grip finishes, so the window can pin itself.
    var onDragFinished: (() -> Void)?

    // Metrics. Tuned against the real candidate widths: Bangla words in the bar
    // run 2-6 graphemes, so the cells stay narrow and the whole bar fits well
    // inside a display even at five candidates.
    private static let font = NSFont.systemFont(ofSize: 16)
    private static let gripWidth: CGFloat = 15
    private static let cellPaddingH: CGFloat = 11
    private static let cellPaddingV: CGFloat = 5
    private static let barPadding: CGFloat = 4
    private static let separatorWidth: CGFloat = 1
    private static let cellCornerRadius: CGFloat = 6

    private var cellFrames: [CGRect] = []
    private var pressedIndex: Int?
    private var hoveredIndex: Int?
    private var trackingArea: NSTrackingArea?

    override var isFlipped: Bool { false }

    /// The size the bar needs for its current candidates. The panel is resized to
    /// this before every show.
    private(set) var fittingBarSize: CGSize = .zero

    // MARK: Layout

    private func layOut() {
        cellFrames.removeAll(keepingCapacity: true)
        hoveredIndex = nil
        pressedIndex = nil

        guard !candidates.isEmpty else {
            fittingBarSize = .zero
            needsDisplay = true
            return
        }

        let cellHeight = ceil(Self.font.ascender - Self.font.descender + Self.font.leading) + Self.cellPaddingV * 2
        let height = cellHeight + Self.barPadding * 2

        var x = Self.gripWidth
        for candidate in candidates {
            let width = ceil(Self.attributedText(candidate, selected: false).size().width) + Self.cellPaddingH * 2
            cellFrames.append(CGRect(x: x, y: Self.barPadding, width: width, height: cellHeight))
            x += width + Self.separatorWidth
        }
        // The last cell contributes no separator.
        let width = x - Self.separatorWidth + Self.barPadding

        fittingBarSize = CGSize(width: width, height: height)
        needsDisplay = true
    }

    private static func attributedText(_ text: String, selected: Bool) -> NSAttributedString {
        NSAttributedString(string: text, attributes: [
            .font: font,
            .foregroundColor: selected ? NSColor.alternateSelectedControlTextColor : NSColor.labelColor,
        ])
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        drawGrip()

        for (index, frame) in cellFrames.enumerated() {
            let isSelected = index == selectedIndex
            if isSelected {
                NSColor.selectedContentBackgroundColor.setFill()
                NSBezierPath(roundedRect: frame, xRadius: Self.cellCornerRadius, yRadius: Self.cellCornerRadius).fill()
            } else if index == hoveredIndex {
                NSColor.quaternaryLabelColor.setFill()
                NSBezierPath(roundedRect: frame, xRadius: Self.cellCornerRadius, yRadius: Self.cellCornerRadius).fill()
            }

            // Hairline between neighbours, skipped next to a filled cell where it
            // would only cut into the fill.
            let nextIsFilled = index + 1 == selectedIndex || index + 1 == hoveredIndex
            if index < cellFrames.count - 1, !isSelected, index != hoveredIndex, !nextIsFilled {
                NSColor.separatorColor.setFill()
                NSRect(
                    x: frame.maxX,
                    y: frame.minY + Self.cellPaddingV,
                    width: Self.separatorWidth,
                    height: frame.height - Self.cellPaddingV * 2
                ).fill()
            }

            let text = Self.attributedText(candidates[index], selected: isSelected)
            let size = text.size()
            text.draw(at: CGPoint(
                x: frame.minX + (frame.width - size.width) / 2,
                y: frame.minY + (frame.height - size.height) / 2
            ))
        }
    }

    private func drawGrip() {
        guard !cellFrames.isEmpty else { return }
        NSColor.tertiaryLabelColor.setFill()
        let diameter: CGFloat = 2
        let spacing: CGFloat = 4
        let columns = 2
        let rows = 3
        let gridWidth = CGFloat(columns) * diameter + CGFloat(columns - 1) * (spacing - diameter)
        let gridHeight = CGFloat(rows - 1) * spacing + diameter
        let originX = (Self.gripWidth - gridWidth) / 2
        let originY = (bounds.height - gridHeight) / 2
        for column in 0..<columns {
            for row in 0..<rows {
                let dot = CGRect(
                    x: originX + CGFloat(column) * spacing,
                    y: originY + CGFloat(row) * spacing,
                    width: diameter,
                    height: diameter
                )
                NSBezierPath(ovalIn: dot).fill()
            }
        }
    }

    // MARK: Mouse

    /// The app is never frontmost, so every click here is a "first mouse". Without
    /// this the first click on the bar would be swallowed.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        // .activeAlways, not .activeInActiveApp: this app is `.prohibited` and never
        // becomes active, so an app-active tracking area would never fire.
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways],
            owner: self
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if point.x < Self.gripWidth {
            // Blocks until the drag ends, then the window pins itself.
            window?.performDrag(with: event)
            onDragFinished?()
            return
        }
        pressedIndex = index(at: point)
        hoveredIndex = pressedIndex
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        defer {
            pressedIndex = nil
            needsDisplay = true
        }
        let point = convert(event.locationInWindow, from: nil)
        guard let pressedIndex, index(at: point) == pressedIndex else { return }
        onSelect?(pressedIndex)
    }

    override func mouseMoved(with event: NSEvent) {
        updateHover(convert(event.locationInWindow, from: nil))
    }

    override func mouseDragged(with event: NSEvent) {
        updateHover(convert(event.locationInWindow, from: nil))
    }

    override func mouseExited(with event: NSEvent) {
        guard hoveredIndex != nil else { return }
        hoveredIndex = nil
        needsDisplay = true
    }

    private func updateHover(_ point: CGPoint) {
        let hit = index(at: point)
        guard hit != hoveredIndex else { return }
        hoveredIndex = hit
        needsDisplay = true
    }

    private func index(at point: CGPoint) -> Int? {
        cellFrames.firstIndex { $0.contains(point) }
    }
}
