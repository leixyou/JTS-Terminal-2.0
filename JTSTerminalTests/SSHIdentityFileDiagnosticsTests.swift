//
//  SSHIdentityFileDiagnosticsTests.swift
//  JTSTerminalTests
//
//  Created on 2026/11/2.
//

import Foundation
import Testing
@testable import JTSTerminal

/// OpenSSH ignores a group/world-readable private key and only reports it after
/// the handshake. These tests pin the local pre-flight that turns that opaque
/// `Permission denied (publickey)` into a repairable diagnosis.
@Suite("SSH identity file diagnostics")
struct SSHIdentityFileDiagnosticsTests {
    private func makeKeyFile(
        name: String = "aws-kp.pem",
        contents: String = """
        -----BEGIN OPENSSH PRIVATE KEY-----
        not-a-real-key
        -----END OPENSSH PRIVATE KEY-----
        """,
        permissions: Int = 0o600
    ) throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("jts-identity-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true
        )
        let url = directory.appendingPathComponent(name)
        try contents.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.posixPermissions: permissions],
            ofItemAtPath: url.path
        )
        return url
    }

    @Test("An empty -i value is not a problem: ssh keeps its own defaults")
    func emptyPathIsNotConfigured() {
        let inspection = SSHIdentityFileInspector.inspect(storedPath: "   ")
        #expect(inspection.status == .notConfigured)
        #expect(!inspection.blocksKeyAuthentication)
        #expect(!inspection.canRepairPermissions)
    }

    @Test("A missing path is blocking and names the expanded location")
    func missingFileIsBlocking() {
        let path = FileManager.default.temporaryDirectory
            .appendingPathComponent("jts-missing-\(UUID().uuidString).pem")
            .path
        let inspection = SSHIdentityFileInspector.inspect(storedPath: path)
        #expect(inspection.status == .notFound)
        #expect(inspection.blocksKeyAuthentication)
        #expect(inspection.expandedPath == path)
    }

    @Test("A directory cannot be used as a key")
    func directoryIsNotARegularFile() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("jts-identity-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true
        )
        let inspection = SSHIdentityFileInspector.inspect(storedPath: directory.path)
        #expect(inspection.status == .notARegularFile)
        #expect(inspection.blocksKeyAuthentication)
    }

    @Test("A browser-downloaded 0644 AWS .pem is exactly the blocking case")
    func browserDownloadPermissionsAreFlagged() throws {
        let url = try makeKeyFile(permissions: 0o644)
        let inspection = SSHIdentityFileInspector.inspect(storedPath: url.path)
        #expect(inspection.status == .permissionsTooOpen(octal: "0644", wrongOwner: false))
        #expect(inspection.blocksKeyAuthentication)
        #expect(inspection.canRepairPermissions)
    }

    @Test("A group-readable key is flagged even when the owner bits are correct")
    func groupReadableIsFlagged() throws {
        let url = try makeKeyFile(permissions: 0o640)
        let inspection = SSHIdentityFileInspector.inspect(storedPath: url.path)
        #expect(inspection.status == .permissionsTooOpen(octal: "0640", wrongOwner: false))
    }

    @Test("A 0600 OpenSSH key is ready and does not block key authentication")
    func ownerOnlyOpenSSHKeyIsReady() throws {
        let url = try makeKeyFile()
        let inspection = SSHIdentityFileInspector.inspect(storedPath: url.path)
        #expect(inspection.status == .ready)
        #expect(!inspection.blocksKeyAuthentication)
        #expect(!inspection.canRepairPermissions)
    }

    @Test("PEM RSA headers are accepted")
    func rsaPEMIsReady() throws {
        let url = try makeKeyFile(contents: """
        -----BEGIN RSA PRIVATE KEY-----
        not-a-real-key
        -----END RSA PRIVATE KEY-----
        """)
        #expect(SSHIdentityFileInspector.inspect(storedPath: url.path).status == .ready)
    }

    @Test("A PuTTY .ppk is reported as unconvertible by ssh itself")
    func puttyFormatIsFlagged() throws {
        let url = try makeKeyFile(
            name: "aws-kp.ppk",
            contents: """
            PuTTY-User-Key-File-3: ssh-rsa
            Encryption: none
            """
        )
        let inspection = SSHIdentityFileInspector.inspect(storedPath: url.path)
        #expect(inspection.status == .puttyFormat)
        #expect(inspection.blocksKeyAuthentication)
    }

    @Test("A public key or arbitrary text is not a usable private key")
    func unsupportedFormatIsFlagged() throws {
        let url = try makeKeyFile(contents: "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIexample")
        let inspection = SSHIdentityFileInspector.inspect(storedPath: url.path)
        #expect(inspection.status == .unsupportedFormat)
        #expect(inspection.blocksKeyAuthentication)
    }

    @Test("Restricting permissions makes a 0644 key usable without touching its bytes")
    func repairRestrictsToOwnerOnly() throws {
        let url = try makeKeyFile(permissions: 0o644)
        let before = try String(contentsOf: url, encoding: .utf8)

        let previous = try SSHIdentityFilePermissionRepair.restrictToOwnerOnly(
            storedPath: url.path
        )
        #expect(previous == 0o644)

        let after = try String(contentsOf: url, encoding: .utf8)
        #expect(after == before, "repair must only change the mode")

        let permissions = try FileManager.default
            .attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber
        #expect(permissions?.intValue == 0o600)
        #expect(SSHIdentityFileInspector.inspect(storedPath: url.path).status == .ready)
    }

    @Test("Tilde and $HOME prefixes resolve against the supplied home directory")
    func homePrefixesResolve() {
        let home = URL(fileURLWithPath: "/Users/fixture")
        #expect(
            SSHIdentityFileInspector.expand("~/Downloads/kp.pem", homeDirectory: home)
                == "/Users/fixture/Downloads/kp.pem"
        )
        #expect(
            SSHIdentityFileInspector.expand("$HOME/.ssh/id_ed25519", homeDirectory: home)
                == "/Users/fixture/.ssh/id_ed25519"
        )
        #expect(
            SSHIdentityFileInspector.expand("/absolute/kp.pem", homeDirectory: home)
                == "/absolute/kp.pem"
        )
    }

    @Test("A profile path with ~ is inspected through its expanded form")
    func storedTildePathIsExpandedBeforeInspection() {
        let home = URL(fileURLWithPath: "/Users/fixture")
        let inspection = SSHIdentityFileInspector.inspect(
            storedPath: "~/Downloads/does-not-exist.pem",
            homeDirectory: home,
            attributes: { _ in nil }
        )
        #expect(inspection.status == .notFound)
        #expect(inspection.storedPath == "~/Downloads/does-not-exist.pem")
        #expect(inspection.expandedPath == "/Users/fixture/Downloads/does-not-exist.pem")
    }
}
