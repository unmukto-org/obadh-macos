import Foundation
import Testing

// The updater decides what code gets installed as root, so every rule it applies is
// tested here against the case that breaks it. The tool output is real, captured
// from `pkgutil` and `spctl` on this team's notarized 1.1 package, an unsigned one,
// and a signed one that was never notarized; the variants are those with one thing
// changed.

private let repositoryRoot = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

// MARK: - Versions

struct ReleaseVersionTests {
    @Test(arguments: ["0", "1", "1.1", "1.1.2", "10.20.30", "9999.9999.9999", "1.0", "1.0.0"])
    func readsAVersion(text: String) {
        #expect(ReleaseVersion(text)?.description == text)
    }

    @Test(arguments: [
        "", " ", "1.", ".1", "1..2", "1.1.1.1", "v1.1", "1.1a", "1.1-beta", "-1", "+1",
        "01", "1.01", "1.1 ", " 1.1", "10000", "1,1", "١.١", "１.１", "1.1\n", "0x1",
    ])
    func refusesAnythingElse(text: String) {
        #expect(ReleaseVersion(text) == nil)
    }

    @Test func readsATag() {
        #expect(ReleaseVersion(tag: "v1.1") == ReleaseVersion("1.1"))
        #expect(ReleaseVersion(tag: "1.1") == nil)
        #expect(ReleaseVersion(tag: "V1.1") == nil)
        #expect(ReleaseVersion(tag: "v") == nil)
    }

    @Test func ordersNumerically() throws {
        let order = try ["0.9", "1.0", "1.0.1", "1.1", "1.2", "1.10", "2"].map { try #require(ReleaseVersion($0)) }
        #expect(order == order.sorted())
        #expect(try #require(ReleaseVersion("1.10")) > #require(ReleaseVersion("1.9")))
    }

    /// `1.1` and `1.1.0` are one version: neither is an update over the other.
    @Test func missingPartsAreZeros() throws {
        let short = try #require(ReleaseVersion("1.1")), long = try #require(ReleaseVersion("1.1.0"))
        #expect(short == long)
        #expect(!(short < long) && !(long < short))
        #expect(Set([short, long]).count == 1)
        #expect(short.description == "1.1")
    }
}

// MARK: - Schedule and shared state

struct UpdateScheduleTests {
    let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
    let hour: TimeInterval = 3600

    @Test func dueWhenNeverChecked() {
        #expect(UpdateSchedule.isDue(now: now, checkedAt: nil, attemptedAt: nil))
    }

    @Test func notDueWithinADayOfACheck() {
        #expect(!UpdateSchedule.isDue(now: now, checkedAt: now - 23 * hour, attemptedAt: now - 23 * hour))
        #expect(UpdateSchedule.isDue(now: now, checkedAt: now - 24 * hour, attemptedAt: now - 24 * hour))
    }

    /// An attempt that got no answer is retried, but not on every app switch.
    @Test func retriesAFailedAttemptAfterAnHour() {
        let checked = now - 30 * hour
        #expect(!UpdateSchedule.isDue(now: now, checkedAt: checked, attemptedAt: now - 59 * 60))
        #expect(UpdateSchedule.isDue(now: now, checkedAt: checked, attemptedAt: now - hour))
    }

    /// A clock set back must not stop checks until it catches up.
    @Test func aFutureTimeCountsAsLongAgo() {
        #expect(UpdateSchedule.isDue(now: now, checkedAt: now + 100 * hour, attemptedAt: now + 100 * hour))
    }
}

struct UpdateDefaultsTests {
    private func defaults() -> UpdateDefaults {
        let suite = "org.unmukto.obadh.tests.\(UUID().uuidString)"
        let store = UserDefaults(suiteName: suite)!
        store.removePersistentDomain(forName: suite)
        return UpdateDefaults(defaults: store)
    }

    @Test func automaticChecksAreOnUntilTurnedOff() {
        let state = defaults()
        #expect(state.automaticChecks)
        state.defaults.set(false, forKey: UpdateDefaults.automaticChecksKey)
        #expect(!state.automaticChecks)
    }

    @Test func offersOnlyANewerVersion() throws {
        let state = defaults()
        let current = try #require(ReleaseVersion("1.1"))
        #expect(state.offer(over: current) == nil)
        state.availableVersion = ReleaseVersion("1.2")
        #expect(state.offer(over: current) == ReleaseVersion("1.2"))
        // Once 1.2 is what runs, the same record offers nothing.
        #expect(state.offer(over: ReleaseVersion("1.2")) == nil)
        #expect(state.offer(over: nil) == nil)
    }

    @Test func aMalformedStoredVersionIsNoVersion() {
        let state = defaults()
        state.defaults.set("1.2; rm -rf /", forKey: UpdateDefaults.availableVersionKey)
        #expect(state.availableVersion == nil)
    }
}

// MARK: - Feed

struct ReleaseFeedTests {
    static let tag = "v1.2"
    static let packageURL = "https://github.com/unmukto-org/obadh-macos/releases/download/v1.2/Obadh.pkg"
    static let digest = "sha256:" + String(repeating: "ab", count: 32)

