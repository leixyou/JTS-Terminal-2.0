import CryptoKit
import Foundation
import JTSCompanionIPC

/// Direct LAN enrollment wire contract (no relay server).
/// Transport pins the Windows SPKI from the `jtswin://pair/...` invitation via TLS (`ALPN = jts-direct-enroll-v1`).
/// Inside TLS, Mac proves possession of both the 256-bit invitation secret (HMAC) and its own P-256 key (ECDSA),
/// and Windows returns a signed bound receipt only after explicit local approval.
public enum DirectEnrollmentWire {
    public struct Request: Codable, Equatable, Sendable {
        public let version: Int
        public let invitationId: String
        public let proofHmacBase64: String
        public let controllerName: String
        public let controllerDeviceId: String
        public let controllerSpkiBase64: String
        public let pairingId: String
        public let grantId: String
        public let fileGrantId: String
        public let rdpGrantId: String
        public let allowWindows10TLS12: Bool
        public let controllerSignatureBase64: String
    }

    public struct Response: Codable, Equatable, Sendable {
        public let version: Int
        public let status: String
        public let boundAtUnixSeconds: Int64?
        public let expiresAtUnixSeconds: Int64?
        public let companionSignatureBase64: String?

        public init(version: Int = 1, status: String, boundAtUnixSeconds: Int64? = nil,
                    expiresAtUnixSeconds: Int64? = nil, companionSignatureBase64: String? = nil) {
            self.version = version
            self.status = status
            self.boundAtUnixSeconds = boundAtUnixSeconds
            self.expiresAtUnixSeconds = expiresAtUnixSeconds
            self.companionSignatureBase64 = companionSignatureBase64
        }

        private enum CodingKeys: String, CodingKey {
            case version, status, boundAtUnixSeconds, expiresAtUnixSeconds, companionSignatureBase64
        }
        public func encode(to encoder: Encoder) throws {
            var fields = encoder.container(keyedBy: CodingKeys.self)
            try fields.encode(version, forKey: .version)
            try fields.encode(status, forKey: .status)
            try fields.encode(boundAtUnixSeconds, forKey: .boundAtUnixSeconds)
            try fields.encode(expiresAtUnixSeconds, forKey: .expiresAtUnixSeconds)
            try fields.encode(companionSignatureBase64, forKey: .companionSignatureBase64)
        }
    }

    public static func requestTranscript(invitationID: String, companionDeviceID: String,
                                         controllerDeviceID: String, controllerName: String,
                                         pairingID: String, grantID: String, fileGrantID: String,
                                         rdpGrantID: String, allowWindows10TLS12: Bool) -> Data {
        DirectDiscoveryWire.requestTranscript(
            invitationID: invitationID, companionDeviceID: companionDeviceID,
            controllerDeviceID: controllerDeviceID, controllerName: controllerName,
            pairingID: pairingID, grantID: grantID, fileGrantID: fileGrantID,
            rdpGrantID: rdpGrantID, allowWindows10TLS12: allowWindows10TLS12
        )
    }

    public static func discoverySecret(companionDeviceID: String, invitationID: UUID) throws -> Data {
        do {
            return try DirectDiscoveryWire.discoverySecret(companionDeviceID: companionDeviceID, invitationID: invitationID)
        } catch {
            throw CompanionTransportError.invalidBinding
        }
    }

    public static func sasCode(companionSpkiBase64: String,
                               controllerSpkiBase64: String,
                               requestTranscript: Data) -> String {
        DirectDiscoveryWire.sasCode(
            companionSpkiBase64: companionSpkiBase64,
            controllerSpkiBase64: controllerSpkiBase64,
            requestTranscript: requestTranscript
        )
    }

    public static func ackTranscript(invitationID: String, companionDeviceID: String,
                                     controllerDeviceID: String, pairingID: String, grantID: String,
                                     fileGrantID: String, rdpGrantID: String,
                                     boundAtUnixSeconds: Int64, expiresAtUnixSeconds: Int64) -> Data {
        Data([
            "jts-direct-enroll-ack-v1", "1", invitationID, companionDeviceID, controllerDeviceID,
            pairingID, grantID, fileGrantID, rdpGrantID,
            String(boundAtUnixSeconds), String(expiresAtUnixSeconds)
        ].joined(separator: "\n").utf8)
    }

