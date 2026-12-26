import CryptoKit
import Foundation
import JTSCompanionIPC
import JTSRelayEnrollment

/// Owns local trust, not remote pairing or authorization. Every operation reloads durable state.
public actor CompanionDeviceRegistry {
    private let persistence: any CompanionDevicePersistence
    private var identity: StoredDeviceIdentity?
    private var observedDocument = false
    private var observedDevices: [UUID: StoredDevice] = [:]
    private var busy = false

    public init(persistence: any CompanionDevicePersistence) { self.persistence = persistence }

    public nonisolated static func peerDeviceID(forSPKI spki: Data) throws -> String {
        try CompanionDeviceCodec.peerDeviceID(spki)
    }

    public func snapshot() async throws -> CompanionDeviceSnapshot? {
        try begin(); defer { busy = false }
        return try await load()?.document.snapshot
    }

    public func initialize() async throws -> CompanionDeviceSnapshot {
        try begin(); defer { busy = false }
        guard try await load() == nil else { throw CompanionDeviceError.alreadyInitialized }
        let key = P256.Signing.PrivateKey()
        let value = StoredDeviceIdentity(identityID: UUID(), deviceID: try Self.peerDeviceID(forSPKI: key.publicKey.derRepresentation),
            publicSPKI: key.publicKey.derRepresentation, privateKey: key.rawRepresentation, createdAt: CompanionDeviceCodec.now())
        let document = DeviceDocument(schemaVersion: 1, identity: value, devices: [])
        let raw = try CompanionDeviceCodec.encode(document)
        do { try await persistence.create(raw) } catch { throw storageError(error) }
        identity = value
        observedDocument = true
        return document.snapshot
    }

    public func addDevice(name: String, relayURL: String, peerSPKI: Data, allowWindows10TLS12: Bool = false,
                          verifiedPeerDeviceID: String) async throws -> CompanionSavedDevice {
        try begin(); defer { busy = false }
        guard var stored = try await load() else { throw CompanionDeviceError.notInitialized }
        let peerID = try Self.peerDeviceID(forSPKI: peerSPKI)
        guard peerID == verifiedPeerDeviceID, peerID != stored.document.identity.deviceID else {
            throw CompanionDeviceError.invalidInput
        }
        guard !stored.document.devices.contains(where: { $0.peerDeviceID == peerID }) else {
            throw CompanionDeviceError.deviceAlreadyKnown
        }
        guard stored.document.devices.count < CompanionDeviceCodec.maximumRecords else { throw CompanionDeviceError.capacityReached }
        let device = StoredDevice(id: UUID(), name: try CompanionDeviceCodec.name(name),
            relayURL: try CompanionDeviceCodec.origin(relayURL), peerDeviceID: peerID, peerSPKI: peerSPKI,
            allowWindows10TLS12: allowWindows10TLS12, confirmedAt: CompanionDeviceCodec.now(), revokedAt: nil)
        stored.document.devices.append(device)
        try await replace(stored.document, expected: stored.raw)
        return device.snapshot
    }

    public func addDirectDevice(name: String, directHost: String, directPort: UInt16 = CompanionIPCOpen.defaultDirectPort,
                                peerSPKI: Data, allowWindows10TLS12: Bool = false,
                                verifiedPeerDeviceID: String) async throws -> CompanionSavedDevice {
        try begin(); defer { busy = false }
        guard var stored = try await load() else { throw CompanionDeviceError.notInitialized }
        let peerID = try Self.peerDeviceID(forSPKI: peerSPKI)
        guard peerID == verifiedPeerDeviceID, peerID != stored.document.identity.deviceID else {
            throw CompanionDeviceError.invalidInput
        }
        guard !stored.document.devices.contains(where: { $0.peerDeviceID == peerID }) else {
            throw CompanionDeviceError.deviceAlreadyKnown
        }
        guard stored.document.devices.count < CompanionDeviceCodec.maximumRecords else { throw CompanionDeviceError.capacityReached }
        let endpoint = try CompanionDeviceCodec.directEndpoint(host: directHost, port: directPort)
        let device = StoredDevice(id: UUID(), name: try CompanionDeviceCodec.name(name),
            relayURL: "", peerDeviceID: peerID, peerSPKI: peerSPKI,
            allowWindows10TLS12: allowWindows10TLS12, confirmedAt: CompanionDeviceCodec.now(), revokedAt: nil,
            directEndpoint: endpoint, transportPreference: .direct)
        stored.document.schemaVersion = 2
        stored.document.devices.append(device)
        try await replace(stored.document, expected: stored.raw)
        return device.snapshot
    }

    public func updateDirectEndpoint(deviceID: UUID, directHost: String, directPort: UInt16 = CompanionIPCOpen.defaultDirectPort,
                                     preference: CompanionTransportPreference? = nil) async throws -> CompanionDeviceSnapshot {
        try begin(); defer { busy = false }
        guard var stored = try await load() else { throw CompanionDeviceError.notInitialized }
        guard let index = stored.document.devices.firstIndex(where: { $0.id == deviceID }) else { throw CompanionDeviceError.deviceNotFound }
        let previous = stored.document.devices[index]
        guard previous.revokedAt == nil else { throw CompanionDeviceError.deviceRevoked }
        let endpoint = try CompanionDeviceCodec.directEndpoint(host: directHost, port: directPort)
        let resolvedPreference: CompanionTransportPreference
        if let preference {
            if preference == .relay || preference == .autoDirectFirst {
                guard !previous.relayURL.isEmpty else { throw CompanionDeviceError.invalidInput }
            }
            resolvedPreference = preference
        } else {
            resolvedPreference = previous.relayURL.isEmpty ? .direct : previous.transportPreference
        }
        stored.document.schemaVersion = 2
        stored.document.devices[index] = StoredDevice(id: previous.id, name: previous.name,
            relayURL: previous.relayURL, peerDeviceID: previous.peerDeviceID, peerSPKI: previous.peerSPKI,
            allowWindows10TLS12: previous.allowWindows10TLS12, confirmedAt: previous.confirmedAt,
            revokedAt: previous.revokedAt, directEndpoint: endpoint, transportPreference: resolvedPreference)
        try await replace(stored.document, expected: stored.raw)
        return stored.document.snapshot
    }

    public func clearDirectEndpoint(deviceID: UUID) async throws -> CompanionDeviceSnapshot {
        try begin(); defer { busy = false }
        guard var stored = try await load() else { throw CompanionDeviceError.notInitialized }
        guard let index = stored.document.devices.firstIndex(where: { $0.id == deviceID }) else { throw CompanionDeviceError.deviceNotFound }
        let previous = stored.document.devices[index]
        guard previous.revokedAt == nil else { throw CompanionDeviceError.deviceRevoked }
        guard !previous.relayURL.isEmpty else { throw CompanionDeviceError.invalidInput }
        stored.document.devices[index] = StoredDevice(id: previous.id, name: previous.name,
            relayURL: previous.relayURL, peerDeviceID: previous.peerDeviceID, peerSPKI: previous.peerSPKI,
            allowWindows10TLS12: previous.allowWindows10TLS12, confirmedAt: previous.confirmedAt,
            revokedAt: previous.revokedAt, directEndpoint: nil, transportPreference: .relay)
        if !stored.document.needsSchemaV2 { stored.document.schemaVersion = 1 }
        try await replace(stored.document, expected: stored.raw)
        return stored.document.snapshot
    }

    public func updateTransportPreference(deviceID: UUID, preference: CompanionTransportPreference) async throws -> CompanionDeviceSnapshot {
        try begin(); defer { busy = false }
        guard var stored = try await load() else { throw CompanionDeviceError.notInitialized }
        guard let index = stored.document.devices.firstIndex(where: { $0.id == deviceID }) else { throw CompanionDeviceError.deviceNotFound }
        let previous = stored.document.devices[index]
        guard previous.revokedAt == nil else { throw CompanionDeviceError.deviceRevoked }
        switch preference {
        case .direct: guard previous.directEndpoint != nil else { throw CompanionDeviceError.invalidInput }
        case .relay: guard !previous.relayURL.isEmpty else { throw CompanionDeviceError.invalidInput }
        case .autoDirectFirst: guard previous.directEndpoint != nil && !previous.relayURL.isEmpty else { throw CompanionDeviceError.invalidInput }
        }
        stored.document.schemaVersion = 2
        stored.document.devices[index] = StoredDevice(id: previous.id, name: previous.name,
            relayURL: previous.relayURL, peerDeviceID: previous.peerDeviceID, peerSPKI: previous.peerSPKI,
            allowWindows10TLS12: previous.allowWindows10TLS12, confirmedAt: previous.confirmedAt,
            revokedAt: previous.revokedAt, directEndpoint: previous.directEndpoint, transportPreference: preference)
        try await replace(stored.document, expected: stored.raw)
        return stored.document.snapshot
    }

    public func attachRelay(deviceID: UUID, relayURL: String) async throws -> CompanionDeviceSnapshot {
        try begin(); defer { busy = false }
        guard var stored = try await load() else { throw CompanionDeviceError.notInitialized }
        guard let index = stored.document.devices.firstIndex(where: { $0.id == deviceID }) else { throw CompanionDeviceError.deviceNotFound }
        let previous = stored.document.devices[index]
        guard previous.revokedAt == nil else { throw CompanionDeviceError.deviceRevoked }
        let origin = try CompanionDeviceCodec.origin(relayURL)
        stored.document.devices[index] = StoredDevice(id: previous.id, name: previous.name,
            relayURL: origin, peerDeviceID: previous.peerDeviceID, peerSPKI: previous.peerSPKI,
            allowWindows10TLS12: previous.allowWindows10TLS12, confirmedAt: previous.confirmedAt,
            revokedAt: previous.revokedAt, directEndpoint: previous.directEndpoint,
            transportPreference: previous.transportPreference)
        if stored.document.needsSchemaV2 { stored.document.schemaVersion = 2 }
        try await replace(stored.document, expected: stored.raw)
        return stored.document.snapshot
    }

    public func revokeDevice(id: UUID) async throws -> CompanionDeviceSnapshot {
        try begin(); defer { busy = false }
        guard var stored = try await load() else { throw CompanionDeviceError.notInitialized }
        guard let index = stored.document.devices.firstIndex(where: { $0.id == id }) else { throw CompanionDeviceError.deviceNotFound }
        if stored.document.devices[index].revokedAt == nil {
            stored.document.devices[index].revokedAt = max(CompanionDeviceCodec.now(), stored.document.devices[index].confirmedAt)
            try await replace(stored.document, expected: stored.raw)
        }
        return stored.document.snapshot
    }

    /// Commits one explicitly verified route change for an exact set of peers. Identity,
    /// grants and revocation are unchanged; stale verification never overwrites new state.
    public func updateRelay(devices expected: [CompanionSavedDevice], relayURL: String,
                            replacingOrigin: String? = nil) async throws -> CompanionDeviceSnapshot {
        try begin(); defer { busy = false }
        guard var stored = try await load() else { throw CompanionDeviceError.notInitialized }
        let origin = try CompanionDeviceCodec.origin(relayURL)
        guard !expected.isEmpty, Set(expected.map(\.id)).count == expected.count else {
            throw CompanionDeviceError.invalidInput
        }
        if let replacingOrigin {
            let currentIDs = Set(stored.document.devices.filter { $0.revokedAt == nil && $0.relayURL == replacingOrigin }.map(\.id))
            guard currentIDs == Set(expected.map(\.id)) else { throw CompanionDeviceError.storageConflict }
        }
        for device in expected {
            guard device.revokedAt == nil,
                  let index = stored.document.devices.firstIndex(where: { $0.id == device.id }),
                  stored.document.devices[index].snapshot == device else { throw CompanionDeviceError.storageConflict }
            let previous = stored.document.devices[index]
            stored.document.devices[index] = StoredDevice(id: previous.id, name: previous.name,
                relayURL: origin, peerDeviceID: previous.peerDeviceID, peerSPKI: previous.peerSPKI,
                allowWindows10TLS12: previous.allowWindows10TLS12, confirmedAt: previous.confirmedAt,
                revokedAt: previous.revokedAt, directEndpoint: previous.directEndpoint,
                transportPreference: previous.transportPreference)
        }
        try await replace(stored.document, expected: stored.raw)
        return stored.document.snapshot
    }

    public func openConfiguration(deviceID: UUID, overrideRoute: CompanionResolvedRoute? = nil) async throws -> CompanionIPCOpen {
        try begin(); defer { busy = false }
        guard let stored = try await load() else { throw CompanionDeviceError.notInitialized }
        guard let device = stored.document.devices.first(where: { $0.id == deviceID }) else { throw CompanionDeviceError.deviceNotFound }
        guard device.revokedAt == nil else { throw CompanionDeviceError.deviceRevoked }
        let chosenRoute = overrideRoute ?? device.snapshot.primaryRoute
        let targetURL: String
        switch chosenRoute {
        case .direct:
            guard let direct = device.directEndpoint else { throw CompanionDeviceError.invalidInput }
            targetURL = direct
        case .relay:
            guard !device.relayURL.isEmpty else { throw CompanionDeviceError.invalidInput }
            targetURL = device.relayURL
        }
        let configuration = CompanionIPCOpen(privateKey: stored.document.identity.privateKey, peerSPKI: device.peerSPKI,
            relayURL: targetURL, allowWindows10TLS12: device.allowWindows10TLS12)
        do { try configuration.validate() } catch { throw CompanionDeviceError.corruptState }
        return configuration
    }

    /// Builds a direct LAN enrollment request for the sandboxed XPC helper without exposing the private key to UI code.
    public func directEnrollRequest(invitation: DirectPairingInvitation, controllerName: String,
                                    pairingID: UUID, grantID: UUID, fileGrantID: UUID,
                                    rdpGrantID: UUID) async throws -> CompanionIPCDirectEnroll {
        try begin(); defer { busy = false }
        guard let stored = try await load() else { throw CompanionDeviceError.notInitialized }
        try invitation.validate()
        guard let invitationUUID = invitation.invitationUUID,
              invitation.companionDeviceId != stored.document.identity.deviceID else {
            throw CompanionDeviceError.invalidInput
        }
        let request = CompanionIPCDirectEnroll(
            privateKey: stored.document.identity.privateKey,
            controllerName: try CompanionDeviceCodec.name(controllerName),
            directURL: invitation.directURL,
            companionSPKI: invitation.companionSPKI,
            invitationID: invitationUUID,
            secret: invitation.secret,
            pairingID: pairingID,
            grantID: grantID,
            fileGrantID: fileGrantID,
            rdpGrantID: rdpGrantID,
            allowWindows10TLS12: invitation.allowWindows10TLS12
        )
        do { try request.validate() } catch { throw CompanionDeviceError.invalidInput }
        return request
    }

    /// Returns a signing client, never raw private material to the GUI or MCP response.
    public func enrollmentClient(relayOrigin: String) async throws -> EnrollmentClient {
        try begin(); defer { busy = false }
        guard let stored = try await load() else { throw CompanionDeviceError.notInitialized }
        return try EnrollmentClient(privateKey: stored.document.identity.privateKey, relayOrigin: relayOrigin)
    }

    private func begin() throws {
        guard !busy else { throw CompanionDeviceError.operationInProgress }
        busy = true
    }

    private func load() async throws -> (raw: String, document: DeviceDocument)? {
        let raw: String?
        do { raw = try await persistence.load() } catch { throw storageError(error) }
        guard let raw else {
            guard !observedDocument else { throw CompanionDeviceError.missingState }
            return nil
        }
        observedDocument = true
        let document = try CompanionDeviceCodec.decode(raw)
        if let identity, identity != document.identity { throw CompanionDeviceError.identityChanged }
        let devices = Dictionary(uniqueKeysWithValues: document.devices.map { ($0.id, $0) })
        for (id, previous) in observedDevices {
            guard var current = devices[id], previous.revokedAt == nil || previous.revokedAt == current.revokedAt else {
                throw CompanionDeviceError.corruptState
            }
            current.revokedAt = previous.revokedAt
            guard current == previous else { throw CompanionDeviceError.corruptState }
        }
        identity = document.identity
        observedDevices = devices
        return (raw, document)
    }

    private func replace(_ document: DeviceDocument, expected: String) async throws {
        let raw = try CompanionDeviceCodec.encode(document)
        do { try await persistence.replace(expected: expected, with: raw) } catch { throw storageError(error) }
        observedDevices = Dictionary(uniqueKeysWithValues: document.devices.map { ($0.id, $0) })
    }

    private func storageError(_ error: Error) -> CompanionDeviceError {
        if let error = error as? CompanionDevicePersistenceError, error == .conflict || error == .alreadyExists {
            return .storageConflict
        }
        return .storageUnavailable
    }
}
