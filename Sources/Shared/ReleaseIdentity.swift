import Foundation

/// Who a release comes from and where it lives, in one place.
///
/// Every check that decides whether something may be installed reads these, so a
/// value here is a security decision: the team identifier is the root of trust for
/// updates, and the paths are the only locations code is ever run from as root.
enum ReleaseIdentity {
    /// The Apple Developer team that signs every release. A package or an app
    /// signed by anyone else is never installed.
    static let teamIdentifier = "YRBZTPZS42"

    /// The input method's bundle identifier, which is also its input source ID and
    /// its preferences domain.
    static let inputMethodBundleIdentifier = "org.unmukto.inputmethod.obadh"

    /// The installer package's identifier. The same as the bundle's, so the receipt
    /// and the bundle are named alike.
    static let packageIdentifier = "org.unmukto.inputmethod.obadh"

    static let updaterBundleIdentifier = "org.unmukto.inputmethod.obadh.updater"

    /// Where an input method available to every account has to live. Owned by root,
    /// which is what makes running code from inside it as root safe.
    static let installDirectory = "/Library/Input Methods"
    static let inputMethodPath = installDirectory + "/Obadh.app"
    static let updaterPath = inputMethodPath + "/Contents/Helpers/ObadhUpdater.app"
    static let updaterExecutablePath = updaterPath + "/Contents/MacOS/ObadhUpdater"

    /// Releases are GitHub Releases on this repository. There is no other server.
    static let repository = "unmukto-org/obadh-macos"

    /// The release asset an update installs: the same signed, notarized package the
    /// installer app carries inside the disk image.
    static let packageAssetName = "Obadh.pkg"

    /// The installed input method's version, read from its bundle on disk, or nil
    /// when it is not installed.
    static var installedVersion: ReleaseVersion? {
        bundleVersion(at: URL(fileURLWithPath: inputMethodPath))
    }

    static func bundleVersion(at bundleURL: URL) -> ReleaseVersion? {
        let plist = bundleURL.appendingPathComponent("Contents/Info.plist")
        guard let info = NSDictionary(contentsOf: plist),
              let text = info["CFBundleShortVersionString"] as? String
        else { return nil }
        return ReleaseVersion(text)
    }
}
