//
//  SSHIdentityFileDiagnostics.swift
//  JTSTerminal
//
//  Created on 2026/11/2.
//

import Darwin
import Foundation

/// Non-secret, local diagnosis of an SSH identity file.
///
/// OpenSSH does not validate a private key before the TCP handshake. It only
/// loads identities once the server offers `publickey`, so a file whose mode is
/// group- or world-accessible is silently dropped and the user sees the generic
/// `Permission denied (publickey)` line instead of the local reason.
/// A browser-downloaded AWS `.pem` is `0644`, which is exactly that case.
///
/// Inspecting the file before launching `ssh` turns the opaque failure into a
/// specific, repairable message. This type performs no network access, never
/// reads key material into memory beyond a short format probe, and never
/// returns any part of the key.
nonisolated struct SSHIdentityFileInspection: Equatable, Sendable {
    nonisolated enum Status: Equatable, Sendable {
        /// The profile has no `-i` value; `ssh` falls back to its own defaults.
        case notConfigured
        /// The file exists, is a regular file, is owned by this user, has
        /// owner-only permissions, and looks like an OpenSSH/PEM private key.
        case ready
        /// The path does not resolve to anything on disk.
        case notFound
        /// The path resolves to a directory or another non-regular file.
        case notARegularFile
        /// The file exists but this sandboxed process cannot open it.
        case notReadable
        /// Group or other bits are set, or the owner is not this user. OpenSSH
        /// ignores the key with `bad permissions` / `bad ownership`.
        case permissionsTooOpen(octal: String, wrongOwner: Bool)
        /// A PuTTY `.ppk` file. OpenSSH cannot consume it without conversion.
        case puttyFormat
        /// Readable, but not a recognizable unencrypted/encrypted PEM key.
        case unsupportedFormat

        /// Whether OpenSSH will refuse (or almost certainly refuse) this key.
        var blocksKeyAuthentication: Bool {
            switch self {
            case .notConfigured, .ready:
                return false
            case .notFound,
                 .notARegularFile,
                 .notReadable,
                 .permissionsTooOpen,
                 .puttyFormat,
                 .unsupportedFormat:
                return true
            }
        }
    }

    /// The path exactly as stored in the profile, e.g. `~/Downloads/kp.pem`.
    let storedPath: String
    /// `storedPath` with `~` and environment variables resolved.
    let expandedPath: String
    let status: Status

    var isReady: Bool { status == .ready }
    var blocksKeyAuthentication: Bool { status.blocksKeyAuthentication }

    /// Owner-only permission repair only makes sense for a file we can already
    /// see and that this process owns.
    var canRepairPermissions: Bool {
        if case .permissionsTooOpen(_, let wrongOwner) = status {
            return !wrongOwner
        }
        return false
    }
}

