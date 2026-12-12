import CryptoKit
import Foundation
import Testing

private final class BundleToken {}

/// The engine's shared typing cases, as far as they hold for the Mac.
///
/// `TypingCases/cases.json` is `tests/typing-cases/cases.json` of obadh_engine at
/// tag v1.0.0, unchanged (its README there says how a case runs). The cases state
/// what the iOS keyboard does, and none of them names macOS: the Mac's bar order,
/// its smileys, its held word and its learning are its own. Two things in them
/// hold for every platform, and those are what run here:
///
/// - The engine's answers each case carries (literals, the generator's list,
///   literal frequencies, smileys) are what the Mac's bridge and bundled models
///   give for the same keys.
/// - The automatic replacement decision, which the Mac shares with iOS (the same
///   gate and thresholds, `AutoInsertGate`), decides the same way for the same
///   answers, except in the cases listed in `macPolicy`, where the Mac's own
///   policy differs.
@Suite(.serialized)
struct TypingCaseTests {
    /// SHA-256 of the vendored file; update it with the file.
    static let casesSHA256 = "6619f204c37de834dda2be372bb369b06e4c58a60c9bda00bb01bcf903d7d6db"

    static let casesURL = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .appendingPathComponent("TypingCases/cases.json")

    /// Cases whose steps the Mac decides differently by its own policy, with the
    /// reason. Everything else that runs must agree. Each is how the Mac has
    /// behaved since before engine 1.0, and none is the engine's to decide.
    static let macPolicy: [String: String] = [
        "delete-chandrabindu-pair": "backspace removes one key, not a qq pair (CompositionSession.deleteBackward)",
        "delete-odd-q-run": "backspace removes one key, and a literal that begins with a combining mark shows the keys (CompositionSession.markedText)",
        "khanda-ta-tqq-is-chandrabindu": "backspace removes one key, so tqq goes back to tq (ৎ), not t",
        "loanword-before-answer": "a commit before the fetch lands commits the literal; nothing is asked on the commit",
        "loanword-equal-to-literal": "only the first record can be a promoted loanword, and the typo gate still judges the list after it",
        "loanword-ignores-protection": "a protected word is never replaced, loanword or not (AutoInsertGate.isTrustedLoanword)",
        "loanword-mixed-case": "only the first record can be a promoted loanword, and it must pass the frequency-ratio rule",
        "loanword-undo-does-not-block-loanword": "undo protects the typed word, and a protected word is never replaced, loanword or not",
    ]

    let engine = ObadhBridgeClient.shared

    init() {
        ObadhBridgeClient.shared.openModel(in: Bundle(for: BundleToken.self))
    }

    static func loadCases() throws -> [[String: Any]] {
        let data = try Data(contentsOf: casesURL)
        return try #require(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
    }

    @Test func theVendoredCasesAreTheEngineV1Set() throws {
        let data = try Data(contentsOf: Self.casesURL)
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        #expect(digest == Self.casesSHA256)
    }

    // MARK: The engine's answers

