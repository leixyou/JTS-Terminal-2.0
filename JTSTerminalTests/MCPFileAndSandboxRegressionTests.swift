import Foundation
import SwiftData
import Testing
@testable import JTSTerminal

struct MCPFileAndSandboxRegressionTests {
    @MainActor
    @Test func writeFileAllowsEmptyContentAndPreservesLeadingTrailingWhitespace() async throws {
        let container = try ModelContainerFactory.makeContainer(isStoredInMemoryOnly: true)
        let context = ModelContext(container)
        let session = RemoteSession(name: "Files", host: "files.example.com", username: "ubuntu")
        session.mcpEnabled = true
        session.mcpAlias = "files"
        context.insert(session)
        try context.save()

        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("jts-write-regression-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try PrivateFileSecurity.secureDirectory(at: root)
        let grantStore = RemoteClientGrantStore(storageURL: root.appendingPathComponent("grants.json"))
        let registration = MCPClientRegistrationRecord(
            registrationID: "test-reg-write",
            configurationKey: "gemini-desktop",
            clientLabel: "Gemini Desktop",
            createdAt: Date()
        )

        var recordedInputs: [String] = []
        let remoteRunner = MCPRemoteCommandRunner { _, _, standardInput, _ in
            recordedInputs.append(standardInput ?? "")
            return CommandResult(
                command: "ssh",
                exitCode: 0,
                standardOutput: #"{"written":true}"#,
                standardError: ""
            )
        }
        let server = MCPStdioServer(
            modelContext: context,
            guiLauncher: .disabled,
            remoteRunner: remoteRunner,
            remoteGrantStore: grantStore,
            clientRegistration: registration
        )

        let emptyReq = try JSONSerialization.data(withJSONObject: [
            "jsonrpc": "2.0",
            "id": 1,
            "method": "tools/call",
            "params": [
                "name": "jts_write_file",
                "arguments": [
                    "server": "files",
                    "path": "/srv/.gitkeep",
                    "content": ""
                ]
            ]
        ])
        let emptyResp = try #require(await server.handleJSONRPCData(emptyReq))
        let emptyObj = try #require(JSONSerialization.jsonObject(with: emptyResp) as? [String: Any])
        #expect(emptyObj["error"] == nil)
        #expect(recordedInputs.last == "")

        let whitespaceContent = "  indented line\nsecond line\n\n"
        let wsReq = try JSONSerialization.data(withJSONObject: [
            "jsonrpc": "2.0",
            "id": 2,
            "method": "tools/call",
            "params": [
                "name": "jts_write_file",
                "arguments": [
                    "server": "files",
                    "path": "/srv/config.yml",
                    "content": whitespaceContent
                ]
            ]
        ])
        let wsResp = try #require(await server.handleJSONRPCData(wsReq))
        let wsObj = try #require(JSONSerialization.jsonObject(with: wsResp) as? [String: Any])
        #expect(wsObj["error"] == nil)
        let lastBase64 = try #require(recordedInputs.last)
        let decoded = try #require(Data(base64Encoded: lastBase64))
        #expect(String(decoding: decoded, as: UTF8.self) == whitespaceContent)

        let badEncReq = try JSONSerialization.data(withJSONObject: [
            "jsonrpc": "2.0",
            "id": 3,
            "method": "tools/call",
            "params": [
                "name": "jts_write_file",
                "arguments": [
                    "server": "files",
                    "path": "/srv/bad.txt",
                    "content": "abc",
                    "encoding": "hex"
                ]
            ]
        ])
        let badEncResp = try #require(await server.handleJSONRPCData(badEncReq))
        let badEncObj = try #require(JSONSerialization.jsonObject(with: badEncResp) as? [String: Any])
        #expect(badEncObj["error"] != nil)
    }

    @Test func writeFileCommandPreservesExistingModeAndAppliesUmaskForNewFiles() {
        let implicitMode = SSHCommandBuilder.writeFileCommand(
            path: "/srv/deploy.sh",
            createParents: true,
            mode: nil
        )
        #expect(implicitMode.contains("existing_stat = os.lstat(path)"))
        #expect(implicitMode.contains("stat.S_ISREG(existing_stat.st_mode)"))
        #expect(implicitMode.contains("elif existing_mode is not None:"))
        #expect(implicitMode.contains("os.chmod(temp_path, existing_mode)"))
        #expect(implicitMode.contains("current_umask = os.umask(0)"))
        #expect(implicitMode.contains("os.chmod(temp_path, 0o666 & ~current_umask)"))
        #expect(implicitMode.contains("os.replace(temp_path, path)"))

        let explicitMode = SSHCommandBuilder.writeFileCommand(
            path: "/srv/secret.env",
            createParents: false,
            mode: "0600"
        )
        #expect(explicitMode.contains("'0600'"))
        #expect(explicitMode.contains("os.chmod(temp_path, int(mode, 8))"))
    }

    @Test func localTransferAccessStoreMatchesSymlinkedAncestorAndBlocksEscape() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("jts-symlink-grant-\(UUID().uuidString)", isDirectory: true)
        let storeDir = root.appendingPathComponent("store", isDirectory: true)
        let realFolder = root.appendingPathComponent("real-folder", isDirectory: true)
        let aliasFolder = root.appendingPathComponent("alias-folder")
        let outsideFolder = root.appendingPathComponent("outside", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        try FileManager.default.createDirectory(at: realFolder, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outsideFolder, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: aliasFolder, withDestinationURL: realFolder)
        let escapingLink = realFolder.appendingPathComponent("escape")
        try FileManager.default.createSymbolicLink(at: escapingLink, withDestinationURL: outsideFolder)

        let store = LocalTransferAccessStore(directory: storeDir, isSandboxed: true)
        try store.authorize(realFolder)

        let aliasTarget = aliasFolder.appendingPathComponent("nested.txt")
        let lease = try store.beginAccess(to: aliasTarget)
        lease.stop()

        let escapedTarget = escapingLink.appendingPathComponent("secret.txt")
        #expect(throws: LocalTransferAccessRequired.self) {
            _ = try store.beginAccess(to: escapedTarget)
        }
    }

