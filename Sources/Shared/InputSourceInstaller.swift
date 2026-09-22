import Carbon
import Foundation
import os

/// Registers, enables, selects and disables the input source.
///
/// `TISRegisterInputSource` is what makes setup work without a logout: an
/// installer tells the system about a bundle in `/Library/Input Methods`, the system
/// rebuilds its caches, and the source is available immediately rather than at the
/// next login scan.
///
/// Every question must be asked by a process that has not looked before. A
/// process's view of the input source list is cached: measured with logging on a
/// real approval, the process that asked first went on reporting the source missing
/// and disabled on every poll, while a process launched a second later reported it
/// present and enabled. So the installer asks through a fresh copy of itself (the
/// helper arguments in `Installer/main.swift`).
///
/// Registration happens twice, and the second matters more. The Allow prompt is
/// drawn by the Keyboard pane of System Settings, which looks the source up in the
/// system-wide cache that only a registration made as root updates; the install
/// script does that. Registering as the user keeps the user's own view current.
///
/// `@MainActor` is load-bearing, not decoration. `TISCreateInputSourceList` asserts
/// it is on the main queue and traps otherwise.
@MainActor
enum InputSourceInstaller {
    /// The input method's bundle identifier, which is also its source ID. Spelled
    /// out rather than read from `Bundle.main`, because the installer, a different
    /// bundle, uses this too.
    static let inputSourceID = "org.unmukto.inputmethod.obadh"

    /// Every call and its result, for diagnosing setup on a Mac we cannot see:
    /// `log stream --predicate 'subsystem == "org.unmukto.obadh"'`. Nothing typed is
    /// ever logged; these are install steps.
    static let log = Logger(subsystem: "org.unmukto.obadh", category: "input-source")

    private static var who: String {
        "pid \(getpid()) ppid \(getppid()) \(Bundle.main.bundleIdentifier ?? "?")"
    }

    enum Status: Int32 {
        case notFound = 20
        case disabled = 21
        case enabled = 22
        /// Enabled, and the source the user is typing with right now.
        case selected = 23
    }

    /// Tell the system about the bundle. Safe to repeat.
    @discardableResult
    static func register(bundleURL: URL = Bundle.main.bundleURL) -> Bool {
        let status = TISRegisterInputSource(bundleURL as CFURL)
        log.notice("register \(bundleURL.path, privacy: .public) -> \(status) [\(who, privacy: .public)]")
        return status == noErr
    }

    static var status: Status {
        let result: Status
        if let source = find() {
            result = !isEnabled(source) ? .disabled : isCurrentlySelected ? .selected : .enabled
        } else {
            result = .notFound
        }
        log.notice("status -> \(String(describing: result), privacy: .public) [\(who, privacy: .public)]")
        return result
    }

    /// Ask macOS to enable the source. For a source this account has not approved,
    /// macOS answers by showing its own prompt ("Allow … to enable …?", drawn by the
    /// Keyboard pane of System Settings) and returns at once, before the user has
    /// answered. So success here means only that the request was accepted.
    static func requestEnable() -> Bool {
        guard let source = find() else {
            log.notice("enable: source not found [\(who, privacy: .public)]")
            return false
        }
        let status = TISEnableInputSource(source)
        log.notice("enable -> \(status) [\(who, privacy: .public)]")
        return status == noErr
    }

    /// Switch to Obadh. Only an enabled source can be selected.
    static func select() -> Bool {
        guard let source = find(), isEnabled(source) else { return false }
        guard TISSelectInputSource(source) == noErr else { return false }
        return isCurrentlySelected
    }

    /// Turn Obadh off for this account, switching away from it first so the user is
    /// never left typing with a source that is about to disappear. Nothing to do
    /// counts as success.
    static func disable() -> Bool {
        guard let source = find() else { return true }
        guard isEnabled(source) else { return true }
        if isCurrentlySelected,
           let fallback = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue() {
            TISSelectInputSource(fallback)
        }
        return TISDisableInputSource(source) == noErr
    }

    // MARK: - Lookup

    private static var isCurrentlySelected: Bool {
        guard let current = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue() else { return false }
        return identifier(of: current) == inputSourceID
    }

    /// `includeAllInstalled: true`, so a source that is installed but not yet
    /// enabled is still found. The default list only has enabled ones.
    private static func find() -> TISInputSource? {
        let list = TISCreateInputSourceList(nil, true)?.takeRetainedValue() as? [TISInputSource] ?? []
        let found = list.first { identifier(of: $0) == inputSourceID }
        if found == nil {
            let others = list.compactMap(identifier(of:)).filter { !$0.hasPrefix("com.apple.") }
            log.notice("find: not in \(list.count) sources; third-party seen: \(others.joined(separator: ","), privacy: .public) [\(who, privacy: .public)]")
        }
        return found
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
