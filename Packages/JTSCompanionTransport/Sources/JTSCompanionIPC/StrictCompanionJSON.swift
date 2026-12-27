import Foundation

/// Bounded, duplicate-aware, single-pass RFC 8259 JSON validator shared by endpoint IPC and desktop frames.
/// Scans raw UTF-8 bytes directly without copying the buffer or invoking secondary JSON decoders per string.
public enum StrictCompanionJSON {
    public static func validate(_ data: Data, requiredKeys: Set<String>? = nil,
                                maximumBytes: Int = CompanionIPCLimits.frameBytes,
                                canonicalBase64Keys: Set<String> = [],
                                nullableBase64Keys: Set<String> = []) throws {
        try validate(data, requiredKeys: requiredKeys, maximumBytes: maximumBytes,
                     upperBound: CompanionIPCLimits.frameBytes,
                     canonicalBase64Keys: canonicalBase64Keys,
                     nullableBase64Keys: nullableBase64Keys)
    }

    /// Desktop video is carried in its own lane, outside the small control/XPC
    /// envelope. Retain the same duplicate/depth checks without widening IPC.
    public static func validateDesktop(_ data: Data, requiredKeys: Set<String>,
                                       canonicalBase64Keys: Set<String> = [],
                                       nullableBase64Keys: Set<String> = []) throws {
        try validate(data, requiredKeys: requiredKeys, maximumBytes: 8 * 1024 * 1024,
                     upperBound: 8 * 1024 * 1024,
                     canonicalBase64Keys: canonicalBase64Keys,
                     nullableBase64Keys: nullableBase64Keys)
    }

    /// Linear-time canonical Base64 validation mathematically equivalent to
    /// `Data(base64Encoded: text)?.base64EncodedString() == text` without allocations.
    public static func isCanonicalBase64(_ text: String) -> Bool {
        var utf8 = text
        return utf8.withUTF8 { buffer in
            isCanonicalBase64Bytes(buffer, start: 0, end: buffer.count)
        }
    }

    private static func validate(_ data: Data, requiredKeys: Set<String>?, maximumBytes: Int, upperBound: Int,
                                 canonicalBase64Keys: Set<String>, nullableBase64Keys: Set<String>) throws {
        guard maximumBytes > 0, maximumBytes <= upperBound,
              !data.isEmpty, data.count <= maximumBytes else {
            throw CompanionIPCError.invalidFrame
        }
        try data.withUnsafeBytes { rawBuffer in
            let bytes = rawBuffer.bindMemory(to: UInt8.self)
            guard isValidUTF8(bytes) else { throw CompanionIPCError.invalidFrame }
            var scanner = Scanner(
                bytes: bytes,
                canonicalBase64Keys: canonicalBase64Keys,
                nullableBase64Keys: nullableBase64Keys
            )
            let keys = try scanner.object(depth: 0)
            if let requiredKeys, keys != requiredKeys { throw CompanionIPCError.invalidFrame }
            scanner.whitespace()
            guard scanner.index == bytes.count else { throw CompanionIPCError.invalidFrame }
        }
    }

    private static func isValidUTF8(_ bytes: UnsafeBufferPointer<UInt8>) -> Bool {
        var i = 0
        let n = bytes.count
        while i < n {
            let b0 = bytes[i]
            if b0 < 0x80 { i += 1; continue }
            if b0 < 0xC2 { return false }
            if b0 <= 0xDF {
                guard i + 1 < n, (bytes[i + 1] & 0xC0) == 0x80 else { return false }
                i += 2
            } else if b0 <= 0xEF {
                guard i + 2 < n else { return false }
                let b1 = bytes[i + 1], b2 = bytes[i + 2]
                guard (b1 & 0xC0) == 0x80, (b2 & 0xC0) == 0x80 else { return false }
                if b0 == 0xE0 && b1 < 0xA0 { return false }
                if b0 == 0xED && b1 >= 0xA0 { return false }
                i += 3
            } else if b0 <= 0xF4 {
                guard i + 3 < n else { return false }
                let b1 = bytes[i + 1], b2 = bytes[i + 2], b3 = bytes[i + 3]
                guard (b1 & 0xC0) == 0x80, (b2 & 0xC0) == 0x80, (b3 & 0xC0) == 0x80 else { return false }
                if b0 == 0xF0 && b1 < 0x90 { return false }
                if b0 == 0xF4 && b1 > 0x8F { return false }
                i += 4
            } else {
                return false
            }
        }
        return true
    }

