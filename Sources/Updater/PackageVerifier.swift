import Foundation

/// Decides whether an installer package may be installed. Nothing else does.
///
/// Every check must pass, and each one fails closed: output that cannot be read, a
/// tool that does not answer, or a field that is missing is a rejection, never a
/// pass. The checks, in order:
///
/// 1. It is a regular file of a sane size.
/// 2. `pkgutil --check-signature`: signed by a Developer ID Installer certificate of
///    this team, chaining to Apple's root, and notarized.
/// 3. `spctl --assess --type install`: Gatekeeper accepts it as notarized Developer
///    ID software from the same signer. A second, independent judgement of the same
///    question, by the policy macOS itself enforces.
/// 4. Its metadata, which the signature covers: our package identifier, our install
///    location, installed as root, not relocatable, and carrying the input method
///    bundle with our bundle identifier at exactly the version the release names.
/// 5. That version is newer than what is installed, so a signed old release served
///    in place of a new one cannot roll anyone back to it.
///
/// The updater runs this twice: in the user's process before asking for a password,
/// so a bad download never gets as far as the prompt, and as root on a root-owned
/// copy immediately before installing, which is the run that counts.
enum PackageVerifier {
    /// What the package is checked against.
    struct Expectation: Sendable {
        /// The version the release says this is.
        let version: ReleaseVersion
        /// What is installed now, or nil when nothing is.
        let installed: ReleaseVersion?
    }

    enum Rejection: Error, Equatable, CustomStringConvertible {
        case file(String)
        case signature(String)
        case notarization(String)
        case metadata(String)
        case version(String)

        var description: String {
            switch self {
            case .file(let reason), .signature(let reason), .notarization(let reason),
                 .metadata(let reason), .version(let reason):
                reason
            }
        }
    }

    /// Anything over this is not ours. The package was 6 MB in 1.1, about 46 MB in
    /// 1.2 with the speech model, and about 60 MB with engine 1.0's models. The
    /// limit that applies to an update is the installed updater's, not the new
    /// one's: 1.1 and 1.2 refuse anything over 64 MiB, so scripts/package.sh keeps
    /// every package under that. This limit is the room a release installed by
    /// this updater has.
    static let sizeLimit: Int64 = 128 << 20