    /// Every answer a case read from the real engine, asked again through the Mac's
    /// bridge against its bundled models. Constructed answers (hand-made gate lists
    /// placed at a threshold) are not the engine's, so they are not compared.
    @Test func theMacBridgeGivesTheAnswersEveryCaseCarries() throws {
        var mismatches: [String] = []
        var literals = 0, answers = 0, smileys = 0
        for spec in try Self.loadCases() {
            let id = spec["id"] as? String ?? "?"
            let fixtures = spec["engine"] as? [String: Any] ?? [:]
            for (keys, literal) in fixtures["literals"] as? [String: String] ?? [:] {
                literals += 1
                let mac = engine.literal(forKeys: keys)
                if mac != literal { mismatches.append("\(id) literal \(keys): engine case \(literal), Mac \(mac)") }
            }
            if fixtures["answersFrom"] as? String == "engine" {
                let slots = (spec["settings"] as? [String: Any])?["slots"] as? Int ?? 3
                let caseLiterals = fixtures["literals"] as? [String: String] ?? [:]
                for (keys, answer) in fixtures["answers"] as? [String: [String: Any]] ?? [:] {
                    answers += 1
                    let expected = Self.corrections(answer["gate"])
                    let ranked = engine.rank(committed: "", keys: keys, gateLimit: slots + 1)
                    if ranked.gate != expected {
                        mismatches.append("\(id) gate \(keys): engine case \(expected.map(\.text)), Mac \(ranked.gate.map(\.text))")
                    }
                    let frequency = UInt64(answer["literalFrequency"] as? String ?? "") ?? 0
                    let literal = caseLiterals[keys] ?? engine.literal(forKeys: keys)
                    let mac = engine.frequency(of: literal)
                    if mac != frequency { mismatches.append("\(id) literalFrequency \(keys): engine case \(frequency), Mac \(mac)") }
                }
            }
            // The cases read smileys in mode 1, where a Bangla digit matches the
            // ASCII digit in its place. The Mac asks in mode 0, where only the ASCII
            // keys match, so only those are compared.
            for (keys, smiley) in fixtures["smileys"] as? [String: [String: Any]] ?? [:] where keys.allSatisfy(\.isASCII) {
                smileys += 1
                let expected = smiley["emoji"] as? String
                let mac = engine.smiley(keys).emoji
                if mac != expected { mismatches.append("\(id) smiley \(keys): engine case \(expected ?? "none"), Mac \(mac ?? "none")") }
            }
        }
        print("OBADH-TYPING-CASES answers literals=\(literals) gates=\(answers) smileys=\(smileys) mismatched=\(mismatches.count)")
        #expect(literals > 0 && answers > 0 && smileys > 0)
        #expect(mismatches.isEmpty, "\(mismatches.joined(separator: "\n"))")
    }

    private static func corrections(_ value: Any?) -> [DetailedCorrection] {
        (value as? [[String: Any]] ?? []).map {
            DetailedCorrection(
                text: $0["text"] as? String ?? "",
                source: UInt8($0["source"] as? Int ?? 255),
                editCost: UInt16($0["editCost"] as? Int ?? 0),
                romanRepairCost: ($0["romanRepairCost"] as? Int).map(UInt16.init),
                frequency: UInt64($0["frequency"] as? String ?? "") ?? 0,
                confidence: ($0["confidence"] as? Int).map(UInt16.init)
            )
        }
    }

    // MARK: The automatic replacement decision

