import CryptoKit
import Foundation
import Testing

// The bundled acknowledgements record a SHA-256 of every input that decides what
// ships (the bridge's Cargo.toml and Cargo.lock). If one changes without
// `scripts/generate-acknowledgements.py` being rerun, the app would ship a stale
// license list; this fails instead. The script's own `--check` is the full
// comparison; this one needs no cargo.

private let repositoryRoot = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

private struct BundledAcknowledgements: Decodable {
    struct Section: Decodable { let shipped: Bool; let components: [Component] }
    struct Component: Decodable { let name: String; let license: String; let texts: [Int] }
    let inputs: [String: String]
    let sections: [Section]
    let texts: [String]

    static func load() throws -> BundledAcknowledgements {
        let data = try Data(contentsOf: repositoryRoot.appendingPathComponent("Resources/Acknowledgements.json"))
        return try JSONDecoder().decode(BundledAcknowledgements.self, from: data)
    }
}

struct AcknowledgementsTests {
    @Test func inputsMatchWhatTheAcknowledgementsWereGeneratedFrom() throws {
        let acknowledgements = try BundledAcknowledgements.load()
        #expect(!acknowledgements.inputs.isEmpty)
        for (path, recorded) in acknowledgements.inputs.sorted(by: { $0.key < $1.key }) {
            let data = try Data(contentsOf: repositoryRoot.appendingPathComponent(path))
            let current = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            #expect(current == recorded,
                    "\(path) changed since the acknowledgements were generated. Run scripts/generate-acknowledgements.py.")
        }
    }

    @Test func everyShippedComponentHasItsLicenseText() throws {
        let acknowledgements = try BundledAcknowledgements.load()
        let components = acknowledgements.sections.filter(\.shipped).flatMap(\.components)
        #expect(!components.isEmpty)
        for component in components {
            #expect(!component.license.isEmpty, "\(component.name)")
            #expect(!component.texts.isEmpty, "\(component.name) has no license text")
            #expect(component.texts.allSatisfy(acknowledgements.texts.indices.contains), "\(component.name)")
        }
    }

    /// Voice typing links sherpa-onnx with what it is built from, and ships a
    /// speech model. Each has to be listed with its license, and the model with
    /// the notice of what Obadh changed in it.
    @Test func theSpeechRuntimeAndModelAreListed() throws {
        let acknowledgements = try BundledAcknowledgements.load()
        let components = acknowledgements.sections.filter(\.shipped).flatMap(\.components)
        for name in ["sherpa-onnx", "ONNX Runtime", "kaldi-native-fbank", "KISS FFT", "kaldi-decoder",
                     "kaldifst", "OpenFst", "simple-sentencepiece", "JSON for Modern C++", "Eigen"] {
            #expect(components.contains { $0.name == name }, "\(name) is not listed")
        }
        let model = try #require(components.first { $0.name == "Bangla streaming speech model" })
        #expect(model.license == "Apache-2.0")
        let texts = model.texts.map { acknowledgements.texts[$0] }
        #expect(texts.contains { $0.contains("Apache License") })
        #expect(texts.contains { $0.contains("Modified by Obadh") })
        // Nothing GPL may be listed, because nothing GPL may be linked: the build
        // script compiles text to speech (and with it eSpeak NG) out.
        #expect(!components.contains { $0.license.contains("GPL") && !$0.license.contains("MPL") })
    }
}
