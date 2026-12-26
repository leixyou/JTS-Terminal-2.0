//
//  WorkspaceModeIsolationTests.swift
//  JTSTerminalTests
//

import Foundation
import SwiftData
import Testing
@testable import JTSTerminal

@MainActor
struct WorkspaceModeIsolationTests {
    @Test func humanTerminalsAreNeverExposedToMCPAutomationEvenWithPersistentControl() async throws {
        let container = try ModelContainerFactory.makeContainer(isStoredInMemoryOnly: true)
        let context = ModelContext(container)
        let session = RemoteSession(name: "VM-4-3", host: "43.128.136.89", username: "ubuntu")
        session.mcpEnabled = true
        session.mcpAlwaysAllowTerminalControl = true
        session.mcpAlias = "vm-4-3"
        context.insert(session)
        try context.save()

        let store = TerminalWorkspaceStore()
        let humanWS = store.humanWorkspace(for: session.persistentModelID, initialKind: .ssh)
        let humanPane = try #require(humanWS.selectedPane)
        let humanProcess = try #require(humanWS.processSession(for: humanPane))
        humanProcess.start(executable: "/bin/sh", arguments: [], label: "human interactive shell")
        humanProcess.setMCPControlEnabled(true)
        defer { humanProcess.stop() }

        #expect(humanProcess.isRunning)
        #expect(store.hasRunningHumanProcesses(for: session.persistentModelID))
        #expect(!store.hasRunningAIProcesses(for: session.persistentModelID))
        #expect(
            store.authorizedOpenTerminals(sessions: [session]).isEmpty,
            "Human interactive PTYs must never be exposed to MCP automation."
        )
    }

    @Test func mcpOpenTerminalCreatesIsolatedAIPTYWithoutTouchingHumanWorkspace() async throws {
        let container = try ModelContainerFactory.makeContainer(isStoredInMemoryOnly: true)
        let context = ModelContext(container)
        let profile = RemoteSession(name: "Local Dev", connectionType: .localShell)
        profile.mcpEnabled = true
        profile.mcpAlwaysAllowTerminalControl = true
        profile.mcpAlias = "local-dev"
        context.insert(profile)
        try context.save()

        let store = TerminalWorkspaceStore()
        let humanWS = store.humanWorkspace(for: profile.persistentModelID, initialKind: .localShell)
        let humanPane = try #require(humanWS.selectedPane)
        let humanProcess = try #require(humanWS.processSession(for: humanPane))
        humanProcess.start(executable: "/bin/sh", arguments: [], label: "human local shell")
        defer { store.stopAllProcesses() }

        let opened = try #require(store.openPreferredTerminal(for: profile))
        let aiProcess = opened.processSession

        #expect(store.navigationRequest?.sessionID == profile.persistentModelID)
        #expect(store.navigationRequest?.mode == .ai)
        #expect(opened.info.terminalID != humanPane.id.uuidString)
        #expect(aiProcess !== humanProcess)

        let mcpResult = try await aiProcess.runMCPCommand(
            command: "printf 'AI_ONLY_OUTPUT'",
            timeoutSeconds: 3,
            maxOutputBytes: 128
        )
        #expect(mcpResult.stdout == "AI_ONLY_OUTPUT")
        #expect(!humanProcess.transcript.contains("AI_ONLY_OUTPUT"))
        #expect(!humanProcess.transcript.contains("[JTS MCP"))

        // Multi-Exec broadcasts target only human terminals, never AI shells.
        let broadcastTargets = store.broadcastTargets(sessions: [profile])
        #expect(broadcastTargets.map(\.id) == [humanPane.id])

        // Pausing/stopping all AI processes leaves the human terminal running untouched.
        store.stopAllAIProcesses()
        #expect(!aiProcess.isRunning)
        #expect(humanProcess.isRunning)
        #expect(store.authorizedOpenTerminals(sessions: [profile]).isEmpty)
    }

    @Test func aiActivityStoreTracksLifecycleFiltersAndPreservesRunningOnClear() {
        let store = AIActivityStore()
        let cmdID = store.beginEvent(
            serverAlias: "VM-4-3",
            clientID: "claude-code@1.0",
            toolName: "jts_terminal_exec",
            summary: "id"
        )
        let runningID = store.beginEvent(
            serverAlias: "vm-4-3",
            clientID: "codex@2.0",
            toolName: "jts_terminal_exec",
            summary: "docker compose logs"
        )
        store.recordCompletedEvent(
            serverAlias: "vm-4-3",
            clientID: "gemini-desktop@1.0",
            toolName: "jts_list_dir",
            summary: "/var/www/html",
            outputPreview: "12 entries",
            status: .succeeded(exitCode: 0),
            durationMs: 84
        )

        #expect(store.runningCount == 2)
        store.completeEvent(
            id: cmdID,
            displayID: "83cbedad",
            status: .succeeded(exitCode: 0),
            outputPreview: "uid=1000(ubuntu)",
            durationMs: 250
        )
        #expect(store.runningCount == 1)

        let allEvents = store.events(forServerAlias: "vm-4-3", filter: .all)
        #expect(allEvents.count == 3)
        #expect(store.events(forServerAlias: "vm-4-3", filter: .files).count == 1)
        #expect(store.events(forServerAlias: "vm-4-3", filter: .commands).count == 2)

        let finished = allEvents.first { $0.id == cmdID }
        #expect(finished?.displayID == "83cbedad")
        #expect(finished?.clientName == "Claude Code")
        #expect(finished?.outputPreview == "uid=1000(ubuntu)")

        // Clear removes finished events while preserving active running ones.
        store.clear(forServerAlias: "vm-4-3")
        let remaining = store.events(forServerAlias: "vm-4-3", filter: .all)
        #expect(remaining.count == 1)
        #expect(remaining.first?.id == runningID)
    }

    @Test func terminalMCPBridgeRecordsLiveActivityWithoutPersistingRawCommandInAudit() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("jts-ai-activity-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let container = try ModelContainerFactory.makeContainer(isStoredInMemoryOnly: true)
        let context = ModelContext(container)
        let local = RemoteSession(name: "AI Bridge Local", connectionType: .localShell)
        local.mcpEnabled = true
        local.mcpAlwaysAllowTerminalControl = true
        local.mcpAlias = "ai-local"
        context.insert(local)
        try context.save()

        let store = TerminalWorkspaceStore()
        let aiWS = store.aiWorkspace(for: local.persistentModelID, initialKind: .localShell)
        let aiPane = try #require(aiWS.selectedPane)
        let aiProcess = try #require(aiWS.processSession(for: aiPane))
        aiProcess.start(executable: "/bin/sh", arguments: [], label: "ai activity shell")

        let activity = AIActivityStore()
        let server = TerminalMCPBridgeServer(runtimeRoot: root)
        server.start(terminalWorkspaceStore: store, modelContext: context, aiActivityStore: activity)
        defer {
            aiProcess.stop()
            server.stop()
        }

        #expect(server.isRunning)
        let client = TerminalMCPBridgeClient(runtimeRoot: root)
        let result = try await Task.detached {
            try client.executeTerminal(
                terminalID: aiPane.id.uuidString,
                command: "printf 'HELLO_AI_MODE' # SECRET_VALUE_123",
                timeoutSeconds: 3,
                maxOutputBytes: 128,
                clientID: "claude-code@1.0"
            )
        }.value

        #expect(result["stdout"] as? String == "HELLO_AI_MODE")
        let recorded = try #require(activity.events(forServerAlias: "ai-local").first)
        #expect(recorded.toolName == "jts_terminal_exec")
        #expect(recorded.clientName == "Claude Code")
        #expect(recorded.outputPreview == "HELLO_AI_MODE")
        #expect(recorded.status == .succeeded(exitCode: 0))

        // Persisted SwiftData audit entry still redacts raw command strings.
        let audit = try #require(context.fetch(FetchDescriptor<MCPAuditEntry>()).last)
        #expect(audit.operationSummary == "command")
        #expect(!audit.operationSummary.contains("SECRET_VALUE_123"))
    }
}
