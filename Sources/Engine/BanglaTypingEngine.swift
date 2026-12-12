import Foundation

/// The minimal typing surface the composer needs from the engine. Kept as its own
/// protocol (rather than depending on the concrete `ObadhBridgeClient`) so the
/// composer can be unit-tested with a fake, and so this contract can be compiled
/// into an integration-test target alongside the real bridge without dragging in
/// the rest of the input method.
protocol BanglaTypingEngine {
    /// The deterministic transliteration of the keys as typed: what the marked text
    /// shows and what the engine ranks as the literal. Needs no model.
    func literal(forKeys keys: String) -> String
}
