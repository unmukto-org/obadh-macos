import Foundation

/// A release, as the feed describes it. Only what survived validation.
struct Release: Equatable, Sendable {
    let version: ReleaseVersion
    let tag: String
    /// Release notes, Markdown, as written on GitHub.
    let notes: String
    /// The release's page on GitHub, which is also the manual way to update.
    let pageURL: URL
    let package: Asset

    struct Asset: Equatable, Sendable {
        let url: URL
        let size: Int64
        /// GitHub's SHA-256 of the file, lowercase hex, when it reports one.
        let sha256: String?
    }
}

/// Where releases are read from: GitHub's API for this repository.
///
/// There is no server of our own. A release is a GitHub Release, which
/// `scripts/publish.sh` creates; the API's `releases/latest` is the newest one that is
/// neither a draft nor a prerelease. The feed is only ever trusted to say what to
/// offer: the package it points at is verified on its own terms before it is
/// installed, so a wrong answer here can at worst offer something that then fails
/// verification.
struct FeedSource: Equatable, Sendable {
    let latestReleaseURL: URL
    /// The only URL a release's package may be downloaded from, for a given tag.
    let packageURL: @Sendable (String) -> URL
    /// Prefix every release page link must have.
    let pagePrefix: String
    /// Hosts a download may be redirected to. GitHub serves release assets from its
    /// own storage domain.
    let redirectAllowed: @Sendable (URL) -> Bool
    let isOverride: Bool

    static func == (lhs: FeedSource, rhs: FeedSource) -> Bool {
        lhs.latestReleaseURL == rhs.latestReleaseURL && lhs.isOverride == rhs.isOverride
    }

    static let official = FeedSource(
        latestReleaseURL: URL(string: "https://api.github.com/repos/\(ReleaseIdentity.repository)/releases/latest")!,
        packageURL: { tag in
            URL(string: "https://github.com/\(ReleaseIdentity.repository)/releases/download/\(tag)/\(ReleaseIdentity.packageAssetName)")!
        },
        pagePrefix: "https://github.com/\(ReleaseIdentity.repository)/releases/",
        redirectAllowed: { url in
            guard url.scheme == "https", let host = url.host?.lowercased() else { return false }
            return host == "github.com" || host.hasSuffix(".githubusercontent.com")
        },
        isOverride: false
    )

    /// For testing a release before it is published: a root-owned
    /// `/Library/Preferences/org.unmukto.inputmethod.obadh.updater.plist` whose
    /// `FeedBaseURL` points at a server laid out like GitHub's release paths.
    ///
    /// Root-owned because only an administrator may choose where updates come from.
    /// It changes nothing else: what it serves is verified exactly as a GitHub
    /// release is, so it can only offer packages signed by this team, notarized,
    /// and newer than what is installed.
    static func current() -> FeedSource {
        overrideSource() ?? .official
    }

    static let overridePath = "/Library/Preferences/\(ReleaseIdentity.updaterBundleIdentifier).plist"

    private static func overrideSource() -> FeedSource? {
        guard FileManager.default.fileExists(atPath: overridePath),
              FileSafety.isRootControlled(overridePath),
              let settings = NSDictionary(contentsOfFile: overridePath),
              let text = settings["FeedBaseURL"] as? String
        else { return nil }
        return overrideSource(base: text)
    }

    /// The base must be HTTPS, or plain HTTP to this Mac itself, and have no query
    /// or fragment to smuggle anything into the paths built from it.
    static func overrideSource(base text: String) -> FeedSource? {
        guard var components = URLComponents(string: text),
              let scheme = components.scheme?.lowercased(), let host = components.host?.lowercased(),
              components.query == nil, components.fragment == nil, components.user == nil
        else { return nil }
        let isLoopback = host == "127.0.0.1" || host == "localhost"
        guard scheme == "https" || (scheme == "http" && isLoopback) else { return nil }
        if components.path.hasSuffix("/") { components.path.removeLast() }
        guard let base = components.url else { return nil }
        let origin = (scheme, host, components.port)
        return FeedSource(
            latestReleaseURL: base.appendingPathComponent("releases/latest"),
            packageURL: { tag in base.appendingPathComponent("releases/download/\(tag)/\(ReleaseIdentity.packageAssetName)") },
            pagePrefix: base.absoluteString + "/",
            redirectAllowed: { url in
                url.scheme?.lowercased() == origin.0 && url.host?.lowercased() == origin.1 && url.port == origin.2
            },
            isOverride: true
        )
    }
}

