import Foundation

/// The input method's settings, in `UserDefaults.standard`.
///
/// The keys keep IMK's word, "candidate", because that is what the framework and
/// the engine call these; the pane says "suggestions", because that is what a
/// person typing Bangla would call them. The split is deliberate: renaming the
/// stored keys would only orphan what users already have set.
///
/// The settings pane and the input method are the same process, so there is no app
/// group and no cross-process notification to arrange: a write here is visible to
/// the next keystroke. The SwiftUI pane binds the same keys through `@AppStorage`,
/// which is why the keys and the defaults are declared here rather than written
/// inline on both sides.
enum ObadhPreferences {
    static let candidateBarEnabledKey = "candidateBarEnabled"
    static let candidateCountKey = "candidateCount"

    static let defaultCandidateBarEnabled = true
    static let defaultCandidateCount = 5

    /// Against the real `bn.fst`, ranking past the fourth entry falls off into
    /// skeleton-vowel-drop noise, so a wider bar would only offer worse words.
    static let candidateCountRange = 3...5

    /// Absent means never set, which is the first run, so the bar is on.
    static var candidateBarEnabled: Bool {
        UserDefaults.standard.object(forKey: candidateBarEnabledKey) as? Bool
            ?? defaultCandidateBarEnabled
    }

    /// Clamped on read rather than trusted: a value left behind by a build with a
    /// wider range must not size the bar past what this one is willing to draw.
    static var candidateCount: Int {
        guard let stored = UserDefaults.standard.object(forKey: candidateCountKey) as? Int else {
            return defaultCandidateCount
        }
        return min(max(stored, candidateCountRange.lowerBound), candidateCountRange.upperBound)
    }
}
