import Foundation
import Testing
@testable import JTSTerminal

struct GeminiDesktopStdioMCPTests {
    @Test func geminiDesktopRequiresUnsandboxedRuntimeWhileOtherClientsWorkSandboxed() {
        #expect(MCPClientKind.geminiDesktop.requiresUnsandboxedRuntime)
        #expect(!MCPClientKind.geminiDesktop.isSupported(isSandboxed: true))
        #expect(MCPClientKind.geminiDesktop.isSupported(isSandboxed: false))

        for client in MCPClientKind.allCases where client != .geminiDesktop {
            #expect(!client.requiresUnsandboxedRuntime)
            #expect(client.isSupported(isSandboxed: true))
            #expect(client.isSupported(isSandboxed: false))
        }
    }

    @Test func geminiDesktopAndAntigravityShareStdioConfigAndMigrateLegacyHTTPEntry() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("jts-gemini-stdio-mcp-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let executableURL = root
            .appendingPathComponent("Applications/JTS Terminal.app/Contents/MacOS/JTS Terminal")
        try FileManager.default.createDirectory(
            at: executableURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: executableURL)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executableURL.path)

        let registrar = MCPClientRegistrar(homeDirectory: root)
        let configURL = registrar.geminiDesktopConfigURL
        #expect(configURL == registrar.antigravityConfigURL)
        #expect(configURL.path.hasSuffix("/.gemini/config/mcp_config.json"))

