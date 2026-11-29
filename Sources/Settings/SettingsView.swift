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

    @AppStorage(UpdateDefaults.automaticChecksKey)
    private var automaticUpdateChecks = UpdateDefaults.defaultAutomaticChecks

    /// Written by Obadh Updater after each check, so the row below changes while
    /// the window is open when a check finds something.
    @AppStorage(UpdateDefaults.availableVersionKey)
    private var availableUpdate: String?

    @StateObject private var voice = VoiceSettingsModel()

    private let learnedWords = LearnedWordStore()
    /// Shown next to Reset so the button is not blind. Autocorrect learns words
    /// silently, and this row is the only place that state is visible or undoable.
    @State private var learnedWordCount = 0
    @State private var showingAcknowledgements = false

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

                // "Learned" is AppKit's own word for this: its text menus offer
                // "Learn Spelling" and "Ignore Spelling".
                LabeledContent("Learned words") {
                    HStack(spacing: 10) {
                        Text(learnedWordCount.formatted())
                            .foregroundStyle(.secondary)
                        Button("Reset") {
                            learnedWords.clear()
                            learnedWordCount = 0
                        }
                        .disabled(learnedWordCount == 0)
                    }
                }
            } header: {
                Text("Autocorrect")
            } footer: {
                // The one thing worth a line: how to refuse a correction, which
                // nothing on screen would suggest.
                Text("Press the left arrow before space, or backspace right after it, to keep your own spelling. Obadh learns that word and stops correcting it.")
            }

            VoiceSettingsSection(model: voice)

            Section {
                // Sparkle's wording, which is what most Mac apps outside the App
                // Store say for this.
                Toggle("Automatically check for updates", isOn: $automaticUpdateChecks)

                LabeledContent("Obadh \(UpdaterLauncher.runningVersion?.description ?? "")") {
                    if let update = offeredUpdate {
                        Button("Update to \(update.description)…") { UpdaterLauncher.showUpdater() }
                    } else {
                        Button("Check Now") { UpdaterLauncher.showUpdater() }
                    }
                }
            } header: {
                Text("Updates")
            } footer: {
                // The one network request Obadh makes, said where it is switched off.
                Text("Once a day, Obadh Updater asks GitHub for the newest release. Nothing you type or say is ever sent.")
            }

            Section {
                LabeledContent("Third-party software") {
                    Button("Acknowledgements…") { showingAcknowledgements = true }
                }
            }
        }
        .formStyle(.grouped)
        .sheet(isPresented: $showingAcknowledgements) { AcknowledgementsView() }
        .frame(width: 480)
        .fixedSize(horizontal: false, vertical: true)
        // Refreshed when the window becomes key, not only onAppear. The settings
        // window is kept and reused, so onAppear fires once for the life of the
        // process and the count would be whatever it was the first time.
        .onAppear(perform: refreshLearnedWordCount)
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
            refreshLearnedWordCount()
            // System Settings may have changed a shortcut or the microphone
            // permission while this window was behind it.
            voice.refresh()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { _ in
            voice.stopRecording()
        }
    }

    /// Only a release newer than this one: once it installs, the stored version is
    /// no longer newer and the row goes back to Check Now on its own.
    private var offeredUpdate: ReleaseVersion? {
        guard let availableUpdate, let version = ReleaseVersion(availableUpdate),
              let running = UpdaterLauncher.runningVersion, version > running
        else { return nil }
        return version
    }

    private func refreshLearnedWordCount() {
        learnedWordCount = learnedWords.protectedWords().count
    }
}

#Preview {
    SettingsView()
}
