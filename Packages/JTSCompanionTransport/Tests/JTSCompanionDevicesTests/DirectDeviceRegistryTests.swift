import CryptoKit
import Foundation
import XCTest
import JTSCompanionDevices
import JTSCompanionIPC

final class DirectDeviceRegistryTests: XCTestCase {
    private actor MemoryStore: CompanionDevicePersistence {
        var value: String?
        func load() async throws -> String? { value }
        func create(_ next: String) async throws {
            guard value == nil else { throw CompanionDevicePersistenceError.alreadyExists }
            value = next
        }
        func replace(expected: String, with next: String) async throws {
            guard value == expected else { throw CompanionDevicePersistenceError.conflict }
            value = next
        }
    }

    func testPureDirectDeviceAndDualRouteLifecycle() async throws {
        let store = MemoryStore()
        let registry = CompanionDeviceRegistry(persistence: store)
        _ = try await registry.initialize()

        let peerSPKI = P256.Signing.PrivateKey().publicKey.derRepresentation
        let peerID = try CompanionDeviceRegistry.peerDeviceID(forSPKI: peerSPKI)
        let direct = try await registry.addDirectDevice(
            name: "Studio Windows", directHost: "192.168.10.20", directPort: 49_872,
            peerSPKI: peerSPKI, verifiedPeerDeviceID: peerID
        )
        XCTAssertFalse(direct.hasRelay)
        XCTAssertTrue(direct.hasDirect)
        XCTAssertEqual(direct.directEndpoint, "direct://192.168.10.20:49872")
        XCTAssertEqual(direct.transportPreference, .direct)
        XCTAssertEqual(direct.desktopAuthorityOrigin, "direct://local")

        let openDirect = try await registry.openConfiguration(deviceID: direct.id)
        XCTAssertTrue(openDirect.isDirect)
        XCTAssertEqual(openDirect.relayURL, "direct://192.168.10.20:49872")

        // Cannot clear direct endpoint when no relay is configured.
        do {
            _ = try await registry.clearDirectEndpoint(deviceID: direct.id)
            XCTFail("Expected invalidInput")
        } catch let error as CompanionDeviceError {
            XCTAssertEqual(error, .invalidInput)
        }

        // Attach a relay to enable dual route and autoDirectFirst.
        let withRelay = try await registry.attachRelay(deviceID: direct.id, relayURL: "https://relay.example:8443")
        XCTAssertEqual(withRelay.devices.first?.relayURL, "https://relay.example:8443")
        XCTAssertEqual(withRelay.devices.first?.desktopAuthorityOrigin, "https://relay.example:8443")

        let autoSnap = try await registry.updateTransportPreference(deviceID: direct.id, preference: .autoDirectFirst)
        XCTAssertEqual(autoSnap.devices.first?.transportPreference, .autoDirectFirst)
        let relayCfg = try await registry.openConfiguration(deviceID: direct.id, overrideRoute: .relay)
        let directCfg = try await registry.openConfiguration(deviceID: direct.id, overrideRoute: .direct)
        XCTAssertEqual(relayCfg.relayURL, "https://relay.example:8443")
        XCTAssertEqual(directCfg.relayURL, "direct://192.168.10.20:49872")

        // Reload from fresh registry instance to verify schema v2 canonical decode.
        let reloaded = CompanionDeviceRegistry(persistence: store)
        let snap = try await reloaded.snapshot()
        XCTAssertEqual(snap?.devices.first?.directEndpoint, "direct://192.168.10.20:49872")
        XCTAssertEqual(snap?.devices.first?.transportPreference, .autoDirectFirst)

        // Clearing direct endpoint falls back to relay-only v1 cleanly.
        let relayOnly = try await reloaded.clearDirectEndpoint(deviceID: direct.id)
        XCTAssertNil(relayOnly.devices.first?.directEndpoint)
        XCTAssertEqual(relayOnly.devices.first?.transportPreference, .relay)
    }

    func testDirectEnrollRequestSealsPrivateKeyAndRedactsDescription() async throws {
        let store = MemoryStore()
        let registry = CompanionDeviceRegistry(persistence: store)
        _ = try await registry.initialize()

        let winKey = P256.Signing.PrivateKey()
        let winID = try CompanionDeviceRegistry.peerDeviceID(forSPKI: winKey.publicKey.derRepresentation)
        let invitation = try DirectPairingInvitation(
            name: "WinPC", host: "10.0.0.5", port: 49_872,
            companionDeviceId: winID, companionSpkiBase64: winKey.publicKey.derRepresentation.base64EncodedString(),
            invitationId: UUID().uuidString.lowercased(),
            secretBase64: Data(repeating: 9, count: 32).base64EncodedString(),
            expiresAtUnixSeconds: Int64(Date().timeIntervalSince1970) + 300
        )
        let request = try await registry.directEnrollRequest(
            invitation: invitation, controllerName: "Mac",
            pairingID: UUID(), grantID: UUID(), fileGrantID: UUID(), rdpGrantID: UUID()
        )
        XCTAssertEqual(request.directURL, "direct://10.0.0.5:49872")
        XCTAssertFalse(String(describing: request).contains(request.privateKey.base64EncodedString()))
        XCTAssertFalse(String(describing: request).contains(request.secret.base64EncodedString()))
    }
}
