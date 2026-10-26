import Foundation
import Observation

/// The update, from asking GitHub to having the new version installed.
///
/// One job runs at a time and replaces the one before, the way the installer's
/// setup flow works, so nothing left over from an earlier attempt can act later.
/// Every step that can fail ends on a screen that offers a way on, and the release
/// page is always one of them: whatever goes wrong here, nobody is left without a
/// way to update.
@MainActor
@Observable
final class UpdateModel {
    enum Phase: Equatable {
        case checking
        case upToDate(ReleaseVersion)
        case available(Release, installed: ReleaseVersion)
        case downloading(Release, fraction: Double)
        case verifying(Release)
        case installing(Release)
        /// `isRunning`: whether the new input method was started straight away. When
        /// it was not, it starts on the next keystroke, which the window says.
        case finished(Release, isOn: Bool, isRunning: Bool)
        case failed(Problem)
    }

    struct Problem: Equatable {
        enum Kind: Equatable {
            case check, download, verification, install, notInstalled
            /// `installer` was stopped after its time limit. What is installed is
            /// unknown, so nothing is retried or started automatically.
            case installTimedOut
            /// This version is installed but its code does not verify.
            case damaged
        }
        let kind: Kind
        /// What the window says, in plain words.
        let message: String
        /// What actually went wrong, for anyone asked to report it.
        let detail: String
        /// The release it was about, when there was one, so Try Again can resume.
        let release: Release?
    }

    private(set) var phase: Phase = .checking
    /// Whether a check or an install is under way. Showing the window again while
    /// one is, from the menu or a notification, must not start another.
    private(set) var isBusy = false
    private var job: Task<Void, Never>?
    private var jobID = 0
    private let defaults = UpdateDefaults.shared()

    /// The release page to send people to when something fails, or the list of
    /// releases when no release was read.
    var fallbackURL: URL {
        switch phase {
        case .available(let release, _), .downloading(let release, _), .verifying(let release),
             .installing(let release), .finished(let release, _, _):
            release.pageURL
        case .failed(let problem):
            problem.release?.pageURL ?? Self.releasesPage
        case .checking, .upToDate:
            Self.releasesPage
        }
    }

    static let releasesPage = URL(string: "https://github.com/\(ReleaseIdentity.repository)/releases")!

    // MARK: - Actions

    func check() {
        run { await self.performCheck() }
    }

    func install(_ release: Release) {
        run { await self.performInstall(release) }
    }

    func retry() {
        guard case .failed(let problem) = phase else { return check() }
        if let release = problem.release, problem.kind != .check {
            install(release)
        } else {
            check()
        }
    }

    // MARK: - Background check

    /// The scheduled check: no window, at most a notification. Returns the release
    /// to announce, if there is one this updater has not announced before. It is
    /// recorded as announced only once the notification is actually posted (see
    /// `UpdaterApp`), so a notification that could not be shown, because the user
    /// had not yet answered macOS's prompt, is tried again on the next check.
    static func backgroundCheck() async -> Release? {
        let defaults = UpdateDefaults.shared()
        guard let installed = ReleaseIdentity.installedVersion else { return nil }
        let release: Release
        do {
            release = try await ReleaseFeed.latest()
        } catch {
            // The newest release is not newer and predates updates: an answer, and
            // nothing to offer. Any other failure is retried on schedule.
            if case .withoutPackage(let version) = error, !(version > installed) {
                updateLog.notice("scheduled check: latest \(version.description, privacy: .public) has no package and is not newer than \(installed.description, privacy: .public)")
                defaults.checkedAt = Date()
                defaults.availableVersion = nil
                await Notifier.withdrawAll()
            } else {
                updateLog.notice("scheduled check failed: \(error.description, privacy: .public)")
            }
            return nil
        }
        defaults.checkedAt = Date()
        updateLog.notice("scheduled check: latest \(release.version.description, privacy: .public), installed \(installed.description, privacy: .public)")
        guard release.version > installed else {
            defaults.availableVersion = nil
            await Notifier.withdrawAll()
            return nil
        }
        defaults.availableVersion = release.version
        guard defaults.notifiedVersion != release.version else { return nil }
        return release
    }

    // MARK: - Steps

    private func run(_ work: @escaping @MainActor () async -> Void) {
        job?.cancel()
        jobID += 1
        let id = jobID
        isBusy = true
        job = Task {
            await work()
            if self.jobID == id { self.isBusy = false }
        }
    }

