import Foundation
import Security

/// The one thing the updater does as root: install a verified package.
///
///     ObadhUpdater --install-package <downloaded.pkg> <version>
///
/// Started by the updater through the administrator prompt, by its fixed installed
/// path, which only root can change. It trusts nothing the user's side did:
///
/// 1. It runs only as root, and only as the copy inside the installed input method,
///    and holds the machine-wide install lock (`ReleaseIdentity.installLockPath`)
///    until it is done, so no other install can change what is installed between
///    its check and its install.
/// 2. It copies the package into a directory of its own that only root can enter,
///    reading it once without following links. From then on nothing the user's
///    processes can touch is used, so the file cannot be swapped between being
///    checked and being installed.
/// 3. It verifies that copy completely, against the version on disk right now.
/// 4. It hands that same copy to `/usr/sbin/installer`.
/// 5. It checks what was installed: the version, and the bundle's code signature
///    against a requirement for this team's notarized Developer ID code.
///
/// Every outcome has its own exit status, and one line on standard error says what
/// happened, which is what the administrator prompt hands back to the updater.
enum RootInstall {
    enum Outcome: Int32 {
        case installed = 0
        case usage = 64
        case notRoot = 65
        case untrustedLocation = 66
        case copyFailed = 67
        case rejected = 68
        case installerFailed = 69
        case unexpectedResult = 70
        /// The installer reported a failure, but the release is in place and
        /// passes its signature check: a script failed after the payload was
        /// written. The update has happened, and is treated as having happened.
        case installedWithWarnings = 71
        case lockUnavailable = 72
        /// `installer` did not finish in time and was stopped. What is installed is
        /// unknown, since PackageKit may still be changing files, so this is never
        /// reconciled into "installed".
        case installerTimedOut = 73
    }

    static let argument = "--install-package"

    /// The command the updater runs as root, quoted for `/bin/sh`.
    static func command(package: URL, version: ReleaseVersion) -> String {
        [ReleaseIdentity.updaterExecutablePath, argument, package.path, version.description]
            .map(Administrator.quotedForShell)
            .joined(separator: " ")
    }

    static func main(_ arguments: [String]) -> Int32 {
        let (outcome, message) = perform(arguments)
        updateLog.notice("root step: \(String(describing: outcome), privacy: .public): \(message, privacy: .public)")
        FileHandle.standardError.write(Data("\(message)\n".utf8))
        return outcome.rawValue
    }

    private static func perform(_ arguments: [String]) -> (Outcome, String) {
        guard arguments.count == 2, let version = ReleaseVersion(arguments[1]) else {
            return (.usage, "usage: \(argument) <package> <version>")
        }
        let source = URL(fileURLWithPath: arguments[0])

        guard getuid() == 0, geteuid() == 0 else {
            return (.notRoot, "The install step must run as root.")
        }
        // Run from anywhere else, this binary could have been put there by anyone.
        guard let executable = Bundle.main.executablePath,
              (executable as NSString).resolvingSymlinksInPath == ReleaseIdentity.updaterExecutablePath,
              FileSafety.isRootControlled(ReleaseIdentity.updaterExecutablePath)
        else {
            return (.untrustedLocation, "The install step runs only from \(ReleaseIdentity.updaterExecutablePath).")
        }
        // Held until this process exits, which releases it.
        guard takeInstallLock() else {
            return (.lockUnavailable, "The install lock at \(ReleaseIdentity.installLockPath) could not be taken.")
        }

        let work: URL
        let package: URL
        do {
            work = try FileSafety.makeRootPrivateDirectory(prefix: "org.unmukto.obadh.install")
            package = try FileSafety.copyRegularFile(
                at: source, into: work, named: ReleaseIdentity.packageAssetName, limit: PackageVerifier.sizeLimit
            )
        } catch {
            return (.copyFailed, "The package could not be taken in: \(error)")
        }
        defer { try? FileManager.default.removeItem(at: work) }
        // Created by root just now, so this holds unless something is badly wrong.
        guard FileSafety.isRootControlled(package.path) else {
            return (.copyFailed, "The working copy is not root's alone.")
        }

        let installed = ReleaseIdentity.installedVersion
        do {
            try PackageVerifier.verify(
                packageAt: package,
                expecting: .init(version: version, installed: installed),
                workDirectory: work
            )
        } catch {
            return (.rejected, "The package was not installed: \(error)")
        }

        let result = Tool.run("/usr/sbin/installer", ["-pkg", package.path, "-target", "/"], timeout: 15 * 60)
        if result.timedOut {
            return (.installerTimedOut, "The installer did not finish in time. Obadh may be partly installed.")
        }
        guard result.status == 0 else {
            let tail = result.output.split(separator: "\n").suffix(3).joined(separator: " ")
            // A script can fail after the payload is written. What is on disk then
            // decides: the verified release in place is an update that happened.
            if ReleaseIdentity.installedVersion == version, signatureProblem(at: ReleaseIdentity.inputMethodPath) == nil {
                return (.installedWithWarnings, "Obadh \(version) is installed, but the installer reported a problem: \(tail)")
            }
            return (.installerFailed, "The installer failed: \(tail)")
        }

        guard ReleaseIdentity.installedVersion == version else {
            return (.unexpectedResult, "After installing, version \(ReleaseIdentity.installedVersion?.description ?? "none") is installed, not \(version).")
        }
        if let problem = signatureProblem(at: ReleaseIdentity.inputMethodPath) {
            return (.unexpectedResult, "The installed input method fails its signature check: \(problem)")
        }
        return (.installed, "Obadh \(version) is installed.")
    }

    /// How long to wait for another install to finish. Longer than any install can
    /// take: the installer's script bounds each of its steps, `installer` itself at
    /// fifteen minutes.
    static let lockWait: Duration = .seconds(20 * 60)

    /// Takes the machine-wide install lock, waiting while another install holds it,
    /// but not past `lockWait`. The descriptor is deliberately never closed: the
    /// lock lasts as long as this process, and exiting releases it.
    private static func takeInstallLock() -> Bool {
        let path = ReleaseIdentity.installLockPath
        let descriptor = open(path, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { return false }
        var info = stat()
        guard fstat(descriptor, &info) == 0,
              (info.st_mode & S_IFMT) == S_IFREG,
              info.st_uid == 0,
              FileSafety.isRootControlled(path)
        else {
            close(descriptor)
            return false
        }
        let deadline = ContinuousClock.now + lockWait
        while flock(descriptor, LOCK_EX | LOCK_NB) != 0 {
            guard errno == EWOULDBLOCK, ContinuousClock.now < deadline else {
                close(descriptor)
                return false
            }
            usleep(200_000)
        }
        return true
    }

    /// Nil when the bundle at `path` satisfies `ReleaseIdentity.installedRequirement`, with every
    /// nested piece of code checked too; otherwise why not.
    static func signatureProblem(at path: String) -> String? {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(URL(fileURLWithPath: path) as CFURL, [], &code) == errSecSuccess, let code else {
            return "it is not code."
        }
        var requirement: SecRequirement?
        guard SecRequirementCreateWithString(ReleaseIdentity.installedRequirement as CFString, [], &requirement) == errSecSuccess,
              let requirement
        else {
            return "the requirement does not compile."
        }
        var error: Unmanaged<CFError>?
        let flags = SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckAllArchitectures | kSecCSCheckNestedCode)
        let status = SecStaticCodeCheckValidityWithErrors(code, flags, requirement, &error)
        guard status == errSecSuccess else {
            let reason = error?.takeRetainedValue().localizedDescription ?? "status \(status)"
            return reason
        }
        return nil
    }
}
