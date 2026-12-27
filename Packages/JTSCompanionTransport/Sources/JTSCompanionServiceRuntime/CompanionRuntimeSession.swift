import CryptoKit
import Foundation
import JTSCompanionIPC
import JTSCompanionTransport

/// One explicitly paired control route. No desktop state, arbitrary byte forwarding or permission creation.
protocol CompanionRuntimeSession: Sendable {
    var usesSerializedKeepalive: Bool { get }
    func connect() async throws -> String
    func heartbeat() async throws
    func execute(_ request: CompanionIPCRequest) async throws -> Data
    func close() async
}

extension CompanionRuntimeSession {
    var usesSerializedKeepalive: Bool { false }
}

enum CompanionRuntimeSessionFactory {
    static func make(_ input: CompanionIPCOpen) throws -> any CompanionRuntimeSession {
        try input.validate()
        if input.isDirect {
            return try DirectCompanionRuntimeSession(input)
        }
        return try PinnedCompanionRuntimeSession(input)
    }
}

actor DirectCompanionRuntimeSession: CompanionRuntimeSession {
    nonisolated var usesSerializedKeepalive: Bool { true }
    private let identity: RelayIdentity
    private let peer: PairedCompanionDevice
    private let connector: DirectCompanionConnector
    private var channel: (any CompanionSecureChannel)?
    private var control: CompanionControlClient?
    private var lastKeepaliveGrantID: UUID?
    private var lastActivity = ContinuousClock.now
    private let idleKeepaliveInterval: Duration = .seconds(45)

    init(_ input: CompanionIPCOpen) throws {
        try input.validate()
        identity = RelayIdentity(privateKey: try P256.Signing.PrivateKey(rawRepresentation: input.privateKey))
        peer = try PairedCompanionDevice(publicKeySPKI: input.peerSPKI, allowedLanes: [.control],
                                        allowWindows10TLS12: input.allowWindows10TLS12)
        guard peer.deviceID != identity.deviceID else { throw CompanionTransportError.invalidIdentity }
        let endpoint = try DirectEndpoint(urlString: input.relayURL)
        connector = DirectCompanionConnector(endpoint: endpoint)
    }

    func connect() async throws -> String {
        let (sessionID, secure, client) = try await connector.connectControl(identity: identity, peer: peer) { [weak self] in
            await self?.close()
        }
        channel = secure
        control = client
        lastActivity = .now
        return sessionID
    }

    func heartbeat() async throws {
        // Windows ControlDispatcher closes idle control streams after 90s without a frame.
        // Send a lightweight status probe after 45s of inactivity once a grant has been verified.
        guard channel != nil, let client = control else { throw CompanionTransportError.connectionClosed }
        guard let grantID = lastKeepaliveGrantID else { return }
        guard lastActivity.duration(to: .now) >= idleKeepaliveInterval else { return }
        do {
            _ = try await client.status(grantID: grantID)
            lastActivity = .now
        } catch CompanionControlError.remote {
            // A remote grant denial proves the TCP/mTLS transport is alive; stop probing this grant.
            lastKeepaliveGrantID = nil
            lastActivity = .now
        }
    }

    func execute(_ request: CompanionIPCRequest) async throws -> Data {
        guard let client = control else { throw CompanionTransportError.authenticationRequired }
        let reply: Data
        switch request.operation {
        case .authorizeDesktop:
            let input = try CompanionIPCCodec.decodePayload(request.payload, as: CompanionIPCDesktopAuthorization.self)
            reply = try CompanionIPCCodec.encodePayload(await client.authorizeDesktop(
                input, identity: identity, authorityOrigin: DirectCompanionLimits.authorityOrigin, peerSPKI: peer.publicKeySPKI))
        case .status:
            let input = try CompanionIPCCodec.decodePayload(request.payload, as: CompanionIPCGrant.self)
            reply = try CompanionIPCCodec.encodePayload(await client.status(grantID: input.grantID))
            lastKeepaliveGrantID = input.grantID
        case .updateCheck:
            let input = try CompanionIPCCodec.decodePayload(request.payload, as: CompanionIPCGrant.self)
            reply = try CompanionIPCCodec.encodePayload(await client.checkUpdate(grantID: input.grantID))
            lastKeepaliveGrantID = input.grantID
        case .updateApply:
            let input = try CompanionIPCCodec.decodePayload(request.payload, as: CompanionIPCGrant.self)
            reply = try CompanionIPCCodec.encodePayload(await client.applyUpdate(grantID: input.grantID))
            lastKeepaliveGrantID = input.grantID
        case .submit:
            let input = try CompanionIPCCodec.decodePayload(request.payload, as: CompanionIPCSubmit.self)
            reply = try CompanionIPCCodec.encodePayload(await client.submit(jobID: input.jobID, grantID: input.grantID,
                kind: input.kind, deadline: Date(timeIntervalSince1970: Double(input.deadlineUnixMilliseconds) / 1000),
                payload: input.payload, allowDisconnected: input.allowDisconnected))
            lastKeepaliveGrantID = input.grantID
        case .job, .cancel:
            let input = try CompanionIPCCodec.decodePayload(request.payload, as: CompanionIPCJob.self)
            let receipt = request.operation == .job
                ? try await client.job(jobID: input.jobID, grantID: input.grantID)
                : try await client.cancel(jobID: input.jobID, grantID: input.grantID)
            reply = try CompanionIPCCodec.encodePayload(receipt)
            lastKeepaliveGrantID = input.grantID
        case .output:
            let input = try CompanionIPCCodec.decodePayload(request.payload, as: CompanionIPCOutput.self)
            reply = try CompanionIPCCodec.encodePayload(await client.output(jobID: input.jobID, grantID: input.grantID,
                offset: input.offset, maximumBytes: input.maximumBytes))
            lastKeepaliveGrantID = input.grantID
        default: throw CompanionControlError.invalidRequest
        }
        lastActivity = .now
        return reply
    }

    func close() async {
        control = nil
        lastKeepaliveGrantID = nil
        let previous = channel
        channel = nil
        await previous?.close()
    }
}

