import CryptoKit
import Foundation
import XCTest
import JTSCompanionIPC

final class DirectPayloadTests: XCTestCase {
    func testDirectOpenURLValidation() throws {
        let validIPv4 = CompanionIPCOpen(privateKey: Data(repeating: 7, count: 32), peerSPKI: Data([1, 2, 3]),
                                         relayURL: "direct://192.168.10.20:49872")
        XCTAssertTrue(validIPv4.isDirect)
        let decoded = try CompanionIPCCodec.decodePayload(CompanionIPCCodec.encodePayload(validIPv4), as: CompanionIPCOpen.self)
        XCTAssertEqual(decoded.relayURL, "direct://192.168.10.20:49872")

        let validIPv6 = CompanionIPCOpen(privateKey: Data(repeating: 7, count: 32), peerSPKI: Data([1, 2, 3]),
                                         relayURL: "direct://[::1]:49872")
        _ = try CompanionIPCCodec.encodePayload(validIPv6)

        for bad in ["direct://192.168.10.20", "direct://192.168.10.20:0", "direct://user@192.168.10.20:49872",
                    "direct://192.168.10.20:49872/path", "direct://192.168.10.20:49872?a=1", "direct://:49872"] {
            XCTAssertThrowsError(try CompanionIPCCodec.encodePayload(CompanionIPCOpen(
                privateKey: Data(repeating: 7, count: 32), peerSPKI: Data([1]), relayURL: bad)))
        }
    }

    func testDirectEnrollRequestAndReplyRoundTrip() throws {
        let key = P256.Signing.PrivateKey()
        let req = CompanionIPCDirectEnroll(
            privateKey: key.rawRepresentation, controllerName: "Studio Mac",
            directURL: "direct://192.168.1.50:49872", companionSPKI: key.publicKey.derRepresentation,
            invitationID: UUID(), secret: Data(repeating: 3, count: 32),
            pairingID: UUID(), grantID: UUID(), fileGrantID: UUID(), rdpGrantID: UUID(),
            allowWindows10TLS12: true
        )
        let encoded = try CompanionIPCCodec.encodePayload(req)
        let decoded = try CompanionIPCCodec.decodePayload(encoded, as: CompanionIPCDirectEnroll.self)
        XCTAssertEqual(decoded.directURL, req.directURL)
        XCTAssertTrue(decoded.allowWindows10TLS12)

        let pending = CompanionIPCDirectEnrollReply(status: "pending")
        XCTAssertEqual(try CompanionIPCCodec.decodePayload(CompanionIPCCodec.encodePayload(pending), as: CompanionIPCDirectEnrollReply.self), pending)

        let bound = CompanionIPCDirectEnrollReply(status: "bound", boundAtUnixSeconds: 1_700_000_000, expiresAtUnixSeconds: 1_800_000_000)
        XCTAssertEqual(try CompanionIPCCodec.decodePayload(CompanionIPCCodec.encodePayload(bound), as: CompanionIPCDirectEnrollReply.self), bound)

        XCTAssertThrowsError(try CompanionIPCCodec.encodePayload(CompanionIPCDirectEnrollReply(status: "bound")))
        XCTAssertThrowsError(try CompanionIPCCodec.encodePayload(CompanionIPCDirectEnrollReply(status: "pending", boundAtUnixSeconds: 10, expiresAtUnixSeconds: 20)))
    }
}