    public static func hmacBase64(secret: Data, transcript: Data) -> String {
        let mac = HMAC<SHA256>.authenticationCode(for: transcript, using: SymmetricKey(data: secret))
        return Data(mac).base64EncodedString()
    }

    public static func frame(_ payload: Data) throws -> Data {
        guard !payload.isEmpty, payload.count <= DirectCompanionLimits.maximumEnrollFrameBytes else {
            throw CompanionTransportError.frameTooLarge
        }
        var length = UInt32(payload.count).bigEndian
        return withUnsafeBytes(of: &length) { Data($0) } + payload
    }
}

/// Runs one bounded direct LAN enrollment poll over pinned TLS inside the sandboxed transport helper.
public enum DirectEnrollmentClient {
    public static func poll(_ input: CompanionIPCDirectEnroll, now: Date = Date()) async throws -> CompanionIPCDirectEnrollReply {
        try input.validate()
        let key = try P256.Signing.PrivateKey(rawRepresentation: input.privateKey)
        let identity = RelayIdentity(privateKey: key)
        let companionKey = try P256.Signing.PublicKey(derRepresentation: input.companionSPKI)
        guard companionKey.derRepresentation == input.companionSPKI else {
            throw CompanionTransportError.invalidIdentity
        }
        let companionDeviceID = RelayIdentity.deviceID(publicKeySPKI: input.companionSPKI)
        guard companionDeviceID != identity.deviceID else { throw CompanionTransportError.invalidIdentity }
        let endpoint = try DirectEndpoint(urlString: input.directURL)

        let invitationID = input.invitationID.uuidString.lowercased()
        let pairingID = input.pairingID.uuidString.lowercased()
        let grantID = input.grantID.uuidString.lowercased()
        let fileGrantID = input.fileGrantID.uuidString.lowercased()
        let rdpGrantID = input.rdpGrantID.uuidString.lowercased()
        let controllerName = input.controllerName.trimmingCharacters(in: .whitespacesAndNewlines)

        let transcript = DirectEnrollmentWire.requestTranscript(
            invitationID: invitationID, companionDeviceID: companionDeviceID,
            controllerDeviceID: identity.deviceID, controllerName: controllerName,
            pairingID: pairingID, grantID: grantID, fileGrantID: fileGrantID,
            rdpGrantID: rdpGrantID, allowWindows10TLS12: input.allowWindows10TLS12
        )
        let proofHmac = DirectEnrollmentWire.hmacBase64(secret: input.secret, transcript: transcript)
        let signature = try identity.signRaw(transcript).base64EncodedString()
        let wireRequest = DirectEnrollmentWire.Request(
            version: 1, invitationId: invitationID, proofHmacBase64: proofHmac,
            controllerName: controllerName, controllerDeviceId: identity.deviceID,
            controllerSpkiBase64: identity.publicKeySPKI.base64EncodedString(),
            pairingId: pairingID, grantId: grantID, fileGrantId: fileGrantID,
            rdpGrantId: rdpGrantID, allowWindows10TLS12: input.allowWindows10TLS12,
            controllerSignatureBase64: signature
        )

        let carrier = try await DirectTCPByteCarrier.connect(endpoint: endpoint)
        defer { Task { await carrier.close() } }
        let preamble = try DirectPreamble.enroll(DirectEnrollPreamble(
            invitationID: invitationID, companionDeviceID: companionDeviceID
        ))
        try await carrier.write(try preamble.encode())

        let tls = try DirectEnrollmentTLS(carrier: carrier, identity: identity,
                                          peerSPKI: input.companionSPKI,
                                          allowTLS12: input.allowWindows10TLS12, server: false)
        try await tls.establish()
        let requestBytes = try DirectEnrollmentWire.frame(try RelayJSON.encode(wireRequest))
        try await tls.send(requestBytes)
        let responseBytes = try await tls.readFrame()

        try StrictRelayJSON.validate(responseBytes,
                                     requiredKeys: ["version", "status", "boundAtUnixSeconds", "expiresAtUnixSeconds", "companionSignatureBase64"])
        let response = try JSONDecoder().decode(DirectEnrollmentWire.Response.self, from: responseBytes)
        guard response.version == 1 else { throw CompanionTransportError.unsupportedVersion }

        switch response.status {
        case "pending", "rejected", "expired":
            guard response.boundAtUnixSeconds == nil, response.expiresAtUnixSeconds == nil,
                  response.companionSignatureBase64 == nil else {
                throw CompanionTransportError.invalidResponse
            }
            return CompanionIPCDirectEnrollReply(status: response.status)
        case "bound":
            guard let boundAt = response.boundAtUnixSeconds,
                  let expiresAt = response.expiresAtUnixSeconds,
                  let sigBase64 = response.companionSignatureBase64,
                  let sigData = Data(base64Encoded: sigBase64),
                  sigData.base64EncodedString() == sigBase64,
                  let ecdsaSig = try? P256.Signing.ECDSASignature(rawRepresentation: sigData) else {
                throw CompanionTransportError.invalidResponse
            }
            let current = Int64(now.timeIntervalSince1970)
            guard boundAt <= current + 300, expiresAt > boundAt, expiresAt > current else {
                throw CompanionTransportError.invalidResponse
            }
            let ack = DirectEnrollmentWire.ackTranscript(
                invitationID: invitationID, companionDeviceID: companionDeviceID,
                controllerDeviceID: identity.deviceID, pairingID: pairingID,
                grantID: grantID, fileGrantID: fileGrantID, rdpGrantID: rdpGrantID,
                boundAtUnixSeconds: boundAt, expiresAtUnixSeconds: expiresAt
            )
            guard companionKey.isValidSignature(ecdsaSig, for: ack) else {
                throw CompanionTransportError.tlsPeerRejected
            }
            let reply = CompanionIPCDirectEnrollReply(status: "bound", boundAtUnixSeconds: boundAt, expiresAtUnixSeconds: expiresAt)
            try reply.validate()
            return reply
        default:
            throw CompanionTransportError.invalidResponse
        }
    }
}