    /// GitHub's answer, trimmed to the fields that matter, shaped as the live API
    /// answers for v1.0.
    static func payload(
        tag: String = tag, draft: Bool = false, prerelease: Bool = false,
        page: String = "https://github.com/unmukto-org/obadh-macos/releases/tag/v1.2",
        assets: [[String: Any]]? = nil, body: String? = "## Fixes\n- Backspace."
    ) -> Data {
        let defaultAssets: [[String: Any]] = [
            ["name": "Obadh.dmg", "size": 7_000_000, "state": "uploaded",
             "browser_download_url": "https://github.com/unmukto-org/obadh-macos/releases/download/\(tag)/Obadh.dmg"],
            ["name": "Obadh.pkg", "size": 5_600_000, "state": "uploaded", "digest": digest,
             "browser_download_url": "https://github.com/unmukto-org/obadh-macos/releases/download/\(tag)/Obadh.pkg"],
        ]
        var object: [String: Any] = [
            "tag_name": tag, "draft": draft, "prerelease": prerelease, "html_url": page,
            "assets": assets ?? defaultAssets, "name": "Obadh", "id": 1,
        ]
        if let body { object["body"] = body }
        return try! JSONSerialization.data(withJSONObject: object)
    }

    static func asset(name: String = "Obadh.pkg", size: Int = 5_600_000, url: String = packageURL,
                      state: String = "uploaded", digest: String? = digest) -> [String: Any] {
        var asset: [String: Any] = ["name": name, "size": size, "browser_download_url": url, "state": state]
        if let digest { asset["digest"] = digest }
        return asset
    }

    @Test func readsAValidRelease() throws {
        let release = try ReleaseFeed.decode(Self.payload(), source: .official)
        #expect(release.version == ReleaseVersion("1.2"))
        #expect(release.tag == "v1.2")
        #expect(release.package.url.absoluteString == Self.packageURL)
        #expect(release.package.size == 5_600_000)
        #expect(release.package.sha256 == String(repeating: "ab", count: 32))
        #expect(release.notes == "## Fixes\n- Backspace.")
        #expect(release.pageURL.absoluteString == "https://github.com/unmukto-org/obadh-macos/releases/tag/v1.2")
    }

    /// Over what 1.1 and 1.2 accept, and within what this updater does.
    @Test func aPackageBetweenTheOldAndTheNewLimitIsOffered() throws {
        let release = try ReleaseFeed.decode(Self.payload(assets: [Self.asset(size: 100 << 20)]), source: .official)
        #expect(release.package.size == 100 << 20)
    }

    @Test func aMissingDigestIsAllowed() throws {
        let release = try ReleaseFeed.decode(Self.payload(assets: [Self.asset(digest: nil)]), source: .official)
        #expect(release.package.sha256 == nil)
    }

    @Test func noNotesIsEmptyNotes() throws {
        #expect(try ReleaseFeed.decode(Self.payload(body: nil), source: .official).notes == "")
    }

    @Test func notesAreBounded() throws {
        let long = String(repeating: "x", count: 100_000)
        #expect(try ReleaseFeed.decode(Self.payload(body: long), source: .official).notes.count == ReleaseFeed.notesLimit)
    }

    static let rejected: [(String, Data)] = [
        ("not JSON", Data("<html>".utf8)),
        ("a draft", payload(draft: true)),
        ("a prerelease", payload(prerelease: true)),
        ("a tag without v", payload(tag: "1.2")),
        ("a tag with a suffix", payload(tag: "v1.2-beta")),
        ("a page elsewhere", payload(page: "https://evil.example/releases/tag/v1.2")),
        ("a page in another repository", payload(page: "https://github.com/someone/obadh-macos/releases/tag/v1.2")),
        ("two packages", payload(assets: [asset(), asset()])),
        ("a package elsewhere", payload(assets: [asset(url: "https://evil.example/Obadh.pkg")])),
        ("a package from another tag", payload(assets: [asset(url: "https://github.com/unmukto-org/obadh-macos/releases/download/v1.1/Obadh.pkg")])),
        ("a package over plain HTTP", payload(assets: [asset(url: "http://github.com/unmukto-org/obadh-macos/releases/download/v1.2/Obadh.pkg")])),
        ("an empty package", payload(assets: [asset(size: 0)])),
        ("a huge package", payload(assets: [asset(size: Int(PackageVerifier.sizeLimit) + 1)])),
        ("a package still uploading", payload(assets: [asset(state: "starter")])),
        ("a digest of another kind", payload(assets: [asset(digest: "md5:" + String(repeating: "a", count: 32))])),
        ("a short digest", payload(assets: [asset(digest: "sha256:abcd")])),
        ("an uppercase digest", payload(assets: [asset(digest: "sha256:" + String(repeating: "AB", count: 32))])),
    ]

    @Test(arguments: rejected)
    func refuses(_ reason: String, _ data: Data) {
        #expect(throws: FeedError.self, "should refuse \(reason)") {
            try ReleaseFeed.decode(data, source: .official)
        }
    }

