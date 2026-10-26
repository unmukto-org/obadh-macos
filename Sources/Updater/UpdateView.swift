import SwiftUI

/// The updater's one window, in the installer's brand language and voice, so
/// updating Obadh looks like the same product that installed it.
struct UpdateView: View {
    let model: UpdateModel
    let onClose: () -> Void

    @Environment(\.colorScheme) private var scheme
    @State private var isRevealed = false

    var body: some View {
        ZStack {
            BrandBackground()

            content
                .padding(.horizontal, 40)
                .frame(maxWidth: 460)
                .id(screenID)
                .transition(
                    .asymmetric(
                        insertion: .opacity.combined(with: .offset(y: 18)),
                        removal: .opacity.combined(with: .offset(y: -14))
                    )
                )
        }
        .safeAreaInset(edge: .bottom) {
            actions
                .padding(.horizontal, 40)
                .padding(.bottom, 28)
                .frame(maxWidth: 460)
                .reveal(5, isVisible: isRevealed)
        }
        .frame(width: 520, height: 500)
        .animation(.smooth(duration: 0.45), value: screenID)
        .onAppear { isRevealed = true }
    }

    /// Changes only when the screen does, not with download progress, so the
    /// progress bar moves without the page being rebuilt each time.
    private var screenID: String {
        switch model.phase {
        case .checking: "checking"
        case .upToDate: "upToDate"
        case .available: "available"
        case .downloading: "downloading"
        case .verifying: "verifying"
        case .installing: "installing"
        case .finished(_, let isOn, let isRunning): "finished-\(isOn)-\(isRunning)"
        case .failed: "failed"
        }
    }

    // MARK: - Screens

    @ViewBuilder private var content: some View {
        switch model.phase {
        case .checking:
            page("arrow.triangle.2.circlepath", "Checking for updates…", nil)

        case .upToDate(let installed):
            page("checkmark.seal.fill", "Obadh is up to date",
                 "Version \(installed) is the newest.", tint: .green)

        case .available(let release, let installed):
            VStack(spacing: 0) {
                page("arrow.down.circle", "Obadh \(release.version)\nis available",
                     "You have \(installed). macOS will ask for your password to install it.")
                if !release.notes.isEmpty {
                    ReleaseNotes(markdown: release.notes)
                        .padding(.top, 18)
                }
            }

        case .downloading(let release, let fraction):
            VStack(spacing: 0) {
                page("arrow.down.circle", "Downloading\nObadh \(release.version)…", nil)
                ProgressView(value: fraction)
                    .progressViewStyle(.linear)
                    .tint(.obadhTeal)
                    .frame(maxWidth: 280)
                    .padding(.top, 22)
            }

        case .verifying:
            page("checkmark.shield", "Checking the download…",
                 "Making sure it is signed by Obadh's developer and notarized by Apple.")

        case .installing(let release):
            page("arrow.triangle.2.circlepath", "Installing\nObadh \(release.version)…",
                 "Enter your password when macOS asks.")

        case .finished(let release, isOn: true, isRunning: true):
            page("checkmark.seal.fill", "Obadh is updated",
                 "Version \(release.version) is installed. Keep typing; there is nothing else to do.", tint: .green)
        case .finished(let release, isOn: true, isRunning: false):
            page("checkmark.seal.fill", "Obadh is updated",
                 "Version \(release.version) is installed. It starts the next time you type; if an app does not respond, switch to another app and back.", tint: .green)
        case .finished(let release, isOn: false, _):
            page("keyboard", "Obadh is updated",
                 "Version \(release.version) is installed but not turned on. In Keyboard settings, add it under Bangla.")

        case .failed(let problem):
            page("exclamationmark.triangle", title(for: problem.kind), problem.message,
                 tint: .orange, detail: problem.detail)
        }
    }

    private func title(for kind: UpdateModel.Problem.Kind) -> String {
        switch kind {
        case .check: "Couldn't check for updates"
        case .download: "Couldn't download the update"
        case .verification: "The update wasn't installed"
        case .install: "Couldn't install the update"
        case .notInstalled: "Obadh isn't installed"
        case .installTimedOut: "The update didn't finish"
        case .damaged: "Obadh needs to be reinstalled"
        }
    }

    // MARK: - Actions

