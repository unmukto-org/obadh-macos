import SwiftUI

/// The settings pane.
///
/// A grouped `Form` is what gives System Settings its look, so using it directly
/// is both less code than drawing cards and correct by construction in light and
/// dark, at every text size, and under VoiceOver.
///
/// `@AppStorage` writes straight to `UserDefaults.standard`, the same store
/// `ObadhPreferences` reads, so a change here reaches the next keystroke with
/// nothing in between.
struct SettingsView: View {
    @AppStorage(ObadhPreferences.candidateBarEnabledKey)
    private var candidateBarEnabled = ObadhPreferences.defaultCandidateBarEnabled

    @AppStorage(ObadhPreferences.candidateCountKey)
    private var candidateCount = ObadhPreferences.defaultCandidateCount

    @AppStorage(ObadhPreferences.autoInsertEnabledKey)
    private var autoInsertEnabled = ObadhPreferences.defaultAutoInsertEnabled

    var body: some View {
        // Labels only, no explanatory subtitles. Apple's own toggles in this pane
        // ("Correct spelling automatically", "Capitalize words automatically",
        // "Add period with double-space") carry none, and a settings row that has to
        // explain itself usually needs a better label instead.
        Form {
            Section("Suggestions") {
                Toggle("Show suggestions", isOn: $candidateBarEnabled)

                Picker("Suggestions shown", selection: $candidateCount) {
                    ForEach(Array(ObadhPreferences.candidateCountRange), id: \.self) { count in
                        Text(count.formatted()).tag(count)
                    }
                }
                .disabled(!candidateBarEnabled)
            }

            Section {
                // The wording macOS itself uses, in Keyboard settings.
                Toggle("Correct spelling automatically", isOn: $autoInsertEnabled)
                    .disabled(!candidateBarEnabled)
            } header: {
                Text("Autocorrect")
            } footer: {
                // The one thing worth a line: it is the only way to refuse a
                // correction, and nothing on screen would suggest it.
                Text("Press the left arrow to keep your own spelling.")
            }
        }
        .formStyle(.grouped)
        .frame(width: 480)
        .fixedSize(horizontal: false, vertical: true)
    }
}

#Preview {
    SettingsView()
}
