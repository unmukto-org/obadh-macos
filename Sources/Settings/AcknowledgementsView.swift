import SwiftUI

/// The third-party components Obadh ships, and their license texts.
///
/// Read from `Acknowledgements.json`, which `scripts/generate-acknowledgements.py`
/// generates from the engine bridge's Cargo graph and
/// `scripts/acknowledgements/config.json`. `THIRD_PARTY_NOTICES.md` comes from the
/// same run, so the two cannot disagree. Do not edit the JSON by hand.
struct Acknowledgements: Decodable, Sendable {
    struct Section: Decodable, Sendable, Identifiable {
        let title: String
        let components: [Component]
        var id: String { title }
    }

    struct Component: Decodable, Sendable, Identifiable, Hashable {
        let name: String
        let version: String
        let license: String
        let url: String
        let note: String
        /// Indices into `texts`; identical license texts are stored once.
        let texts: [Int]
        var id: String { "\(name) \(version)" }
    }

    let sections: [Section]
    let texts: [String]

    /// Decoded on first use, never on the keystroke path.
    static let bundled: Acknowledgements? = {
        guard let url = Bundle.main.url(forResource: "Acknowledgements", withExtension: "json"),
              let data = try? Data(contentsOf: url)
        else { return nil }
        return try? JSONDecoder().decode(Acknowledgements.self, from: data)
    }()
}

/// Shown as a sheet on the settings window: a sidebar of components, and the
/// selected one's license text.
struct AcknowledgementsView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var selection: Acknowledgements.Component?
    private let acknowledgements = Acknowledgements.bundled

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                List(selection: $selection) {
                    ForEach(acknowledgements?.sections ?? []) { section in
                        Section(section.title) {
                            ForEach(section.components) { component in
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(component.name)
                                    Text([component.version, component.license].filter { !$0.isEmpty }.joined(separator: " · "))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                .tag(component)
                            }
                        }
                    }
                }
                .listStyle(.sidebar)
                .frame(width: 240)

                Divider()

                detail
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            Divider()

            HStack {
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(12)
        }
        .frame(width: 720, height: 520)
        .onAppear {
            if selection == nil { selection = acknowledgements?.sections.first?.components.first }
        }
    }

    @ViewBuilder
    private var detail: some View {
        if let acknowledgements, let component = selection {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    Text(component.name)
                        .font(.title3.bold())
                    Text([component.version, component.license].filter { !$0.isEmpty }.joined(separator: " · "))
                        .foregroundStyle(.secondary)
                    Text(component.note)
                        .foregroundStyle(.secondary)
                    if let url = URL(string: component.url) {
                        Link(component.url, destination: url)
                    }
                    ForEach(component.texts, id: \.self) { index in
                        Divider()
                        // One view per paragraph, so the longest texts are laid
                        // out lazily as they scroll.
                        ForEach(Array(LicenseParagraphs.split(acknowledgements.texts[index]).enumerated()), id: \.offset) { _, paragraph in
                            Text(paragraph)
                                .font(.callout)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
                .padding(20)
            }
            .id(component.id)
        } else {
            Text(acknowledgements == nil ? "Acknowledgements Unavailable" : "No Selection")
                .foregroundStyle(.secondary)
        }
    }
}

/// License files are hard-wrapped at about 80 columns. Prose paragraphs are
/// rejoined into one line each; anything laid out by hand (lists, tables, rules,
/// aligned columns) keeps its line breaks.
enum LicenseParagraphs {
    static func split(_ text: String) -> [String] {
        text.components(separatedBy: "\n\n")
            .map(reflow)
            .filter { !$0.isEmpty }
    }

    static func reflow(_ paragraph: String) -> String {
        let lines = paragraph.split(separator: "\n")
            .map(String.init)
            .filter { !$0.allSatisfy(\.isWhitespace) }
        let trimmed = lines.map { $0.trimmingCharacters(in: .whitespaces) }
        if trimmed.count > 1, !trimmed.contains(where: isLaidOut) {
            return trimmed.joined(separator: " ")
        }
        let indent = lines.map { $0.prefix(while: { $0 == " " }).count }.min() ?? 0
        return lines.map { String($0.dropFirst(indent)) }.joined(separator: "\n")
    }

    private static func isLaidOut(_ line: String) -> Bool {
        if line.contains("   ") { return true }
        if let first = line.first, "*-•=_#|+".contains(first) { return true }
        return false
    }
}
