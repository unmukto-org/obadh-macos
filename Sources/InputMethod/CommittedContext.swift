import Foundation
import InputMethodKit

/// The committed text before the insertion point, as the host reports it: the
/// context the engine ranks a word in (engine design 4.1).
///
/// On macOS the marked text is already separate from the committed text, so the
/// insertion point is where the marked text starts, or the start of the selection
/// when nothing is marked. Text after the insertion point is never read. When the
/// host gives no insertion point or no text, there is no context, and the engine
/// ranks the word without one; nothing is ever filled in from elsewhere.
enum CommittedContext {
    /// How much is read, in UTF-16 units. The engine reads the last 4096 bytes of
    /// the context and cuts them where no word is cut. Every UTF-16 unit is at
    /// least one UTF-8 byte, so this many units always cover more than 4096 bytes
    /// when the text is that long. One unit lets the engine check the character
    /// before its cut. The other covers a surrogate pair split by this read.
    static let readLimit = 4098

    static func before(in client: IMKTextInput) -> String {
        let marked = client.markedRange()
        let selected = client.selectedRange()
        let end: Int
        if marked.location != NSNotFound, marked.length > 0 {
            end = marked.location
        } else if selected.location != NSNotFound {
            end = selected.location
        } else {
            return ""
        }
        guard end > 0 else { return "" }
        let start = max(0, end - readLimit)
        let requested = NSRange(location: start, length: end - start)
        var actual = NSRange(location: NSNotFound, length: 0)
        if let text = client.string(from: requested, actualRange: &actual), !text.isEmpty {
            return clipped(text as NSString, requested: requested, actual: actual)
        }
        // Some hosts answer only this form, as voice typing found
        // (`VoiceClientContext`). It reports no range, so only a whole answer is
        // taken.
        if let text = client.attributedSubstring(from: requested)?.string, !text.isEmpty {
            return clipped(text as NSString, requested: requested, actual: NSRange(location: NSNotFound, length: 0))
        }
        return ""
    }

    /// The part of what the host returned that lies before the insertion point.
    /// A host may return less than was asked for, or report a different range;
    /// text that does not end at the insertion point is not the context, so it is
    /// none. Without a reported range, only an answer of exactly the requested
    /// length is known to be the requested text.
    static func clipped(_ text: NSString, requested: NSRange, actual: NSRange) -> String {
        var range = NSRange(location: 0, length: text.length)
        if actual.location != NSNotFound {
            guard actual.location >= 0, actual.length == text.length else { return "" }
            // The host says which part of the document it returned.
            let end = requested.location + requested.length
            let (actualEnd, overflow) = actual.location.addingReportingOverflow(actual.length)
            guard !overflow, actualEnd >= end, actual.location <= end else { return "" }
            let from = max(requested.location, actual.location)
            range = NSRange(location: from - actual.location, length: end - from)
        } else if text.length != requested.length {
            return ""
        }
        // A read that starts inside a surrogate pair begins with its second half.
        if range.length > 0, UTF16.isTrailSurrogate(text.character(at: range.location)) {
            range.location += 1
            range.length -= 1
        }
        return text.substring(with: range)
    }
}
