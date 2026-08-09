import Cocoa
import InputMethodKit

/// Where the caret is, in screen coordinates, as reported by the host app.
///
/// `attributes(forCharacterIndex:lineHeightRectangle:)` is the only caret query
/// InputMethodKit offers, and not every host answers it: some return an all-zero
/// rect, some a position with no line height. Both are filtered here so the caller
/// can fall back rather than place the bar in a screen corner.
enum CaretAnchor {
    /// Used when a host gives a caret position but no line height, so the
    /// flip-above test still has a line to flip over.
    static let nominalLineHeight: CGFloat = 16

    static func rect(for client: IMKTextInput, characterIndex: Int = 0) -> CGRect? {
        var line = NSRect.zero
        _ = client.attributes(forCharacterIndex: characterIndex, lineHeightRectangle: &line)

        guard line.origin.x.isFinite, line.origin.y.isFinite,
              line.size.width.isFinite, line.size.height.isFinite else { return nil }
        // A host that does not implement the query reports the zero rect. A caret
        // genuinely at the screen origin is not a case worth serving.
        guard line.origin != .zero else { return nil }

        if line.size.height <= 0 { line.size.height = nominalLineHeight }
        return line
    }
}
