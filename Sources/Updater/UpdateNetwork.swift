import CryptoKit
import Foundation

/// The updater's only network access, and so the only network access anywhere in
/// Obadh. The input method itself never links this code.
///
/// Each request gets an ephemeral session: no cookies, no cache, no credentials,
/// nothing kept between requests. The User-Agent is a fixed name with no version or
/// system details, because GitHub requires one and needs nothing more.
enum UpdateNetwork {
    static let userAgent = "Obadh-Updater"

    static func session(redirectAllowed: @escaping @Sendable (URL) -> Bool,
                        delegate: (any URLSessionDelegate)? = nil) -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 15 * 60
        configuration.waitsForConnectivity = false
        configuration.tlsMinimumSupportedProtocolVersion = .TLSv12
        configuration.httpAdditionalHeaders = ["User-Agent": userAgent]
        return URLSession(
            configuration: configuration,
            delegate: delegate ?? RedirectPolicy(allowed: redirectAllowed),
            delegateQueue: nil
        )
    }

    /// Follows a redirect only to an allowed URL; anything else ends the request.
    final class RedirectPolicy: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        let allowed: @Sendable (URL) -> Bool

        init(allowed: @escaping @Sendable (URL) -> Bool) {
            self.allowed = allowed
        }

        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? {
            guard let url = request.url, allowed(url) else { return nil }
            return request
        }
    }
}

/// Downloads a release's package into a private directory, checking it against what
/// the feed said as it arrives.
///
/// Size and digest are integrity checks, not trust: a file that passes them still
/// has to pass `PackageVerifier`. They exist to stop a truncated, padded or swapped
/// download early, with a clear reason.
final class PackageDownload: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    enum Failure: Error, Equatable, CustomStringConvertible {
        case transfer(String)
        case badStatus(Int)
        case size(expected: Int64, actual: Int64)
        case digest
        case io(String)

        var description: String {
            switch self {
            case .transfer(let reason): reason
            case .badStatus(let status): "The server answered \(status)."
            case .size(let expected, let actual): "The download is \(actual) bytes; the release says \(expected)."
            case .digest: "The download does not match the checksum GitHub published for it."
            case .io(let reason): reason
            }
        }
    }

    private let asset: Release.Asset
    private let destination: URL
    private let redirectAllowed: @Sendable (URL) -> Bool
    private let progress: @Sendable (Double) -> Void
    private let lock = NSLock()
    private var continuation: CheckedContinuation<URL, any Error>?
    private var outcome: Result<URL, Failure>?

    /// - Parameters:
    ///   - destination: where the file goes; its directory must be private.
    ///   - progress: fraction received, 0…1, from a background queue.
    init(asset: Release.Asset, to destination: URL,
         redirectAllowed: @escaping @Sendable (URL) -> Bool,
         progress: @escaping @Sendable (Double) -> Void) {
        self.asset = asset
        self.destination = destination
        self.redirectAllowed = redirectAllowed
        self.progress = progress
    }

    func run() async throws(Failure) -> URL {
        let session = UpdateNetwork.session(redirectAllowed: redirectAllowed, delegate: self)
        defer { session.finishTasksAndInvalidate() }
        let task = session.downloadTask(with: URLRequest(url: asset.url))
        do {
            return try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    lock.withLock { self.continuation = continuation }
                    task.resume()
                }
            } onCancel: {
                task.cancel()
            }
        } catch let failure as Failure {
            throw failure
        } catch {
            throw .transfer(error.localizedDescription)
        }
    }

    // MARK: URLSessionDelegate

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? {
        guard let url = request.url, redirectAllowed(url) else { return nil }
        return request
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        // Stop as soon as it is larger than the feed said it would be.
        if totalBytesWritten > asset.size {
            record(.failure(.size(expected: asset.size, actual: totalBytesWritten)))
            downloadTask.cancel()
            return
        }
        progress(Double(totalBytesWritten) / Double(asset.size))
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        // The temporary file is deleted when this returns, so everything happens here.
        if let http = downloadTask.response as? HTTPURLResponse, http.statusCode != 200 {
            record(.failure(.badStatus(http.statusCode)))
            return
        }
        do {
            try FileManager.default.moveItem(at: location, to: destination)
        } catch {
            record(.failure(.io("Could not keep the download: \(error.localizedDescription)")))
            return
        }
        record(Self.check(destination, against: asset).map { destination })
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        if let error { record(.failure(.transfer(error.localizedDescription))) }
        let finished: (CheckedContinuation<URL, any Error>, Result<URL, Failure>)? = lock.withLock {
            guard let continuation else { return nil }
            self.continuation = nil
            return (continuation, outcome ?? .failure(.transfer("The download ended without a file.")))
        }
        guard let (continuation, outcome) = finished else { return }
        continuation.resume(with: outcome.mapError { $0 as any Error })
    }

    /// The first outcome stands: a later cancellation error must not replace the
    /// reason the download was cancelled.
    private func record(_ result: Result<URL, Failure>) {
        lock.withLock { if outcome == nil { outcome = result } }
    }

    /// Size, then digest, read from the file now on disk.
    static func check(_ file: URL, against asset: Release.Asset) -> Result<Void, Failure> {
        guard let size = (try? FileManager.default.attributesOfItem(atPath: file.path)[.size]) as? Int64 else {
            return .failure(.io("Could not read the downloaded file."))
        }
        guard size == asset.size else { return .failure(.size(expected: asset.size, actual: size)) }
        guard let expected = asset.sha256 else { return .success(()) }
        guard let handle = try? FileHandle(forReadingFrom: file) else { return .failure(.io("Could not read the downloaded file.")) }
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try? handle.read(upToCount: 1 << 16), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        let actual = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        return actual == expected ? .success(()) : .failure(.digest)
    }
}
