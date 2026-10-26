import Foundation

/// What starting an install should do, given what is on disk. Pure, so every case
/// is tested without installing anything.
enum InstallStart: Equatable {
    case download
    case newerInstalled(ReleaseVersion)
    /// This version is installed and its code verifies: finish, do not reinstall.
    case alreadyInstalled
    /// This version or a newer one is installed, and its code does not verify.
    case damaged

    /// A version number on disk is no evidence that what is installed is intact,
    /// newer or not: it is trusted only once its code passes the requirement.
    static func decide(release: ReleaseVersion, installed: ReleaseVersion?,
                       installedIsTrusted: () -> Bool) -> InstallStart {
        guard let installed, !(release > installed) else { return .download }
        guard installedIsTrusted() else { return .damaged }
        return installed > release ? .newerInstalled(installed) : .alreadyInstalled
    }
}
