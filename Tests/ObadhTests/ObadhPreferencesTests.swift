import Foundation
import Testing

/// Reading side of the settings. The pane writes through `@AppStorage`, so what
/// matters here is that the input method reads the same keys, falls back to the
/// shipped defaults on a first run, and refuses a value it cannot draw.
///
/// Serialized, and each test restores the keys it touched: these are the real
/// `UserDefaults.standard` keys, not a fixture.
@Suite(.serialized)
struct ObadhPreferencesTests {
    private func clear() {
        UserDefaults.standard.removeObject(forKey: ObadhPreferences.candidateBarEnabledKey)
        UserDefaults.standard.removeObject(forKey: ObadhPreferences.candidateCountKey)
    }

    @Test func firstRunShowsTheBarWithTheDefaultCount() {
        clear()
        defer { clear() }
        #expect(ObadhPreferences.candidateBarEnabled)
        #expect(ObadhPreferences.candidateCount == ObadhPreferences.defaultCandidateCount)
    }

    @Test func readsWhatThePaneWrote() {
        clear()
        defer { clear() }
        UserDefaults.standard.set(false, forKey: ObadhPreferences.candidateBarEnabledKey)
        UserDefaults.standard.set(3, forKey: ObadhPreferences.candidateCountKey)
        #expect(!ObadhPreferences.candidateBarEnabled)
        #expect(ObadhPreferences.candidateCount == 3)
    }

    /// A value left behind by a build with a wider range must not size the bar past
    /// what this one is willing to draw, and a nonsense value must not give a bar
    /// with no candidates in it.
    @Test(arguments: [(9, 5), (99, 5), (2, 3), (0, 3), (-4, 3)])
    func clampsAStoredCountIntoTheSupportedRange(stored: Int, expected: Int) {
        clear()
        defer { clear() }
        UserDefaults.standard.set(stored, forKey: ObadhPreferences.candidateCountKey)
        #expect(ObadhPreferences.candidateCount == expected)
    }
}
