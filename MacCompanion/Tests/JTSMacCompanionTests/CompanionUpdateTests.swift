import CryptoKit
import Foundation
import JTSCompanionTransport
import Testing
@testable import JTSMacCompanion

struct CompanionUpdateTests {
    private let key = P256.Signing.PrivateKey()

    private func index(_ packages: [[String: Any]]) throws -> PackagesIndex {
        let payload = try JSONSerialization.data(withJSONObject: ["schema": "jts-packages-index-v1", "sequence": 2,
            "issuedAtUtc": "2026-10-06T08:00:00Z", "packages": packages], options: [.sortedKeys])
        let signature = try key.signature(for: Data("jts-packages-index-v1\n".utf8) + payload).rawRepresentation
        let envelope = Data(#"{"payload":"\#(payload.base64EncodedString())","signature":"\#(signature.base64EncodedString())"}"#.utf8)
        return try PackagesIndex.verify(envelope: envelope, publicKey: key.publicKey)
    }

    private func mac(_ version: String) -> [String: Any] {
        ["component": "mac-companion", "platform": "macos-universal", "version": version,
         "fileName": "JTS-Mac-Companion-\(version).pkg", "size": 1, "sha256": String(repeating: "a", count: 64)]
    }

    @Test func onlyAHigherMacVersionIsOffered() throws {
        let newer = try index([mac("0.4.0")])
        guard case .available(let package) = try CompanionUpdateOutcome.evaluate(newer, installedVersion: "0.3.0") else {
            Issue.record("expected an available update"); return
        }
        #expect(package.version == "0.4.0")
        #expect(try CompanionUpdateOutcome.evaluate(try index([mac("0.3.0")]), installedVersion: "0.3.0") == .upToDate(installed: "0.3.0"))
        #expect(try CompanionUpdateOutcome.evaluate(try index([mac("0.2.9")]), installedVersion: "0.3.0") == .upToDate(installed: "0.3.0"))
        let windowsOnly: [String: Any] = ["component": "windows-companion", "platform": "windows-x64", "version": "9.0",
                                          "fileName": "Setup.exe", "size": 1, "sha256": String(repeating: "b", count: 64)]
        #expect(try CompanionUpdateOutcome.evaluate(try index([windowsOnly]), installedVersion: "0.3.0") == .notPublished)
    }

    @MainActor @Test func aBuildWithoutTheReleaseKeyCannotCheck() {
        let name = "JTSMacCompanion.update-test.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let updater = CompanionUpdater(defaults: defaults, bundle: Bundle(for: BundleMarker.self))
        updater.relayOrigin = "https://relay.example.com"
        #expect(!updater.canCheck)
        #expect(updater.status.contains("没有内置发布公钥"))
        updater.adoptRelayOrigin("https://other.example.com")
        #expect(updater.relayOrigin == "https://relay.example.com")
        #expect(defaults.string(forKey: CompanionUpdater.originKey) == "https://relay.example.com")
    }
}

private final class BundleMarker {}