    /// Every release before the updater, v1.0 among them, has no package. That is
    /// its own answer, carrying the version, so a check can tell "nothing newer"
    /// from "something newer that cannot be installed".
    @Test func aReleaseWithoutAPackageSaysWhichVersionItIs() {
        let dmgOnly: [[String: Any]] = [[
            "name": "Obadh.dmg", "size": 7_577_822, "state": "uploaded",
            "browser_download_url": "https://github.com/unmukto-org/obadh-macos/releases/download/v1.2/Obadh.dmg",
        ]]
        #expect(throws: FeedError.withoutPackage(ReleaseVersion("1.2")!)) {
            try ReleaseFeed.decode(Self.payload(assets: dmgOnly), source: .official)
        }
        #expect(throws: FeedError.withoutPackage(ReleaseVersion("1.2")!)) {
            try ReleaseFeed.decode(Self.payload(assets: []), source: .official)
        }
    }

    @Test func redirectsStayOnGitHub() {
        let allowed = FeedSource.official.redirectAllowed
        #expect(allowed(URL(string: "https://release-assets.githubusercontent.com/x")!))
        #expect(allowed(URL(string: "https://objects.githubusercontent.com/x")!))
        #expect(allowed(URL(string: "https://github.com/x")!))
        #expect(!allowed(URL(string: "http://release-assets.githubusercontent.com/x")!))
        #expect(!allowed(URL(string: "https://githubusercontent.com.evil.example/x")!))
        #expect(!allowed(URL(string: "https://evilgithubusercontent.com/x")!))
        #expect(!allowed(URL(string: "https://evil.example/x")!))
    }

    @Test func anOverrideIsHTTPSOrThisMac() {
        #expect(FeedSource.overrideSource(base: "https://staging.example/obadh") != nil)
        #expect(FeedSource.overrideSource(base: "http://127.0.0.1:8765") != nil)
        #expect(FeedSource.overrideSource(base: "http://localhost:8765") != nil)
        #expect(FeedSource.overrideSource(base: "http://staging.example") == nil)
        #expect(FeedSource.overrideSource(base: "file:///tmp/feed") == nil)
        #expect(FeedSource.overrideSource(base: "https://staging.example/?x=1") == nil)
        #expect(FeedSource.overrideSource(base: "https://user@staging.example") == nil)
    }

    /// scripts/serve-test-feed.py, which rehearses an update before it is
    /// published, must describe a release exactly as this decoder (unchanged since
    /// 1.1) accepts one.
    @Test func theRehearsalFeedIsAReleaseTheUpdaterAccepts() throws {
        let work = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }
        let package = work.appendingPathComponent("Obadh.pkg")
        try Data("not really a package".utf8).write(to: package)
        let notes = work.appendingPathComponent("notes.md")
        try Data("## What's new\n\n- ভয়েস টাইপিং".utf8).write(to: notes)

        let script = repositoryRoot.appendingPathComponent("scripts/serve-test-feed.py").path
        let result = Tool.run("/usr/bin/python3", [
            script, "--pkg", package.path, "--version", "1.2", "--notes", notes.path, "--print",
        ], timeout: 30)
        #expect(result.status == 0, "\(result.output)")

        let source = try #require(FeedSource.overrideSource(base: "http://127.0.0.1:8765"))
        let release = try ReleaseFeed.decode(Data(result.output.utf8), source: source)
        #expect(release.version == ReleaseVersion("1.2"))
        #expect(release.tag == "v1.2")
        #expect(release.package.url == source.packageURL("v1.2"))
        #expect(release.package.size == 20)
        // SHA-256 of the bytes above.
        #expect(release.package.sha256?.count == 64)
        #expect(release.notes.contains("ভয়েস টাইপিং"))
        #expect(source.redirectAllowed(release.package.url))
    }

    /// The updater already installed decides what it will accept. 1.1 and 1.2
    /// shipped with 64 MiB, which binds every package they are asked to install,
    /// so scripts/package.sh keeps packages under it. This updater allows twice
    /// that, so a release it installs has room.
    @Test func thePackageSizeLimitLeavesRoomForLaterReleases() {
        #expect(PackageVerifier.sizeLimit == 134_217_728)
        #expect(PackageVerifier.sizeLimit > 67_108_864)
    }

    @Test func anOverrideOnlyServesItsOwnPaths() throws {
        let source = try #require(FeedSource.overrideSource(base: "http://127.0.0.1:8765"))
        #expect(source.latestReleaseURL.absoluteString == "http://127.0.0.1:8765/releases/latest")
        #expect(source.packageURL("v1.2").absoluteString == "http://127.0.0.1:8765/releases/download/v1.2/Obadh.pkg")
        #expect(source.redirectAllowed(URL(string: "http://127.0.0.1:8765/elsewhere")!))
        #expect(!source.redirectAllowed(URL(string: "http://127.0.0.1:9999/x")!))
        #expect(!source.redirectAllowed(URL(string: "https://github.com/x")!))
    }

    /// No override file on a normal Mac, and none on this one.
    @Test func theOfficialFeedIsGitHub() {
        #expect(FeedSource.official.latestReleaseURL.absoluteString
            == "https://api.github.com/repos/unmukto-org/obadh-macos/releases/latest")
        #expect(!FileManager.default.fileExists(atPath: FeedSource.overridePath))
        #expect(FeedSource.current() == .official)
    }
}

// MARK: - Signature, notarization, metadata

struct SignatureReportTests {
    static let notarized = """
        Package "Obadh.pkg":
           Status: signed by a developer certificate issued by Apple for distribution
           Notarization: trusted by the Apple notary service
           Signed with a trusted timestamp on: 2026-10-26 03:48:29 +0000
           Certificate Chain:
            1. Developer ID Installer: Nazmus Shakib Sayom (YRBZTPZS42)
               Expires: 2027-02-01 22:12:15 +0000
               SHA256 Fingerprint:
                   37 C0 23 70 EC 37 F0 D2 5F E1 C4 59 3B 7A D9 6B CB 12 3A 13 74 D2
                   9A 4F 0B 7E D7 2A F8 B7 F4 B6
               ------------------------------------------------------------------------
            2. Developer ID Certification Authority
               Expires: 2027-02-01 22:12:15 +0000
               SHA256 Fingerprint:
                   7A FC 9D 01 A6 2F 03 A2 DE 96 37 93 6D 4A FE 68 09 0D 2D E1 8D 03
                   F2 9C 88 CF B0 B1 BA 63 58 7F
               ------------------------------------------------------------------------
            3. Apple Root CA
               Expires: 2035-02-09 21:40:36 +0000
               SHA256 Fingerprint:
                   B0 B1 73 0E CB C7 FF 45 05 14 2C 49 F1 29 5E 6E DA 6B CA ED 7E 2C
                   68 C5 BE 91 B5 A1 10 01 F0 24

        """

