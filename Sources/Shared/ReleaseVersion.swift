import Foundation

/// A release version: one to three dot-separated numbers, `1.1` or `1.1.2`.
///
/// Parsed strictly, because it decides what gets installed. Anything else, a
/// suffix, a sign, a space, a leading zero, an empty part or a fourth part, is not
/// a version and is refused rather than guessed at. Each part has at most four
/// digits, so arithmetic on them can never overflow.
///
/// Missing parts are zeros: `1.1` and `1.1.0` are the same version, and compare and
/// hash as one.
struct ReleaseVersion: Comparable, Hashable, CustomStringConvertible, Sendable {
    /// As written, for display. `1.1` stays `1.1`, never `1.1.0`.
    let description: String
    /// Always three parts, padded with zeros.
    private let parts: [Int]

    init?(_ text: String) {
        let pieces = text.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...3).contains(pieces.count) else { return nil }
        var parts: [Int] = []
        for piece in pieces {
            guard (1...4).contains(piece.count),
                  piece.allSatisfy({ $0.isASCII && $0.isNumber }),
                  piece == "0" || piece.first != "0",
                  let value = Int(piece)
            else { return nil }
            parts.append(value)
        }
        while parts.count < 3 { parts.append(0) }
        self.parts = parts
        self.description = text
    }

    /// A release tag, which is the version with a `v` in front: `v1.1`.
    init?(tag: String) {
        guard tag.hasPrefix("v") else { return nil }
        self.init(String(tag.dropFirst()))
    }

    static func < (lhs: ReleaseVersion, rhs: ReleaseVersion) -> Bool {
        lhs.parts.lexicographicallyPrecedes(rhs.parts)
    }

    static func == (lhs: ReleaseVersion, rhs: ReleaseVersion) -> Bool {
        lhs.parts == rhs.parts
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(parts)
    }
}
