import SwiftUI

/// First-run setup, shown once by the installer. Three steps: what it is, add it,
/// how to switch to it.
///
/// Mirrors obadh-ios's first run, in the same brand language and the same voice, so
/// the two apps introduce themselves the same way. What differs is the middle step:
/// on iOS the user has to walk to Settings and add the keyboard by hand, while here
/// `TISRegisterInputSource` and `TISEnableInputSource` do it, so the step is a
/// button rather than a set of instructions.
struct OnboardingView: View {
    private enum Step {
        case welcome, setup, done
    }

    var onFinish: () -> Void = { NSApp.terminate(nil) }

    @Environment(\.colorScheme) private var scheme
    /// The middle step is a small machine, not two booleans. Cross-fading a label
    /// and a button stack in place left the old and new text overlapping on screen.
    private enum Setup {
        case idle, working, awaitingApproval, failed
    }

    @State private var step: Step = .welcome
    @State private var setup: Setup = .idle
    @State private var isRevealed = false

    var body: some View {
        ZStack {
            BrandBackground()

            content
                .padding(.horizontal, 40)
                .frame(maxWidth: 460)
                // Recreating on `step` is what drives the transition.
                .id(step)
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
        .frame(width: 520, height: 470)
        .onAppear { isRevealed = true }
        // A fast path, and a way to recover if the source is added by another
        // route entirely (Keyboard settings). The poll in waitForApproval is what
        // actually carries the flow, since this notification did not arrive here.
        .onReceive(DistributedNotificationCenter.default().publisher(
            for: InputSourceInstaller.enabledSourcesChangedNotification
        )) { _ in
            guard setup == .awaitingApproval || setup == .failed else { return }
            guard InputSourceInstaller.isInstalledAndEnabled else { return }
            InputSourceInstaller.selectFreshly()
            Task { await confirmAdded() }
        }
    }

    // MARK: - Steps

    @ViewBuilder private var content: some View {
        switch step {
        case .welcome: welcome
        case .setup: setupStep
        case .done: done
        }
    }

    private var welcome: some View {
        VStack(spacing: 0) {
            BrandMark()
                .reveal(0, isVisible: isRevealed)

            Text("Obadh")
                .font(BrandFont.wordmark(50))
                .tracking(-0.5)
                .foregroundStyle(BrandGradient.wordmark(scheme))
                .padding(.top, 30)
                .reveal(1, isVisible: isRevealed)

            Text("ভাষা হোক আরও উন্মুক্ত")
                .font(BrandFont.bangla(19))
                .foregroundStyle(scheme == .dark ? Color.obadhTealLight : Color.obadhDeep)
                .opacity(0.9)
                .padding(.top, 10)
                .reveal(2, isVisible: isRevealed)
        }
    }

    private var setupStep: some View {
        VStack(spacing: 0) {
            switch setup {
            case .idle, .working:
                halo("keyboard")
                title("Add Obadh to\nyour input sources")
                    .padding(.top, 26)
                // Says what is about to happen, rather than congratulating
                // ourselves on what it does not do.
                message("macOS will ask for your password.")
                    .padding(.top, 14)
            case .awaitingApproval:
                halo("hand.raised")
                title("Allow Obadh")
                    .padding(.top, 26)
                message("macOS is asking whether to enable it. Choose Allow.")
                    .padding(.top, 14)
            case .failed:
                halo("keyboard")
                title("Add Obadh by hand")
                    .padding(.top, 26)
                message("Obadh could not be added automatically. Add it in Keyboard settings, under Bangla.")
                    .padding(.top, 14)
            }
        }
        // Replaced rather than cross-faded, so two states never occupy the same
        // space at once.
        .id(setup)
    }

    private var done: some View {
        VStack(spacing: 0) {
            halo("checkmark.seal.fill", tint: .green)

            title("You're all set")
                .padding(.top, 26)

            message("Press the Globe key or Control-Space to switch to Obadh, then type Bangla in Roman letters.")
                .padding(.top, 14)
        }
    }

    // MARK: - Actions

    @ViewBuilder private var actions: some View {
        VStack(spacing: 4) {
            switch step {
            case .welcome:
                primaryButton("Get Started") { advance(to: .setup) }

            case .setup:
                switch setup {
                case .idle:
                    primaryButton("Add Obadh") { addInputSource() }
                case .working, .awaitingApproval:
                    // Same height as the button it replaces, so the footer does not
                    // jump when the state changes.
                    ProgressView()
                        .controlSize(.small)
                        .frame(maxWidth: .infinity)
                        .frame(height: 45)
                case .failed:
                    primaryButton("Open Keyboard Settings", action: openKeyboardSettings)
                    // Without this the step is a trap: someone who cannot add it
                    // right now has no way forward.
                    secondaryButton("Not now") { advance(to: .done) }
                }

            case .done:
                primaryButton("Done", action: onFinish)
            }
        }
    }

    private func addInputSource() {
        setup = .working
        Task {
            do {
                // Put the app where an input method available to every account has
                // to live. Already there (setup re-run from the menu) means nothing
                // to copy.
                if !SystemInstall.isInstalledCopy() {
                    try SystemInstall.install()
                }
            } catch SystemInstall.Failure.cancelled {
                // They dismissed the password prompt. That is a decision, not a
                // failure, so go back to the button rather than accusing the system
                // of not working.
                setup = .idle
                return
            } catch {
                setup = .failed
                return
            }

            // Register the copy that is actually installed: this one when setup is
            // re-run from an Input Methods directory, the system copy otherwise.
            let installed = SystemInstall.isInstalledCopy() ? Bundle.main.bundleURL : SystemInstall.destinationURL
            switch await InputSourceInstaller.setUp(bundleURL: installed) {
            case .ready:
                await confirmAdded()
            case .awaitingApproval:
                // macOS is asking whether to allow it. Wait for the answer.
                setup = .awaitingApproval
                await waitForApproval()
            case .notEnabled, .notFound:
                setup = .failed
            }
        }
    }

    /// Wait for macOS's consent dialog to be answered.
    ///
    /// The check is asked of a FRESH process, which is the whole trick. A process's
    /// view of the input source list is cached: measured with logging on a real
    /// approval, this process reported the source missing and disabled on every one
    /// of its polls, while a process launched a second later reported it present and
    /// enabled. The notification, the enabled flag and a direct select all failed for
    /// that one reason, not three.
    ///
    /// There is no deadline on a person reading a dialog, so this waits minutes, not
    /// seconds. Giving up early is what previously declared failure over a live prompt.
    private func waitForApproval() async {
        for _ in 0..<430 {   // ~5 minutes at 700 ms
            try? await Task.sleep(for: .milliseconds(700))
            guard setup == .awaitingApproval else { return }

            // Asked of a FRESH process, because this one's view is cached and will
            // report the source disabled forever. See the note in main.swift.
            guard await SystemInstall.isSelectedByFreshProcess() else { continue }
            await confirmAdded()
            return
        }
        // Still unanswered after a long wait. Offer the manual route rather than
        // spinning forever.
        if setup == .awaitingApproval { setup = .failed }
    }

    /// Straight to the last step. There was a separate "Obadh is added" screen
    /// here, with the same green seal and the same shape as "You're all set", shown
    /// for 900 ms before replacing itself. Two success screens in a row is one too
    /// many; the seal on the final step already carries the confirmation.
    private func confirmAdded() async {
        advance(to: .done)
    }

    private func openKeyboardSettings() {
        NSWorkspace.shared.open(
            URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension")!
        )
        advance(to: .done)
    }

    private func advance(to next: Step) {
        withAnimation(.smooth(duration: 0.45)) { step = next }
    }

    // MARK: - Pieces

    private func halo(_ symbol: String, tint: Color = .obadhTeal) -> some View {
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

    private func title(_ text: String) -> some View {
        Text(text)
            .font(BrandFont.title)
            .tracking(-0.4)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func message(_ text: String) -> some View {
        Text(text)
            .font(BrandFont.body)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func primaryButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .buttonStyle(BrandButtonStyle())
            .keyboardShortcut(.defaultAction)
    }

    private func secondaryButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .buttonStyle(.plain)
            .font(BrandFont.body)
            .foregroundStyle(.secondary)
            .padding(.vertical, 10)
    }
}

#Preview {
    OnboardingView(onFinish: {})
}
