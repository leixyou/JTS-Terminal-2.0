import CryptoKit
import Foundation
import JTSCompanionIPC

public enum PackagesIndexError: Error, Equatable {
    case invalidEnvelope, invalidSignature, invalidPayload, staleSequence, issuedInFuture, digestMismatch
}

/// The packages-v1 index (Protocols/JTSRelay/4.0.0-packages.1). A relay is only an untrusted
/// mirror: an index is accepted solely when the release key built into this installation signed it.
public struct PackagesIndex: Equatable, Sendable {
    public struct Package: Equatable, Sendable {
        public let component: String
        public let platform: String
        public let version: String
        public let fileName: String
        public let size: Int64
        public let sha256: String
    }

    public let sequence: Int64
    public let issuedAtUTC: String
    public let packages: [Package]

    public static let maximumEnvelopeBytes = 131_072
    static let maximumPayloadBytes = 65_536
    static let signingPrefix = Data("jts-packages-index-v1\n".utf8)
    private static let packageKeys: Set<String> = ["component", "platform", "version", "fileName", "size", "sha256"]

    public func package(component: String, platform: String) -> Package? {
        packages.first { $0.component == component && $0.platform == platform }
    }

    public static func publicKey(pem: String) throws -> P256.Signing.PublicKey {
        do { return try P256.Signing.PublicKey(pemRepresentation: pem) }
        catch { throw PackagesIndexError.invalidEnvelope }
    }

    /// Verifies signature, schema and limits. `minimumSequence` is the highest sequence this
    /// installation accepted before; an older index is refused so a mirror cannot roll it back.
    public static func verify(envelope: Data, publicKey: P256.Signing.PublicKey,
                              minimumSequence: Int64 = 0, now: Date = Date()) throws -> PackagesIndex {
        guard (try? StrictCompanionJSON.validate(envelope, requiredKeys: ["payload", "signature"],
                                                 maximumBytes: maximumEnvelopeBytes)) != nil,
              let outer = try? JSONSerialization.jsonObject(with: envelope) as? [String: Any],
              let payload = canonicalBase64(outer["payload"]), let signature = canonicalBase64(outer["signature"]),
              (1...maximumPayloadBytes).contains(payload.count), signature.count == 64 else {
            throw PackagesIndexError.invalidEnvelope
        }
        guard let ecdsa = try? P256.Signing.ECDSASignature(rawRepresentation: signature),
              publicKey.isValidSignature(ecdsa, for: signingPrefix + payload) else {
            throw PackagesIndexError.invalidSignature
        }
        let index = try parse(payload)
        guard index.sequence >= minimumSequence else { throw PackagesIndexError.staleSequence }
        guard let issued = ISO8601DateFormatter().date(from: index.issuedAtUTC),
              issued <= now.addingTimeInterval(24 * 3600) else { throw PackagesIndexError.issuedInFuture }
        return index
    }

    /// Numeric dotted versions; missing parts count as zero, so 2.5 == 2.5.0.
    public static func compareVersions(_ left: String, _ right: String) throws -> ComparisonResult {
        let a = try versionParts(left), b = try versionParts(right)
        for (x, y) in zip(a, b) where x != y { return x < y ? .orderedAscending : .orderedDescending }
        return .orderedSame
    }

    static func versionParts(_ version: String) throws -> [Int] {
        let parts = version.split(separator: ".", omittingEmptySubsequences: false)
        guard (2...4).contains(parts.count), parts.allSatisfy({ part in
            (1...9).contains(part.count) && part.utf8.allSatisfy { (48...57).contains($0) }
                && (part.count == 1 || part.first != "0")
        }) else { throw PackagesIndexError.invalidPayload }
        return parts.map { Int($0)! } + Array(repeating: 0, count: 4 - parts.count)
    }

    private static func parse(_ payload: Data) throws -> PackagesIndex {
        guard (try? StrictCompanionJSON.validate(payload, requiredKeys: ["schema", "sequence", "issuedAtUtc", "packages"],
                                                 maximumBytes: maximumPayloadBytes)) != nil,
              let root = try? JSONSerialization.jsonObject(with: payload) as? [String: Any],
              root["schema"] as? String == "jts-packages-index-v1",
              let sequence = integer(root["sequence"]), (1...9_007_199_254_740_991).contains(sequence),
              let issued = root["issuedAtUtc"] as? String, matches(issued, #"\A[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z\z"#),
              let entries = root["packages"] as? [Any], (1...32).contains(entries.count) else {
            throw PackagesIndexError.invalidPayload
        }
        var packages: [Package] = []
        var targets = Set<String>(), hashes = Set<String>(), names = Set<String>()
        for entry in entries {
            guard let object = entry as? [String: Any], Set(object.keys) == packageKeys,
                  let component = object["component"] as? String, matches(component, #"\A[a-z][a-z0-9-]{0,63}\z"#),
                  let platform = object["platform"] as? String, matches(platform, #"\A[a-z][a-z0-9-]{0,31}\z"#),
                  let version = object["version"] as? String, (try? versionParts(version)) != nil,
                  let fileName = object["fileName"] as? String, matches(fileName, #"\A[A-Za-z0-9][A-Za-z0-9._-]{0,127}\z"#),
                  !fileName.contains(".."), !fileName.hasSuffix("."),
                  let size = integer(object["size"]), (1...4_294_967_295).contains(size),
                  let sha256 = object["sha256"] as? String, matches(sha256, #"\A[0-9a-f]{64}\z"#),
                  targets.insert(component + "/" + platform).inserted, hashes.insert(sha256).inserted,
                  names.insert(fileName.lowercased()).inserted else {
                throw PackagesIndexError.invalidPayload
            }
            packages.append(Package(component: component, platform: platform, version: version,
                                    fileName: fileName, size: size, sha256: sha256))
        }
        return PackagesIndex(sequence: sequence, issuedAtUTC: issued, packages: packages)
    }

    private static func integer(_ value: Any?) -> Int64? {
        // JSONSerialization yields NSNumber for booleans and floats too; accept only integer literals.
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
              ["q", "l", "i", "s"].contains(String(cString: number.objCType)) else { return nil }
        return number.int64Value
    }

    private static func matches(_ value: String, _ pattern: String) -> Bool {
        value.range(of: pattern, options: .regularExpression) != nil
    }

    private static func canonicalBase64(_ value: Any?) -> Data? {
        guard let text = value as? String, let data = Data(base64Encoded: text),
              data.base64EncodedString() == text else { return nil }
        return data
    }
}
