import CPinnedTLS
import CryptoKit
import Foundation

/// Synchronous memory-BIO engine. Its owner must serialize every operation (the channel actor does).
final class PinnedTLSEngine {
    private let handle: OpaquePointer

    init(identity: RelayIdentity, peerSPKI: Data?, allowTLS12: Bool, server: Bool = false,
         alpn: String = "jts-relay-v1", requirePeerCert: Bool = true) throws {
        let key = identity.privateKeyDER
        let pin = peerSPKI.map { Data(SHA256.hash(data: $0)) }
        let pointer: OpaquePointer? = alpn.withCString { alpnPointer in
            key.withUnsafeBytes { keyBytes in
                if let pin {
                    return pin.withUnsafeBytes { pinBytes in
                        jts_tls_create_ex(keyBytes.bindMemory(to: UInt8.self).baseAddress, key.count,
                            pinBytes.bindMemory(to: UInt8.self).baseAddress, allowTLS12 ? 1 : 0,
                            server ? 1 : 0, alpnPointer, requirePeerCert ? 1 : 0)
                    }
                } else {
                    return jts_tls_create_ex(keyBytes.bindMemory(to: UInt8.self).baseAddress, key.count,
                        nil, allowTLS12 ? 1 : 0, server ? 1 : 0, alpnPointer, requirePeerCert ? 1 : 0)
                }
            }
        }
        guard let pointer else { throw CompanionTransportError.tlsUnavailable }
        handle = pointer
    }

    deinit { jts_tls_free(handle) }

    var authenticated: Bool { jts_tls_is_authenticated(handle) == 1 }
    var pendingOutgoingCount: Int { Int(jts_tls_pending_outgoing(handle)) }

    func handshake() throws -> Bool {
        let status = jts_tls_handshake(handle)
        guard status >= 0 else { throw CompanionTransportError.tlsHandshakeFailed }
        return status == 1
    }

    func feed(_ ciphertext: Data) throws {
        let status = ciphertext.withUnsafeBytes {
            jts_tls_feed(handle, $0.bindMemory(to: UInt8.self).baseAddress, ciphertext.count)
        }
        guard status == 1 else { throw CompanionTransportError.tlsHandshakeFailed }
    }

    func drain() throws -> Data? {
        let pending = pendingOutgoingCount
        guard pending > 0 else { return nil }
        let capacity = min(pending, RelayLimits.webSocketMessageBytes)
        var result = Data(count: capacity)
        var written = 0
        let status = result.withUnsafeMutableBytes {
            jts_tls_drain(handle, $0.bindMemory(to: UInt8.self).baseAddress,
                          capacity, &written)
        }
        guard status >= 0 else { throw CompanionTransportError.tlsHandshakeFailed }
        guard status == 1 else { return nil }
        result.count = written
        return result
    }

    func read(maximumBytes: Int) throws -> Data? {
        guard maximumBytes > 0, maximumBytes <= RelayLimits.webSocketMessageBytes else {
            throw CompanionTransportError.frameTooLarge
        }
        var result = Data(count: maximumBytes)
        var written = 0
        let status = result.withUnsafeMutableBytes {
            jts_tls_read(handle, $0.bindMemory(to: UInt8.self).baseAddress, maximumBytes, &written)
        }
        if status == -2 { throw CompanionTransportError.connectionClosed }
        guard status >= 0 else { throw CompanionTransportError.tlsHandshakeFailed }
        guard status == 1 else { return nil }
        result.count = written
        return result
    }

    func write(_ plaintext: Data) throws -> Int {
        var written = 0
        let status = plaintext.withUnsafeBytes {
            jts_tls_write(handle, $0.bindMemory(to: UInt8.self).baseAddress, plaintext.count, &written)
        }
        guard status >= 0 else { throw CompanionTransportError.tlsHandshakeFailed }
        return status == 1 ? written : 0
    }
}
