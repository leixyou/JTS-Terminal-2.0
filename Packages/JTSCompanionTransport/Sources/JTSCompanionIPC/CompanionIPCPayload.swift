import Foundation

public protocol CompanionIPCPayload: Codable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    static var requiredKeys: Set<String> { get }
    static var dataKeys: Set<String> { get }
    func validate() throws
}
public extension CompanionIPCPayload {
    static var dataKeys: Set<String> { [] }
    var description: String { "\(Self.self) (contents redacted)" }
    var debugDescription: String { description }
}

public struct CompanionIPCEmpty: CompanionIPCPayload {
    public static let requiredKeys: Set<String> = []
    public init() {}
    public func validate() throws {}
}

public struct CompanionIPCOpen: CompanionIPCPayload {
    public static let requiredKeys: Set<String> = ["privateKey", "peerSPKI", "relayURL", "allowWindows10TLS12"]
    public static let dataKeys: Set<String> = ["privateKey", "peerSPKI"]
    public static let defaultDirectPort: UInt16 = 49_872
    public let privateKey, peerSPKI: Data
    public let relayURL: String
    public let allowWindows10TLS12: Bool
    public var isDirect: Bool { relayURL.hasPrefix("direct://") }

    public init(privateKey: Data, peerSPKI: Data, relayURL: String, allowWindows10TLS12: Bool = false) {
        self.privateKey = privateKey; self.peerSPKI = peerSPKI
        self.relayURL = relayURL; self.allowWindows10TLS12 = allowWindows10TLS12
    }

    public static func directURL(host: String, port: UInt16 = defaultDirectPort) throws -> String {
        let trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.utf8.count <= 253, port > 0,
              !trimmed.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) || CharacterSet.whitespacesAndNewlines.contains($0) || $0 == "\\" || $0 == "/" || $0 == "@" || $0 == "?" || $0 == "#" }) else {
            throw CompanionIPCError.invalidPayload
        }
        let unbracketed = trimmed.hasPrefix("[") && trimmed.hasSuffix("]")
            ? String(trimmed.dropFirst().dropLast()) : trimmed
        guard !unbracketed.isEmpty else { throw CompanionIPCError.invalidPayload }
        let formattedHost = unbracketed.contains(":") ? "[\(unbracketed.lowercased())]" : unbracketed.lowercased()
        let candidate = "direct://\(formattedHost):\(port)"
        _ = try parseDirectEndpoint(candidate)
        return candidate
    }

    public static func parseDirectEndpoint(_ raw: String) throws -> (host: String, port: UInt16) {
        guard (1...2048).contains(raw.utf8.count),
              !raw.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) || $0 == "\\" }),
              let components = URLComponents(string: raw),
              components.scheme == "direct",
              let host = components.host, !host.isEmpty, host.utf8.count <= 253,
              components.user == nil, components.password == nil,
              components.query == nil, components.fragment == nil,
              components.path.isEmpty,
              let port = components.port, (1...65535).contains(port),
              components.url != nil else {
            throw CompanionIPCError.invalidPayload
        }
        let cleanHost = host.hasPrefix("[") && host.hasSuffix("]")
            ? String(host.dropFirst().dropLast()) : host
        guard !cleanHost.isEmpty,
              cleanHost.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.contains($0) || ".:-_%".unicodeScalars.contains($0) }) else {
            throw CompanionIPCError.invalidPayload
        }
        return (cleanHost.lowercased(), UInt16(port))
    }

    public func validate() throws {
        guard privateKey.count == 32, (1...512).contains(peerSPKI.count),
              (1...2048).contains(relayURL.utf8.count),
              !relayURL.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) || $0 == "\\" }),
              let url = URLComponents(string: relayURL), let host = url.host, !host.isEmpty,
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
              url.url != nil else { throw CompanionIPCError.invalidPayload }
        if url.scheme == "https" {
            guard url.path.isEmpty || url.path == "/",
                  url.port == nil || (1...65535).contains(url.port!) else { throw CompanionIPCError.invalidPayload }
        } else if url.scheme == "direct" {
            _ = try Self.parseDirectEndpoint(relayURL)
        } else {
            throw CompanionIPCError.invalidPayload
        }
        // ASN.1/P-256 and pinned TLS verification belong exclusively to the sandbox helper.
    }
}

public struct CompanionIPCGrant: CompanionIPCPayload {
    public static let requiredKeys: Set<String> = ["grantID"]
    public let grantID: UUID
    public init(grantID: UUID) { self.grantID = grantID }
    public func validate() throws { try CompanionIPCPayloadValidation.id(grantID) }
}

public struct CompanionIPCJob: CompanionIPCPayload {
    public static let requiredKeys: Set<String> = ["grantID", "jobID"]
    public let grantID, jobID: UUID
    public init(grantID: UUID, jobID: UUID) { self.grantID = grantID; self.jobID = jobID }
    public func validate() throws { try CompanionIPCPayloadValidation.id(grantID); try CompanionIPCPayloadValidation.id(jobID) }
}

public struct CompanionIPCState: CompanionIPCPayload, Equatable {
    public static let requiredKeys: Set<String> = ["phase", "sessionID"]
    public let phase: String
    public let sessionID: String?
    public init(phase: String, sessionID: String? = nil) { self.phase = phase; self.sessionID = sessionID }
    public func validate() throws {
        guard ["connecting", "connected", "disconnected", "failed"].contains(phase) else { throw CompanionIPCError.invalidPayload }
        if phase == "connected" {
            guard let sessionID, sessionID.count == 36, let id = UUID(uuidString: sessionID) else { throw CompanionIPCError.invalidPayload }
            try CompanionIPCPayloadValidation.id(id)
        } else if sessionID != nil { throw CompanionIPCError.invalidPayload }
    }
    private enum CodingKeys: String, CodingKey { case phase, sessionID }
    public func encode(to encoder: Encoder) throws {
        var fields = encoder.container(keyedBy: CodingKeys.self)
        try fields.encode(phase, forKey: .phase); try fields.encode(sessionID, forKey: .sessionID)
    }
}

enum CompanionIPCPayloadValidation {
    static func id(_ value: UUID) throws {
        guard value.uuidString != "00000000-0000-0000-0000-000000000000" else { throw CompanionIPCError.invalidPayload }
    }
}