    /// The cases typed on letter keys, backspace and space alone, in a text field
    /// typed from its end, run through the Mac's composition with the case's
    /// answers. Each step compares the marked text with the open word's literal,
    /// what a commit would insert in its place, and after a space, the field.
    @Test func theMacDecidesReplacementsAsTheCasesSay() throws {
        var ran = 0
        var skipped = 0
        var differing: [String: [String]] = [:]
        for spec in try Self.loadCases() {
            let id = spec["id"] as? String ?? "?"
            guard let failures = run(spec) else { skipped += 1; continue }
            ran += 1
            if !failures.isEmpty { differing[id] = failures }
        }
        print("OBADH-TYPING-CASES decisions ran=\(ran) skipped=\(skipped) differing=\(differing.count)")
        for (id, failures) in differing.sorted(by: { $0.key < $1.key }) {
            print("OBADH-TYPING-CASES \(id): \(failures.joined(separator: "; "))")
        }
        #expect(ran > 0)
        #expect(Set(differing.keys) == Set(Self.macPolicy.keys),
                "unexpected: \(Set(differing.keys).subtracting(Self.macPolicy.keys).sorted()), no longer differing: \(Set(Self.macPolicy.keys).subtracting(differing.keys).sorted())")
    }

    private final class CaseEngine: BanglaTypingEngine {
        let literals: [String: String]
        init(_ literals: [String: String]) { self.literals = literals }
        func literal(forKeys keys: String) -> String { literals[keys] ?? keys }
    }

    /// Runs one case, or returns nil when it needs something the Mac has no form
    /// of: another field kind, a host edit, a tap, a smiley, or a key that is not a
    /// letter.
    private func run(_ spec: [String: Any]) -> [String]? {
        guard spec["field"] as? String == "text",
              (spec["fieldOptions"] as? [String: Any] ?? [:]).isEmpty,
              let start = spec["start"] as? [String: Any],
              let startText = start["text"] as? String,
              start["cursor"] as? Int == (startText as NSString).length
        else { return nil }
        let steps = spec["steps"] as? [[String: Any]] ?? []
        for step in steps {
            let event = step["event"] as? [String: Any] ?? [:]
            switch event["type"] as? String {
            case "insert":
                guard let text = event["text"] as? String,
                      text.allSatisfy({ $0.isASCII && $0.isLetter }) else { return nil }
            case "deleteBackward":
                guard event["unit"] == nil else { return nil }
            case "space":
                guard event["quick"] == nil else { return nil }
            default:
                return nil
            }
        }

        let fixtures = spec["engine"] as? [String: Any] ?? [:]
        let answers = fixtures["answers"] as? [String: [String: Any]] ?? [:]
        let startProtected = Set(fixtures["protected"] as? [String] ?? [])
        let settings = spec["settings"] as? [String: Any] ?? [:]
        let slots = settings["slots"] as? Int ?? 3
        let autoReplace = settings["autoReplace"] as? Bool ?? true
        let session = CompositionSession(engine: CaseEngine(fixtures["literals"] as? [String: String] ?? [:]),
                                         candidateLimit: { slots })
        var field = startText
        var protected = startProtected
        var failures: [String] = []

        func answer() {
            guard session.isActive, let answer = answers[session.roman] else { return }
            let gate = Self.corrections(answer["gate"])
            let display = answer["display"] as? [String] ?? gate.map(\.text)
            session.mergeCandidates(display, generation: session.generation)
            session.applyCorrections(
                baselineFrequency: UInt64(answer["literalFrequency"] as? String ?? "") ?? 0,
                corrections: gate,
                allowsTypoCorrection: autoReplace,
                isProtected: { protected.contains($0) }
            )
        }

        for (index, step) in steps.enumerated() {
            let event = step["event"] as? [String: Any] ?? [:]
            let expect = step["expect"] as? [String: Any] ?? [:]
            // A word space changed is held (`HeldWord`): the next backspace puts
            // back what was typed, without the space, and protects it; any other
            // key keeps the word.
            var undone = false
            if let held = session.heldWord {
                _ = session.takeHeldWord()
                if event["type"] as? String == "deleteBackward" {
                    field.removeLast(held.inserted.count)
                    field += held.typed
                    if CompositionSession.isLearnable(held.typed, typedRoman: held.typedRoman) {
                        protected.insert(held.typed)
                    }
                    undone = true
                }
            }
            switch undone ? nil : event["type"] as? String {
            case "insert":
                for character in event["text"] as? String ?? "" { session.append(character) }
                if event["answer"] as? String != "pending" { answer() }
            case "deleteBackward":
                if session.isActive {
                    session.deleteBackward()
                    if event["answer"] as? String != "pending" { answer() }
                } else if !field.isEmpty {
                    field.removeLast()
                }
            case "space":
                if let held = session.holdChangedWord() {
                    field += held.inserted
                } else if session.isActive {
                    field += (session.takeCommit() ?? "") + " "
                } else {
                    field += " "
                }
            default:
                break
            }

            let open = expect["open"] as? [String: Any]
            if let open {
                let literal = open["literal"] as? String
                if session.markedText != literal {
                    failures.append("step \(index) literal: case \(literal ?? "none"), Mac \(session.markedText)")
                }
                let replacement = open["replacement"] as? String
                let mac = session.selected == session.baseline ? nil : session.selected
                if mac != replacement {
                    failures.append("step \(index) replacement: case \(replacement ?? "none"), Mac \(mac ?? "none")")
                }
            } else if session.isActive {
                failures.append("step \(index): case has no open word, Mac has \(session.roman)")
            }
            if open == nil, let text = expect["text"] as? String, text != field {
                failures.append("step \(index) text: case \(text), Mac \(field)")
            }
        }
        return failures
    }
}
