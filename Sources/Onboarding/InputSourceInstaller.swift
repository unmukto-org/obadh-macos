import Carbon
import Foundation

/// Registers, enables, and selects the input source, so setting Obadh up needs no
/// trip through System Settings and no logout.
///
/// `TISRegisterInputSource` is the call that makes this possible. It is documented
/// for exactly this: an installer tells the system about a bundle in
/// `/Library/Input Methods`, the system rebuilds its caches, and the source is
/// available immediately rather than at the next login scan. Without it, a freshly
/// installed input method is invisible until the user logs out and back in.
///
/// It is also the repair for a source that has gone stale, which is what happens
/// when a bundle is deleted and recreated underneath a running system.
///
/// `@MainActor` is load-bearing, not decoration. `TISCreateInputSourceList` asserts
/// it is on the main queue and traps otherwise. An `async` function without it
/// resumes on the cooperative pool after its first suspension, which crashed the
/// app on the retry loop below with `dispatch_assert_queue_fail`.
@MainActor
enum InputSourceInstaller {
    /// An input method's source ID is its bundle identifier, so read it rather than
    /// repeat it: a rename then cannot leave this looking for the old one.
    static let inputSourceID = Bundle.main.bundleIdentifier ?? "org.unmukto.inputmethod.obadh"

    enum SetupResult: Equatable {
        case ready
        /// Enabling put macOS's own consent dialog on screen ("Allow … to enable …?",
        /// warning that the developer can see everything typed with it). That answer
        /// arrives whenever the user gives it, so the caller waits for
        /// `enabledSourcesChangedNotification` rather than deciding anything now.
        case awaitingApproval
        /// Registered but the system would not enable it. The caller should fall
        /// back to sending the user to Keyboard settings.
        case notEnabled
        case notFound
    }

    /// Tell the system about the bundle. Safe to repeat: registering an already
    /// registered source is how a stale registration gets rebuilt.
    @discardableResult
    static func register(bundleURL: URL = Bundle.main.bundleURL) -> Bool {
        TISRegisterInputSource(bundleURL as CFURL) == noErr
    }

    /// Register, enable, and switch to it, retrying briefly.
    ///
    /// The retry is not defensive padding. The cache rebuild that
    /// `TISRegisterInputSource` kicks off is not synchronous, and setup runs
    /// seconds after an installer wrote the bundle. Measured on a real install:
    /// called immediately, this failed and the user was sent to Keyboard settings;
    /// the identical calls a moment later succeeded.
    static func setUp(bundleURL: URL = Bundle.main.bundleURL, attempts: Int = 8) async -> SetupResult {
        // The retry is for the registration cache only. The rebuild that
        // `TISRegisterInputSource` kicks off is not synchronous, and setup runs
        // moments after the bundle was copied into place, so the source is briefly
        // not enumerable. Measured on a real install.
        var source: TISInputSource?
        for attempt in 0..<max(1, attempts) {
            if attempt > 0 {
                try? await Task.sleep(for: .milliseconds(300))
            }
            register(bundleURL: bundleURL)
            if let found = find() {
                source = found
                break
            }
        }
        guard let source else { return .notFound }

        if isEnabled(source) {
            return selectFreshly() ? .ready : .notEnabled
        }

        guard TISEnableInputSource(source) == noErr else { return .notEnabled }

        // Approval may already have been given for this source before, in which case
        // no dialog appears and it is enabled by the time this returns.
        if isInstalledAndEnabled {
            return selectFreshly() ? .ready : .awaitingApproval
        }
        return .awaitingApproval
    }

    /// Enabled, and selected as a result. Used by the `--select` helper invocation,
    /// which runs in a fresh process precisely so its view is not the cached one.
    static func selectIfEnabled() -> Bool {
        guard let source = find(), isEnabled(source) else { return false }
        guard let fresh = find(), TISSelectInputSource(fresh) == noErr else { return false }
        return isCurrentlySelected
    }

    /// Select through a freshly fetched handle. The one held before an enable is
    /// stale and selecting through it returns paramErr. Measured.
    @discardableResult
    static func selectFreshly() -> Bool {
        guard let fresh = find() else { return false }
        return TISSelectInputSource(fresh) == noErr
    }

    /// Whether Obadh is the input source the user is currently typing with.
    static var isCurrentlySelected: Bool {
        guard let current = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue() else { return false }
        return identifier(of: current) == inputSourceID
    }

    /// Fires whenever the user switches input source, so onboarding can show what
    /// is actually true rather than asking the user to confirm it.
    static let selectionChangedNotification = Notification.Name(
        kTISNotifySelectedKeyboardInputSourceChanged as String
    )

    /// Fires when the set of enabled sources changes, including when one is added
    /// from Keyboard settings. Setup listens so it can recover on its own.
    static let enabledSourcesChangedNotification = Notification.Name(
        kTISNotifyEnabledKeyboardInputSourcesChanged as String
    )

    /// Present and enabled, however it got there.
    static var isInstalledAndEnabled: Bool {
        guard let source = find() else { return false }
        return isEnabled(source)
    }

    // MARK: - Lookup

    /// `includeAllInstalled: true`, so a source that is installed but not yet
    /// enabled is still found. The default list only has enabled ones.
    private static func find() -> TISInputSource? {
        let list = TISCreateInputSourceList(nil, true)?.takeRetainedValue() as? [TISInputSource] ?? []
        return list.first { identifier(of: $0) == inputSourceID }
    }

    private static func identifier(of source: TISInputSource) -> String? {
        guard let pointer = TISGetInputSourceProperty(source, kTISPropertyInputSourceID) else { return nil }
        return Unmanaged<CFString>.fromOpaque(pointer).takeUnretainedValue() as String
    }

    private static func isEnabled(_ source: TISInputSource) -> Bool {
        guard let pointer = TISGetInputSourceProperty(source, kTISPropertyInputSourceIsEnabled) else { return false }
        return CFBooleanGetValue(Unmanaged<CFBoolean>.fromOpaque(pointer).takeUnretainedValue())
    }
}
