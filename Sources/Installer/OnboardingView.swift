import SwiftUI

/// The whole installer: install, update, turn on, and uninstall.
///
/// Mirrors obadh-ios's first run, in the same brand language and the same voice, so
/// the two apps introduce themselves the same way. What differs is that here
/// `TISRegisterInputSource` and `TISEnableInputSource` do the work, so turning Obadh
/// on is a button rather than a set of instructions.
///
/// Opening it works out what is already on the Mac and offers the one thing that
/// makes sense: add it, update it, turn it on for this account, or say it is
/// installed. Every step that waits runs as the single `job`, which is cancelled
/// whenever another starts, so nothing from an earlier attempt can act later.
struct OnboardingView: View {
    enum Plan: Hashable {
        case install
        case update(from: String)
        case installed(isOn: Bool)
        case newerInstalled(String)
    }

    enum Outcome: Hashable {
        case allSet, upToDate, installedNotOn, uninstalled
    }

    enum Problem: Hashable {
        case install, uninstall, check
    }

    enum Screen: Hashable {
        case welcome
        case working(String)
        case plan(Plan)
        /// macOS's Allow prompt should be up. `overdue` once it has had time to be
        /// answered: after Don't Allow, or with the prompt buried behind a window,
        /// waiting longer would never end, so asking again is offered.
        case awaitingApproval(overdue: Bool)
        /// Installed, but macOS did not turn it on. Still watching, so adding it
        /// from Keyboard settings finishes setup on its own.
        case turnOnManually
        case confirmUninstall
        /// Voice typing: its switch and both shortcuts, shown once Obadh is on.
        case voice
        case finished(Outcome)
        case failed(Problem, detail: String)
    }

    var onFinish: () -> Void

    @Environment(\.colorScheme) private var scheme
    @State private var screen: Screen

    /// `startingAt` is for previews, which is how a screen deep in the flow gets
    /// looked at without installing anything.
    init(onFinish: @escaping () -> Void = { NSApp.terminate(nil) }, startingAt screen: Screen = .welcome) {
        self.onFinish = onFinish
        _screen = State(initialValue: screen)
    }
    @State private var job: Task<Void, Never>?
    @State private var isRevealed = false
    @State private var voiceEnabled = VoiceSettings.shared().isEnabled
    /// Read when the voice screen appears, so it shows the shortcuts as they are
    /// set on this Mac (an update keeps what the user chose) and whether macOS
    /// has since taken either.
    @State private var voiceShortcuts = VoiceShortcutStatus.evaluate(settings: .shared(), system: .none)

    private var newVersion: String { SystemInstall.bundledVersion?.description ?? "" }