    private func performCheck() async {
        phase = .checking
        guard let installed = ReleaseIdentity.installedVersion else {
            return fail(.notInstalled, "Obadh is not installed on this Mac.", "Nothing at \(ReleaseIdentity.inputMethodPath).", nil)
        }
        let release: Release
        do {
            release = try await ReleaseFeed.latest()
        } catch {
            guard !Task.isCancelled else { return }
            if case .withoutPackage(let version) = error, !(version > installed) {
                updateLog.notice("check: latest \(version.description, privacy: .public) has no package and is not newer than \(installed.description, privacy: .public)")
                defaults.checkedAt = Date()
                await settleWithNothingNewer(installed: installed, release: nil)
                return
            }
            return fail(.check, Self.message(for: error), "\(error)", nil)
        }
        guard !Task.isCancelled else { return }
        defaults.checkedAt = Date()
        updateLog.notice("check: latest \(release.version.description, privacy: .public), installed \(installed.description, privacy: .public)")
        if release.version > installed {
            defaults.availableVersion = release.version
            phase = .available(release, installed: installed)
        } else {
            await settleWithNothingNewer(installed: installed, release: release)
        }
    }

    /// The one way a check ends with nothing newer to offer, whichever way the feed
    /// answered, so no path can call Obadh up to date without this: the installed
    /// version counts only if its code passes the signature requirement. If it does
    /// not, it is not "up to date", and not something to reinstall automatically.
    private func settleWithNothingNewer(installed: ReleaseVersion, release: Release?) async {
        defaults.availableVersion = nil
        await Notifier.withdrawAll()
        if RootInstall.signatureProblem(at: ReleaseIdentity.inputMethodPath) != nil {
            fail(.damaged, Self.damagedMessage, "Version \(installed) is installed but does not pass its signature check.", release)
        } else {
            phase = .upToDate(installed)
        }
    }

    private func performInstall(_ release: Release) async {
        // An earlier attempt can have installed this version and then reported a
        // failure. Its version number alone is no evidence it is intact.
        switch InstallStart.decide(
            release: release.version,
            installed: ReleaseIdentity.installedVersion,
            installedIsTrusted: { RootInstall.signatureProblem(at: ReleaseIdentity.inputMethodPath) == nil }
        ) {
        case .download:
            break
        case .newerInstalled(let installed):
            defaults.availableVersion = nil
            await Notifier.withdrawAll()
            phase = .upToDate(installed)
            return
        case .alreadyInstalled:
            // Nothing to replace: whatever input method is running is this version's.
            await completeInstall(release, replacing: [])
            return
        case .damaged:
            return fail(.damaged, Self.damagedMessage, "Version \(release.version) is installed but does not pass its signature check.", release)
        }
        let work: URL
        do {
            work = try FileSafety.makePrivateDirectory(prefix: "org.unmukto.obadh.update")
        } catch {
            return fail(.download, "The update could not be prepared.", "\(error)", release)
        }
        defer { try? FileManager.default.removeItem(at: work) }

        // Download.
        phase = .downloading(release, fraction: 0)
        let package: URL
        do {
            package = try await PackageDownload(
                asset: release.package,
                to: work.appendingPathComponent(ReleaseIdentity.packageAssetName),
                redirectAllowed: FeedSource.current().redirectAllowed,
                progress: { [weak self] fraction in
                    Task { @MainActor in self?.showProgress(fraction, for: release) }
                }
            ).run()
        } catch {
            guard !Task.isCancelled else { return }
            return fail(.download, "The update could not be downloaded.", "\(error)", release)
        }
        guard !Task.isCancelled else { return }

        // Verify, before the password is asked for. The root step verifies again.
        phase = .verifying(release)
        let expectation = PackageVerifier.Expectation(version: release.version, installed: ReleaseIdentity.installedVersion)
        let verdict = await Task.detached(priority: .userInitiated) { () -> PackageVerifier.Rejection? in
            do throws(PackageVerifier.Rejection) {
                try PackageVerifier.verify(packageAt: package, expecting: expectation, workDirectory: work)
                return nil
            } catch {
                return error
            }
        }.value
        guard !Task.isCancelled else { return }
        if let verdict {
            return fail(.verification, "This download failed its security check, so it was not installed. Nothing on your Mac changed.", verdict.description, release)
        }

        // Install, as root, behind the system's password prompt.
        phase = .installing(release)
        // Who is using the input method now, so the new one can be started in its
        // place the moment it is installed (see InputMethodHandover).
        let previous = InputMethodHandover.runningProcesses()
        // Let the window draw the new state before the prompt takes the main thread.
        try? await Task.sleep(for: .milliseconds(150))
        do throws(Administrator.Failure) {
            try Administrator.run(
                RootInstall.command(package: package, version: release.version),
                prompt: "Obadh Updater wants to install Obadh \(release.version)."
            )
        } catch {
            switch error {
            case .cancelled:
                // A decision, not a failure: back to where they chose to update.
                phase = .available(release, installed: ReleaseIdentity.installedVersion ?? release.version)
            case .failed(let status, let message):
                let outcome = status.flatMap { RootInstall.Outcome(rawValue: Int32($0)) }
                if outcome == .installedWithWarnings {
                    // Installed and verified; a script complained afterwards. The
                    // update happened, so finish it like one.
                    updateLog.notice("install: \(release.version.description, privacy: .public) installed with warnings: \(message, privacy: .public)")
                    await completeInstall(release, replacing: previous)
                    return
                }
                if outcome == .installerTimedOut {
                    return fail(.installTimedOut,
                                "The update didn't finish in time, so Obadh may be partly installed. Download Obadh from GitHub and run Install Obadh to make sure it is complete.",
                                message.trimmingCharacters(in: .whitespacesAndNewlines), release)
                }
                let rejected = outcome == .rejected
                fail(
                    rejected ? .verification : .install,
                    rejected
                        ? "The update failed its security check, so it was not installed. Nothing on your Mac changed."
                        : "The update could not be installed.",
                    message.trimmingCharacters(in: .whitespacesAndNewlines),
                    release
                )
            }
            return
        }

        // Done: the root step has already confirmed the version and the signature.
        updateLog.notice("install: \(release.version.description, privacy: .public) installed")
        await completeInstall(release, replacing: previous)
    }

