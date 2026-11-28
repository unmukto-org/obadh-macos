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
}