    var body: some View {
        ZStack {
            BrandBackground()

            content
                .padding(.horizontal, 40)
                .frame(maxWidth: 460)
                // Recreating on the screen is what drives the transition, and it
                // means two screens never occupy the same space at once.
                .id(screen)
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
    }

    // MARK: - Screens

    @ViewBuilder private var content: some View {
        switch screen {
        case .welcome:
            welcome

        case .working(let label):
            page("keyboard", label, nil)

        case .plan(.install):
            page("keyboard", "Add Obadh to\nyour input sources", "macOS will ask for your password.")
        case .plan(.update(let from)):
            page("arrow.triangle.2.circlepath", "Update Obadh",
                 "Version \(from) is installed. This updates it to \(newVersion). macOS will ask for your password.")
        case .plan(.installed(isOn: true)):
            page("checkmark.seal.fill", "Obadh is installed",
                 "Version \(newVersion) is installed and turned on.", tint: .green)
        case .plan(.installed(isOn: false)):
            page("keyboard", "Turn on Obadh",
                 "Obadh is installed on this Mac but not turned on for your account.")
        case .plan(.newerInstalled(let installed)):
            page("info.circle", "A newer Obadh\nis installed",
                 "Version \(installed) is installed. This installer has \(newVersion).")

        case .awaitingApproval(let overdue):
            page("hand.raised", "Allow Obadh",
                 overdue
                    ? "Don't see the prompt, or chose Don't Allow? Ask again, or add Obadh in Keyboard settings."
                    : "macOS is asking whether to enable it. Choose Allow.")
        case .turnOnManually:
            page("keyboard", "Turn on Obadh",
                 "Obadh is installed. In Keyboard settings, click Edit next to Input Sources, then + and add it under Bangla.")

        case .confirmUninstall:
            page("trash", "Uninstall Obadh?",
                 "This removes Obadh for everyone on this Mac. Your settings and learned words are kept, in case you install it again.")

        case .voice:
            voice

        case .finished(.allSet):
            page("checkmark.seal.fill", "You're all set",
                 "Press the Globe key or Control-Space to switch to Obadh, then type Bangla in Roman letters.", tint: .green)
        case .finished(.upToDate):
            page("checkmark.seal.fill", "Obadh is up to date",
                 "Version \(newVersion) is installed.", tint: .green)
        case .finished(.installedNotOn):
            page("keyboard", "Obadh is installed",
                 "Turn it on whenever you're ready: open this installer again, or add it in Keyboard settings under Bangla.")
        case .finished(.uninstalled):
            page("checkmark.circle", "Obadh is uninstalled",
                 "Your settings and learned words are kept, in case you install it again.", tint: .green)

        case .failed(.install, let detail):
            page("exclamationmark.triangle", "Couldn't install Obadh",
                 "Try again. Installing again also repairs a copy that was left incomplete.",
                 tint: .orange, detail: detail)
        case .failed(.uninstall, let detail):
            page("exclamationmark.triangle", "Couldn't uninstall Obadh",
                 "Obadh is still installed. Try again.", tint: .orange, detail: detail)
        case .failed(.check, let detail):
            page("exclamationmark.triangle", "Something is missing",
                 "This copy of the installer is incomplete. Download Obadh again.", tint: .orange, detail: detail)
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

    /// Voice typing, introduced where the user has just finished setting Obadh up:
    /// what it is, the switch, and the two shortcuts exactly as they are set.
    private var voice: some View {
        VStack(spacing: 0) {
            halo("mic.fill", size: 72)
            title("Voice typing")
                .padding(.top, 18)
            message("Speak Bangla and Obadh types it. Your speech is recognized on this Mac and never leaves it.")
                .padding(.top, 10)

            VStack(spacing: 0) {
                HStack {
                    Text("Voice typing").font(BrandFont.body)
                    Spacer()
                    Toggle("Voice typing", isOn: $voiceEnabled)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .tint(.obadhTeal)
                }
                .padding(.vertical, 10)
                .onChange(of: voiceEnabled) { _, enabled in
                    VoiceSettings.shared().isEnabled = enabled
                    InputSourceInstaller.log.notice("setup: voice typing \(enabled ? "on" : "off", privacy: .public)")
                }

                ForEach(VoiceShortcutRole.allCases.reversed(), id: \.self) { role in
                    Divider()
                    HStack {
                        Text(role.title).font(BrandFont.body)
                        Spacer()
                        keycaps(voiceShortcuts[role].shortcut)
                    }
                    .padding(.vertical, 9)
                    .opacity(voiceEnabled ? 1 : 0.45)
                }
            }
            .padding(.horizontal, 16)
            .background(RoundedRectangle(cornerRadius: 12).fill(.ultraThinMaterial))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.obadhTeal.opacity(0.2), lineWidth: 1))
            .padding(.top, 16)

            Text(voiceNote)
                .font(BrandFont.caption)
                .foregroundStyle(voiceShortcuts.hasConflict ? AnyShapeStyle(.orange) : AnyShapeStyle(.tertiary))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 10)
        }
        .onAppear {
            voiceEnabled = VoiceSettings.shared().isEnabled
            voiceShortcuts = VoiceShortcutStatus.evaluate(settings: .shared(), system: .current())
        }
    }

    /// Where to change the shortcuts, or, when macOS already uses one of them on
    /// this Mac, that instead: a shortcut that will not work should not be
    /// introduced as if it did.
    private var voiceNote: String {
        for role in VoiceShortcutRole.allCases {
            let item = voiceShortcuts[role]
            if let shortcut = item.shortcut, let conflict = item.conflicts.first {
                return "\(shortcut.displayString) will not work yet: \(conflict.message) Choose another in Obadh's Settings."
            }
        }
        return "It works while Obadh is the selected input source. Change the shortcuts in Settings, in Obadh's menu in the menu bar."
    }