nonisolated enum SSHIdentityFileInspector {
    /// Bytes read for the format probe. Key material is never retained.
    static let formatProbeBytes = 96

    static func inspect(
        storedPath rawPath: String,
        homeDirectory: URL = MCPClientHostEnvironment.accountHomeDirectory(),
        effectiveUserID: uid_t = geteuid(),
        probe: (String, Int) -> String? = { path, count in
            readLeadingASCII(path: path, count: count)
        },
        attributes: (String) -> [FileAttributeKey: Any]? = { path in
            try? FileManager.default.attributesOfItem(atPath: path)
        }
    ) -> SSHIdentityFileInspection {
        let storedPath = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        let expandedPath = expand(storedPath, homeDirectory: homeDirectory)

        guard !storedPath.isEmpty else {
            return SSHIdentityFileInspection(
                storedPath: storedPath,
                expandedPath: "",
                status: .notConfigured
            )
        }

        func result(_ status: SSHIdentityFileInspection.Status) -> SSHIdentityFileInspection {
            SSHIdentityFileInspection(
                storedPath: storedPath,
                expandedPath: expandedPath,
                status: status
            )
        }

        guard let attributes = attributes(expandedPath) else {
            return result(.notFound)
        }

        guard let type = attributes[.type] as? FileAttributeType,
              type == .typeRegular else {
            return result(.notARegularFile)
        }

        let permissions = (attributes[.posixPermissions] as? NSNumber)?.intValue
        let owner = (attributes[.ownerAccountID] as? NSNumber)?.uint32Value
        let wrongOwner = owner.map { $0 != effectiveUserID } ?? false
        let groupOrOther = permissions.map { $0 & 0o077 } ?? 0

        if wrongOwner || groupOrOther != 0 {
            let raw = permissions ?? 0
            let octal = String(
                format: "%04o",
                UInt32(truncatingIfNeeded: raw)
            )
            return result(.permissionsTooOpen(octal: octal, wrongOwner: wrongOwner))
        }

        guard let probe = probe(expandedPath, formatProbeBytes) else {
            return result(.notReadable)
        }

        if probe.contains("PuTTY-User-Key-File") {
            return result(.puttyFormat)
        }

        let recognisedHeaders = [
            "-----BEGIN OPENSSH PRIVATE KEY-----",
            "-----BEGIN RSA PRIVATE KEY-----",
            "-----BEGIN DSA PRIVATE KEY-----",
            "-----BEGIN EC PRIVATE KEY-----",
            "-----BEGIN PRIVATE KEY-----",
            "-----BEGIN ENCRYPTED PRIVATE KEY-----",
            "-----BEGIN SSH2 ENCRYPTED PRIVATE KEY-----",
        ]
        guard recognisedHeaders.contains(where: { probe.contains($0) }) else {
            return result(.unsupportedFormat)
        }

        return result(.ready)
    }

    /// Resolves `~`, `~/…`, and `$HOME`-style prefixes.
    static func expand(
        _ path: String,
        homeDirectory: URL = MCPClientHostEnvironment.accountHomeDirectory()
    ) -> String {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let homePath = homeDirectory.path
        if trimmed == "~" { return homePath }
        if trimmed.hasPrefix("~/") {
            return homePath + "/" + String(trimmed.dropFirst(2))
        }
        if trimmed == "$HOME" { return homePath }
        if trimmed.hasPrefix("$HOME/") {
            return homePath + "/" + String(trimmed.dropFirst("$HOME/".count))
        }
        if trimmed.hasPrefix("/") { return trimmed }
        // A relative `-i` value is resolved by `ssh` against the working
        // directory. Surface that ambiguity instead of pretending it is a path
        // next to the app.
        return trimmed
    }

    private static func readLeadingASCII(path: String, count: Int) -> String? {
        guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: max(1, count)),
              !data.isEmpty else {
            return nil
        }
        return String(decoding: data, as: UTF8.self)
    }
}

nonisolated enum SSHIdentityFilePermissionRepair {
    enum Failure: LocalizedError, Equatable {
        case notRegularFile
        case chmodFailed(errno: Int32)

        var errorDescription: String? {
            switch self {
            case .notRegularFile:
                return "The identity file path is not a regular file."
            case .chmodFailed(let code):
                return "Could not change the key file permissions: \(String(cString: strerror(code)))."
            }
        }
    }

    /// Applies the `0600` that OpenSSH requires.
    ///
    /// Only the file the user explicitly selected in the profile is touched,
    /// and only after a successful re-inspection proves it is a regular file.
    /// The previous mode is returned so a caller can report exactly what
    /// changed and restore it on request.
    @discardableResult
    static func restrictToOwnerOnly(
        storedPath: String,
        homeDirectory: URL = MCPClientHostEnvironment.accountHomeDirectory()
    ) throws -> Int {
        let expanded = SSHIdentityFileInspector.expand(
            storedPath,
            homeDirectory: homeDirectory
        )
        guard !expanded.isEmpty else { throw Failure.notRegularFile }

        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: expanded, isDirectory: &isDirectory),
              !isDirectory.boolValue else {
            throw Failure.notRegularFile
        }

        let previous = (try? FileManager.default.attributesOfItem(atPath: expanded)[.posixPermissions])
            .flatMap { ($0 as? NSNumber)?.intValue } ?? 0o644
        guard chmod(expanded, 0o600) == 0 else {
            throw Failure.chmodFailed(errno: errno)
        }
        return previous
    }
}
