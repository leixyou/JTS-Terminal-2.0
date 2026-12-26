import Foundation

/// Establishes direct LAN channels over DirectTCPByteCarrier using the same pinned mutual TLS
/// and inner lane binding/authorization protocol as the relay route, with domain-separated ALPN (`jts-direct-v1`).
public struct DirectCompanionConnector: Sendable {
    public let endpoint: DirectEndpoint
    private let secureFactory: PinnedTLSChannelFactory

    public init(endpoint: DirectEndpoint) {
        self.endpoint = endpoint
        self.secureFactory = PinnedTLSChannelFactory(alpn: DirectCompanionLimits.laneALPN)
    }

    public func connect(identity: RelayIdentity, peer: PairedCompanionDevice,
                        lane: RelayLane) async throws -> (sessionID: String, channel: any CompanionSecureChannel) {
        guard peer.deviceID != identity.deviceID else { throw CompanionTransportError.invalidIdentity }
        guard peer.allowedLanes.contains(lane) else { throw CompanionTransportError.unsupportedLane }
        let sessionID = UUID().uuidString.lowercased()
        let carrier = try await DirectTCPByteCarrier.connect(endpoint: endpoint)
        do {
            let preamble = try DirectPreamble.lane(DirectLanePreamble(
                sessionID: sessionID, lane: lane,
                controllerDeviceID: identity.deviceID, companionDeviceID: peer.deviceID
            ))
            try await carrier.write(try preamble.encode())
            let binding = try CompanionLaneBinding(
                sessionID: sessionID, lane: lane,
                controllerDeviceID: identity.deviceID, companionDeviceID: peer.deviceID
            )
            let channel = try await secureFactory.authenticate(carrier: carrier, identity: identity, peer: peer, binding: binding)
            guard channel.binding == binding else {
                await channel.close()
                throw CompanionTransportError.invalidBinding
            }
            return (sessionID, channel)
        } catch {
            await carrier.close()
            throw error
        }
    }

    public func connectControl(identity: RelayIdentity, peer: PairedCompanionDevice,
                               onFailure: @escaping @Sendable () async -> Void) async throws -> (sessionID: String, channel: any CompanionSecureChannel, client: CompanionControlClient) {
        let (sessionID, channel) = try await connect(identity: identity, peer: peer, lane: .control)
        do {
            let client = try CompanionControlClient(channel: channel, onFailure: onFailure)
            return (sessionID, channel, client)
        } catch {
            await channel.close()
            throw error
        }
    }

    public func connectAndAuthorizeLane(identity: RelayIdentity, peer: PairedCompanionDevice,
                                        lane: RelayLane, grantID: UUID) async throws -> (sessionID: String, channel: any CompanionSecureChannel) {
        guard lane != .control else { throw CompanionTransportError.unsupportedLane }
        let (sessionID, channel) = try await connect(identity: identity, peer: peer, lane: lane)
        do {
            try await CompanionLaneAuthorization.authorize(channel: channel, grantID: grantID)
            return (sessionID, channel)
        } catch {
            await channel.close()
            throw error
        }
    }

    public func accept(carrier: any RelayByteCarrier, identity: RelayIdentity,
                       peer: PairedCompanionDevice, preamble: DirectLanePreamble) async throws -> any CompanionSecureChannel {
        guard preamble.companionDeviceId == identity.deviceID,
              preamble.controllerDeviceId == peer.deviceID,
              peer.allowedLanes.contains(preamble.lane) else {
            await carrier.close()
            throw CompanionTransportError.unauthorizedDevice
        }
        let binding = try CompanionLaneBinding(
            sessionID: preamble.sessionId, lane: preamble.lane,
            controllerDeviceID: peer.deviceID, companionDeviceID: identity.deviceID
        )
        return try await secureFactory.accept(carrier: carrier, identity: identity, peer: peer, binding: binding)
    }
}