    private func keycaps(_ shortcut: VoiceShortcut?) -> some View {
        HStack(spacing: 4) {
            if let shortcut {
                ForEach(Array(shortcut.keycaps.enumerated()), id: \.offset) { _, cap in
                    Text(cap)
                        .font(.system(size: 13, weight: .medium))
                        .padding(.horizontal, 7)
                        .frame(minWidth: 24, minHeight: 24)
                        .background(
                            RoundedRectangle(cornerRadius: 6)
                                .fill(Color.obadhTeal.opacity(scheme == .dark ? 0.22 : 0.14))
                        )
                }
            } else {
                Text("None").font(BrandFont.body).foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - Actions

    @ViewBuilder private var actions: some View {
        VStack(spacing: 4) {
            switch screen {
            case .welcome:
                primaryButton("Get Started") { check() }

            case .working:
                spinner

            case .plan(.install):
                primaryButton("Add Obadh") { install(updating: false) }
            case .plan(.update):
                primaryButton("Update") { install(updating: true) }
                secondaryButtons(("Uninstall…", confirmUninstall))
            case .plan(.installed(isOn: true)):
                primaryButton("Done", action: onFinish)
                secondaryButtons(("Voice Typing", { stop(); go(.voice) }), ("Reinstall", { install(updating: true) }),
                                 ("Uninstall…", confirmUninstall))
            case .plan(.installed(isOn: false)):
                primaryButton("Turn On") { run { await turnOn() } }
                secondaryButtons(("Uninstall…", confirmUninstall))
            case .plan(.newerInstalled):
                primaryButton("Done", action: onFinish)
                secondaryButtons(("Install \(newVersion)", { install(updating: true) }), ("Uninstall…", confirmUninstall))

            case .awaitingApproval(overdue: false):
                spinner
            case .awaitingApproval(overdue: true):
                primaryButton("Ask Again") { run { await turnOn() } }
                secondaryButtons(("Open Keyboard Settings", openKeyboardSettings))
            case .turnOnManually:
                primaryButton("Open Keyboard Settings", action: openKeyboardSettings)
                // Without this the step is a trap: someone who cannot turn it on
                // right now has no way forward.
                secondaryButtons(("Not Now", { stop(); go(.finished(.installedNotOn)) }))

            case .confirmUninstall:
                primaryButton("Uninstall") { uninstall() }
                secondaryButtons(("Cancel", check))

            case .voice:
                primaryButton("Done", action: onFinish)

            // Obadh is on: one more screen, for voice typing.
            case .finished(.allSet), .finished(.upToDate):
                primaryButton("Continue") { go(.voice) }

            case .finished:
                primaryButton("Done", action: onFinish)

            case .failed(.install, _):
                primaryButton("Try Again") { install(updating: true) }
                secondaryButtons(("Quit", onFinish))
            case .failed(.uninstall, _):
                primaryButton("Try Again") { uninstall() }
                secondaryButtons(("Cancel", check))
            case .failed(.check, _):
                primaryButton("Quit", action: onFinish)
            }
        }
    }

    // MARK: - Flow

    /// Replace any running job with this one.
    private func run(_ work: @escaping @MainActor () async -> Void) {
        job?.cancel()
        job = Task { await work() }
    }

    private func stop() {
        job?.cancel()
        job = nil
    }

    /// Work out what is on the Mac and offer the one thing that fits.
    private func check() {
        run {
            go(.working("One moment…"))
            guard let bundled = SystemInstall.bundledVersion else {
                go(.failed(.check, detail: "The input method is missing from Contents/Helpers."))
                return
            }
            guard let installed = SystemInstall.installedVersion else {
                go(.plan(.install))
                return
            }
            if installed < bundled {
                go(.plan(.update(from: installed.description)))
            } else if installed == bundled {
                let isOn = await isOn()
                guard !Task.isCancelled else { return }
                go(.plan(.installed(isOn: isOn)))
            } else {
                go(.plan(.newerInstalled(installed.description)))
            }
        }
    }

    /// Install, update, reinstall or downgrade. They are one operation: whatever is
    /// installed is replaced by the version this installer carries.
    private func install(updating: Bool) {
        run {
            // Asked before the files change: an update of a copy that was on should
            // stay on without asking the user anything again.
            let wasOn = SystemInstall.installedVersion != nil ? await isOn() : false
            guard !Task.isCancelled else { return }
            go(.working(updating ? "Updating…" : "Installing…"))
            // Who is using the input method now, so the new one can be started in
            // its place the moment it is installed (see InputMethodHandover).
            let previous = InputMethodHandover.runningProcesses()
            do {
                try SystemInstall.install()
            } catch SystemInstall.Failure.cancelled {
                // They dismissed the password prompt. That is a decision, not a
                // failure, so go back rather than accuse the system of anything.
                check()
                return
            } catch SystemInstall.Failure.failed(let message) {
                go(.failed(.install, detail: message))
                return
            } catch {
                go(.failed(.install, detail: "\(error)"))
                return
            }
            guard !Task.isCancelled else { return }
            InputSourceInstaller.log.notice("setup: copy finished")

            // First, before anything that can fail: whoever was typing with the old
            // input method gets the new one now, not after a registration problem.
            if !previous.isEmpty {
                let started = await InputMethodHandover.startInstalled(replacing: previous)
                InputSourceInstaller.log.notice("setup: new input method \(started ? "started" : "not started", privacy: .public)")
            }
            guard registerInProcess() else {
                go(.failed(.install, detail: "Obadh was copied, but macOS did not register it."))
                return
            }
            if wasOn, await isOn() {
                guard !Task.isCancelled else { return }
                go(.finished(.upToDate))
                return
            }
            await turnOn()
        }
    }

    /// Turn Obadh on for this account: enable, wait for the Allow prompt to be
    /// answered, then switch to it. Runs inside the current job.
    private func turnOn() async {
        go(.working("Turning on Obadh…"))
        guard await registerAndSettle(), !Task.isCancelled else {
            await fallBackToKeyboardSettings()
            return
        }
        if await isOn() {
            await switchAndFinish()
            return
        }
        guard await requestEnable(), !Task.isCancelled else {
            await fallBackToKeyboardSettings()
            return
        }
        go(.awaitingApproval(overdue: false))
        if await waitUntilOn(for: .seconds(15), reasking: true) || Task.isCancelled { return }
        go(.awaitingApproval(overdue: true))
        if await waitUntilOn(for: .seconds(300), reasking: true) || Task.isCancelled { return }
        await fallBackToKeyboardSettings()
    }

    /// Register, then wait until the source has stayed findable for a few checks in
    /// a row, registering again whenever it drops out.
    ///
    /// Asking to enable a source macOS cannot find does nothing at all: System
    /// Settings opens on the Keyboard pane and no prompt appears. And a freshly
    /// installed source does drop out. Measured on a clean macOS 26.6 VM: registered
    /// a second after the copy, found, then gone four seconds later, when the input
    /// source cache was rewritten without it; the enable request sent in between
    /// produced no prompt. Registered again once things had settled, it stayed, and
    /// the same request put the prompt up at once.
    private func registerAndSettle(timeout: Duration = .seconds(30)) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        var consecutive = 0
        guard registerInProcess() else { return false }
        while ContinuousClock.now < deadline {
            try? await Task.sleep(for: .seconds(1))
            if Task.isCancelled { return false }
            let status = await Helper.status()
            InputSourceInstaller.log.notice("setup: settle check \(String(describing: status), privacy: .public), \(consecutive) in a row")
            if status == nil || status == .notFound {
                consecutive = 0
                _ = registerInProcess()
            } else {
                consecutive += 1
                if consecutive >= 4 { return true }
            }
        }
        return false
    }

    /// Registers for this user's view of the input sources. The system-wide
    /// registration, the one System Settings reads when it puts up the Allow prompt,
    /// is done as root in the install script (see `SystemInstall.install()`); this
    /// keeps the user's own processes current, which is what the status checks read.
    private func registerInProcess() -> Bool {
        InputSourceInstaller.register(bundleURL: URL(fileURLWithPath: SystemInstall.destinationPath))
    }

    /// The enable request needs this process to see the source. Its view is cached
    /// from before the install, so look a few times, registering again between
    /// looks: the cache rebuild a registration starts is not synchronous.
    private func requestEnable() async -> Bool {
        for attempt in 0..<10 {
            if attempt > 0 {
                try? await Task.sleep(for: .milliseconds(300))
                _ = registerInProcess()
            }
            if InputSourceInstaller.requestEnable() { return true }
        }
        return false
    }

    private func fallBackToKeyboardSettings() async {
        guard !Task.isCancelled else { return }
        go(.turnOnManually)
        await waitUntilOn(for: .seconds(900), reasking: false)
    }

    /// Poll a fresh process until the source is on, then finish. Returns whether it
    /// finished. The screen stays as it is while waiting.
    ///
    /// With `reasking`, a source that drops out while the prompt is awaited is
    /// registered again and asked for again, a few times at most: the request made
    /// before it dropped out cannot produce a prompt any more.
    @discardableResult
    private func waitUntilOn(for duration: Duration, reasking: Bool) async -> Bool {
        let deadline = ContinuousClock.now + duration
        var reasks = 0
        while ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(700))
            if Task.isCancelled { return false }
            switch await Helper.status() {
            case .enabled, .selected:
                guard !Task.isCancelled else { return false }
                await switchAndFinish()
                return true
            case .notFound where reasking && reasks < 3:
                reasks += 1
                InputSourceInstaller.log.notice("setup: source dropped out while awaiting approval; asking again (\(reasks))")
                guard await registerAndSettle(), !Task.isCancelled else { continue }
                _ = await requestEnable()
            default:
                continue
            }
        }
        return false
    }