enum FeedError: Error, Equatable, CustomStringConvertible {
    /// No connection, or the server did not answer.
    case unreachable(String)
    /// GitHub's unauthenticated limit, 60 requests an hour per address.
    case rateLimited
    case badStatus(Int)
    /// The answer was not a release this updater can use.
    case invalid(String)
    /// A valid release with no package to install, as every release before the
    /// updater existed is. Not an error when that release is not newer than what is
    /// installed: there is nothing to update to either way.
    case withoutPackage(ReleaseVersion)

    var description: String {
        switch self {
        case .unreachable(let reason): reason
        case .rateLimited: "GitHub is limiting requests from this network."
        case .badStatus(let status): "GitHub answered \(status)."
        case .invalid(let reason): reason
        case .withoutPackage(let version): "Release \(version) has no \(ReleaseIdentity.packageAssetName) to install."
        }
    }
}

enum ReleaseFeed {
    /// The API answers in a few kilobytes. Anything larger is not a release.
    static let responseLimit = 1 << 20
    /// Release notes are shown in a small panel; this is far more than fits.
    static let notesLimit = 20_000

    static func latest(from source: FeedSource = .current()) async throws(FeedError) -> Release {
        var request = URLRequest(url: source.latestReleaseURL)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await UpdateNetwork.session(redirectAllowed: source.redirectAllowed).data(for: request)
        } catch {
            throw .unreachable(error.localizedDescription)
        }
        guard let http = response as? HTTPURLResponse else { throw .invalid("The answer was not HTTP.") }
        switch http.statusCode {
        case 200: break
        case 403, 429: throw .rateLimited
        default: throw .badStatus(http.statusCode)
        }
        guard data.count <= responseLimit else { throw .invalid("The answer was \(data.count) bytes.") }
        return try decode(data, source: source)
    }

    /// Everything the feed answers is checked here, field by field. Pure, so every
    /// way an answer can be wrong is testable without a network.
    static func decode(_ data: Data, source: FeedSource) throws(FeedError) -> Release {
        let payload: Payload
        do {
            payload = try JSONDecoder().decode(Payload.self, from: data)
        } catch {
            throw .invalid("The answer is not a GitHub release.")
        }
        guard !payload.draft, !payload.prerelease else { throw .invalid("The latest release is a draft or a prerelease.") }
        guard let version = ReleaseVersion(tag: payload.tag_name) else {
            throw .invalid("\(payload.tag_name) is not a release tag.")
        }
        guard let page = URL(string: payload.html_url), payload.html_url.hasPrefix(source.pagePrefix) else {
            throw .invalid("The release page is not on \(source.pagePrefix).")
        }

        let packages = payload.assets.filter { $0.name == ReleaseIdentity.packageAssetName }
        if packages.isEmpty { throw .withoutPackage(version) }
        guard packages.count == 1, let asset = packages.first else {
            throw .invalid("Release \(payload.tag_name) has \(packages.count) \(ReleaseIdentity.packageAssetName) assets, not one.")
        }
        if let state = asset.state, state != "uploaded" {
            throw .invalid("\(asset.name) is \(state), not uploaded.")
        }
        let expectedURL = source.packageURL(payload.tag_name)
        guard asset.browser_download_url == expectedURL.absoluteString else {
            throw .invalid("\(asset.name) is at \(asset.browser_download_url), not \(expectedURL.absoluteString).")
        }
        guard asset.size > 0, asset.size <= PackageVerifier.sizeLimit else {
            throw .invalid("\(asset.name) is \(asset.size) bytes.")
        }
        var sha256: String?
        if let digest = asset.digest {
            guard let hex = digest.value(after: "sha256:"), hex.count == 64,
                  hex.allSatisfy({ $0.isHexDigit && ($0.isNumber || $0.isLowercase) })
            else { throw .invalid("\(asset.name) has a malformed digest.") }
            sha256 = hex
        }

        let notes = String((payload.body ?? "").trimmingCharacters(in: .whitespacesAndNewlines).prefix(notesLimit))
        return Release(
            version: version,
            tag: payload.tag_name,
            notes: notes,
            pageURL: page,
            package: Release.Asset(url: expectedURL, size: asset.size, sha256: sha256)
        )
    }

    /// The fields used, named as GitHub names them. Anything else in the answer is
    /// ignored; anything missing here fails decoding.
    private struct Payload: Decodable {
        let tag_name: String
        let draft: Bool
        let prerelease: Bool
        let html_url: String
        let body: String?
        let assets: [AssetPayload]
    }

    private struct AssetPayload: Decodable {
        let name: String
        let size: Int64
        let browser_download_url: String
        let state: String?
        let digest: String?
    }
}

private extension String {
    func value(after prefix: String) -> String? {
        hasPrefix(prefix) ? String(dropFirst(prefix.count)) : nil
    }
}
