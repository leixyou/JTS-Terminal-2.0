import Foundation

// These types never leave this module. Persistence receives the encoded document only.
struct DeviceDocument: CustomStringConvertible, CustomDebugStringConvertible {
    var schemaVersion: Int
    let identity: StoredDeviceIdentity
    var devices: [StoredDevice]

    var description: String { "DeviceDocument (private contents redacted)" }
    var debugDescription: String { description }

    var snapshot: CompanionDeviceSnapshot {
        CompanionDeviceSnapshot(identityID: identity.identityID, deviceID: identity.deviceID,
            publicSPKI: identity.publicSPKI, createdAt: deviceDate(identity.createdAt), devices: devices.map(\.snapshot))
    }

    var needsSchemaV2: Bool {
        devices.contains { $0.directEndpoint != nil || $0.relayURL.isEmpty || $0.transportPreference != .relay }
    }
}

struct StoredDeviceIdentity: Codable, Equatable, CustomStringConvertible, CustomDebugStringConvertible {
    let identityID: UUID
    let deviceID: String
    let publicSPKI, privateKey: Data
    let createdAt: Int64
    var description: String { "StoredDeviceIdentity (private contents redacted)" }
    var debugDescription: String { description }
}

struct StoredDevice: Equatable {
    let id: UUID
    let name, relayURL, peerDeviceID: String
    let directEndpoint: String?
    let transportPreference: CompanionTransportPreference
    let peerSPKI: Data
    let allowWindows10TLS12: Bool
    let confirmedAt: Int64
    var revokedAt: Int64?

    init(id: UUID, name: String, relayURL: String, peerDeviceID: String,
         peerSPKI: Data, allowWindows10TLS12: Bool, confirmedAt: Int64, revokedAt: Int64?,
         directEndpoint: String? = nil, transportPreference: CompanionTransportPreference = .relay) {
        self.id = id
        self.name = name
        self.relayURL = relayURL
        self.peerDeviceID = peerDeviceID
        self.directEndpoint = directEndpoint
        self.transportPreference = transportPreference
        self.peerSPKI = peerSPKI
        self.allowWindows10TLS12 = allowWindows10TLS12
        self.confirmedAt = confirmedAt
        self.revokedAt = revokedAt
    }

    var snapshot: CompanionSavedDevice {
        CompanionSavedDevice(id: id, name: name, relayURL: relayURL, peerDeviceID: peerDeviceID,
            peerSPKI: peerSPKI, allowWindows10TLS12: allowWindows10TLS12,
            confirmedAt: deviceDate(confirmedAt), revokedAt: revokedAt.map(deviceDate),
            directEndpoint: directEndpoint, transportPreference: transportPreference)
    }
}

struct DeviceDocumentV1: Codable {
    let schemaVersion: Int
    let identity: StoredDeviceIdentity
    let devices: [StoredDeviceV1]
}

struct StoredDeviceV1: Codable {
    let id: UUID
    let name, relayURL, peerDeviceID: String
    let peerSPKI: Data
    let allowWindows10TLS12: Bool
    let confirmedAt: Int64
    let revokedAt: Int64?

    private enum CodingKeys: String, CodingKey {
        case id, name, relayURL, peerDeviceID, peerSPKI, allowWindows10TLS12, confirmedAt, revokedAt
    }
    func encode(to encoder: Encoder) throws {
        var fields = encoder.container(keyedBy: CodingKeys.self)
        try fields.encode(id, forKey: .id); try fields.encode(name, forKey: .name)
        try fields.encode(relayURL, forKey: .relayURL); try fields.encode(peerDeviceID, forKey: .peerDeviceID)
        try fields.encode(peerSPKI, forKey: .peerSPKI); try fields.encode(allowWindows10TLS12, forKey: .allowWindows10TLS12)
        try fields.encode(confirmedAt, forKey: .confirmedAt); try fields.encode(revokedAt, forKey: .revokedAt)
    }
}

struct DeviceDocumentV2: Codable {
    let schemaVersion: Int
    let identity: StoredDeviceIdentity
    let devices: [StoredDeviceV2]
}

struct StoredDeviceV2: Codable {
    let id: UUID
    let name, relayURL, peerDeviceID: String
    let directEndpoint: String?
    let transportPreference: CompanionTransportPreference
    let peerSPKI: Data
    let allowWindows10TLS12: Bool
    let confirmedAt: Int64
    let revokedAt: Int64?

    private enum CodingKeys: String, CodingKey {
        case id, name, relayURL, peerDeviceID, directEndpoint, transportPreference, peerSPKI, allowWindows10TLS12, confirmedAt, revokedAt
    }
    func encode(to encoder: Encoder) throws {
        var fields = encoder.container(keyedBy: CodingKeys.self)
        try fields.encode(id, forKey: .id); try fields.encode(name, forKey: .name)
        try fields.encode(relayURL, forKey: .relayURL); try fields.encode(peerDeviceID, forKey: .peerDeviceID)
        try fields.encode(directEndpoint, forKey: .directEndpoint)
        try fields.encode(transportPreference, forKey: .transportPreference)
        try fields.encode(peerSPKI, forKey: .peerSPKI); try fields.encode(allowWindows10TLS12, forKey: .allowWindows10TLS12)
        try fields.encode(confirmedAt, forKey: .confirmedAt); try fields.encode(revokedAt, forKey: .revokedAt)
    }
}

func deviceDate(_ milliseconds: Int64) -> Date { Date(timeIntervalSince1970: Double(milliseconds) / 1000) }
