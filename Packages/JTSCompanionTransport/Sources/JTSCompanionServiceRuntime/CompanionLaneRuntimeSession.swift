import CryptoKit
import Foundation
import JTSCompanionIPC
import JTSCompanionTransport

protocol CompanionLaneRuntimeSession: Sendable {
    func connect() async throws -> CompanionIPCLaneState
    func heartbeat() async throws
    func read(maximumBytes: Int) async throws -> Data
    func write(_ data: Data) async throws
    func close() async
}

enum CompanionLaneRuntimeSessionFactory {
    static func make(_ input: CompanionIPCLaneOpen) throws -> any CompanionLaneRuntimeSession {
        try input.validate()
        if input.configuration.isDirect {
            return try DirectCompanionLaneRuntimeSession(input)
        }
        return try PinnedCompanionLaneRuntimeSession(input)
    }
}

actor DirectCompanionLaneRuntimeSession: CompanionLaneRuntimeSession {
    private let identity: RelayIdentity
    private let peer: PairedCompanionDevice
    private let lane: RelayLane
    private let input: CompanionIPCLaneOpen
    private let connector: DirectCompanionConnector
    private var channel: (any CompanionSecureChannel)?

    init(_ input: CompanionIPCLaneOpen) throws {
        try input.validate()
        identity = RelayIdentity(privateKey: try P256.Signing.PrivateKey(rawRepresentation: input.privateKey))
        guard let selected = RelayLane(rawValue: input.lane.rawValue), selected != .control else {
            throw CompanionTransportError.unsupportedLane
        }
        lane = selected
        peer = try PairedCompanionDevice(publicKeySPKI: input.peerSPKI, allowedLanes: [lane],
                                        allowWindows10TLS12: input.allowWindows10TLS12)
        guard peer.deviceID != identity.deviceID else { throw CompanionTransportError.invalidIdentity }
        let endpoint = try DirectEndpoint(urlString: input.relayURL)
        connector = DirectCompanionConnector(endpoint: endpoint)
        self.input = input
    }

    func connect() async throws -> CompanionIPCLaneState {
        let (sessionID, secure) = try await connector.connectAndAuthorizeLane(
            identity: identity, peer: peer, lane: lane, grantID: input.grantID
        )
        guard let uuid = UUID(uuidString: sessionID) else {
            await secure.close()
            throw CompanionTransportError.authenticationRequired
        }
        channel = secure
        return CompanionIPCLaneState(lane: input.lane, sessionID: uuid)
    }

    func heartbeat() async throws {
        guard channel != nil else { throw CompanionTransportError.connectionClosed }
    }

    func read(maximumBytes: Int) async throws -> Data {
        guard let channel else { throw CompanionTransportError.authenticationRequired }
        return try await channel.receive(maximumBytes: maximumBytes)
    }

    func write(_ data: Data) async throws {
        guard let channel else { throw CompanionTransportError.authenticationRequired }
        try await channel.send(data)
    }

    func close() async {
        let previous = channel
        channel = nil
        await previous?.close()
    }
}

struct PinnedCompanionLaneRuntimeSession: CompanionLaneRuntimeSession {
    let relay: RelayHTTPClient
    let coordinator: CompanionDeviceCoordinator
    let peer: PairedCompanionDevice
    let lane: RelayLane
    let input: CompanionIPCLaneOpen

    init(_ input: CompanionIPCLaneOpen) throws {
        try input.validate()
        let identity = RelayIdentity(privateKey: try P256.Signing.PrivateKey(rawRepresentation: input.privateKey))
        guard let selected = RelayLane(rawValue: input.lane.rawValue), selected != .control else {
            throw CompanionTransportError.unsupportedLane
        }
        lane = selected
        peer = try PairedCompanionDevice(publicKeySPKI: input.peerSPKI, allowedLanes: [lane],
                                        allowWindows10TLS12: input.allowWindows10TLS12)
        guard peer.deviceID != identity.deviceID, let url = URL(string: input.relayURL) else {
            throw CompanionTransportError.invalidIdentity
        }
        relay = RelayHTTPClient(endpoint: try RelayEndpoint(url), identity: identity)
        coordinator = CompanionDeviceCoordinator(identity: identity, relay: relay, secureFactory: PinnedTLSChannelFactory())
        self.input = input
    }

    func connect() async throws -> CompanionIPCLaneState {
        try await relay.presence()
        try Task.checkCancellation()
        await coordinator.registerExplicitPairing(peer)
        try await coordinator.connect(deviceID: peer.deviceID, lane: lane)
        try await coordinator.authorizeLane(deviceID: peer.deviceID, lane: lane, grantID: input.grantID)
        guard let state = await coordinator.state(deviceID: peer.deviceID),
              case .connected(let sessionID) = state.lanes[lane], let id = UUID(uuidString: sessionID) else {
            throw CompanionTransportError.authenticationRequired
        }
        return CompanionIPCLaneState(lane: input.lane, sessionID: id)
    }

    func heartbeat() async throws { try await relay.presence() }
    func read(maximumBytes: Int) async throws -> Data {
        try await coordinator.receive(deviceID: peer.deviceID, lane: lane, maximumBytes: maximumBytes)
    }
    func write(_ data: Data) async throws { try await coordinator.send(deviceID: peer.deviceID, lane: lane, plaintext: data) }
    func close() async { await coordinator.revoke(deviceID: peer.deviceID) }
}
