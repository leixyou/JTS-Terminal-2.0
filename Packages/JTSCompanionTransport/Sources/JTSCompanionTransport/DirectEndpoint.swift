import Foundation
import JTSCompanionIPC

public enum DirectCompanionLimits {
    public static let defaultPort: UInt16 = CompanionIPCOpen.defaultDirectPort
    public static let laneALPN = "jts-direct-v1"
    public static let enrollALPN = "jts-direct-enroll-v1"
    public static let authorityOrigin = "direct://local"
    public static let preambleMagic = Data([0x4A, 0x54, 0x53, 0x44]) // "JTSD"
    public static let preambleVersion: UInt8 = 1
    public static let maximumPreambleBytes = 1024
    public static let maximumEnrollFrameBytes = 16 * 1024
    public static let connectTimeoutNanoseconds: UInt64 = 15_000_000_000
}

public struct DirectEndpoint: Equatable, Sendable {
    public let host: String
    public let port: UInt16
    public let canonicalURL: String

    public init(urlString: String) throws {
        do {
            let parsed = try CompanionIPCOpen.parseDirectEndpoint(urlString)
            host = parsed.host
            port = parsed.port
            canonicalURL = try CompanionIPCOpen.directURL(host: parsed.host, port: parsed.port)
        } catch {
            throw CompanionTransportError.invalidEndpoint
        }
    }

    public init(host: String, port: UInt16 = DirectCompanionLimits.defaultPort) throws {
        do {
            let url = try CompanionIPCOpen.directURL(host: host, port: port)
            try self.init(urlString: url)
        } catch {
            throw CompanionTransportError.invalidEndpoint
        }
    }
}

/// Unauthenticated TCP routing hint sent before upgrading to pinned TLS.
/// Never trusted on its own: inner TLS verifies the peer SPKI and exchanges the encrypted binding.
public enum DirectPreambleKind: UInt8, Sendable {
    case lane = 1
    case enroll = 2
}

public struct DirectLanePreamble: Codable, Equatable, Sendable {
    public let sessionId: String
    public let lane: RelayLane
    public let controllerDeviceId: String
    public let companionDeviceId: String

    public init(sessionID: String, lane: RelayLane, controllerDeviceID: String, companionDeviceID: String) throws {
        guard UUID(uuidString: sessionID) != nil,
              RelayIdentity.validateDeviceID(controllerDeviceID),
              RelayIdentity.validateDeviceID(companionDeviceID),
              controllerDeviceID != companionDeviceID else {
            throw CompanionTransportError.invalidBinding
        }
        sessionId = sessionID.lowercased()
        self.lane = lane
        controllerDeviceId = controllerDeviceID
        companionDeviceId = companionDeviceID
    }
}

public struct DirectEnrollPreamble: Codable, Equatable, Sendable {
    public let invitationId: String
    public let companionDeviceId: String

    public init(invitationID: String, companionDeviceID: String) throws {
        guard let uuid = UUID(uuidString: invitationID),
              uuid.uuidString != "00000000-0000-0000-0000-000000000000",
              RelayIdentity.validateDeviceID(companionDeviceID) else {
            throw CompanionTransportError.invalidBinding
        }
        invitationId = uuid.uuidString.lowercased()
        companionDeviceId = companionDeviceID
    }
}

public enum DirectPreamble: Equatable, Sendable {
    case lane(DirectLanePreamble)
    case enroll(DirectEnrollPreamble)

    public func encode() throws -> Data {
        let kind: DirectPreambleKind
        let body: Data
        switch self {
        case .lane(let value):
            kind = .lane
            body = try RelayJSON.encode(value)
        case .enroll(let value):
            kind = .enroll
            body = try RelayJSON.encode(value)
        }
        guard !body.isEmpty, body.count <= DirectCompanionLimits.maximumPreambleBytes else {
            throw CompanionTransportError.frameTooLarge
        }
        var header = Data()
        header.reserveCapacity(8 + body.count)
        header.append(DirectCompanionLimits.preambleMagic)
        header.append(DirectCompanionLimits.preambleVersion)
        header.append(kind.rawValue)
        var length = UInt16(body.count).bigEndian
        withUnsafeBytes(of: &length) { header.append(contentsOf: $0) }
        header.append(body)
        return header
    }

    public static func read(from carrier: any RelayByteCarrier) async throws -> DirectPreamble {
        let header = try await readExact(from: carrier, count: 8)
        guard header.prefix(4) == DirectCompanionLimits.preambleMagic else {
            throw CompanionTransportError.invalidBinding
        }
        guard header[4] == DirectCompanionLimits.preambleVersion else {
            throw CompanionTransportError.unsupportedVersion
        }
        guard let kind = DirectPreambleKind(rawValue: header[5]) else {
            throw CompanionTransportError.invalidBinding
        }
        let length = (Int(header[6]) << 8) | Int(header[7])
        guard length > 0, length <= DirectCompanionLimits.maximumPreambleBytes else {
            throw CompanionTransportError.frameTooLarge
        }
        let body = try await readExact(from: carrier, count: length)
        switch kind {
        case .lane:
            try StrictRelayJSON.validate(body, requiredKeys: ["sessionId", "lane", "controllerDeviceId", "companionDeviceId"])
            let decoded = try JSONDecoder().decode(DirectLanePreamble.self, from: body)
            _ = try DirectLanePreamble(sessionID: decoded.sessionId, lane: decoded.lane,
                                       controllerDeviceID: decoded.controllerDeviceId,
                                       companionDeviceID: decoded.companionDeviceId)
            return .lane(decoded)
        case .enroll:
            try StrictRelayJSON.validate(body, requiredKeys: ["invitationId", "companionDeviceId"])
            let decoded = try JSONDecoder().decode(DirectEnrollPreamble.self, from: body)
            _ = try DirectEnrollPreamble(invitationID: decoded.invitationId, companionDeviceID: decoded.companionDeviceId)
            return .enroll(decoded)
        }
    }

    static func readExact(from carrier: any RelayByteCarrier, count: Int) async throws -> Data {
        var collected = Data()
        collected.reserveCapacity(count)
        while collected.count < count {
            let chunk = try await carrier.read(maximumBytes: count - collected.count)
            guard !chunk.isEmpty else { throw CompanionTransportError.connectionClosed }
            collected.append(chunk)
        }
        return collected
    }
}
