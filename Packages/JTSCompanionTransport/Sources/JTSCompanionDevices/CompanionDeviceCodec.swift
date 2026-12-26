import CryptoKit
import Foundation
import JTSCompanionIPC

enum CompanionDeviceCodec {
    static let maximumRecords = 256
    static let maximumBytes = CompanionIPCLimits.frameBytes
    private static let zeroID = UUID(uuidString: "00000000-0000-0000-0000-000000000000")!

    static func peerDeviceID(_ spki: Data) throws -> String {
        guard spki.count <= 512, let key = try? P256.Signing.PublicKey(derRepresentation: spki),
              key.derRepresentation == spki else { throw CompanionDeviceError.invalidInput }
        // Identical SHA-256-over-canonical-SPKI representation to the relay's RelayIdentity.
        return SHA256.hash(data: spki).map { String(format: "%02x", $0) }.joined()
    }

    static func name(_ value: String) throws -> String {
        let result = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...128).contains(result.utf8.count),
              !result.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else {
            throw CompanionDeviceError.invalidInput
        }
        return result
    }

    static func origin(_ value: String) throws -> String {
        do {
            try CompanionIPCOpen(privateKey: Data(repeating: 0, count: 32), peerSPKI: Data([1]), relayURL: value).validate()
            guard var parts = URLComponents(string: value), parts.scheme == "https" else {
                throw CompanionDeviceError.invalidInput
            }
            parts.host = parts.host?.lowercased(); parts.path = ""
            if parts.port == 443 { parts.port = nil }
            guard let result = parts.string else { throw CompanionDeviceError.invalidInput }
            return result
        } catch { throw CompanionDeviceError.invalidInput }
    }

    static func directEndpoint(host: String, port: UInt16) throws -> String {
        do {
            return try CompanionIPCOpen.directURL(host: host, port: port)
        } catch {
            throw CompanionDeviceError.invalidInput
        }
    }

    static func normalizedDirectEndpoint(_ value: String) throws -> String {
        do {
            let parsed = try CompanionIPCOpen.parseDirectEndpoint(value)
            return try CompanionIPCOpen.directURL(host: parsed.host, port: parsed.port)
        } catch {
            throw CompanionDeviceError.invalidInput
        }
    }

    static func now() -> Int64 { Int64(Date().timeIntervalSince1970 * 1000) }
    static func validTime(_ value: Int64) -> Bool { (0...253_402_300_799_000).contains(value) }

    static func encode(_ document: DeviceDocument) throws -> String {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        let version = document.needsSchemaV2 ? 2 : document.schemaVersion
        let data: Data
        if version == 1 {
            let wire = DeviceDocumentV1(schemaVersion: 1, identity: document.identity, devices: document.devices.map {
                StoredDeviceV1(id: $0.id, name: $0.name, relayURL: $0.relayURL, peerDeviceID: $0.peerDeviceID,
                               peerSPKI: $0.peerSPKI, allowWindows10TLS12: $0.allowWindows10TLS12,
                               confirmedAt: $0.confirmedAt, revokedAt: $0.revokedAt)
            })
            data = try encoder.encode(wire)
        } else {
            let wire = DeviceDocumentV2(schemaVersion: 2, identity: document.identity, devices: document.devices.map {
                StoredDeviceV2(id: $0.id, name: $0.name, relayURL: $0.relayURL, peerDeviceID: $0.peerDeviceID,
                               directEndpoint: $0.directEndpoint, transportPreference: $0.transportPreference,
                               peerSPKI: $0.peerSPKI, allowWindows10TLS12: $0.allowWindows10TLS12,
                               confirmedAt: $0.confirmedAt, revokedAt: $0.revokedAt)
            })
            data = try encoder.encode(wire)
        }
        guard data.count <= maximumBytes else { throw CompanionDeviceError.capacityReached }
        return String(decoding: data, as: UTF8.self)
    }

    static func decode(_ raw: String) throws -> DeviceDocument {
        do {
            guard !raw.isEmpty, raw.utf8.count <= maximumBytes else { throw CompanionDeviceError.corruptState }
            let data = Data(raw.utf8)
            try StrictCompanionJSON.validate(data, requiredKeys: ["schemaVersion", "identity", "devices"])
            guard let jsonObject = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let versionNumber = jsonObject["schemaVersion"] as? NSNumber,
                  CFGetTypeID(versionNumber) != CFBooleanGetTypeID() else {
                throw CompanionDeviceError.corruptState
            }
            let version = versionNumber.intValue
            let document: DeviceDocument
            if version == 1 {
                let wire = try JSONDecoder().decode(DeviceDocumentV1.self, from: data)
                document = DeviceDocument(schemaVersion: 1, identity: wire.identity, devices: wire.devices.map {
                    StoredDevice(id: $0.id, name: $0.name, relayURL: $0.relayURL, peerDeviceID: $0.peerDeviceID,
                                 peerSPKI: $0.peerSPKI, allowWindows10TLS12: $0.allowWindows10TLS12,
                                 confirmedAt: $0.confirmedAt, revokedAt: $0.revokedAt,
                                 directEndpoint: nil, transportPreference: .relay)
                })
            } else if version == 2 {
                let wire = try JSONDecoder().decode(DeviceDocumentV2.self, from: data)
                document = DeviceDocument(schemaVersion: 2, identity: wire.identity, devices: wire.devices.map {
                    StoredDevice(id: $0.id, name: $0.name, relayURL: $0.relayURL, peerDeviceID: $0.peerDeviceID,
                                 peerSPKI: $0.peerSPKI, allowWindows10TLS12: $0.allowWindows10TLS12,
                                 confirmedAt: $0.confirmedAt, revokedAt: $0.revokedAt,
                                 directEndpoint: $0.directEndpoint, transportPreference: $0.transportPreference)
                })
                guard document.needsSchemaV2 else { throw CompanionDeviceError.corruptState }
            } else {
                throw CompanionDeviceError.corruptState
            }

            guard document.devices.count <= maximumRecords,
                  document.identity.identityID != zeroID, validTime(document.identity.createdAt),
                  document.identity.privateKey.count == 32,
                  let key = try? P256.Signing.PrivateKey(rawRepresentation: document.identity.privateKey),
                  key.rawRepresentation == document.identity.privateKey,
                  key.publicKey.derRepresentation == document.identity.publicSPKI,
                  try peerDeviceID(document.identity.publicSPKI) == document.identity.deviceID else {
                throw CompanionDeviceError.corruptState
            }
            var ids = Set<UUID>(), peers = Set<String>()
            for device in document.devices {
                guard device.id != zeroID, ids.insert(device.id).inserted,
                      peers.insert(device.peerDeviceID).inserted, device.peerDeviceID != document.identity.deviceID,
                      try peerDeviceID(device.peerSPKI) == device.peerDeviceID,
                      try name(device.name) == device.name,
                      validTime(device.confirmedAt),
                      device.revokedAt.map({ validTime($0) && $0 >= device.confirmedAt }) ?? true else {
                    throw CompanionDeviceError.corruptState
                }
                let hasRelay = !device.relayURL.isEmpty
                if hasRelay {
                    guard try origin(device.relayURL) == device.relayURL else { throw CompanionDeviceError.corruptState }
                }
                let hasDirect: Bool
                if let direct = device.directEndpoint {
                    guard version == 2, try normalizedDirectEndpoint(direct) == direct else {
                        throw CompanionDeviceError.corruptState
                    }
                    hasDirect = true
                } else {
                    hasDirect = false
                }
                guard hasRelay || hasDirect else { throw CompanionDeviceError.corruptState }
                switch device.transportPreference {
                case .relay: guard hasRelay else { throw CompanionDeviceError.corruptState }
                case .direct: guard version == 2 && hasDirect else { throw CompanionDeviceError.corruptState }
                case .autoDirectFirst: guard version == 2 && hasDirect && hasRelay else { throw CompanionDeviceError.corruptState }
                }
            }
            // Exact canonical encoding also rejects unknown nested keys, missing null fields,
            // alternate base64, non-integer number forms, and ambiguous UUID representations.
            guard try encode(document) == raw else { throw CompanionDeviceError.corruptState }
            return document
        } catch { throw CompanionDeviceError.corruptState }
    }
}