struct PinnedCompanionRuntimeSession: CompanionRuntimeSession {
    let identity: RelayIdentity
    let relay: RelayHTTPClient
    let coordinator: CompanionDeviceCoordinator
    let peer: PairedCompanionDevice

    init(_ input: CompanionIPCOpen) throws {
        try input.validate()
        identity = RelayIdentity(privateKey: try P256.Signing.PrivateKey(rawRepresentation: input.privateKey))
        peer = try PairedCompanionDevice(publicKeySPKI: input.peerSPKI, allowedLanes: [.control],
                                        allowWindows10TLS12: input.allowWindows10TLS12)
        guard peer.deviceID != identity.deviceID, let url = URL(string: input.relayURL) else {
            throw CompanionTransportError.invalidIdentity
        }
        relay = RelayHTTPClient(endpoint: try RelayEndpoint(url), identity: identity)
        coordinator = CompanionDeviceCoordinator(identity: identity, relay: relay, secureFactory: PinnedTLSChannelFactory())
    }

    func connect() async throws -> String {
        try await relay.presence()
        try Task.checkCancellation()
        await coordinator.registerExplicitPairing(peer)
        try await coordinator.connect(deviceID: peer.deviceID, lane: .control)
        guard let state = await coordinator.state(deviceID: peer.deviceID),
              case .connected(let sessionID) = state.lanes[.control] else {
            throw CompanionTransportError.authenticationRequired
        }
        return sessionID
    }

    func heartbeat() async throws { try await relay.presence() }

    func execute(_ request: CompanionIPCRequest) async throws -> Data {
        let client = try await coordinator.controlClient(deviceID: peer.deviceID)
        switch request.operation {
        case .authorizeDesktop:
            let input = try CompanionIPCCodec.decodePayload(request.payload, as: CompanionIPCDesktopAuthorization.self)
            return try CompanionIPCCodec.encodePayload(await client.authorizeDesktop(input, identity: identity,
                endpoint: relay.endpoint, peerSPKI: peer.publicKeySPKI))
        case .status:
            let input = try CompanionIPCCodec.decodePayload(request.payload, as: CompanionIPCGrant.self)
            return try CompanionIPCCodec.encodePayload(await client.status(grantID: input.grantID))
        case .updateCheck:
            let input = try CompanionIPCCodec.decodePayload(request.payload, as: CompanionIPCGrant.self)
            return try CompanionIPCCodec.encodePayload(await client.checkUpdate(grantID: input.grantID))
        case .updateApply:
            let input = try CompanionIPCCodec.decodePayload(request.payload, as: CompanionIPCGrant.self)
            return try CompanionIPCCodec.encodePayload(await client.applyUpdate(grantID: input.grantID))
        case .submit:
            let input = try CompanionIPCCodec.decodePayload(request.payload, as: CompanionIPCSubmit.self)
            return try CompanionIPCCodec.encodePayload(await client.submit(jobID: input.jobID, grantID: input.grantID,
                kind: input.kind, deadline: Date(timeIntervalSince1970: Double(input.deadlineUnixMilliseconds) / 1000),
                payload: input.payload, allowDisconnected: input.allowDisconnected))
        case .job, .cancel:
            let input = try CompanionIPCCodec.decodePayload(request.payload, as: CompanionIPCJob.self)
            let receipt = request.operation == .job
                ? try await client.job(jobID: input.jobID, grantID: input.grantID)
                : try await client.cancel(jobID: input.jobID, grantID: input.grantID)
            return try CompanionIPCCodec.encodePayload(receipt)
        case .output:
            let input = try CompanionIPCCodec.decodePayload(request.payload, as: CompanionIPCOutput.self)
            return try CompanionIPCCodec.encodePayload(await client.output(jobID: input.jobID, grantID: input.grantID,
                offset: input.offset, maximumBytes: input.maximumBytes))
        default: throw CompanionControlError.invalidRequest
        }
    }

    func close() async { await coordinator.revoke(deviceID: peer.deviceID) }
}