    @inline(__always)
    private static func base64Value(_ byte: UInt8) -> Int {
        switch byte {
        case 65...90: return Int(byte - 65)        // A-Z
        case 97...122: return Int(byte - 97 + 26)  // a-z
        case 48...57: return Int(byte - 48 + 52)   // 0-9
        case 43: return 62                         // +
        case 47: return 63                         // /
        default: return -1
        }
    }

    fileprivate static func isCanonicalBase64Bytes(_ bytes: UnsafeBufferPointer<UInt8>, start: Int, end: Int) -> Bool {
        let length = end - start
        guard length >= 0, (length & 3) == 0 else { return false }
        if length == 0 { return true }
        var i = start
        let lastQuad = end - 4
        while i < lastQuad {
            if base64Value(bytes[i]) < 0 || base64Value(bytes[i + 1]) < 0
                || base64Value(bytes[i + 2]) < 0 || base64Value(bytes[i + 3]) < 0 {
                return false
            }
            i += 4
        }
        let v0 = base64Value(bytes[lastQuad])
        let v1 = base64Value(bytes[lastQuad + 1])
        guard v0 >= 0, v1 >= 0 else { return false }
        let b2 = bytes[lastQuad + 2]
        let b3 = bytes[lastQuad + 3]
        if b3 == 61 { // '='
            if b2 == 61 {
                return (v1 & 0x0F) == 0
            }
            let v2 = base64Value(b2)
            return v2 >= 0 && (v2 & 0x03) == 0
        }
        return base64Value(b2) >= 0 && base64Value(b3) >= 0
    }

    private struct Scanner {
        let bytes: UnsafeBufferPointer<UInt8>
        let canonicalBase64Keys: Set<String>
        let nullableBase64Keys: Set<String>
        var index = 0

        @inline(__always)
        mutating func whitespace() {
            let n = bytes.count
            while index < n {
                let b = bytes[index]
                if b == 32 || b == 9 || b == 10 || b == 13 { index += 1 }
                else { break }
            }
        }

        @inline(__always)
        mutating func expect(_ byte: UInt8) throws {
            whitespace()
            guard index < bytes.count, bytes[index] == byte else { throw CompanionIPCError.invalidFrame }
            index += 1
        }

        mutating func readKeyString() throws -> String {
            whitespace()
            guard index < bytes.count, bytes[index] == 34 else { throw CompanionIPCError.invalidFrame }
            index += 1
            let contentStart = index
            var hasEscape = false
            let n = bytes.count
            while index < n {
                let b = bytes[index]
                if b == 34 {
                    let contentEnd = index
                    index += 1
                    if !hasEscape {
                        return String(decoding: UnsafeBufferPointer(rebasing: bytes[contentStart..<contentEnd]), as: UTF8.self)
                    }
                    return try decodeEscapedString(start: contentStart, end: contentEnd)
                }
                if b < 0x20 { throw CompanionIPCError.invalidFrame }
                if b == 92 {
                    hasEscape = true
                    index += 1
                    try skipEscapeTail()
                } else {
                    index += 1
                }
            }
            throw CompanionIPCError.invalidFrame
        }

        mutating func skipString(requireCanonicalBase64: Bool = false) throws {
            whitespace()
            guard index < bytes.count, bytes[index] == 34 else { throw CompanionIPCError.invalidFrame }
            index += 1
            let contentStart = index
            let n = bytes.count
            if requireCanonicalBase64 {
                while index < n {
                    let b = bytes[index]
                    if b == 34 {
                        let contentEnd = index
                        index += 1
                        guard StrictCompanionJSON.isCanonicalBase64Bytes(bytes, start: contentStart, end: contentEnd) else {
                            throw CompanionIPCError.invalidFrame
                        }
                        return
                    }
                    if b < 0x20 || b == 92 { throw CompanionIPCError.invalidFrame }
                    index += 1
                }
                throw CompanionIPCError.invalidFrame
            }
            while index < n {
                let b = bytes[index]
                if b == 34 { index += 1; return }
                if b < 0x20 { throw CompanionIPCError.invalidFrame }
                if b == 92 {
                    index += 1
                    try skipEscapeTail()
                } else {
                    index += 1
                }
            }
            throw CompanionIPCError.invalidFrame
        }