    private func switchAndFinish() async {
        _ = await Helper.succeeds("--select")
        guard !Task.isCancelled else { return }
        go(.finished(.allSet))
        job = nil
    }

    private func isOn() async -> Bool {
        switch await Helper.status() {
        case .enabled, .selected: true
        default: false
        }
    }

    private func confirmUninstall() {
        stop()
        go(.confirmUninstall)
    }

    private func uninstall() {
        run {
            go(.working("Uninstalling…"))
            // Off for this account first, which also switches the user to another
            // source, so nobody is left typing with one that is about to vanish.
            _ = await Helper.succeeds("--disable")
            guard !Task.isCancelled else { return }
            do {
                try SystemInstall.uninstall()
            } catch SystemInstall.Failure.cancelled {
                go(.confirmUninstall)
                return
            } catch SystemInstall.Failure.failed(let message) {
                go(.failed(.uninstall, detail: message))
                return
            } catch {
                go(.failed(.uninstall, detail: "\(error)"))
                return
            }
            go(.finished(.uninstalled))
        }
    }

    /// Opens Keyboard settings and keeps watching, so adding Obadh there finishes
    /// setup here without another click.
    private func openKeyboardSettings() {
        NSWorkspace.shared.open(
            URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension")!
        )
        if screen != .turnOnManually {
            run { await fallBackToKeyboardSettings() }
        }
    }