    static let unsigned = """
        Package "unsigned.pkg":
           Status: no signature

        """

    /// Signed with the same certificate, never notarized: no Notarization line.
    static let notNotarized = notarized.replacingOccurrences(
        of: "   Notarization: trusted by the Apple notary service\n", with: "")

    private func evaluate(_ output: String, status: Int32 = 0) -> PackageVerifier.Rejection? {
        do {
            try PackageVerifier.SignatureReport.evaluate(Tool.Result(status: status, output: output, timedOut: false))
            return nil
        } catch {
            return error
        }
    }

    @Test func acceptsTheNotarizedRelease() {
        #expect(evaluate(Self.notarized) == nil)
        let report = PackageVerifier.SignatureReport.parse(Self.notarized)
        #expect(report.chain == [
            "Developer ID Installer: Nazmus Shakib Sayom (YRBZTPZS42)",
            "Developer ID Certification Authority",
            "Apple Root CA",
        ])
    }

    @Test func refusesAnUnsignedPackage() {
        if case .signature = evaluate(Self.unsigned, status: 1) {} else { Issue.record("unsigned was not a signature rejection") }
    }

    @Test func refusesAPackageThatWasNeverNotarized() {
        #expect(evaluate(Self.notNotarized) == .notarization("The package is not notarized by Apple."))
    }

    static let tampered: [(String, String)] = [
        ("another team", notarized.replacingOccurrences(of: "(YRBZTPZS42)", with: "(ABCDE12345)")),
        ("the team only inside the name", notarized.replacingOccurrences(
            of: "Nazmus Shakib Sayom (YRBZTPZS42)", with: "Evil (YRBZTPZS42) Corp (ABCDE12345)")),
        ("a name with the team appended", notarized.replacingOccurrences(
            of: "Nazmus Shakib Sayom (YRBZTPZS42)", with: "Evil (ABCDE12345) (YRBZTPZS42)")),
        ("an Application certificate", notarized.replacingOccurrences(
            of: "Developer ID Installer:", with: "Developer ID Application:")),
        ("a development certificate", notarized.replacingOccurrences(
            of: "Developer ID Installer:", with: "Apple Development:")),
        ("another intermediate", notarized.replacingOccurrences(
            of: "2. Developer ID Certification Authority", with: "2. Apple Worldwide Developer Relations Certification Authority")),
        ("another root", notarized.replacingOccurrences(of: "3. Apple Root CA", with: "3. Evil Root CA")),
        ("a fourth certificate", notarized.replacingOccurrences(
            of: "3. Apple Root CA", with: "3. Apple Root CA\n    4. Evil")),
        ("a chain out of order", notarized.replacingOccurrences(of: "2. Developer", with: "4. Developer")),
        ("a self-signed status", notarized.replacingOccurrences(
            of: "signed by a developer certificate issued by Apple for distribution", with: "signed by a certificate untrusted")),
        ("a revoked notarization", notarized.replacingOccurrences(
            of: "trusted by the Apple notary service", with: "revoked by the Apple notary service")),
        ("no output", ""),
    ]

    @Test(arguments: tampered)
    func refusesTampered(_ reason: String, _ output: String) {
        #expect(evaluate(output) != nil, "should refuse \(reason)")
    }

    @Test func refusesAFailedOrStuckTool() {
        #expect(evaluate(Self.notarized, status: 1) != nil)
        #expect((try? PackageVerifier.SignatureReport.evaluate(
            Tool.Result(status: 0, output: Self.notarized, timedOut: true))) == nil)
    }
}

struct GatekeeperReportTests {
    static let path = "/private/var/folders/zz/T/org.unmukto.obadh.install.ABCDEFGH/Obadh.pkg"
    static let accepted = "\(path): accepted\nsource=Notarized Developer ID\norigin=Developer ID Installer: Nazmus Shakib Sayom (YRBZTPZS42)\n"

    private func evaluate(_ output: String, status: Int32 = 0) -> PackageVerifier.Rejection? {
        do {
            try PackageVerifier.GatekeeperReport.evaluate(Tool.Result(status: status, output: output, timedOut: false), path: Self.path)
            return nil
        } catch {
            return error
        }
    }

    @Test func acceptsTheNotarizedRelease() {
        #expect(evaluate(Self.accepted) == nil)
    }

    static let refused: [(String, String, Int32)] = [
        ("unsigned", "\(path): rejected\nsource=no usable signature\n", 3),
        ("not notarized", "\(path): rejected\nsource=Unnotarized Developer ID\norigin=Developer ID Installer: Nazmus Shakib Sayom (YRBZTPZS42)\n", 3),
        ("accepted but exit status 3", accepted, 3),
        ("another team", accepted.replacingOccurrences(of: "(YRBZTPZS42)", with: "(ABCDE12345)"), 0),
        ("Apple's own software", "\(path): accepted\nsource=Apple Installer\norigin=Apple\n", 0),
        ("another file's verdict", accepted.replacingOccurrences(of: path, with: "/tmp/other.pkg"), 0),
        ("no origin", "\(path): accepted\nsource=Notarized Developer ID\n", 0),
    ]