        private mutating func skipEscapeTail() throws {
            guard index < bytes.count else { throw CompanionIPCError.invalidFrame }
            let esc = bytes[index]
            index += 1
            switch esc {
            case 34, 92, 47, 98, 102, 110, 114, 116: // " \ / b f n r t
                return
            case 117: // u
                let unit = try readHex4()
                if (0xD800...0xDBFF).contains(unit) {
                    guard index + 2 <= bytes.count, bytes[index] == 92, bytes[index + 1] == 117 else {
                        throw CompanionIPCError.invalidFrame
                    }
                    index += 2
                    let low = try readHex4()
                    guard (0xDC00...0xDFFF).contains(low) else { throw CompanionIPCError.invalidFrame }
                } else if (0xDC00...0xDFFF).contains(unit) {
                    throw CompanionIPCError.invalidFrame
                }
            default:
                throw CompanionIPCError.invalidFrame
            }
        }

        private mutating func readHex4() throws -> UInt16 {
            guard index + 4 <= bytes.count else { throw CompanionIPCError.invalidFrame }
            var value: UInt16 = 0
            for offset in 0..<4 {
                let b = bytes[index + offset]
                let digit: UInt16
                switch b {
                case 48...57: digit = UInt16(b - 48)
                case 65...70: digit = UInt16(b - 55)
                case 97...102: digit = UInt16(b - 87)
                default: throw CompanionIPCError.invalidFrame
                }
                value = (value << 4) | digit
            }
            index += 4
            return value
        }

        private func decodeEscapedString(start: Int, end: Int) throws -> String {
            var out: [UInt8] = []
            out.reserveCapacity(end - start)
            var i = start
            while i < end {
                let b = bytes[i]
                if b != 92 {
                    out.append(b)
                    i += 1
                    continue
                }
                i += 1
                guard i < end else { throw CompanionIPCError.invalidFrame }
                let esc = bytes[i]
                i += 1
                switch esc {
                case 34: out.append(34)
                case 92: out.append(92)
                case 47: out.append(47)
                case 98: out.append(8)
                case 102: out.append(12)
                case 110: out.append(10)
                case 114: out.append(13)
                case 116: out.append(9)
                case 117:
                    let high = try parseHex4(at: i, limit: end)
                    i += 4
                    let scalarValue: UInt32
                    if (0xD800...0xDBFF).contains(high) {
                        guard i + 6 <= end, bytes[i] == 92, bytes[i + 1] == 117 else {
                            throw CompanionIPCError.invalidFrame
                        }
                        let low = try parseHex4(at: i + 2, limit: end)
                        i += 6
                        guard (0xDC00...0xDFFF).contains(low) else { throw CompanionIPCError.invalidFrame }
                        scalarValue = 0x10000 + ((UInt32(high) - 0xD800) << 10) + (UInt32(low) - 0xDC00)
                    } else if (0xDC00...0xDFFF).contains(high) {
                        throw CompanionIPCError.invalidFrame
                    } else {
                        scalarValue = UInt32(high)
                    }
                    guard let scalar = UnicodeScalar(scalarValue) else { throw CompanionIPCError.invalidFrame }
                    out.append(contentsOf: String(scalar).utf8)
                default:
                    throw CompanionIPCError.invalidFrame
                }
            }
            return String(decoding: out, as: UTF8.self)
        }

        private func parseHex4(at pos: Int, limit: Int) throws -> UInt16 {
            guard pos + 4 <= limit else { throw CompanionIPCError.invalidFrame }
            var value: UInt16 = 0
            for offset in 0..<4 {
                let b = bytes[pos + offset]
                let digit: UInt16
                switch b {
                case 48...57: digit = UInt16(b - 48)
                case 65...70: digit = UInt16(b - 55)
                case 97...102: digit = UInt16(b - 87)
                default: throw CompanionIPCError.invalidFrame
                }
                value = (value << 4) | digit
            }
            return value
        }