    private func go(_ next: Screen) {
        guard next != screen else { return }
        InputSourceInstaller.log.notice("setup: screen \(String(describing: next), privacy: .public)")
        withAnimation(.smooth(duration: 0.45)) { screen = next }
    }

    // MARK: - Pieces

    private func page(
        _ symbol: String,
        _ heading: String,
        _ body: String?,
        tint: Color = .obadhTeal,
        detail: String? = nil
    ) -> some View {
        VStack(spacing: 0) {
            halo(symbol, tint: tint)
            title(heading)
                .padding(.top, 26)
            if let body {
                message(body)
                    .padding(.top, 14)
            }
            if let detail, !detail.isEmpty {
                // What actually went wrong, for anyone asked to report it.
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

    /// Same height as the button it replaces, so the footer does not jump when the
    /// state changes.
    private var spinner: some View {
        ProgressView()
            .controlSize(.small)
            .frame(maxWidth: .infinity)
            .frame(height: 45)
    }

    private func halo(_ symbol: String, tint: Color = .obadhTeal, size: CGFloat = 104) -> some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.4, weight: .regular))
            .symbolRenderingMode(.hierarchical)
            .foregroundStyle(scheme == .dark ? tint : Color.obadhDeep)
            .frame(width: size, height: size)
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

    /// Side by side rather than stacked, so the footer keeps the same height with
    /// one secondary action or two.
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

#Preview {
    OnboardingView(onFinish: {})
}

#Preview("Voice typing") {
    OnboardingView(onFinish: {}, startingAt: .voice)
}