    @Test func sftpFailureRecognizerCatchesResumeAndSavedPasswordErrors() {
        let cases = [
            #"resume "/tmp/src.txt": destination file same size or larger"#,
            #"Unable to resume download of "/tmp/dst.txt": local file is larger than remote"#,
            #"dest open "/srv/missing/a.txt": No such file or directory"#,
            #"remote open("/srv/locked"): Permission denied"#,
            #"Invalid command."#,
            #"Cannot upload directory: Is a directory"#,
            #"Couldn't create directory: File exists"#,
        ]
        for stderrLine in cases {
            let result = CommandResult(
                command: "/usr/bin/sftp",
                exitCode: 0,
                standardOutput: "",
                standardError: stderrLine
            )
            let normalized = RemoteSFTPTransport.resultByRecognizingSFTPFailureOutput(result)
            #expect(!normalized.succeeded, "Expected SFTP failure recognition for: \(stderrLine)")
        }
    }

    @MainActor
    @Test func remoteTildePathsExpandSafelyInExecMkdirRenameAndRemove() async throws {
        #expect(SSHCommandBuilder.shellQuoteRemotePath("~") == "\"$HOME\"")
        #expect(SSHCommandBuilder.shellQuoteRemotePath("~/") == "\"$HOME\"")
        #expect(SSHCommandBuilder.shellQuoteRemotePath("~/my dir/it's.txt") == "\"$HOME\"/'my dir/it'\\''s.txt'")
        #expect(SSHCommandBuilder.shellQuoteRemotePath("/srv/data") == "'/srv/data'")

        let container = try ModelContainerFactory.makeContainer(isStoredInMemoryOnly: true)
        let context = ModelContext(container)
        let session = RemoteSession(name: "Box", host: "box.example.com", username: "ubuntu")
        session.mcpEnabled = true
        session.mcpAlias = "box"
        context.insert(session)
        try context.save()

        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("jts-tilde-cmd-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try PrivateFileSecurity.secureDirectory(at: root)
        let grantStore = RemoteClientGrantStore(storageURL: root.appendingPathComponent("grants.json"))
        let registration = MCPClientRegistrationRecord(
            registrationID: "test-reg-tilde",
            configurationKey: "gemini-desktop",
            clientLabel: "Gemini Desktop",
            createdAt: Date()
        )

        var commands: [String] = []
        let remoteRunner = MCPRemoteCommandRunner { _, command, _, _ in
            commands.append(command)
            return CommandResult(command: "ssh", exitCode: 0, standardOutput: "ok", standardError: "")
        }
        let server = MCPStdioServer(
            modelContext: context,
            guiLauncher: .disabled,
            remoteRunner: remoteRunner,
            remoteGrantStore: grantStore,
            clientRegistration: registration
        )

        func invoke(_ name: String, _ args: [String: Any]) async throws {
            let data = try JSONSerialization.data(withJSONObject: [
                "jsonrpc": "2.0",
                "id": UUID().uuidString,
                "method": "tools/call",
                "params": ["name": name, "arguments": args]
            ])
            let response = try #require(await server.handleJSONRPCData(data))
            let obj = try #require(JSONSerialization.jsonObject(with: response) as? [String: Any])
            #expect(obj["error"] == nil)
        }

        try await invoke("jts_exec", ["server": "box", "command": "ls", "cwd": "~/project"])
        #expect(commands.last == #"cd -- "$HOME"/'project' && ls"#)

        try await invoke("jts_mkdir", ["server": "box", "path": "~/new dir", "parents": true])
        #expect(commands.last == #"mkdir -p -- "$HOME"/'new dir'"#)

        try await invoke("jts_rename", ["server": "box", "from": "~/a.txt", "to": "~/b.txt"])
        #expect(commands.last == #"mv -- "$HOME"/'a.txt' "$HOME"/'b.txt'"#)

        try await invoke("jts_remove", ["server": "box", "path": "~/link"])
        #expect(commands.last == #"if [ -d "$HOME"/'link' ] && [ ! -L "$HOME"/'link' ]; then rmdir -- "$HOME"/'link'; else rm -- "$HOME"/'link'; fi"#)
    }

    @Test func accountHomeTildeExpansionNeverTargetsSandboxContainer() {
        let accountHome = MCPClientHostEnvironment.accountHomeDirectory().path
        #expect(!accountHome.contains("/Library/Containers/"))
        #expect(MCPClientHostEnvironment.expandingTilde(in: "~/Downloads/a.bin") == "\(accountHome)/Downloads/a.bin")
        #expect(SSHCommandBuilder.expandedHomePath("~/.ssh/id_ed25519") == "\(accountHome)/.ssh/id_ed25519")
        #expect(SSHIdentityFileAccess.storageKey(for: "~/.ssh/id_ed25519") == "\(accountHome)/.ssh/id_ed25519")
        #expect(SSHIdentityFileInspector.expand("~/.ssh/id_ed25519") == "\(accountHome)/.ssh/id_ed25519")
    }

    @Test func processExecutorHandlesLargeStdinAndEarlyExitWithoutDeadlockOrCrash() async throws {
        let executor = ProcessExecutor()

        // 1. >128KB payload (larger than macOS 64KB pipe buffer) completes cleanly.
        let largePayload = String(repeating: "A", count: 160_000)
        let wcResult = try await executor.run(
            executable: "/usr/bin/wc",
            arguments: ["-c"],
            standardInput: largePayload,
            timeoutSeconds: 15
        )
        #expect(wcResult.succeeded)
        #expect(wcResult.standardOutput.trimmingCharacters(in: .whitespacesAndNewlines) == "160000")

        // 2. Child exits immediately without reading stdin -> EPIPE must not crash the process.
        let earlyExitResult = try await executor.run(
            executable: "/usr/bin/false",
            arguments: [],
            standardInput: largePayload,
            timeoutSeconds: 15
        )
        #expect(earlyExitResult.exitCode == 1)
    }
}
