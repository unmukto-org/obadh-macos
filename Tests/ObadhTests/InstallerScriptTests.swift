import Foundation
import Testing

// The installer's root step is a shell script made of system tools, so it is tested
// by running exactly that script: its verification against real packages, and the
// file handling it relies on. Nothing here installs anything or runs as root.

private let repositoryRoot = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

@Suite(.serialized)
struct InstallerScriptTests {
    /// Runs `verify_package` from the script the installer runs as root.
    private func verify(_ package: URL, version: String, requireSignature: Bool) -> Tool.Result {
        let work = try! FileSafety.makePrivateDirectory(prefix: "org.unmukto.obadh.tests")
        defer { try? FileManager.default.removeItem(at: work) }
        return Tool.run("/bin/sh", [
            "-c", PrivilegedInstallScript.functions + #"verify_package "$1" "$2" "$3" "$4""#,
            "sh", package.path, work.path, version, requireSignature ? "1" : "0",
        ], timeout: 120)
    }

    /// A package laid out like ours, unsigned, as a development build carries.
    private func unsignedPackage(identifier: String = ReleaseIdentity.packageIdentifier,
                                 bundleID: String = ReleaseIdentity.inputMethodBundleIdentifier,
                                 version: String = "9.9", in work: URL) throws -> URL {
        let contents = work.appendingPathComponent("root/Obadh.app/Contents")
        try FileManager.default.createDirectory(at: contents.appendingPathComponent("MacOS"), withIntermediateDirectories: true)
        let info: [String: Any] = [
            "CFBundleIdentifier": bundleID, "CFBundleShortVersionString": version, "CFBundleVersion": "1",
            "CFBundlePackageType": "APPL", "CFBundleExecutable": "Obadh",
        ]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: contents.appendingPathComponent("Info.plist"))
        try Data("#!/bin/sh\n".utf8).write(to: contents.appendingPathComponent("MacOS/Obadh"))
        let package = work.appendingPathComponent("unsigned.pkg")
        let built = Tool.run("/usr/bin/pkgbuild", [
            "--root", work.appendingPathComponent("root").path,
            "--component-plist", repositoryRoot.appendingPathComponent("packaging/pkg/component.plist").path,
            "--identifier", identifier, "--version", version,
            "--install-location", ReleaseIdentity.installDirectory, package.path,
        ], timeout: 60)
        #expect(built.status == 0, "\(built.output)")
        return package
    }

    static let release = repositoryRoot.appendingPathComponent("dist/Obadh.pkg")
    static var hasRelease: Bool {
        FileManager.default.fileExists(atPath: release.path)
            && Tool.run("/usr/sbin/pkgutil", ["--check-signature", release.path], timeout: 60).output.contains("Notarization: trusted")
    }

    private var releaseVersion: String {
        let work = try! FileSafety.makePrivateDirectory(prefix: "org.unmukto.obadh.tests")
        defer { try? FileManager.default.removeItem(at: work) }
        _ = Tool.run("/usr/sbin/pkgutil", ["--expand", Self.release.path, work.appendingPathComponent("x").path], timeout: 60)
        return try! PackageVerifier.PackageInfo.parse(Data(contentsOf: work.appendingPathComponent("x/PackageInfo"))).attributes["version"]!
    }

    @Test(.enabled(if: hasRelease)) func acceptsTheNotarizedReleaseAtItsVersion() {
        let result = verify(Self.release, version: releaseVersion, requireSignature: true)
        #expect(result.status == 0, "\(result.output)")
    }

    /// The installer installs exactly its own version, so another release, even a
    /// signed one of ours, cannot be swapped in.
    @Test(.enabled(if: hasRelease)) func refusesTheReleaseUnderAnotherVersion() {
        let result = verify(Self.release, version: "0.1", requireSignature: true)
        #expect(result.status == PrivilegedInstallScript.Status.rejected.rawValue)
    }

    @Test func refusesAnUnsignedPackageWhenASignatureIsRequired() throws {
        let work = try FileSafety.makePrivateDirectory(prefix: "org.unmukto.obadh.tests")
        defer { try? FileManager.default.removeItem(at: work) }
        let result = verify(try unsignedPackage(in: work), version: "9.9", requireSignature: true)
        #expect(result.status == PrivilegedInstallScript.Status.rejected.rawValue)
        #expect(result.output.contains("signature"))
    }

    /// A development installer carries an unsigned package; its identity is still
    /// checked in full.
    @Test func acceptsAnUnsignedDevelopmentPackageOnlyIfItIsOurs() throws {
        let work = try FileSafety.makePrivateDirectory(prefix: "org.unmukto.obadh.tests")
        defer { try? FileManager.default.removeItem(at: work) }
        let ours = try unsignedPackage(in: work)
        #expect(verify(ours, version: "9.9", requireSignature: false).status == 0)
        #expect(verify(ours, version: "9.8", requireSignature: false).status == PrivilegedInstallScript.Status.rejected.rawValue)
    }

    @Test(arguments: [("com.example.evil", ReleaseIdentity.inputMethodBundleIdentifier),
                      (ReleaseIdentity.packageIdentifier, "com.example.evil")])
    func refusesAnotherPackageOrBundle(identifier: String, bundleID: String) throws {
        let work = try FileSafety.makePrivateDirectory(prefix: "org.unmukto.obadh.tests")
        defer { try? FileManager.default.removeItem(at: work) }
        let package = try unsignedPackage(identifier: identifier, bundleID: bundleID, in: work)
        #expect(verify(package, version: "9.9", requireSignature: false).status == PrivilegedInstallScript.Status.rejected.rawValue)
    }

    /// The script's copy, `cp -RP`, takes a link or a FIFO in as what it is,
    /// without following or reading it, so the copy is refused instead of blocking.
    @Test func theCopyNeverFollowsALinkOrReadsAFIFO() throws {
        let work = try FileSafety.makePrivateDirectory(prefix: "org.unmukto.obadh.tests")
        defer { try? FileManager.default.removeItem(at: work) }
        let fifo = work.appendingPathComponent("fifo"), link = work.appendingPathComponent("link")
        #expect(mkfifo(fifo.path, 0o600) == 0)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: URL(fileURLWithPath: "/etc/hosts"))
        for (source, name) in [(fifo, "a"), (link, "b")] {
            let target = work.appendingPathComponent(name)
            let copy = Tool.run("/bin/cp", ["-RP", source.path, target.path], timeout: 5)
            #expect(!copy.timedOut)
            var info = stat()
            #expect(lstat(target.path, &info) == 0)
            #expect((info.st_mode & S_IFMT) != S_IFREG)
        }
    }

    @Test func theWholeScriptIsValidShell() {
        let command = PrivilegedInstallScript.command(package: "/tmp/a b/'c'.pkg", version: "1.1")
        let check = Tool.run("/bin/sh", ["-n", "-c", command], timeout: 10)
        #expect(check.status == 0, "\(check.output)")
    }

    /// A build without OBADH_DEVELOPMENT_INSTALLER, which every distributed one is,
    /// always requires a signed package: the flag is compiled in, and the command
    /// the installer runs as root says so.
    @Test func aDistributedBuildAlwaysRequiresASignature() {
        #expect(PrivilegedInstallScript.requiresSignature)
        #expect(PrivilegedInstallScript.command(package: "/x.pkg", version: "1.1").hasSuffix(" 1"))
    }

    /// Runs `bounded` from the root script.
    private func bounded(_ command: String) -> (Tool.Result, TimeInterval) {
        let work = try! FileSafety.makePrivateDirectory(prefix: "org.unmukto.obadh.tests")
        defer { try? FileManager.default.removeItem(at: work) }
        let started = Date()
        let result = Tool.run("/bin/sh", ["-c", PrivilegedInstallScript.functions + "BOUNDED_DIR=\"$1\"; " + command, "sh", work.path], timeout: 30)
        let leftover = (try? FileManager.default.contentsOfDirectory(atPath: work.path)) ?? []
        #expect(leftover.isEmpty, "flags left behind: \(leftover)")
        return (result, Date().timeIntervalSince(started))
    }

    @Test func boundedStopsACommandThatRunsTooLong() {
        let (result, elapsed) = bounded("bounded 1 /bin/sleep 20; echo \"status $?\"")
        #expect(result.output.contains("status 124"), "\(result.output)")
        #expect(elapsed < 10)
    }

    @Test func boundedPassesStatusAndOutputThroughAndReturnsAtOnce() {
        let (result, elapsed) = bounded(#"out=$(bounded 20 /bin/echo hi); echo "[$out]"; bounded 20 /bin/sh -c 'exit 3'; echo "status $?""#)
        #expect(result.output.contains("[hi]"))
        #expect(result.output.contains("status 3"))
        // The watchdog holds none of the output: $(...) does not wait out its timer.
        #expect(elapsed < 5)
    }

    /// The installer's script locks with lockf(1) and Obadh Updater's root step with
    /// flock(2): they must exclude each other, and -k must keep the lock file.
    @Test func lockfAndFlockExcludeEachOtherAndTheFileStays() throws {
        let work = try FileSafety.makePrivateDirectory(prefix: "org.unmukto.obadh.tests")
        defer { try? FileManager.default.removeItem(at: work) }
        let path = work.appendingPathComponent("install.lock").path
        let descriptor = open(path, O_CREAT | O_RDWR, 0o600)
        defer { close(descriptor) }
        #expect(flock(descriptor, LOCK_EX) == 0)
        #expect(Tool.run("/usr/bin/lockf", ["-k", "-t", "0", path, "/usr/bin/true"], timeout: 10).status == 75)
        #expect(flock(descriptor, LOCK_UN) == 0)
        #expect(Tool.run("/usr/bin/lockf", ["-k", "-t", "0", path, "/usr/bin/true"], timeout: 10).status == 0)
        #expect(FileManager.default.fileExists(atPath: path))
    }
}

struct FIFOOpenTests {
    /// The root step's own copy refuses a FIFO at once instead of blocking in open.
    @Test func copyRegularFileRefusesAFIFOWithoutBlocking() throws {
        let work = try FileSafety.makePrivateDirectory(prefix: "org.unmukto.obadh.tests")
        defer { try? FileManager.default.removeItem(at: work) }
        let fifo = work.appendingPathComponent("fifo")
        #expect(mkfifo(fifo.path, 0o600) == 0)
        let out = work.appendingPathComponent("out")
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: false)
        #expect(throws: FileSafety.Failure.notARegularFile(fifo.path)) {
            try FileSafety.copyRegularFile(at: fifo, into: out, named: "x", limit: 1 << 20)
        }
    }
}
