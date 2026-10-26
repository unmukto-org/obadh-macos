import Foundation
import Testing

private final class BundleToken {}

/// Emoticons against the real engine (0.9.5 added them), as bar suggestions only.
///
/// The engine recognises an exact ASCII emoticon and answers with the literal and
/// then its emoji. Here that is one more choice behind the deterministic word:
/// nothing converts on its own, so space commits exactly what it did before, and
/// `8)` starting a numbered list stays ৮).
@Suite(.serialized)
struct EmoticonIntegrationTests {
    let engine = ObadhBridgeClient.shared

    init() {
        _ = ObadhBridgeClient.shared.configureModels(in: Bundle(for: BundleToken.self))
    }

    /// Composes `roman` the way `ObadhInputController` does, with autocorrect on so
    /// the strictest case is the one tested: a token without a letter gets only
    /// the compose, and a word also gets its corrections.
    private func compose(_ roman: String, limit: Int = 5) -> CompositionSession {
        let session = CompositionSession(engine: engine, candidateLimit: { limit })
        for character in roman { session.append(character) }
        session.mergeCandidates(
            engine.compositionSuggestions(for: roman, limit: session.fetchLimit),
            generation: session.generation
        )
        if session.isWordLike {
            session.applyCorrections(
                baselineFrequency: engine.wordFrequency(session.baseline),
                corrections: engine.detailedCorrections(for: roman, limit: session.fetchLimit),
                allowsTypoCorrection: true,
                isProtected: { _ in false }
            )
        }
        return session
    }

    static let emoticons = [
        (":)", "😃"), (":-)", "😃"), (";)", "😉"), ("<3", "❤️"), (":(", "😦"),
        (":/", "😕"), (":*", "😗"),
        // With a letter in them, so they take the word path, corrections and all.
        (":D", "😄"), (":-D", "😄"), (":P", "😛"), (":p", "😛"), (":O", "😮"), ("xD", "😆"),
        // Shaped like list markers, which is why nothing here converts on its own.
        ("8)", "😎"), ("B)", "😎"),
    ]

    @Test(arguments: emoticons)
    func offersTheEmojiWithoutReplacingAnything(roman: String, emoji: String) {
        let session = compose(roman)
        #expect(session.candidates.first == engine.transliterate(roman))
        #expect(session.candidates.contains(roman))
        #expect(session.candidates.contains(emoji))
        #expect(session.selected == engine.transliterate(roman))
        #expect(session.armedCorrection == nil)
    }

    /// The smallest bar the settings allow still shows it.
    @Test(arguments: emoticons)
    func fitsTheSmallestBar(roman: String, emoji: String) {
        let session = compose(roman, limit: ObadhPreferences.candidateCountRange.lowerBound)
        #expect(session.candidates.contains(emoji))
    }

    /// Reachable with the arrows, and committing it inserts the emoji itself.
    @Test func theEmojiIsWhatCommitsOnceSelected() {
        let session = compose(":)")
        let index = try! #require(session.candidates.firstIndex(of: "😃"))
        session.moveSelection(by: index)
        #expect(session.takeCommit() == "😃")
    }

    /// The engine marks these with their own source, and neither gate fires on it,
    /// so even with autocorrect on an emoji is never armed.
    @Test(arguments: [":)", ":D", "xD", "8)"])
    func neitherGateTrustsAnEmoticon(roman: String) {
        let records = engine.detailedCorrections(for: roman, limit: 6)
        let emoticon = try! #require(records.first)
        #expect(emoticon.source == DetailedCorrection.Source.emoticonExact)
        #expect(!AutoInsertGate.shouldAutoInsert(baselineFrequency: 0, correction: emoticon, isProtected: false))
        #expect(!AutoInsertGate.isTrustedLoanword(emoticon, baselineFrequency: 0, isProtected: false))
    }

    /// Letterless tokens that are not emoticons are fetched now too. They must come
    /// back as they were before: the Bangla first, the literal where it differs, and
    /// a bar that does not appear when there is nothing to choose.
    @Test(arguments: [
        ("10:30", ["১০:৩০", "10:30"]),
        ("$5", ["৳৫", "$5"]),
        ("2011", ["২০১১", "2011"]),
        (",", [","]),
        ("?", ["?"]),
    ])
    func otherPunctuationAndDigitsAreUnchanged(roman: String, expected: [String]) {
        #expect(compose(roman).candidates == expected)
    }

    /// Against the real engine: every face with eyes transliterates to a leading
    /// mark, so its preview is what was typed, and nothing else moves.
    @Test(arguments: [":)", ":-)", ":D", ":(", ":P", ":/", ":*", "^_^", ":"])
    func aFaceWithEyesPreviewsAsTyped(roman: String) {
        let session = compose(roman)
        #expect(session.markedText == roman)
        #expect(session.selected == engine.transliterate(roman))
    }

    @Test(arguments: ["ami", "bangla", "<3", ";)", "8)", "xD", "10:30", "du:kho"])
    func everythingElsePreviewsAsBangla(roman: String) {
        #expect(compose(roman).markedText == engine.transliterate(roman))
    }

    /// Exact whole tokens only: an emoticon inside a word, or a near miss, is not one.
    @Test(arguments: ["du:kho", "XD", ":))", "ami:)"])
    func onlyAnExactTokenIsAnEmoticon(roman: String) {
        let session = compose(roman)
        #expect(!session.candidates.contains { $0.unicodeScalars.contains { $0.properties.isEmojiPresentation } })
    }
}
