import Foundation
import Testing
@testable import JTSTerminal

struct LocalShellSandboxGuideTests {
    @Test func appSandboxRuntimeDetectsContainerEnvironmentAndEntitlementFallback() {
        #expect(AppSandboxRuntime.isSandboxed(
            environment: ["APP_SANDBOX_CONTAINER_ID": "com.lljts.JTSTerminal"]
        ))
        #expect(!AppSandboxRuntime.isSandboxed(environment: [:]))
        #expect(!AppSandboxRuntime.isSandboxed(environment: ["APP_SANDBOX_CONTAINER_ID": "   "]))
        #expect(AppSandboxRuntime.isSandboxed(environment: [:], entitlementValue: true))
        #expect(!AppSandboxRuntime.isSandboxed(environment: [:], entitlementValue: false))
    }

    @Test @MainActor func distributionChannelLabelReflectsSandboxState() {
        #expect(AppSandboxRuntime.distributionChannelLabel(language: .english, isSandboxed: true) == "App Store (Sandboxed)")
        #expect(AppSandboxRuntime.distributionChannelLabel(language: .simplifiedChinese, isSandboxed: true) == "App Store（沙盒版）")
        #expect(AppSandboxRuntime.distributionChannelLabel(language: .english, isSandboxed: false) == "Direct (Full Local Access)")
        #expect(AppSandboxRuntime.distributionChannelLabel(language: .simplifiedChinese, isSandboxed: false) == "直装版（非沙盒完整权限）")
    }

    @Test @MainActor func localMacSSHGuideDetectsAndReusesExistingLoopbackProfiles() {
        #expect(LocalMacSSHGuide.isLoopbackHost("127.0.0.1"))
        #expect(LocalMacSSHGuide.isLoopbackHost(" localhost "))
        #expect(LocalMacSSHGuide.isLoopbackHost("::1"))
        #expect(!LocalMacSSHGuide.isLoopbackHost("192.168.1.10"))
        #expect(!LocalMacSSHGuide.isLoopbackHost(""))

        let remoteSSH = RemoteSession(name: "Prod", host: "10.0.0.5", username: "alice", connectionType: .ssh)
        let localShell = RemoteSession(name: "Local", host: "127.0.0.1", username: "alice", connectionType: .localShell)
        let otherUserLoopback = RemoteSession(name: "Local Root", host: "localhost", username: "root", connectionType: .ssh)
        let matchingUserLoopback = RemoteSession(name: "My Mac", host: "127.0.0.1", username: "alice", connectionType: .ssh)

        #expect(!LocalMacSSHGuide.isLoopbackSSH(remoteSSH))
        #expect(!LocalMacSSHGuide.isLoopbackSSH(localShell))
        #expect(LocalMacSSHGuide.isLoopbackSSH(otherUserLoopback))
        #expect(LocalMacSSHGuide.isLoopbackSSH(matchingUserLoopback))

        let chosen = LocalMacSSHGuide.existingLocalSSHSession(
            in: [remoteSSH, localShell, otherUserLoopback, matchingUserLoopback],
            username: "alice"
        )
        #expect(chosen?.name == "My Mac")

        let fallback = LocalMacSSHGuide.existingLocalSSHSession(
            in: [remoteSSH, localShell, otherUserLoopback],
            username: "alice"
        )
        #expect(fallback?.name == "Local Root")

        #expect(LocalMacSSHGuide.existingLocalSSHSession(in: [remoteSSH, localShell], username: "alice") == nil)
    }

    @Test @MainActor func localMacSSHGuideCreatesLeastPrivilegeLoopbackSession() {
        let englishSession = LocalMacSSHGuide.makeLocalSSHSession(language: .english, username: "alice")
        #expect(englishSession.name == "This Mac (SSH)")
        #expect(englishSession.host == "127.0.0.1")
        #expect(englishSession.port == 22)
        #expect(englishSession.username == "alice")
        #expect(englishSession.connectionType == .ssh)
        #expect(!englishSession.mcpEnabled)

        let chineseSession = LocalMacSSHGuide.makeLocalSSHSession(language: .simplifiedChinese, username: "bob")
        #expect(chineseSession.name == "本机 Mac (SSH)")
        #expect(chineseSession.host == "127.0.0.1")
        #expect(chineseSession.username == "bob")
    }

    @Test func directEditionAllowsCustomSSHAgentSocketsAndNativeZshJobControl() {
        let onePasswordSock = "/Users/example/Library/Group Containers/2BUA8C4S2C.com.1password/t/agent.sock"
        #expect(
            SSHAgentSandboxPolicy.availability(
                environment: ["SSH_AUTH_SOCK": onePasswordSock],
                isSandboxed: true
            ) == .blockedBySandbox(socketPath: onePasswordSock)
        )
        #expect(
            SSHAgentSandboxPolicy.availability(
                environment: ["SSH_AUTH_SOCK": onePasswordSock],
                isSandboxed: false
            ) == .directAgent(socketPath: onePasswordSock)
        )

        #expect(
            LocalShellLaunchConfiguration.resolved(
                environment: ["SHELL": "/bin/zsh"],
                isSandboxed: true
            ).arguments == ["+m", "-i"]
        )
        #expect(
            LocalShellLaunchConfiguration.resolved(
                environment: ["SHELL": "/bin/zsh"],
                isSandboxed: false
            ).arguments == ["-i"]
        )
    }

    @Test func directEditionAllowsLocalTransferAndIdentityPathsWithoutBookmarks() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("direct-transfer-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        try PrivateFileSecurity.secureDirectory(at: root)

        let broken = root.appendingPathComponent("broken.json")
        try Data("corrupt".utf8).write(to: broken)
        try PrivateFileSecurity.securePrivateFile(at: broken)

        let directStore = LocalTransferAccessStore(directory: root, isSandboxed: false)
        let arbitraryPath = URL(fileURLWithPath: "/Users/example/Projects/secret.bin")
        let lease = try directStore.beginAccess(to: arbitraryPath)
        lease.stop()

        let suiteName = "LocalShellSandboxGuideTests.identity.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        #expect(SSHIdentityFileAccess.hasStoredAccess(for: "~/.ssh/id_ed25519", defaults: defaults, isSandboxed: false))
        #expect(!SSHIdentityFileAccess.hasStoredAccess(for: "~/.ssh/id_ed25519", defaults: defaults, isSandboxed: true))
    }
}
