import Foundation
import Testing

/// Resolves the test bundle, so the artifacts are found the same way the input
/// method finds them in `Obadh.app`.
private final class BundleToken {}

/// The bundled autocorrect artifacts, exercised across the real Swift↔C boundary.
/// These are what fills the candidate bar, so if they stop loading or stop
/// producing corrections the bar is silently empty and nothing else would say so.
@Suite(.serialized)
struct BundledArtifactTests {
    let engine = ObadhBridgeClient.shared
    let configuration: ObadhModelConfiguration

    init() {
        // Idempotent: opens the handles once, then no-ops on later instances.
        configuration = ObadhBridgeClient.shared.configureModels(in: Bundle(for: BundleToken.self))
    }

    @Test func autocorrectLoadsFromTheBundledArtifacts() {
        #expect(configuration.autocorrectAvailable)
    }

    /// Autosuggest is deliberately not bundled yet: the n-gram artifact is 28 MB
    /// and nothing on the macOS surface consumes it. This pins that absence, so
    /// the day it is added the omission is a decision and not a surprise.
    @Test func autosuggestIsNotBundledYet() {
        #expect(!configuration.autosuggestAvailable)
    }

    /// The engine's content hash of `bn.fst`. Pinned so an engine bump that swaps
    /// the artifact fails here instead of quietly changing what the bar offers.
    /// The same value is pinned in obadh-ios, which ships the identical artifact.
    @Test func autocorrectArtifactMatchesThePinnedFingerprint() {
        #expect(engine.autocorrectFingerprint() == 16_395_964_778_339_222_933)
    }

    @Test(arguments: [
        ("ami", "আমি"),
        ("bangla", "বাংলা"),
        ("sonkha1", "সনখা১"),
    ])
    func transliterates(roman: String, expected: String) {
        #expect(engine.transliterate(roman) == expected)
    }

    /// Baseline-first is what lets the bar put the deterministic word in slot 0
    /// and leave a hands-off commit unchanged.
    @Test func composeLeadsWithTheDeterministicBaseline() {
        let candidates = engine.compositionSuggestions(for: "manus", limit: 5)
        #expect(candidates.first == engine.transliterate("manus"))
        #expect(candidates.contains("মানুষ"))
        #expect(!candidates.contains(""))
    }

    /// More than one candidate is what makes the bar appear at all, so a typo the
    /// engine can fix has to produce at least two.
    @Test func aTypoProducesSomethingToChooseBetween() {
        #expect(engine.compositionSuggestions(for: "bondu", limit: 5).count > 1)
    }
}
