import Testing

/// A stand-in engine, so the composition rules are tested without the FST
/// artifacts and without the timing of a real fetch.
private final class FakeEngine: BanglaTypingEngine {
    var transliterations: [String: String] = [:]
    func transliterate(_ input: String) -> String { transliterations[input] ?? input }
    func compositionSuggestions(for romanInput: String, limit: Int) -> [String] { [] }
    func autosuggestSuggestions(for context: String, limit: Int) -> [String] { [] }
}

/// The invariant the candidate bar rests on: the deterministic word is always
/// index 0 and selection always starts there, so typing that never touches an
/// arrow key commits exactly what the engine's deterministic core produces.
struct CompositionSessionTests {
    private func session(
        _ transliterations: [String: String] = [:],
        candidateLimit: Int = ObadhPreferences.defaultCandidateCount
    ) -> CompositionSession {
        let engine = FakeEngine()
        engine.transliterations = transliterations
        return CompositionSession(engine: engine, candidateLimit: { candidateLimit })
    }

    @Test func leadsWithTheDeterministicWordAndSelectsIt() {
        let session = session(["ami": "আমি"])
        session.append("a")
        session.append("m")
        session.append("i")

        #expect(session.baseline == "আমি")
        #expect(session.selectedIndex == 0)
        #expect(session.selected == "আমি")
    }

    @Test func keepsTheDeterministicWordFirstWhenCorrectionsMergeBehindIt() {
        let session = session(["manus": "মানুস"])
        for character in "manus" { session.append(character) }
        session.mergeCandidates(["মানুস", "মানুষ", "মানুশ"], generation: session.generation)

        #expect(session.candidates.first == "মানুস")
        #expect(session.candidates.contains("মানুষ"))
        #expect(session.selected == "মানুস")   // untouched selection commits the baseline
    }

    @Test func dropsAFetchThatLandsAfterTheBufferMovedOn() {
        let session = session(["manus": "মানুস", "manush": "মানুশ"])
        for character in "manus" { session.append(character) }
        let stale = session.generation
        session.append("h")

        session.mergeCandidates(["মানুস", "মানুষ"], generation: stale)

        #expect(session.candidates == ["মানুশ"])
    }

    /// The fetch takes milliseconds, and the user may step off the baseline inside
    /// that window. The merge must not move the highlight out from under them.
    @Test func followsTheSelectedTextAcrossAMerge() {
        let session = session(["manus": "মানুস"])
        for character in "manus" { session.append(character) }
        session.mergeCandidates(["মানুস", "মানুষ"], generation: session.generation)
        session.moveSelection(by: 1)
        #expect(session.selected == "মানুষ")

        session.mergeCandidates(["মানুস", "মানুশ", "মানুষ"], generation: session.generation)
        #expect(session.selected == "মানুষ")
    }

    @Test func resetsSelectionToTheBaselineOnTheNextKeystroke() {
        let session = session(["manus": "মানুস", "manush": "মানুশ"])
        for character in "manus" { session.append(character) }
        session.mergeCandidates(["মানুস", "মানুষ"], generation: session.generation)
        session.moveSelection(by: 1)

        session.append("h")
        #expect(session.selectedIndex == 0)
        #expect(session.selected == "মানুশ")
    }

    @Test func commitsTheSelectedCandidateAndClears() {
        let session = session(["manus": "মানুস"])
        for character in "manus" { session.append(character) }
        session.mergeCandidates(["মানুস", "মানুষ"], generation: session.generation)
        session.moveSelection(by: 1)

        #expect(session.takeCommit() == "মানুষ")
        #expect(!session.isActive)
        #expect(session.candidates.isEmpty)
        #expect(session.takeCommit() == nil)
    }

    @Test(arguments: ObadhPreferences.candidateCountRange)
    func neverOffersMoreThanTheConfiguredCandidateCount(limit: Int) {
        let session = session(["a": "আ"], candidateLimit: limit)
        session.append("a")
        session.mergeCandidates(["আ", "১", "২", "৩", "৪", "৫", "৬"], generation: session.generation)
        #expect(session.candidates.count == limit)
        #expect(session.fetchLimit == limit + 1)
    }

    @Test func dropsDuplicatesAndEmptiesFromTheFetch() {
        let session = session(["ami": "আমি"])
        for character in "ami" { session.append(character) }
        session.mergeCandidates(["আমি", "", "আমি", "আমরা"], generation: session.generation)
        #expect(session.candidates == ["আমি", "আমরা"])
    }

    @Test func backspaceEmptiesTheBufferAndTheBar() {
        let session = session(["a": "আ"])
        session.append("a")
        #expect(session.deleteBackward())
        #expect(!session.isActive)
        #expect(session.candidates.isEmpty)
        // The marked text is drawn from the baseline, so it must empty too, or the
        // last letter is re-marked rather than removed.
        #expect(session.baseline.isEmpty)
        #expect(!session.deleteBackward())
    }
}

/// Punctuation and bare digits are not words: no lexicon search for them, and
/// nothing letter-less enters the personal word store.
///
/// Engine 0.9.1 also stopped returning corrections for such tokens (obadh_engine#34),
/// so this is now the cheaper path rather than the only thing standing between a
/// comma and four unrelated Bangla words.
struct WordLikeTokenTests {
    private func session(_ text: String) -> CompositionSession {
        let engine = FakeEngine()
        let session = CompositionSession(engine: engine, candidateLimit: { 5 })
        for character in text { session.append(character) }
        return session
    }

    @Test(arguments: [",", ".", "?", "!", "-", "()", "1", "2011", "^"])
    func punctuationAndDigitsAreNotWords(token: String) {
        #expect(!session(token).isWordLike)
    }