        // Pre-populate a legacy registration record carrying a bearerToken to confirm
        // existing registry files remain readable after removing HTTP MCP support.
        let legacyID = UUID().uuidString.lowercased()
        let legacyToken = String(repeating: "ab", count: 32)
        let registryDirectory = registrar.registrationRegistryURL.deletingLastPathComponent()
        try PrivateFileSecurity.secureDirectory(at: registryDirectory)
        let legacyRegistryJSON = #"""
        {
          "formatVersion": 1,
          "registrations": [
            {
              "bearerToken": "\#(legacyToken)",
              "clientLabel": "Gemini Desktop",
              "configurationKey": "\#(configURL.standardizedFileURL.path)",
              "createdAt": 818857143.0,
              "registrationID": "\#(legacyID)"
            }
          ]
        }
        """#
        try Data(legacyRegistryJSON.utf8).write(to: registrar.registrationRegistryURL)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o600],
            ofItemAtPath: registrar.registrationRegistryURL.path
        )
        let loadedRecord = try #require(try registrar.registrationRegistry.record(for: configURL))
        #expect(loadedRecord.registrationID == legacyID)

        // Pre-populate ~/.gemini/config/mcp_config.json with an unrelated server and
        // a legacy HTTP jts-terminal entry.
        try FileManager.default.createDirectory(
            at: configURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let legacyConfig = #"""
        {
          "mcpServers": {
            "colab-mcp": {
              "command": "/usr/local/bin/uvx",
              "args": ["colab-mcp"]
            },
            "jts-terminal": {
              "url": "http://127.0.0.1:52749/mcp",
              "headers": {
                "Authorization": "Bearer \#(legacyToken)",
                "X-Custom": "keep"
              },
              "env": {
                "CUSTOM_FLAG": "1"
              }
            }
          }
        }
        """#
        try legacyConfig.write(to: configURL, atomically: true, encoding: .utf8)

        #expect(
            registrar.registrationStatus(for: .geminiDesktop, commandPath: executableURL.path).state
                == .needsUpdate
        )
        #expect(
            registrar.registrationStatus(for: .antigravity, commandPath: executableURL.path).state
                == .needsUpdate
        )

        // Confirmation preview must redact the legacy Bearer token and propose stdio.
        let preview = try registrar.registrationPreview(for: .geminiDesktop, commandPath: executableURL.path)
        #expect(!preview.focusedDiff.contains(legacyToken))
        #expect(preview.focusedDiff.contains("Bearer ••••"))
        #expect(preview.focusedDiff.contains("Command: \(executableURL.path)"))

        let result = try registrar.registerGeminiDesktop(commandPath: executableURL.path)
        #expect(result.client == .geminiDesktop)
        #expect(result.registrationID == legacyID)
        #expect(result.displayMessage.contains("~/.gemini/config/mcp_config.json"))
        #expect(!result.displayMessage.contains("Streamable HTTP"))
        #expect(!result.displayMessage.contains("Copy Gemini Connector URL"))

        let migratedData = try Data(contentsOf: configURL)
        let migratedRoot = try #require(JSONSerialization.jsonObject(with: migratedData) as? [String: Any])
        let servers = try #require(migratedRoot["mcpServers"] as? [String: Any])
        #expect(servers["colab-mcp"] != nil)

        let jts = try #require(servers["jts-terminal"] as? [String: Any])
        #expect(jts["command"] as? String == executableURL.path)
        #expect(jts["args"] as? [String] == MCPClientRegistrar.arguments(registrationID: legacyID))
        #expect(jts["url"] == nil)
        #expect(jts["serverUrl"] == nil)
        #expect(jts["httpUrl"] == nil)
        #expect((jts["headers"] as? [String: String]) == ["X-Custom": "keep"])
        #expect((jts["env"] as? [String: String]) == ["CUSTOM_FLAG": "1"])
        #expect(!String(decoding: migratedData, as: UTF8.self).contains(legacyToken))

        #expect(
            registrar.registrationStatus(for: .geminiDesktop, commandPath: executableURL.path).state
                == .registered
        )
        #expect(
            registrar.registrationStatus(for: .antigravity, commandPath: executableURL.path).state
                == .registered
        )

        // A mixed entry containing a stray URL or Authorization header must report .needsUpdate.
        var mixedJTS = jts
        mixedJTS["url"] = "http://127.0.0.1:52749/mcp"
        var mixedServers = servers
        mixedServers["jts-terminal"] = mixedJTS
        let mixedData = try JSONSerialization.data(withJSONObject: ["mcpServers": mixedServers])
        try mixedData.write(to: configURL)
        #expect(
            registrar.registrationStatus(for: .antigravity, commandPath: executableURL.path).state
                == .needsUpdate
        )

        // If headers only held Authorization, migrating drops the empty headers object.
        var authOnlyHTTP = jts
        authOnlyHTTP.removeValue(forKey: "command")
        authOnlyHTTP.removeValue(forKey: "args")
        authOnlyHTTP["headers"] = ["authorization": "Bearer \(legacyToken)"]
        mixedServers["jts-terminal"] = authOnlyHTTP
        try JSONSerialization.data(withJSONObject: ["mcpServers": mixedServers]).write(to: configURL)
        _ = try registrar.registerAntigravity(commandPath: executableURL.path)
        let secondRoot = try #require(try JSONSerialization.jsonObject(with: try Data(contentsOf: configURL)) as? [String: Any])
        let secondServers = try #require(secondRoot["mcpServers"] as? [String: Any])
        let secondJTS = try #require(secondServers["jts-terminal"] as? [String: Any])
        #expect(secondJTS["headers"] == nil)
        #expect(secondJTS["command"] as? String == executableURL.path)

        // Removing the shared entry clears both Gemini Desktop and Antigravity while preserving colab-mcp.
        #expect(try registrar.unregister(.geminiDesktop))
        let removedRoot = try #require(try JSONSerialization.jsonObject(with: try Data(contentsOf: configURL)) as? [String: Any])
        let removedServers = try #require(removedRoot["mcpServers"] as? [String: Any])
        #expect(removedServers["colab-mcp"] != nil)
        #expect(removedServers["jts-terminal"] == nil)
        #expect(
            registrar.registrationStatus(for: .geminiDesktop, commandPath: executableURL.path).state
                == .notRegistered
        )
        #expect(
            registrar.registrationStatus(for: .antigravity, commandPath: executableURL.path).state
                == .notRegistered
        )
    }
}