    /// After a verified install: start the new input method in place of the old,
    /// and clear everything that said an update was waiting.
    private func completeInstall(_ release: Release, replacing previous: Set<pid_t>) async {
        var isRunning = !InputMethodHandover.runningProcesses().isEmpty
        if !previous.isEmpty {
            isRunning = await InputMethodHandover.startInstalled(replacing: previous)
            updateLog.notice("install: new input method \(isRunning ? "started" : "not started", privacy: .public)")
        }
        defaults.availableVersion = nil
        defaults.checkedAt = Date()
        // "Obadh … is available" is no longer true; leave nothing in Notification
        // Center that would open the updater for nothing.
        await Notifier.withdrawAll()
        phase = .finished(release, isOn: await InputSourceCheck.isOn(), isRunning: isRunning || previous.isEmpty)
    }

    private func showProgress(_ fraction: Double, for release: Release) {
        guard case .downloading(let current, _) = phase, current == release else { return }
        phase = .downloading(release, fraction: min(max(fraction, 0), 1))
    }

    private func fail(_ kind: Problem.Kind, _ message: String, _ detail: String, _ release: Release?) {
        updateLog.error("\(String(describing: kind), privacy: .public) failed for \(release?.version.description ?? "-", privacy: .public): \(detail, privacy: .public)")
        phase = .failed(Problem(kind: kind, message: message, detail: detail, release: release))
    }

    static let damagedMessage = "The installed copy of Obadh is incomplete or damaged. Download Obadh from GitHub and run Install Obadh to repair it."

    private static func message(for error: FeedError) -> String {
        switch error {
        case .unreachable: "Couldn't reach GitHub. Check your connection and try again."
        case .rateLimited: "GitHub is limiting requests right now. Try again in a little while."
        case .badStatus, .invalid, .withoutPackage: "The latest release couldn't be read."
        }
    }
}

/// Whether Obadh is turned on, asked of a fresh process.
///
/// A process's view of the input source list is cached from the first time it
/// looks (see `InputSourceInstaller`), and the install has just changed it, so the
/// answer comes from a new copy of this executable started with `--status`.
enum InputSourceCheck {
    static let argument = "--status"

    @MainActor
    static func isOn() async -> Bool {
        // Re-registering as the user keeps this account's view current; the package
        // registered system-wide as root already.
        InputSourceInstaller.register(bundleURL: URL(fileURLWithPath: ReleaseIdentity.inputMethodPath))
        guard let executable = Bundle.main.executablePath else { return false }
        let result = await Task.detached {
            Tool.run(executable, [argument], timeout: 15)
        }.value
        let status = InputSourceInstaller.Status(rawValue: result.status)
        return status == .enabled || status == .selected
    }
}