        mutating func object(depth: Int) throws -> Set<String> {
            guard depth <= CompanionIPCLimits.maximumDepth else { throw CompanionIPCError.invalidFrame }
            try expect(123)
            whitespace()
            var keys = Set<String>()
            if index < bytes.count && bytes[index] == 125 { index += 1; return keys }
            while index < bytes.count {
                let key = try readKeyString()
                guard keys.insert(key).inserted else { throw CompanionIPCError.invalidFrame }
                try expect(58)
                if depth == 0 && canonicalBase64Keys.contains(key) {
                    try validateCanonicalBase64Field(nullable: nullableBase64Keys.contains(key))
                } else {
                    try value(depth: depth + 1)
                }
                whitespace()
                if index < bytes.count && bytes[index] == 125 { index += 1; return keys }
                try expect(44)
            }
            throw CompanionIPCError.invalidFrame
        }

        private mutating func validateCanonicalBase64Field(nullable: Bool) throws {
            whitespace()
            guard index < bytes.count else { throw CompanionIPCError.invalidFrame }
            if nullable && bytes[index] == 110 { // 'n' -> null
                try expectLiteral(110, 117, 108, 108)
                return
            }
            try skipString(requireCanonicalBase64: true)
        }

        mutating func value(depth: Int) throws {
            guard depth <= CompanionIPCLimits.maximumDepth else { throw CompanionIPCError.invalidFrame }
            whitespace()
            guard index < bytes.count else { throw CompanionIPCError.invalidFrame }
            switch bytes[index] {
            case 123: // '{'
                _ = try object(depth: depth)
            case 34: // '"'
                try skipString()
            case 91: // '['
                index += 1
                whitespace()
                if index < bytes.count && bytes[index] == 93 { index += 1; return }
                while index < bytes.count {
                    try value(depth: depth + 1)
                    whitespace()
                    if index < bytes.count && bytes[index] == 93 { index += 1; return }
                    try expect(44)
                }
                throw CompanionIPCError.invalidFrame
            case 116: // 't' -> true
                try expectLiteral(116, 114, 117, 101)
            case 102: // 'f' -> false
                try expectLiteral5(102, 97, 108, 115, 101)
            case 110: // 'n' -> null
                try expectLiteral(110, 117, 108, 108)
            case 45, 48...57: // '-' or '0'-'9'
                try scanNumber()
            default:
                throw CompanionIPCError.invalidFrame
            }
        }

        private mutating func expectLiteral(_ b0: UInt8, _ b1: UInt8, _ b2: UInt8, _ b3: UInt8) throws {
            guard index + 4 <= bytes.count,
                  bytes[index] == b0, bytes[index + 1] == b1,
                  bytes[index + 2] == b2, bytes[index + 3] == b3 else {
                throw CompanionIPCError.invalidFrame
            }
            index += 4
        }

        private mutating func expectLiteral5(_ b0: UInt8, _ b1: UInt8, _ b2: UInt8, _ b3: UInt8, _ b4: UInt8) throws {
            guard index + 5 <= bytes.count,
                  bytes[index] == b0, bytes[index + 1] == b1,
                  bytes[index + 2] == b2, bytes[index + 3] == b3, bytes[index + 4] == b4 else {
                throw CompanionIPCError.invalidFrame
            }
            index += 5
        }

        private mutating func scanNumber() throws {
            let n = bytes.count
            if index < n && bytes[index] == 45 { index += 1 }
            guard index < n else { throw CompanionIPCError.invalidFrame }
            let first = bytes[index]
            if first == 48 { // '0'
                index += 1
                if index < n && (48...57).contains(bytes[index]) {
                    throw CompanionIPCError.invalidFrame // leading zero rejected
                }
            } else if (49...57).contains(first) {
                index += 1
                while index < n && (48...57).contains(bytes[index]) { index += 1 }
            } else {
                throw CompanionIPCError.invalidFrame
            }
            if index < n && bytes[index] == 46 { // '.'
                index += 1
                let fracStart = index
                while index < n && (48...57).contains(bytes[index]) { index += 1 }
                guard index > fracStart else { throw CompanionIPCError.invalidFrame }
            }
            if index < n && (bytes[index] == 101 || bytes[index] == 69) { // 'e' or 'E'
                index += 1
                if index < n && (bytes[index] == 43 || bytes[index] == 45) { index += 1 }
                let expStart = index
                while index < n && (48...57).contains(bytes[index]) { index += 1 }
                guard index > expStart else { throw CompanionIPCError.invalidFrame }
            }
        }
    }
}