/// Framed TLS helper for direct LAN enrollment (`ALPN = jts-direct-enroll-v1`).
/// Public for in-process loopback server testing.
public actor DirectEnrollmentTLS {
    private let carrier: any RelayByteCarrier
    private let engine: PinnedTLSEngine
    private var open = false

    public init(carrier: any RelayByteCarrier, identity: RelayIdentity,
                peerSPKI: Data?, allowTLS12: Bool, server: Bool) throws {
        self.carrier = carrier
        self.engine = try PinnedTLSEngine(identity: identity, peerSPKI: peerSPKI,
                                          allowTLS12: allowTLS12, server: server,
                                          alpn: DirectCompanionLimits.enrollALPN,
                                          requirePeerCert: !server)
    }

    public func establish() async throws {
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask { try await self.handshakeLoop() }
            group.addTask {
                try await Task.sleep(nanoseconds: 15_000_000_000)
                await self.carrier.close()
                throw CompanionTransportError.tlsHandshakeFailed
            }
            defer { group.cancelAll() }
            _ = try await group.next()
        }
        guard engine.authenticated else { throw CompanionTransportError.tlsPeerRejected }
        open = true
    }

    private func handshakeLoop() async throws {
        while true {
            try Task.checkCancellation()
            let finished = try engine.handshake()
            try await flush()
            if finished { break }
            try await feed()
        }
    }

    public func send(_ data: Data) async throws {
        guard open else { throw CompanionTransportError.authenticationRequired }
        var remaining = data
        while !remaining.isEmpty {
            try Task.checkCancellation()
            let written = try engine.write(remaining)
            try await flush()
            guard written > 0 else { throw CompanionTransportError.tlsHandshakeFailed }
            remaining.removeFirst(written)
        }
    }

    public func readFrame() async throws -> Data {
        guard open else { throw CompanionTransportError.authenticationRequired }
        let header = try await readExact(4)
        let length = header.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        guard length > 0, length <= DirectCompanionLimits.maximumEnrollFrameBytes else {
            throw CompanionTransportError.frameTooLarge
        }
        return try await readExact(Int(length))
    }

    private func readExact(_ count: Int) async throws -> Data {
        var collected = Data()
        collected.reserveCapacity(count)
        while collected.count < count {
            try Task.checkCancellation()
            if let bytes = try engine.read(maximumBytes: count - collected.count), !bytes.isEmpty {
                try await flush()
                collected.append(bytes)
            } else {
                try await flush()
                try await feed()
            }
        }
        return collected
    }

    private func feed() async throws {
        let ciphertext = try await carrier.read(maximumBytes: RelayLimits.webSocketMessageBytes)
        try engine.feed(ciphertext)
    }

    private func flush() async throws {
        while let ciphertext = try engine.drain() {
            try await carrier.write(ciphertext)
        }
    }
}
