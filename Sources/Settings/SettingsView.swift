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

    var body: some View {
        Form {
            Section {
                Toggle(isOn: $candidateBarEnabled) {
                    Text("Show suggestions")
                    Text("Alternative spellings appear under the word you are typing.")
                }

                Picker("Suggestions shown", selection: $candidateCount) {
                    ForEach(Array(ObadhPreferences.candidateCountRange), id: \.self) { count in
                        Text(count.formatted()).tag(count)
                    }
                }
                .disabled(!candidateBarEnabled)
            } header: {
                Text("Suggestions")
            } footer: {
                Text("Move through them with the arrow keys, Tab, or Control-N and Control-P. Return or space inserts the highlighted one, and Escape hides them.")
                    .foregroundStyle(.secondary)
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
