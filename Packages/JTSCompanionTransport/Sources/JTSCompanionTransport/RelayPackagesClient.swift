import CryptoKit
import Foundation

/// Fetches packages-v1 content from a relay. The carrier certificate is accepted like every other
/// relay request; trust comes only from the signed index and the exact SHA-256 of the bytes.
public final class RelayPackagesClient: @unchecked Sendable {
    public let endpoint: RelayEndpoint
    private let session: URLSession

    public init(endpoint: RelayEndpoint) {
        self.endpoint = endpoint
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 60
        configuration.timeoutIntervalForResource = 3600
        session = URLSession(configuration: configuration, delegate: RelaySessionDelegate(), delegateQueue: nil)
    }

    deinit { session.invalidateAndCancel() }

    /// Returns nil when the node has no published packages (`404`).
    public func index(publicKey: P256.Signing.PublicKey, minimumSequence: Int64) async throws -> PackagesIndex? {
        let request = URLRequest(url: try endpoint.httpURL(path: "/v1/packages/index"))
        let (bytes, response) = try await session.bytes(for: request)
        guard let response = response as? HTTPURLResponse, response.url == request.url else {
            throw CompanionTransportError.invalidResponse
        }
        if response.statusCode == 404 { return nil }
        guard response.statusCode == 200, response.expectedContentLength <= PackagesIndex.maximumEnvelopeBytes else {
            throw CompanionTransportError.invalidResponse
        }
        var data = Data()
        for try await byte in bytes {
            guard data.count < PackagesIndex.maximumEnvelopeBytes else { throw CompanionTransportError.responseTooLarge }
            data.append(byte)
        }
        return try PackagesIndex.verify(envelope: data, publicKey: publicKey, minimumSequence: minimumSequence)
    }

    /// Downloads into `directory` under a new name and returns it only after the exact size and
    /// SHA-256 match the signed entry. A partial or mismatched file is removed.
    public func download(_ package: PackagesIndex.Package, into directory: URL) async throws -> URL {
        let request = URLRequest(url: try endpoint.httpURL(path: "/v1/packages/files/\(package.sha256)"))
        let (temporary, response) = try await session.download(for: request)
        defer { try? FileManager.default.removeItem(at: temporary) }
        guard let response = response as? HTTPURLResponse, response.url == request.url, response.statusCode == 200 else {
            throw CompanionTransportError.invalidResponse
        }
        guard try Self.digest(of: temporary, expectedSize: package.size) == package.sha256 else {
            throw PackagesIndexError.digestMismatch
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var destination = directory.appendingPathComponent(package.fileName)
        var attempt = 1
        while FileManager.default.fileExists(atPath: destination.path) {
            attempt += 1
            let base = (package.fileName as NSString).deletingPathExtension
            let suffix = (package.fileName as NSString).pathExtension
            destination = directory.appendingPathComponent("\(base)-\(attempt)" + (suffix.isEmpty ? "" : ".\(suffix)"))
        }
        try FileManager.default.moveItem(at: temporary, to: destination)
        return destination
    }

    static func digest(of file: URL, expectedSize: Int64) throws -> String? {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hasher = SHA256(), size: Int64 = 0
        while let block = try handle.read(upToCount: 1 << 20), !block.isEmpty {
            size += Int64(block.count)
            guard size <= expectedSize else { return nil }
            hasher.update(data: block)
        }
        guard size == expectedSize else { return nil }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
