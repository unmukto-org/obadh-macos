import Foundation
import Testing

private final class BundleToken {}

/// Emoticons against the real engine, as bar suggestions only.
///
/// The engine's smiley probe (`obadh_smiley`) recognises an exact ASCII emoticon
/// and gives its emoji. Here that is one more choice behind the deterministic
/// word, after the emoticon as typed: nothing converts on its own, so space
/// commits exactly what it did before, and `8)` starting a numbered list stays ৮).
@Suite(.serialized)
struct EmoticonIntegrationTests {
    let engine = ObadhBridgeClient.shared

    init() {
        ObadhBridgeClient.shared.openModel(in: Bundle(for: BundleToken.self))
    }

    /// Composes `roman` the way `ObadhInputController` does, with autocorrect on so
    /// the strictest case is the one tested: a token without a letter gets only
    /// the smiley lookup, and a word also gets its ranking and corrections.
    private func compose(_ roman: String, limit: Int = 5) -> CompositionSession {
        let session = CompositionSession(engine: engine, candidateLimit: { limit })
        for character in roman { session.append(character) }
        let fetch = fetched(roman, session)
        session.mergeCandidates(fetch.candidates, generation: session.generation)
        if !fetch.corrections.isEmpty {
            session.applyCorrections(
                baselineFrequency: fetch.baselineFrequency,
                corrections: fetch.corrections,
                allowsTypoCorrection: true,
                isProtected: { _ in false }
            )
        }
        return session
    }

    private func fetched(_ roman: String, _ session: CompositionSession) -> CandidateFetch {
        CandidateFetch.run(
            engine: engine, roman: roman, baseline: session.baseline, context: "",
            limit: session.fetchLimit, isWordLike: session.isWordLike
        )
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
        #expect(session.candidates.first == engine.literal(forKeys: roman))
        // The emoticon as typed, then its emoji right behind it.
        let typed = try! #require(session.candidates.firstIndex(of: roman))
        #expect(session.candidates.firstIndex(of: emoji) == typed + 1)
        #expect(session.selected == engine.literal(forKeys: roman))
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

    /// Nothing is decided for an emoticon, so even with autocorrect on neither gate
    /// sees a list for one, and the generator never offers an emoji itself.
    @Test(arguments: Self.emoticons + [(":-p", "😛"), (":-o", "😮")])
    func neitherGateSeesAnEmoticon(roman: String, emoji: String) {
        let session = compose(roman)
        let fetch = fetched(roman, session)
        #expect(fetch.corrections.isEmpty)
        #expect(session.armedCorrection == nil)
        #expect(session.selected == engine.literal(forKeys: roman))
        #expect(!engine.detailed(keys: roman, limit: 8).contains { $0.text == emoji })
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
        #expect(session.selected == engine.literal(forKeys: roman))
    }

    @Test(arguments: ["ami", "bangla", "<3", ";)", "8)", "xD", "10:30", "du:kho"])
    func everythingElsePreviewsAsBangla(roman: String) {
        #expect(compose(roman).markedText == engine.literal(forKeys: roman))
    }

    /// Exact whole tokens only: an emoticon inside a word, or a near miss, is not one.
    @Test(arguments: ["du:kho", "XD", ":))", "ami:)"])
    func onlyAnExactTokenIsAnEmoticon(roman: String) {
        let session = compose(roman)
        #expect(!session.candidates.contains { $0.unicodeScalars.contains { $0.properties.isEmojiPresentation } })
    }
}