    /// Runs every check. Synchronous and slow (Gatekeeper can take seconds): call it
    /// off the main thread. `workDirectory` must be private to the caller; the
    /// package's metadata is expanded inside it.
    static func verify(packageAt package: URL, expecting expectation: Expectation, workDirectory: URL) throws(Rejection) {
        try checkFile(package)

        let signature = Tool.run("/usr/sbin/pkgutil", ["--check-signature", package.path], timeout: 60)
        try SignatureReport.evaluate(signature)

        let gatekeeper = Tool.run("/usr/sbin/spctl", ["--assess", "--type", "install", "-vv", package.path], timeout: 120)
        try GatekeeperReport.evaluate(gatekeeper, path: package.path)

        let expanded = workDirectory.appendingPathComponent("expanded")
        let expand = Tool.run("/usr/sbin/pkgutil", ["--expand", package.path, expanded.path], timeout: 120)
        guard expand.status == 0, !expand.timedOut else {
            throw .metadata("The package could not be opened: \(expand.output.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
        let infoURL = expanded.appendingPathComponent("PackageInfo")
        guard let data = try? Data(contentsOf: infoURL), data.count < 1 << 20 else {
            // A product archive (a distribution package) has no top-level
            // PackageInfo. Ours is always a component package.
            throw .metadata("The package has no PackageInfo; it is not a component package.")
        }
        let info = try PackageInfo.parse(data)
        try info.validate(expecting: expectation.version)

        if let installed = expectation.installed, !(expectation.version > installed) {
            throw .version("Version \(expectation.version) is not newer than the installed \(installed).")
        }
    }

    private static func checkFile(_ package: URL) throws(Rejection) {
        var info = stat()
        guard lstat(package.path, &info) == 0 else { throw .file("The package is missing.") }
        guard (info.st_mode & S_IFMT) == S_IFREG else { throw .file("The package is not a regular file.") }
        guard info.st_size > 0, info.st_size <= sizeLimit else {
            throw .file("The package is \(info.st_size) bytes, outside 1…\(sizeLimit).")
        }
    }

    // MARK: - pkgutil --check-signature

    /// What `pkgutil --check-signature` says about a package.
    struct SignatureReport: Equatable {
        var status: String?
        var notarization: String?
        /// Certificate names from the leaf to the root.
        var chain: [String] = []

        static let distributionStatus = "signed by a developer certificate issued by Apple for distribution"
        static let notarizedStatus = "trusted by the Apple notary service"

        /// Reads the report. Lines it does not recognise are ignored; what it needs
        /// and does not find stays nil and fails evaluation.
        static func parse(_ output: String) -> SignatureReport {
            var report = SignatureReport()
            var inChain = false
            for raw in output.split(separator: "\n", omittingEmptySubsequences: false) {
                let line = raw.trimmingCharacters(in: .whitespaces)
                if let value = line.value(after: "Status: ") {
                    report.status = value
                } else if let value = line.value(after: "Notarization: ") {
                    report.notarization = value
                } else if line == "Certificate Chain:" {
                    inChain = true
                } else if inChain, let entry = line.chainEntry(expectedIndex: report.chain.count + 1) {
                    report.chain.append(entry)
                }
            }
            return report
        }

        static func evaluate(_ result: Tool.Result) throws(Rejection) {
            guard !result.timedOut else { throw .signature("Checking the signature timed out.") }
            let report = parse(result.output)
            guard result.status == 0 else {
                throw .signature("The package's signature is not valid (\(report.status ?? "no status")).")
            }
            try report.validate()
        }

        func validate() throws(Rejection) {
            guard status == Self.distributionStatus else {
                throw .signature("The package is not signed for distribution (\(status ?? "no status")).")
            }
            guard let leaf = chain.first, leaf.isDeveloperIDInstaller(of: ReleaseIdentity.teamIdentifier) else {
                throw .signature("The package is signed by \(chain.first ?? "no one"), not by team \(ReleaseIdentity.teamIdentifier).")
            }
            guard chain.count == 3,
                  chain[1] == "Developer ID Certification Authority",
                  chain[2] == "Apple Root CA"
            else {
                throw .signature("The signature does not chain through Developer ID to Apple's root: \(chain.joined(separator: " → ")).")
            }
            guard notarization == Self.notarizedStatus else {
                throw .notarization("The package is not notarized by Apple.")
            }
        }
    }

    // MARK: - spctl --assess --type install

    /// Gatekeeper's verdict, from `spctl --assess --type install -vv`.
    struct GatekeeperReport: Equatable {
        var verdict: String?
        var source: String?
        var origin: String?

        static func parse(_ output: String, path: String) -> GatekeeperReport {
            var report = GatekeeperReport()
            for raw in output.split(separator: "\n") {
                let line = String(raw)
                if let value = line.value(after: path + ": ") {
                    report.verdict = value
                } else if let value = line.value(after: "source=") {
                    report.source = value
                } else if let value = line.value(after: "origin=") {
                    report.origin = value
                }
            }
            return report
        }

        static func evaluate(_ result: Tool.Result, path: String) throws(Rejection) {
            guard !result.timedOut else { throw .notarization("Gatekeeper did not answer in time.") }
            let report = parse(result.output, path: path)
            guard result.status == 0, report.verdict == "accepted" else {
                throw .notarization("Gatekeeper rejects the package (\(report.source ?? result.output.firstLine)).")
            }
            guard report.source == "Notarized Developer ID" else {
                throw .notarization("Gatekeeper accepts the package as \(report.source ?? "unknown"), not as notarized Developer ID software.")
            }
            guard let origin = report.origin, origin.isDeveloperIDInstaller(of: ReleaseIdentity.teamIdentifier) else {
                throw .signature("Gatekeeper reports the package's origin as \(report.origin ?? "unknown").")
            }
        }
    }

    // MARK: - PackageInfo

    /// The metadata at the top of a component package, which its signature covers.
    struct PackageInfo: Equatable {
        var attributes: [String: String] = [:]
        /// Every `bundle` element in the payload description, by path.
        var bundles: [[String: String]] = []

        static func parse(_ data: Data) throws(Rejection) -> PackageInfo {
            let reader = Reader()
            let parser = XMLParser(data: data)
            parser.shouldResolveExternalEntities = false
            parser.delegate = reader
            guard parser.parse(), reader.sawRoot else {
                throw .metadata("The package's PackageInfo is not readable.")
            }
            return reader.info
        }

        func validate(expecting version: ReleaseVersion) throws(Rejection) {
            guard attributes["identifier"] == ReleaseIdentity.packageIdentifier else {
                throw .metadata("The package is \(attributes["identifier"] ?? "unnamed"), not \(ReleaseIdentity.packageIdentifier).")
            }
            guard attributes["install-location"] == ReleaseIdentity.installDirectory else {
                throw .metadata("The package installs to \(attributes["install-location"] ?? "nowhere"), not \(ReleaseIdentity.installDirectory).")
            }
            guard attributes["auth"] == "root", attributes["relocatable"] == "false" else {
                throw .metadata("The package is not a fixed-location root install.")
            }
            guard let packageVersion = attributes["version"].flatMap({ ReleaseVersion($0) }), packageVersion == version else {
                throw .version("The package is version \(attributes["version"] ?? "none"), but the release is \(version).")
            }
            let inputMethods = bundles.filter { $0["path"] == "./Obadh.app" }
            guard inputMethods.count == 1, let bundle = inputMethods.first,
                  bundle["id"] == ReleaseIdentity.inputMethodBundleIdentifier
            else {
                throw .metadata("The package does not carry the Obadh input method.")
            }
            guard let bundleVersion = bundle["CFBundleShortVersionString"].flatMap({ ReleaseVersion($0) }), bundleVersion == version else {
                throw .version("The input method inside is version \(bundle["CFBundleShortVersionString"] ?? "none"), but the release is \(version).")
            }
            // Everything the package carries is inside the input method's bundle.
            guard bundles.allSatisfy({ $0["path"] == "./Obadh.app" || ($0["path"] ?? "").hasPrefix("./Obadh.app/") }) else {
                throw .metadata("The package carries bundles outside the input method.")
            }
        }

        private final class Reader: NSObject, XMLParserDelegate {
            var info = PackageInfo()
            var sawRoot = false
            private var depth = 0

            func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                        qualifiedName: String?, attributes: [String: String] = [:]) {
                depth += 1
                if depth == 1 {
                    guard name == "pkg-info" else { parser.abortParsing(); return }
                    sawRoot = true
                    info.attributes = attributes
                } else if depth == 2, name == "bundle" {
                    info.bundles.append(attributes)
                }
            }

            func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
                depth -= 1
            }
        }
    }
}

private extension String {
    func value(after prefix: String) -> String? {
        hasPrefix(prefix) ? String(dropFirst(prefix.count)) : nil
    }

    var firstLine: String {
        split(separator: "\n").first.map(String.init)?.trimmingCharacters(in: .whitespaces) ?? ""
    }

    /// `1. Developer ID Installer: Name (TEAM)` → the name, when the number is the
    /// one expected next. Out-of-order numbering ends the chain rather than being
    /// stitched together.
    func chainEntry(expectedIndex: Int) -> String? {
        value(after: "\(expectedIndex). ")
    }

    /// `Developer ID Installer: <name> (<team>)`, with the team in its own
    /// parentheses at the very end: a name that merely contains the team ID does
    /// not count.
    func isDeveloperIDInstaller(of team: String) -> Bool {
        guard let rest = value(after: "Developer ID Installer: "), rest.hasSuffix(" (\(team))") else { return false }
        let name = rest.dropLast(team.count + 3)
        return !name.isEmpty && !name.contains("(") && !name.contains(")")
    }
}
