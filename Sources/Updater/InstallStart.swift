import Foundation

/// What starting an install should do, given what is on disk. Pure, so every case
/// is tested without installing anything.
enum InstallStart: Equatable {
    case download
    case newerInstalled(ReleaseVersion)
    /// This version is installed and its code verifies: finish, do not reinstall.
    case alreadyInstalled
    /// This version is installed and its code does not verify.
    case damaged

    static func decide(release: ReleaseVersion, installed: ReleaseVersion?,
                       installedIsTrusted: () -> Bool) -> InstallStart {
        guard let installed, !(release > installed) else { return .download }
        if installed > release { return .newerInstalled(installed) }
        return installedIsTrusted() ? .alreadyInstalled : .damaged
    }
}