    @Test(arguments: ["amar", "a", "sonkha1", "obadh.com", "banhla"])
    func anythingWithALetterIsAWord(token: String) {
        #expect(session(token).isWordLike)
    }
}

/// The Roman literal offered beside the Bangla, for tokens the engine transforms
/// but which are not words. The only way to type a Latin digit, colon or dollar
/// sign without switching input source.
struct RomanAlternativeTests {
    private func session(_ text: String, _ transliterations: [String: String]) -> CompositionSession {
        let engine = FakeEngine()
        engine.transliterations = transliterations
        let session = CompositionSession(engine: engine, candidateLimit: { 5 })
        for character in text { session.append(character) }
        return session
    }

    @Test func offersTheLiteralWhenTheEngineChangedIt() {
        let session = session("2011", ["2": "২", "20": "২০", "201": "২০১", "2011": "২০১১"])
        #expect(session.candidates == ["২০১১", "2011"])
        #expect(session.selected == "২০১১")   // the Bangla still commits by default
    }

    @Test func theLiteralIsReachableWithOnePress() {
        let session = session("2011", ["2011": "২০১১"])
        session.moveSelection(by: 1)
        #expect(session.takeCommit() == "2011")
    }

    /// Output equals input, so there is nothing to choose between.
    @Test(arguments: [",", "?", "-", "!"])
    func offersNothingWhenTheEngineLeftItAlone(token: String) {
        let session = session(token, [:])
        #expect(session.candidates == [token])
    }

    /// Latin `amar` beside আমার is noise, and would cost a correction its slot.
    @Test func neverOffersTheLiteralForAWord() {
        let session = session("amar", ["amar": "আমার"])
        #expect(session.candidates == ["আমার"])
    }

    /// Letterless tokens are fetched now, for their emoticons, and the fetch for
    /// most of them is just the baseline. The merge must not take the literal away.
    @Test func keepsTheLiteralWhenTheFetchLands() {
        let session = session("10:30", ["10:30": "১০:৩০"])
        session.mergeCandidates(["১০:৩০"], generation: session.generation)
        #expect(session.candidates == ["১০:৩০", "10:30"])
        #expect(session.selected == "১০:৩০")
    }

    /// The engine answers an emoticon with its literal, then the emoji. Both go
    /// behind the baseline, which stays selected: the emoji is a choice, never a
    /// replacement.
    @Test func offersAnEmoticonsEmojiBehindTheBaseline() {
        let session = session(":)", [":)": "ঃ)"])
        session.mergeCandidates([":)", "😃"], generation: session.generation)
        #expect(session.candidates == ["ঃ)", ":)", "😃"])
        #expect(session.selected == "ঃ)")
        session.moveSelection(by: 2)
        #expect(session.takeCommit() == "😃")
    }

    /// The smallest bar the settings allow still has room for the emoji.
    @Test func theEmojiFitsTheSmallestBar() {
        let engine = FakeEngine()
        engine.transliterations = [":)": "ঃ)"]
        let session = CompositionSession(engine: engine, candidateLimit: { ObadhPreferences.candidateCountRange.lowerBound })
        for character in ":)" { session.append(character) }
        session.mergeCandidates([":)", "😃"], generation: session.generation)
        #expect(session.candidates == ["ঃ)", ":)", "😃"])
    }
}

/// The marked text, which is the deterministic word unless that would begin with a
/// combining mark: Chrome's rich editors leave a leading mark behind on every update
/// and on the commit.
struct MarkedTextTests {
    private func session(_ text: String, _ transliteration: String) -> CompositionSession {
        let engine = FakeEngine()
        engine.transliterations = [text: transliteration]
        let session = CompositionSession(engine: engine, candidateLimit: { 5 })
        for character in text { session.append(character) }
        return session
    }

    @Test func isTheDeterministicWord() {
        #expect(session("ami", "আমি").markedText == "আমি")
    }

    @Test(arguments: [
        (":D", "ঃড"),     // Mc, visarga
        ("^_^", "ঁ_ঁ"),   // Mn, chandrabindu
        ("ng", "ং"),      // Mc, anusvara
    ])
    func isTheRomanWhenTheWordWouldBeginWithAMark(roman: String, bangla: String) {
        let session = session(roman, bangla)
        #expect(session.markedText == roman)
        // Only the preview changes: space still inserts the Bangla.
        #expect(session.baseline == bangla)
        #expect(session.selected == bangla)
    }

    /// A mark anywhere but first is ordinary Bangla.
    @Test func aMarkAfterTheFirstLetterIsLeftAlone() {
        #expect(session("du:kho", "দুঃখ").markedText == "দুঃখ")
    }

    @Test func emptiesWithTheBuffer() {
        let session = session(":", "ঃ")
        session.deleteBackward()
        #expect(session.markedText.isEmpty)
    }
}

/// What a commit may teach `LearnedWordStore`.
struct LearnableCommitTests {
    @Test(arguments: [
        ("আমি", "ami"),
        ("মানুস", "manus"),
        ("স্কুল", "school"),
    ])
    func aBanglaWordIsLearnable(committed: String, roman: String) {
        #expect(CompositionSession.isLearnable(committed, typedRoman: roman))
    }

    @Test(arguments: [
        ("😄", ":D"),     // an emoji picked for an emoticon with a letter in it
        ("😆", "xD"),
        ("😃", ":)"),
        (":D", ":D"),     // the literal committed as itself
        ("school", "school"),
        ("ঃড", ":D"),     // begins with a combining mark, which no Bangla word does
        ("ং", "ng"),
        ("ঃ)", ":)"),     // a token with no letter
        (",", ","),
        ("২০১১", "2011"),
    ])
    func nothingElseIs(committed: String, roman: String) {
        #expect(!CompositionSession.isLearnable(committed, typedRoman: roman))
    }
}