    @Test(arguments: refused)
    func refuses(_ reason: String, _ output: String, _ status: Int32) {
        #expect(evaluate(output, status: status) != nil, "should refuse \(reason)")
    }
}

struct PackageInfoTests {
    /// Real, from the notarized 1.1 package.
    static let real = """
        <?xml version="1.0" encoding="utf-8"?>
        <pkg-info overwrite-permissions="true" relocatable="false" identifier="org.unmukto.inputmethod.obadh" postinstall-action="none" version="1.1" format-version="2" generator-version="InstallCmds-883 (26A428)" install-location="/Library/Input Methods" auth="root">
            <payload numberOfFiles="35" installKBytes="11028"/>
            <bundle path="./Obadh.app" id="org.unmukto.inputmethod.obadh" CFBundleShortVersionString="1.1" CFBundleVersion="3"/>
            <bundle-version/>
            <upgrade-bundle>
                <bundle id="org.unmukto.inputmethod.obadh"/>
            </upgrade-bundle>
            <update-bundle/>
            <atomic-update-bundle/>
            <strict-identifier>
                <bundle id="org.unmukto.inputmethod.obadh"/>
            </strict-identifier>
            <relocate/>
            <scripts>
                <preinstall file="./preinstall" timeout="600"/>
                <postinstall file="./postinstall" timeout="600"/>
            </scripts>
        </pkg-info>
        """

    private func validate(_ xml: String, version: String = "1.1") -> PackageVerifier.Rejection? {
        do {
            try PackageVerifier.PackageInfo.parse(Data(xml.utf8)).validate(expecting: ReleaseVersion(version)!)
            return nil
        } catch {
            return error
        }
    }

    @Test func acceptsTheRelease() {
        #expect(validate(Self.real) == nil)
    }

    @Test func refusesAnotherVersion() {
        if case .version = validate(Self.real, version: "1.2") {} else { Issue.record("a version mismatch passed") }
    }

