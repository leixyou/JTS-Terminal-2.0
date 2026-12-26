import CryptoKit
import Foundation
import XCTest
@testable import JTSCompanionTransport

final class PackagesIndexTests: XCTestCase {
    private let key = P256.Signing.PrivateKey()
    private let windows: [String: Any] = ["component": "windows-companion", "platform": "windows-x64", "version": "2.5.0.7",
                                          "fileName": "Setup.exe", "size": 10, "sha256": String(repeating: "a", count: 64)]
    private let mac: [String: Any] = ["component": "mac-companion", "platform": "macos-universal", "version": "1.0.3",
                                      "fileName": "Companion.pkg", "size": 20, "sha256": String(repeating: "b", count: 64)]

    private func payload(_ changes: [String: Any] = [:], packages: [[String: Any]]? = nil) -> [String: Any] {
        var document: [String: Any] = ["schema": "jts-packages-index-v1", "sequence": 4,
                                       "issuedAtUtc": "2026-10-06T08:00:00Z", "packages": packages ?? [windows, mac]]
        for (field, value) in changes { document[field] = value }
        return document
    }

    private func envelope(_ payload: Data, signer: P256.Signing.PrivateKey? = nil, prefixed: Bool = true) throws -> Data {
        let message = (prefixed ? PackagesIndex.signingPrefix : Data()) + payload
        let signature = try (signer ?? key).signature(for: message).rawRepresentation
        return Data(#"{"payload":"\#(payload.base64EncodedString())","signature":"\#(signature.base64EncodedString())"}"#.utf8)
    }

    private func envelope(_ document: [String: Any]) throws -> Data {
        try envelope(JSONSerialization.data(withJSONObject: document, options: [.sortedKeys]))
    }

    func testProtocolFixtureVerifiesWithItsPublicKey() throws {
        let keyFixture = try Data(contentsOf: Bundle.module.url(forResource: "release-public-key", withExtension: "json", subdirectory: "Fixtures")!)
        let pem = try XCTUnwrap((try JSONSerialization.jsonObject(with: keyFixture) as? [String: String])?["publicKeyPem"])
        let fixture = try Data(contentsOf: Bundle.module.url(forResource: "packages-index", withExtension: "json", subdirectory: "Fixtures")!)
        let index = try PackagesIndex.verify(envelope: fixture, publicKey: try PackagesIndex.publicKey(pem: pem))
        XCTAssertEqual(index.sequence, 3)
        XCTAssertEqual(index.package(component: "windows-companion", platform: "windows-x64")?.version, "2.5.0.7")
        XCTAssertEqual(index.package(component: "mac-companion", platform: "macos-universal")?.fileName, "JTS-Mac-Companion-1.0.3.pkg")
        XCTAssertThrowsError(try PackagesIndex.verify(envelope: fixture, publicKey: key.publicKey))
    }

    func testRollbackFutureIssueAndUnprefixedSignaturesAreRejected() throws {
        let valid = try envelope(payload())
        XCTAssertEqual(try PackagesIndex.verify(envelope: valid, publicKey: key.publicKey, minimumSequence: 4).sequence, 4)
        XCTAssertThrowsError(try PackagesIndex.verify(envelope: valid, publicKey: key.publicKey, minimumSequence: 5)) {
            XCTAssertEqual($0 as? PackagesIndexError, .staleSequence)
        }
        let early = ISO8601DateFormatter().date(from: "2026-10-04T00:00:00Z")!
        XCTAssertThrowsError(try PackagesIndex.verify(envelope: valid, publicKey: key.publicKey, now: early)) {
            XCTAssertEqual($0 as? PackagesIndexError, .issuedInFuture)
        }
        let bare = try envelope(JSONSerialization.data(withJSONObject: payload(), options: [.sortedKeys]), prefixed: false)
        XCTAssertThrowsError(try PackagesIndex.verify(envelope: bare, publicKey: key.publicKey)) {
            XCTAssertEqual($0 as? PackagesIndexError, .invalidSignature)
        }
    }

    func testStrictPayloadRejections() throws {
        var cases: [[String: Any]] = [payload(["extra": 1]), payload(["schema": "jts-packages-index-v2"]),
                                      payload(["sequence": 0]), payload(["sequence": true]), payload(["sequence": 1.5]),
                                      payload(["issuedAtUtc": "2026-10-06 08:00:00"]), payload(packages: [])]
        for (field, value) in [("version", "2.5.0-preview.1"), ("version", "02.5"), ("fileName", "../x.exe"),
                               ("fileName", "Setup.exe."), ("sha256", String(repeating: "A", count: 64)), ("size", 0),
                               ("size", "10"), ("size", true), ("component", "Windows"), ("component", "windows-companion\n"),
                               ("platform", "windows_x64")] as [(String, Any)] {
            var entry = windows
            entry[field] = value
            cases.append(payload(packages: [entry]))
        }
        var extraField = windows
        extraField["url"] = "https://example.com"
        cases.append(payload(packages: [extraField]))
        var sameTarget = windows
        sameTarget["sha256"] = String(repeating: "c", count: 64)
        sameTarget["fileName"] = "Other.exe"
        cases.append(payload(packages: [windows, sameTarget]))
        for document in cases {
            XCTAssertThrowsError(try PackagesIndex.verify(envelope: envelope(document), publicKey: key.publicKey), "\(document)")
        }
        let duplicateKey = Data(#"{"schema":"jts-packages-index-v1","schema":"x","sequence":1,"issuedAtUtc":"2026-10-06T08:00:00Z","packages":[]}"#.utf8)
        XCTAssertThrowsError(try PackagesIndex.verify(envelope: envelope(duplicateKey), publicKey: key.publicKey))
    }

    func testNoncanonicalBase64AndTamperingAreRejected() throws {
        let valid = try envelope(payload())
        var outer = try JSONSerialization.jsonObject(with: valid) as! [String: String]
        outer["payload"] = " " + outer["payload"]!
        XCTAssertThrowsError(try PackagesIndex.verify(envelope: JSONSerialization.data(withJSONObject: outer), publicKey: key.publicKey))
        let tampered = String(decoding: valid, as: UTF8.self).replacingOccurrences(of: "\"signature\":\"", with: "\"signature\":\"A")
        XCTAssertThrowsError(try PackagesIndex.verify(envelope: Data(tampered.utf8), publicKey: key.publicKey))
        let otherKey = P256.Signing.PrivateKey()
        let foreign = try envelope(JSONSerialization.data(withJSONObject: payload(), options: [.sortedKeys]), signer: otherKey)
        XCTAssertThrowsError(try PackagesIndex.verify(envelope: foreign, publicKey: key.publicKey))
    }

    func testVersionsCompareNumerically() throws {
        XCTAssertEqual(try PackagesIndex.compareVersions("2.5", "2.5.0"), .orderedSame)
        XCTAssertEqual(try PackagesIndex.compareVersions("2.5.9", "2.5.10"), .orderedAscending)
        XCTAssertEqual(try PackagesIndex.compareVersions("1.0.3", "0.3.0"), .orderedDescending)
        XCTAssertThrowsError(try PackagesIndex.compareVersions("1", "1.0"))
    }

    func testDigestRequiresExactSizeAndHash() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data("package".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let expected = SHA256.hash(data: Data("package".utf8)).map { String(format: "%02x", $0) }.joined()
        XCTAssertEqual(try RelayPackagesClient.digest(of: file, expectedSize: 7), expected)
        XCTAssertNil(try RelayPackagesClient.digest(of: file, expectedSize: 6))
        XCTAssertNil(try RelayPackagesClient.digest(of: file, expectedSize: 8))
    }
}