    @ViewBuilder private var actions: some View {
        VStack(spacing: 4) {
            switch model.phase {
            case .checking, .downloading, .verifying, .installing:
                spinner

            case .upToDate:
                primaryButton("Done", action: onClose)

            case .available(let release, _):
                primaryButton("Update Now") { model.install(release) }
                secondaryButtons(("Not Now", onClose), ("Release Notes", { open(release.pageURL) }))

            case .finished(_, isOn: true, _):
                primaryButton("Done", action: onClose)
            case .finished(_, isOn: false, _):
                primaryButton("Open Keyboard Settings") {
                    open(URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension")!)
                }
                secondaryButtons(("Done", onClose))

            case .failed(let problem) where problem.kind == .notInstalled:
                primaryButton("Download Obadh") { open(model.fallbackURL) }
                secondaryButtons(("Close", onClose))
            case .failed(let problem) where problem.kind == .installTimedOut || problem.kind == .damaged:
                // No Try Again: what is installed is unknown or untrusted, and the
                // installer is what repairs it, whatever state it is in.
                primaryButton("Download from GitHub") { open(model.fallbackURL) }
                secondaryButtons(("Close", onClose))
            case .failed:
                primaryButton("Try Again") { model.retry() }
                // Always offered: the manual way to update works whatever failed here.
                secondaryButtons(("Download from GitHub", { open(model.fallbackURL) }), ("Close", onClose))
            }
        }
    }

    private func open(_ url: URL) {
        NSWorkspace.shared.open(url)
    }

    // MARK: - Pieces

    private func page(_ symbol: String, _ heading: String, _ body: String?,
                      tint: Color = .obadhTeal, detail: String? = nil) -> some View {
        VStack(spacing: 0) {
            halo(symbol, tint: tint)
            Text(heading)
                .font(BrandFont.title)
                .tracking(-0.4)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 26)
            if let body {
                Text(body)
                    .font(BrandFont.body)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 14)
            }
            if let detail, !detail.isEmpty {
                Text(detail)
                    .font(BrandFont.caption)
                    .foregroundStyle(.tertiary)
                    .multilineTextAlignment(.center)
                    .lineLimit(3)
                    .textSelection(.enabled)
                    .padding(.top, 10)
            }
        }
    }

    private func halo(_ symbol: String, tint: Color) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 42, weight: .regular))
            .symbolRenderingMode(.hierarchical)
            .foregroundStyle(scheme == .dark ? tint : Color.obadhDeep)
            .frame(width: 104, height: 104)
            .background(
                Circle()
                    .fill(.ultraThinMaterial)
                    .overlay(Circle().stroke(tint.opacity(0.25), lineWidth: 1))
            )
            .shadow(color: tint.opacity(0.22), radius: 24, y: 8)
    }

    /// Same height as the button it replaces, so the footer does not jump.
    private var spinner: some View {
        ProgressView()
            .controlSize(.small)
            .frame(maxWidth: .infinity)
            .frame(height: 45)
    }

    private func primaryButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .buttonStyle(BrandButtonStyle())
            .keyboardShortcut(.defaultAction)
    }

    private func secondaryButtons(_ buttons: (String, () -> Void)...) -> some View {
        HStack(spacing: 24) {
            ForEach(Array(buttons.enumerated()), id: \.offset) { _, button in
                Button(button.0, action: button.1)
                    .buttonStyle(.plain)
                    .font(BrandFont.body)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 10)
            }
        }
    }
}

/// The release's notes, rendered from GitHub's Markdown as inline text only: no
/// images, no HTML, no links that act on their own. Text from the feed is never
/// anything but text here.
private struct ReleaseNotes: View {
    let markdown: String

    var body: some View {
        ScrollView {
            Text(rendered)
                .font(BrandFont.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
        }
        .frame(maxHeight: 120)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(.white.opacity(0.08)))
    }

    private var rendered: AttributedString {
        let options = AttributedString.MarkdownParsingOptions(
            allowsExtendedAttributes: false,
            interpretedSyntax: .inlineOnlyPreservingWhitespace,
            failurePolicy: .returnPartiallyParsedIfPossible
        )
        var text = (try? AttributedString(markdown: markdown, options: options)) ?? AttributedString(markdown)
        // Links are shown as text and do nothing when clicked: the Release Notes
        // button is the one way out to GitHub, and it goes where the feed was checked
        // to point.
        let linked = text.runs.filter { $0.link != nil }.map(\.range)
        for range in linked {
            text[range].link = nil
        }
        return text
    }
}