    static let tampered: [(String, String)] = [
        ("another package", real.replacingOccurrences(of: #"identifier="org.unmukto.inputmethod.obadh" postinstall"#, with: #"identifier="com.evil" postinstall"#)),
        ("another location", real.replacingOccurrences(of: #"install-location="/Library/Input Methods""#, with: #"install-location="/Library/LaunchDaemons""#)),
        ("relocatable", real.replacingOccurrences(of: #"relocatable="false""#, with: #"relocatable="true""#)),
        ("not as root", real.replacingOccurrences(of: #"auth="root""#, with: #"auth="none""#)),
        ("a package version that differs from the bundle", real.replacingOccurrences(of: #" version="1.1" "#, with: #" version="1.2" "#)),
        ("a bundle version that differs from the package", real.replacingOccurrences(of: #"CFBundleShortVersionString="1.1""#, with: #"CFBundleShortVersionString="1.0""#)),
        ("another bundle identifier", real.replacingOccurrences(of: #"<bundle path="./Obadh.app" id="org.unmukto.inputmethod.obadh""#, with: #"<bundle path="./Obadh.app" id="com.evil""#)),
        ("no input method", real.replacingOccurrences(of: #"<bundle path="./Obadh.app""#, with: #"<bundle path="./Other.app""#)),
        ("a second bundle outside it", real.replacingOccurrences(of: "<bundle-version/>", with: #"<bundle path="./Evil.app" id="com.evil" CFBundleShortVersionString="1.1"/><bundle-version/>"#)),
        ("a second input method", real.replacingOccurrences(of: "<bundle-version/>", with: #"<bundle path="./Obadh.app" id="org.unmukto.inputmethod.obadh" CFBundleShortVersionString="1.1"/><bundle-version/>"#)),
        ("another root element", real.replacingOccurrences(of: "pkg-info", with: "installer-gui-script")),
        ("not XML", "PackageInfo"),
        ("an unterminated document", String(real.prefix(300))),
    ]

    @Test(arguments: tampered)
    func refusesTampered(_ reason: String, _ xml: String) {
        #expect(validate(xml) != nil, "should refuse \(reason)")
    }

    /// The parser must never fetch anything an XML document points it at.
    @Test func ignoresExternalEntities() {
        let xml = """
            <?xml version="1.0"?>
            <!DOCTYPE pkg-info [<!ENTITY id SYSTEM "file:///etc/passwd">]>
            <pkg-info identifier="&id;" version="1.1" install-location="/Library/Input Methods" auth="root" relocatable="false">
                <bundle path="./Obadh.app" id="org.unmukto.inputmethod.obadh" CFBundleShortVersionString="1.1"/>
            </pkg-info>
            """
        #expect(validate(xml) != nil)
    }
}

// MARK: - The whole verifier, on real packages

@Suite(.serialized)
struct PackageVerifierTests {
    static let release = repositoryRoot.appendingPathComponent("dist/Obadh.pkg")
    static var hasRelease: Bool {
        FileManager.default.fileExists(atPath: release.path)
            && Tool.run("/usr/sbin/pkgutil", ["--check-signature", release.path], timeout: 60).output.contains("Notarization: trusted")
    }

    private func verify(_ package: URL, version: String, installed: String?) -> PackageVerifier.Rejection? {
        let work = try! FileSafety.makePrivateDirectory(prefix: "org.unmukto.obadh.tests")
        defer { try? FileManager.default.removeItem(at: work) }
        do {
            try PackageVerifier.verify(
                packageAt: package,
                expecting: .init(version: ReleaseVersion(version)!, installed: installed.flatMap { ReleaseVersion($0) }),
                workDirectory: work
            )
            return nil
        } catch {
            return error
        }
    }

    /// The notarized package `scripts/package.sh` builds. Its version is read from
    /// the package itself, so this follows whatever release was built last.
    private var releaseVersion: String {
        let work = try! FileSafety.makePrivateDirectory(prefix: "org.unmukto.obadh.tests")
        defer { try? FileManager.default.removeItem(at: work) }
        _ = Tool.run("/usr/sbin/pkgutil", ["--expand", Self.release.path, work.appendingPathComponent("x").path], timeout: 60)
        let info = try! PackageVerifier.PackageInfo.parse(Data(contentsOf: work.appendingPathComponent("x/PackageInfo")))
        return info.attributes["version"]!
    }

    @Test(.enabled(if: hasRelease)) func acceptsTheNotarizedReleaseOverAnOlderOne() {
        #expect(verify(Self.release, version: releaseVersion, installed: "1.0") == nil)
        #expect(verify(Self.release, version: releaseVersion, installed: nil) == nil)
    }

    @Test(.enabled(if: hasRelease)) func refusesItOverItself() {
        if case .version = verify(Self.release, version: releaseVersion, installed: releaseVersion) {} else {
            Issue.record("a reinstall of the same version passed")
        }
    }

    @Test(.enabled(if: hasRelease)) func refusesItUnderAnotherVersion() {
        if case .version = verify(Self.release, version: "99.0", installed: "1.0") {} else {
            Issue.record("a package claiming another version passed")
        }
    }

    @Test func refusesAnUnsignedPackage() throws {
        let work = try FileSafety.makePrivateDirectory(prefix: "org.unmukto.obadh.tests")
        defer { try? FileManager.default.removeItem(at: work) }
        let root = work.appendingPathComponent("root/Obadh.app/Contents")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: root.appendingPathComponent("Info.plist"))
        let package = work.appendingPathComponent("unsigned.pkg")
        let built = Tool.run("/usr/bin/pkgbuild", [
            "--root", work.appendingPathComponent("root").path, "--identifier", ReleaseIdentity.packageIdentifier,
            "--version", "9.9", "--install-location", ReleaseIdentity.installDirectory, package.path,
        ], timeout: 60)
        try #require(built.status == 0)
        if case .signature = verify(package, version: "9.9", installed: "1.0") {} else {
            Issue.record("an unsigned package passed")
        }
    }

    /// A file of `size` bytes that takes no disk: the size check reads only the
    /// length.
    private func sparsePackage(size: UInt64, in work: URL) throws -> URL {
        let url = work.appendingPathComponent("sparse.pkg")
        try #require(FileManager.default.createFile(atPath: url.path, contents: nil))
        let handle = try FileHandle(forWritingTo: url)
        try handle.truncate(atOffset: size)
        try handle.close()
        return url
    }

    /// The size check runs first, so a 100 MiB package that is refused for its
    /// signature got past it: over what 1.1 and 1.2 accept, within this limit.
    @Test func aPackageUnderTheLimitGetsPastTheSizeCheck() throws {
        let work = try FileSafety.makePrivateDirectory(prefix: "org.unmukto.obadh.tests")
        defer { try? FileManager.default.removeItem(at: work) }
        let package = try sparsePackage(size: 100 << 20, in: work)
        if case .signature = verify(package, version: "9.9", installed: "1.0") {} else {
            Issue.record("a 100 MiB package did not reach the signature check")
        }
    }

    @Test func aPackageOverTheLimitIsRefusedBeforeAnythingRuns() throws {
        let work = try FileSafety.makePrivateDirectory(prefix: "org.unmukto.obadh.tests")
        defer { try? FileManager.default.removeItem(at: work) }
        let package = try sparsePackage(size: UInt64(PackageVerifier.sizeLimit) + 1, in: work)
        if case .file = verify(package, version: "9.9", installed: "1.0") {} else {
            Issue.record("a package over the limit was not refused by its size")
        }
    }

    @Test func refusesWhatIsNotAFile() throws {
        let work = try FileSafety.makePrivateDirectory(prefix: "org.unmukto.obadh.tests")
        defer { try? FileManager.default.removeItem(at: work) }
        let link = work.appendingPathComponent("link.pkg")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: URL(fileURLWithPath: "/etc/hosts"))
        if case .file = verify(link, version: "1.1", installed: nil) {} else { Issue.record("a link passed") }
        if case .file = verify(work.appendingPathComponent("missing.pkg"), version: "1.1", installed: nil) {} else {
            Issue.record("a missing file passed")
        }
    }
}

// MARK: - Downloads

struct PackageDownloadCheckTests {
    private func file(_ content: String) throws -> URL {
        let work = try FileSafety.makePrivateDirectory(prefix: "org.unmukto.obadh.tests")
        let url = work.appendingPathComponent("Obadh.pkg")
        try Data(content.utf8).write(to: url)
        return url
    }

    private func failure(_ url: URL, _ asset: Release.Asset) -> PackageDownload.Failure? {
        if case .failure(let failure) = PackageDownload.check(url, against: asset) { return failure }
        return nil
    }

    @Test func passesTheRightFile() throws {
        let url = try file("obadh")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        // Computed by a different implementation than the one under test.
        let digest = String(Tool.run("/usr/bin/shasum", ["-a", "256", url.path], timeout: 10).output.prefix(64))
        #expect(failure(url, Release.Asset(url: url, size: 5, sha256: digest)) == nil)
        #expect(failure(url, Release.Asset(url: url, size: 5, sha256: nil)) == nil)
    }

    @Test func refusesTheWrongSizeOrDigest() throws {
        let url = try file("obadh")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        #expect(failure(url, Release.Asset(url: url, size: 6, sha256: nil)) == .size(expected: 6, actual: 5))
        #expect(failure(url, Release.Asset(url: url, size: 5, sha256: String(repeating: "0", count: 64))) == .digest)
    }
}

// MARK: - Files

struct FileSafetyTests {
    @Test func systemPathsAreRootControlled() {
        #expect(FileSafety.isRootControlled("/usr/bin/true"))
        #expect(FileSafety.isRootControlled("/Library/Preferences"))
        #expect(FileSafety.isRootControlled("/"))
    }

    /// Root's temporary directory is under `/private/var/folders`. A check that
    /// normalized the path saw `/var`, a link, and refused it, which made every
    /// update fail: found only by installing one as root.
    @Test func pathsUnderPrivateAreCheckedAsGiven() {
        #expect(FileSafety.isRootControlled("/private/var/folders"))
        #expect(FileSafety.isRootControlled("/private/var/root"))
        #expect(!FileSafety.isRootControlled("/var/folders"))
    }

    /// Only canonical paths: anything that would need normalizing is refused, so
    /// the path checked is always the path used.
    @Test(arguments: ["/usr/bin/../bin/true", "/usr/./bin/true", "/usr//bin/true", "/usr/bin/", "/Library/Preferences/."])
    func nonCanonicalPathsAreRefused(path: String) {
        #expect(!FileSafety.isRootControlled(path))
    }

    /// What the root step will use for its work directory, resolved the same way it
    /// resolves it, must pass the check that root makes of it. Run as this user, so
    /// this is the user's own temporary directory, which must not pass.
    @Test func theResolvedTemporaryDirectoryIsCheckedAsTheRootStepSeesIt() throws {
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        #expect(confstr(_CS_DARWIN_USER_TEMP_DIR, &buffer, buffer.count) > 0)
        let resolved = try #require(realpath(buffer, nil))
        defer { free(resolved) }
        let path = String(cString: resolved)
        #expect(path.hasPrefix("/private/var/folders/"))
        // Every directory above this user's own folder is root's alone: only the
        // last two levels, which belong to the user, may fail.
        let rootPart = (path as NSString).deletingLastPathComponent.split(separator: "/").dropLast().joined(separator: "/")
        #expect(FileSafety.isRootControlled("/" + rootPart))
        #expect(!FileSafety.isRootControlled(path))
    }

    @Test func userPathsAreNot() throws {
        let work = try FileSafety.makePrivateDirectory(prefix: "org.unmukto.obadh.tests")
        defer { try? FileManager.default.removeItem(at: work) }
        #expect(!FileSafety.isRootControlled(work.path))
        #expect(!FileSafety.isRootControlled(NSHomeDirectory()))
        // `/tmp` is a symbolic link into `/private`, and links are refused.
        #expect(!FileSafety.isRootControlled("/tmp"))
        #expect(!FileSafety.isRootControlled("relative/path"))
        #expect(!FileSafety.isRootControlled("/does/not/exist"))
    }

    @Test func privateDirectoriesAreThisUsersAlone() throws {
        let work = try FileSafety.makePrivateDirectory(prefix: "org.unmukto.obadh.tests")
        defer { try? FileManager.default.removeItem(at: work) }
        var info = stat()
        #expect(lstat(work.path, &info) == 0)
        #expect(info.st_mode & 0o777 == 0o700)
        #expect(info.st_uid == getuid())
    }

    @Test func copiesExactlyWhatWasThere() throws {
        let work = try FileSafety.makePrivateDirectory(prefix: "org.unmukto.obadh.tests")
        defer { try? FileManager.default.removeItem(at: work) }
        let source = work.appendingPathComponent("source.pkg")
        let bytes = Data((0..<200_000).map { UInt8($0 % 251) })
        try bytes.write(to: source)
        let target = try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: work, create: true)
        defer { try? FileManager.default.removeItem(at: target) }
        let copy = try FileSafety.copyRegularFile(at: source, into: target, named: "Obadh.pkg", limit: 1 << 20)
        #expect(try Data(contentsOf: copy) == bytes)
        var info = stat()
        #expect(lstat(copy.path, &info) == 0 && info.st_mode & 0o777 == 0o600)
        // Never over something already there.
        #expect(throws: FileSafety.Failure.self) {
            try FileSafety.copyRegularFile(at: source, into: target, named: "Obadh.pkg", limit: 1 << 20)
        }
    }

    @Test func refusesLinksDirectoriesAndOversizedFiles() throws {
        let work = try FileSafety.makePrivateDirectory(prefix: "org.unmukto.obadh.tests")
        defer { try? FileManager.default.removeItem(at: work) }
        let link = work.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: URL(fileURLWithPath: "/etc/hosts"))
        let big = work.appendingPathComponent("big")
        try Data(count: 2048).write(to: big)
        let out = work.appendingPathComponent("out")
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: false)

        #expect(throws: FileSafety.Failure.notARegularFile(link.path)) {
            try FileSafety.copyRegularFile(at: link, into: out, named: "a", limit: 1 << 20)
        }
        #expect(throws: FileSafety.Failure.notARegularFile(out.path)) {
            try FileSafety.copyRegularFile(at: out, into: out, named: "b", limit: 1 << 20)
        }
        #expect(throws: FileSafety.Failure.tooLarge(big.path, bytes: 2048, limit: 1024)) {
            try FileSafety.copyRegularFile(at: big, into: out, named: "c", limit: 1024)
        }
    }
}

// MARK: - The root step

struct RootInstallTests {
    /// What `/bin/sh` makes of the command: exactly four arguments, whatever is in
    /// the path.
    @Test(arguments: [
        "/Users/someone/Downloads/Obadh.pkg",
        "/Users/a b/c'd/e\"f/$(id)/`id`/;rm -rf ~;/\\n/Obadh.pkg",
        "/tmp/\n/Obadh.pkg",
        "/tmp/অবাধ/Obadh.pkg",
    ])
    func theCommandIsFourArgumentsWhateverThePath(path: String) throws {
        let command = RootInstall.command(package: URL(fileURLWithPath: path), version: try #require(ReleaseVersion("1.2")))
        let result = Tool.run("/bin/sh", ["-c", "set -- \(command); printf '%s\\0' \"$@\""], timeout: 10)
        let words = result.output.split(separator: "\0", omittingEmptySubsequences: false).dropLast().map(String.init)
        #expect(words == [ReleaseIdentity.updaterExecutablePath, RootInstall.argument, URL(fileURLWithPath: path).path, "1.2"])
    }

    @Test func refusesToRunAsAnyoneButRoot() {
        // These tests do not run as root.
        #expect(RootInstall.main(["/tmp/Obadh.pkg", "1.2"]) == RootInstall.Outcome.notRoot.rawValue)
    }

    @Test func refusesMalformedArguments() {
        #expect(RootInstall.main([]) == RootInstall.Outcome.usage.rawValue)
        #expect(RootInstall.main(["/tmp/Obadh.pkg"]) == RootInstall.Outcome.usage.rawValue)
        #expect(RootInstall.main(["/tmp/Obadh.pkg", "1.2; id"]) == RootInstall.Outcome.usage.rawValue)
        #expect(RootInstall.main(["/tmp/Obadh.pkg", "1.2", "extra"]) == RootInstall.Outcome.usage.rawValue)
    }

    /// The requirement the installed bundle is held to compiles, accepts the
    /// notarized release, and refuses a development build.
    @Test(.enabled(if: FileManager.default.fileExists(atPath: repositoryRoot.appendingPathComponent("dist/Obadh.app").path)))
    func theInstalledRequirementAcceptsOnlyTheNotarizedRelease() {
        #expect(RootInstall.signatureProblem(at: repositoryRoot.appendingPathComponent("dist/Obadh.app").path) == nil)
        let development = repositoryRoot.appendingPathComponent("build/dd/Build/Products/Debug/Obadh.app").path
        if FileManager.default.fileExists(atPath: development) {
            #expect(RootInstall.signatureProblem(at: development) != nil)
        }
        #expect(RootInstall.signatureProblem(at: "/System/Applications/Calculator.app") != nil)
    }
}

// MARK: - Quoting

struct AdministratorQuotingTests {
    nonisolated static let hostile = [
        "plain", "", "a b", "it's", "''", "'; rm -rf ~; '", "$(id)", "`id`", "$HOME", "a\\b", "a\nb", "\"quoted\"",
        "অবাধ", "\u{0}tail".replacingOccurrences(of: "\u{0}", with: ""), "!history", "*", "~", "#comment",
    ]

    @Test(arguments: hostile)
    func theShellSeesTheTextExactly(text: String) {
        let result = Tool.run("/bin/sh", ["-c", "printf '%s' \(Administrator.quotedForShell(text))"], timeout: 10)
        #expect(result.output == text)
    }

    @MainActor
    @Test(arguments: hostile)
    func appleScriptSeesTheTextExactly(text: String) throws {
        let script = try #require(NSAppleScript(source: "return \(Administrator.quotedForAppleScript(text))"))
        var error: NSDictionary?
        let result = script.executeAndReturnError(&error)
        #expect(error == nil)
        #expect(result.stringValue == text)
    }
}

// MARK: - Starting an install

struct InstallStartTests {
    let release = ReleaseVersion("1.2")!

    @Test func downloadsWhenNothingOrSomethingOlderIsInstalled() {
        #expect(InstallStart.decide(release: release, installed: nil, installedIsTrusted: { true }) == .download)
        #expect(InstallStart.decide(release: release, installed: ReleaseVersion("1.1"), installedIsTrusted: { true }) == .download)
    }

    @Test func aNewerInstallIsUpToDateOnlyIfItVerifies() {
        #expect(InstallStart.decide(release: release, installed: ReleaseVersion("1.3"), installedIsTrusted: { true })
            == .newerInstalled(ReleaseVersion("1.3")!))
        // A newer Info.plist over damaged code is no more evidence than an equal one.
        #expect(InstallStart.decide(release: release, installed: ReleaseVersion("1.3"), installedIsTrusted: { false }) == .damaged)
    }

    /// The same version on disk counts as installed only if its code verifies. A
    /// matching Info.plist over damaged code is what an interrupted install leaves.
    @Test func theSameVersionCountsOnlyIfItVerifies() {
        #expect(InstallStart.decide(release: release, installed: ReleaseVersion("1.2"), installedIsTrusted: { true }) == .alreadyInstalled)
        #expect(InstallStart.decide(release: release, installed: ReleaseVersion("1.2.0"), installedIsTrusted: { false }) == .damaged)
    }
}
