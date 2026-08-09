import CoreGraphics

/// Where the candidate bar goes, as pure geometry: an anchor rect (the caret's
/// line, in screen coordinates), the bar's size, and the visible frames of the
/// displays. No AppKit, so the multi-display and edge cases are unit-testable
/// without a window or a second monitor.
///
/// Screen coordinates here are Cocoa's: origin bottom-left, y growing upward.
enum CandidatePlacement {
    /// Space between the caret's line and the bar.
    static let defaultGap: CGFloat = 4

    static func frame(
        anchor: CGRect,
        size: CGSize,
        visibleFrames: [CGRect],
        gap: CGFloat = defaultGap
    ) -> CGRect {
        // With no display to place against, sit below the anchor and let the
        // caller decide. Only reachable if NSScreen reports nothing.
        guard let host = hostFrame(for: anchor, in: visibleFrames) else {
            return CGRect(x: anchor.minX, y: anchor.minY - gap - size.height, width: size.width, height: size.height)
        }

        var y = anchor.minY - gap - size.height
        if y < host.minY {
            // Below the line runs off the bottom, so flip above it — but only if
            // the bar actually fits there. In a window pinched between the two,
            // staying below and clamping keeps the bar on screen instead of
            // pushing it under the menu bar.
            let above = anchor.maxY + gap
            y = above + size.height <= host.maxY
                ? above
                : min(max(y, host.minY), max(host.minY, host.maxY - size.height))
        }

        // Left-aligned with the composition, pulled back in when the tail would
        // cross the right edge.
        var x = anchor.minX
        if x + size.width > host.maxX { x = host.maxX - size.width }
        if x < host.minX { x = host.minX }

        return CGRect(x: x, y: y, width: size.width, height: size.height)
    }

    /// The display the caret is on. Containment first, then the largest overlap
    /// so a caret straddling two displays lands on the one showing more of it,
    /// then nearest by centre so an anchor in a dead zone between displays still
    /// resolves.
    static func hostFrame(for anchor: CGRect, in visibleFrames: [CGRect]) -> CGRect? {
        guard !visibleFrames.isEmpty else { return nil }

        let caret = CGPoint(x: anchor.midX, y: anchor.midY)
        if let containing = visibleFrames.first(where: { $0.contains(caret) }) {
            return containing
        }

        var bestOverlap: CGRect?
        var bestArea: CGFloat = 0
        for frame in visibleFrames {
            let overlap = frame.intersection(anchor)
            guard !overlap.isNull else { continue }
            let area = overlap.width * overlap.height
            if area > bestArea {
                bestArea = area
                bestOverlap = frame
            }
        }
        if let bestOverlap { return bestOverlap }

        return visibleFrames.min { squaredDistance(from: caret, to: $0) < squaredDistance(from: caret, to: $1) }
    }

    private static func squaredDistance(from point: CGPoint, to rect: CGRect) -> CGFloat {
        let dx = point.x - rect.midX
        let dy = point.y - rect.midY
        return dx * dx + dy * dy
    }
}
