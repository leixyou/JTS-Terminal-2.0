//
//  MCPClientRegistrar.swift
//  JTSTerminal
//
//  Created by Codex on 2026/5/19.
//

import CryptoKit
import Darwin
import Foundation

nonisolated enum MCPClientKind: CaseIterable, Equatable, Hashable {
    case codexDesktop
    case codexCLI
    case antigravity
    case claudeDesktop
    case claudeCLI
    case grokCLI
    case cursor
    case geminiDesktop
    case deepSeekHarness

    static let registrationDisplayOrder: [MCPClientKind] = [
        .claudeDesktop,
        .claudeCLI,
        .cursor,
        .codexDesktop,
        .codexCLI,
        .grokCLI,
        .geminiDesktop,
        .antigravity,
        .deepSeekHarness
    ]

    var displayName: String {
        switch self {
        case .codexDesktop:
            return "Codex Desktop"
        case .codexCLI:
            return "Codex CLI"
        case .antigravity:
            return "Antigravity"
        case .claudeDesktop:
            return "Claude Desktop"
        case .claudeCLI:
            return "Claude CLI"
        case .grokCLI:
            return "Grok CLI"
        case .cursor:
            return "Cursor"
        case .geminiDesktop:
            return "Gemini Desktop"
        case .deepSeekHarness:
            return "DeepSeek Harness"
        }
    }

    var identifier: String {
        switch self {
        case .codexDesktop:
            return "codex"
        case .codexCLI:
            return "codex-cli"
        case .antigravity:
            return "antigravity"
        case .claudeDesktop:
            return "claude"
        case .claudeCLI:
            return "claude-cli"
        case .grokCLI:
            return "grok-cli"
        case .cursor:
            return "cursor"
        case .geminiDesktop:
            return "gemini-desktop"
        case .deepSeekHarness:
            return "deepseek-harness"
        }
    }

    /// Gemini Desktop (`Gemini.app`) launches stdio MCP commands inside macOS
    /// `/usr/bin/sandbox-exec`, which terminates executables signed with
    /// `com.apple.security.app-sandbox` (`SIGTRAP`). It therefore requires the
    /// non-sandboxed GitHub Releases Direct edition.
    var requiresUnsandboxedRuntime: Bool {
        self == .geminiDesktop
    }

    func isSupported(isSandboxed: Bool) -> Bool {
        !requiresUnsandboxedRuntime || !isSandboxed
    }
}

nonisolated enum MCPClientRegistrationState: Equatable {
    case notRegistered
    case registered
    case needsUpdate
    case accessRequired
    case invalidConfiguration(String)
}

nonisolated struct MCPClientRegistrationStatus: Equatable {
    let client: MCPClientKind
    let configPath: String
    let state: MCPClientRegistrationState
    let verification: MCPClientRegistrationVerification?

    init(
        client: MCPClientKind,
        configPath: String,
        state: MCPClientRegistrationState,
        verification: MCPClientRegistrationVerification? = nil
    ) {
        self.client = client
        self.configPath = configPath
        self.state = state
        self.verification = verification
    }

    var isRegistered: Bool {
        state == .registered
    }
}

nonisolated enum MCPClientRegistrationStatusRefresh {
    static let storageKey = "mcpClientRegistrationStatusRefreshToken.v1"

    @MainActor
    static func bump(defaults: UserDefaults = .standard) {
        defaults.set(UUID().uuidString, forKey: storageKey)
    }
}

nonisolated struct MCPClientRegistrationResult: Equatable {
    let client: MCPClientKind
    let configPath: String
    let registrationID: String

    var displayMessage: String {
        if client == .geminiDesktop {
            return "JTS Terminal configured \(client.displayName) automatically (~/.gemini/config/mcp_config.json, shared with Antigravity 2.0 using stdio). Fully quit (⌘Q) and reopen \(client.displayName) to reload tools. If \(client.displayName) restricts local access for jts-terminal, enable Full File Access for it under Connectors."
        }
        return "JTS Terminal configured \(client.displayName) automatically. Restart \(client.displayName) or start a new session to reload tools."
    }

    @MainActor
    func displayMessage(language: AppLanguage) -> String {
        if client == .geminiDesktop {
            return language.localized(
                displayMessage,
                "JTS Terminal 已自动完成 \(client.displayName) 配置（~/.gemini/config/mcp_config.json，与 Antigravity 2.0 共用同一条 stdio 配置）。请完全退出（⌘Q）并重新打开 \(client.displayName) 以重新加载工具。如果 Gemini 限制了 jts-terminal 的本地访问，请在连接器中为其开启「完全文件访问」。"
            )
        }
        return language.localized(
            displayMessage,
            "JTS Terminal 已自动完成 \(client.displayName) 配置。请重启 \(client.displayName) 或开启新会话以重新加载工具。"
        )
    }
}

nonisolated struct MCPClientConfigurationSnapshot: Equatable, Sendable {
    let exists: Bool
    let sha256: String
    let byteCount: Int
}

nonisolated struct MCPClientRegistrationPreview: Equatable {
    let client: MCPClientKind
    let destinationURL: URL
    let registration: MCPClientRegistrationRecord
    let configurationSnapshot: MCPClientConfigurationSnapshot
    let commandPath: String
    let arguments: [String]
    let configurationSnippet: String
    let focusedDiff: String

    var commandAndArguments: String {
        ([commandPath] + arguments).map(MCPClientRegistrar.shellDisplayLiteral).joined(separator: " ")
    }
}

nonisolated enum MCPClientDisplayIdentity {
    static func registered(clientLabel: String, registrationID: String) -> String {
        let label = sanitized(clientLabel) ?? "Registered MCP client"
        return "\(label) · …\(registrationID.suffix(8))"
    }

    static func resolved(_ value: String?, authorizationID: String) -> String {
        sanitized(value) ?? fallback(authorizationID: authorizationID)
    }

    static func sanitized(_ value: String?) -> String? {
        guard let value else { return nil }
        let scalars = value.unicodeScalars
            .filter { !CharacterSet.controlCharacters.contains($0) }
            .prefix(128)
        let result = String(String.UnicodeScalarView(scalars))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return result.isEmpty ? nil : result
    }

    private static func fallback(authorizationID: String) -> String {
        let suffix = authorizationID
            .split(separator: ":")
            .last
            .map(String.init) ?? authorizationID
        if authorizationID.hasPrefix("mcp-registration:") {
            return "Registered MCP client · …\(suffix.suffix(8))"
        }
        return sanitized(authorizationID) ?? "Unidentified MCP client"
    }
}

/// An opaque identity issued by JTS Terminal for one concrete MCP configuration
/// file. The MCP peer's self-reported `initialize.clientInfo` is deliberately
/// not part of this identity.
nonisolated struct MCPClientRegistrationRecord: Codable, Equatable, Sendable {
    let registrationID: String
    let configurationKey: String
    let clientLabel: String
    let createdAt: Date

    var authorizationClientID: String {
        "mcp-registration:\(registrationID)"
    }

    var displayIdentity: String {
        MCPClientDisplayIdentity.registered(
            clientLabel: clientLabel,
            registrationID: registrationID
        )
    }
}

nonisolated enum MCPClientRegistrationRegistryError: LocalizedError, Equatable {
    case corruptRegistry
    case insecurePermissions
    case invalidRecord
    case previewChanged

    var errorDescription: String? {
        switch self {
        case .corruptRegistry:
            return AppLanguage.localizedForStoredLanguage(
                "The MCP client registration registry is damaged. AI client access remains disabled.",
                "MCP 客户端注册记录已损坏。AI 客户端访问保持禁用。"
            )
        case .insecurePermissions:
            return AppLanguage.localizedForStoredLanguage(
                "The MCP client registration registry is not private (0600). AI client access remains disabled.",
                "MCP 客户端注册记录不是私有文件（0600）。AI 客户端访问保持禁用。"
            )
        case .invalidRecord:
            return AppLanguage.localizedForStoredLanguage(
                "The MCP client registration registry contains an invalid or duplicate identity. AI client access remains disabled.",
                "MCP 客户端注册记录包含无效或重复的身份。AI 客户端访问保持禁用。"
            )
        case .previewChanged:
            return AppLanguage.localizedForStoredLanguage(
                "The MCP client configuration changed while JTS Terminal was preparing the update. Choose Configure again so JTS Terminal can merge the latest settings safely.",
                "JTS Terminal 准备更新时，MCP 客户端配置被修改了。请再次选择“配置”，JTS Terminal 会安全合并最新设置。"
            )
        }
    }
}

/// Small fail-closed registry shared by the GUI registrar and the stdio MCP
/// process. Writes are atomic and private; a malformed registry never falls
/// back to a self-reported client name.
nonisolated struct MCPClientRegistrationRegistry {
    private struct PersistedState: Codable {
        var formatVersion: Int
        var registrations: [MCPClientRegistrationRecord]
    }

    static let formatVersion = 1

    let storageURL: URL
    var fileManager: FileManager = .default

    func previewRecord(for client: MCPClientKind, configurationURL: URL) throws -> MCPClientRegistrationRecord {
        let key = Self.configurationKey(for: configurationURL)
        if let existing = try load().first(where: { $0.configurationKey == key }) {
            return existing
        }
        return MCPClientRegistrationRecord(
            registrationID: UUID().uuidString.lowercased(),
            configurationKey: key,
            clientLabel: Self.clientLabel(for: client),
            createdAt: Date()
        )
    }

    @discardableResult
    func activate(_ preview: MCPClientRegistrationRecord) throws -> MCPClientRegistrationRecord {
        var records = try load()
        if let existing = records.first(where: { $0.configurationKey == preview.configurationKey }) {
            guard existing.registrationID == preview.registrationID else {
                throw MCPClientRegistrationRegistryError.previewChanged
            }
            return existing
        }
        guard Self.isValid(preview),
              !records.contains(where: { $0.registrationID == preview.registrationID }) else {
            throw MCPClientRegistrationRegistryError.invalidRecord
        }
        records.append(preview)
        try persist(records)
        return preview
    }

    /// Removes the record for one configuration file, revoking its ID.
    @discardableResult
    func remove(configurationURL: URL) throws -> MCPClientRegistrationRecord? {
        var records = try load()
        let key = Self.configurationKey(for: configurationURL)
        guard let index = records.firstIndex(where: { $0.configurationKey == key }) else {
            return nil
        }
        let removed = records.remove(at: index)
        try persist(records)
        return removed
    }

    /// Moves the registry aside, damaged or not, so registration can start
    /// over. Every previously issued ID stops working; each client must be
    /// configured again. Returns where the old file was kept.
    @discardableResult
    func moveAside(at date: Date = Date()) throws -> URL? {
        guard fileManager.fileExists(atPath: storageURL.path) else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let destination = storageURL.deletingLastPathComponent()
            .appendingPathComponent(
                storageURL.deletingPathExtension().lastPathComponent
                    + ".reset-\(formatter.string(from: date))-\(UUID().uuidString.prefix(8))."
                    + storageURL.pathExtension
            )
        try fileManager.moveItem(at: storageURL, to: destination)
        return destination
    }

    func resolve(registrationID: String) throws -> MCPClientRegistrationRecord? {
        let normalized = registrationID.lowercased()
        guard Self.isValidRegistrationID(normalized) else { return nil }
        return try load().first { $0.registrationID == normalized }
    }

    func record(for configurationURL: URL) throws -> MCPClientRegistrationRecord? {
        let key = Self.configurationKey(for: configurationURL)
        return try load().first { $0.configurationKey == key }
    }

    func records(for client: MCPClientKind) throws -> [MCPClientRegistrationRecord] {
        let label = Self.clientLabel(for: client)
        return try load()
            .filter { $0.clientLabel == label }
            .sorted { $0.createdAt > $1.createdAt }
    }

    private func load() throws -> [MCPClientRegistrationRecord] {
        guard fileManager.fileExists(atPath: storageURL.path) else { return [] }
        do {
            try PrivateFileSecurity.verifyPrivateDirectory(
                at: storageURL.deletingLastPathComponent()
            )
            try PrivateFileSecurity.verifyPrivateFile(at: storageURL)
        } catch {
            throw MCPClientRegistrationRegistryError.insecurePermissions
        }
        let data = try Data(contentsOf: storageURL)
        guard !data.isEmpty,
              let state = try? JSONDecoder().decode(PersistedState.self, from: data),
              state.formatVersion == Self.formatVersion else {
            throw MCPClientRegistrationRegistryError.corruptRegistry
        }
        let ids = Set(state.registrations.map(\.registrationID))
        let keys = Set(state.registrations.map(\.configurationKey))
        guard ids.count == state.registrations.count,
              keys.count == state.registrations.count,
              state.registrations.allSatisfy(Self.isValid) else {
            throw MCPClientRegistrationRegistryError.invalidRecord
        }
        return state.registrations
    }

    private func persist(_ records: [MCPClientRegistrationRecord]) throws {
        let directory = storageURL.deletingLastPathComponent()
        try PrivateFileSecurity.secureDirectory(
            at: directory,
            fileManager: fileManager
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(PersistedState(
            formatVersion: Self.formatVersion,
            registrations: records
        ))
        try writePrivateAtomically(data)
    }

    /// Creates the replacement with private permissions *before* it contains
    /// registry data, then atomically installs it. `Data.write(.atomic)` applies
    /// process-default permissions to its temporary file, which can briefly make
    /// a newly-created bearer identity group/world-readable before a later chmod.
    private func writePrivateAtomically(_ data: Data) throws {
        let stagedFile = try PrivateFileSecurity.createStagedFile(
            adjacentTo: storageURL,
            fileManager: fileManager
        )
        defer {
            PrivateFileSecurity.removeStaging(
                stagedFile,
                fileManager: fileManager
            )
        }

        do {
            try stagedFile.handle.write(contentsOf: data)
            try stagedFile.handle.synchronize()
            try stagedFile.handle.close()
        } catch {
            try? stagedFile.handle.close()
            throw error
        }
        try PrivateFileSecurity.installReplacing(stagedFile, at: storageURL)
        try PrivateFileSecurity.verifyPrivateFile(at: storageURL)
    }

    private static func configurationKey(for url: URL) -> String {
        url.standardizedFileURL.path
    }

    private static func clientLabel(for client: MCPClientKind) -> String {
        switch client {
        case .codexDesktop, .codexCLI:
            return "Codex"
        case .grokCLI:
            return "Grok CLI"
        case .cursor:
            return "Cursor"
        default:
            return client.displayName
        }
    }

    private static func isValid(_ record: MCPClientRegistrationRecord) -> Bool {
        isValidRegistrationID(record.registrationID) &&
            !record.configurationKey.isEmpty &&
            record.configurationKey.hasPrefix("/") &&
            URL(fileURLWithPath: record.configurationKey).standardizedFileURL.path == record.configurationKey &&
            !record.clientLabel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private static func isValidRegistrationID(_ value: String) -> Bool {
        guard value == value.lowercased(), let uuid = UUID(uuidString: value) else { return false }
        return uuid.uuidString.lowercased() == value
    }
}

nonisolated enum MCPClientConfiguration {
    static let fallbackApplicationPath = "/Applications/JTS Terminal.app/Contents/MacOS/JTS Terminal"

    static func commandPath(bundle: Bundle = .main) -> String {
        bundle.executableURL?.path ?? fallbackApplicationPath
    }

    static func stdioJSONText(commandPath: String, arguments: [String]) -> String {
        let config: [String: Any] = [
            "mcpServers": [
                MCPClientRegistrar.serverName: [
                    "type": "stdio",
                    "command": commandPath,
                    "args": arguments
                ]
            ]
        ]
        let data = (try? JSONSerialization.data(withJSONObject: config, options: [.prettyPrinted, .sortedKeys])) ?? Data()
        return String(data: data, encoding: .utf8) ?? """
        {
          "mcpServers": {
              "\(MCPClientRegistrar.serverName)": {
                "type": "stdio",
                "command": "\(commandPath)",
                "args": []
              }
            }
          }
        """
    }
}

/// DeepSeek Harness stores MCP servers as Loader plugin rows inside a profile
/// patch instead of an `mcpServers` JSON/TOML document, and its desktop
/// profile is managed by the Electron application. JTS Terminal therefore owns
/// a small JSON entry list and appends one stable `cordis:include` pointer to
/// the profile patch. Token rotation rewrites only the JTS-owned JSON file and
/// never edits unrelated user YAML.
nonisolated enum MCPDeepSeekHarnessConfiguration {
    static let profileName = "desktop"
    static let includeEntryID = "jts-terminal-mcp"
    static let serverEntryID = "jts-terminal-mcp-server"
    static let clientPackage = "@deepseek-ai/dsh-mcp-client"
    static let profilePatchFileName = "cordis.patch.yml"
    static let configurationFileName = "jts-terminal-mcp.json"
    static let toolCallTimeoutMilliseconds = 300_000

    static func profileDirectoryURL(homeDirectory: URL) -> URL {
        homeDirectory
            .appendingPathComponent(".dsh", isDirectory: true)
            .appendingPathComponent("profiles", isDirectory: true)
            .appendingPathComponent(profileName, isDirectory: true)
    }

    static func patchURL(homeDirectory: URL) -> URL {
        profileDirectoryURL(homeDirectory: homeDirectory)
            .appendingPathComponent(profilePatchFileName)
    }

    static func configurationURL(homeDirectory: URL) -> URL {
        profileDirectoryURL(homeDirectory: homeDirectory)
            .appendingPathComponent(configurationFileName)
    }

    static func arguments(registrationID: String) -> [String] {
        ["--mcp", "--mcp-client-registration", registrationID]
    }

    static func serverEntry(
        commandPath: String,
        arguments: [String]
    ) -> [String: Any] {
        let configuration: [String: Any] = [
            "serverName": MCPClientRegistrar.serverName,
            "transport": "stdio",
            "command": commandPath,
            "args": arguments,
            "toolCallTimeoutMs": toolCallTimeoutMilliseconds,
            "failOnStartupError": false
        ]
        return [
            "id": serverEntryID,
            "name": clientPackage,
            "config": configuration
        ]
    }

    enum IncludeRowState: Equatable {
        case missing
        case canonical
        case conflicting(String)
    }

    /// Scans the profile patch for the single stable include row. Only the
    /// block-style YAML written by this app is accepted; anything that already
    /// mentions the expected path but cannot be recognized fails closed instead
    /// of risking a duplicate row.
    static func includeRowState(
        in text: String,
        expectedPath: String
    ) -> IncludeRowState {
        let lines = text
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map(String.init)
        var idLines: [Int] = []
        for (index, line) in lines.enumerated() {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty, !trimmed.hasPrefix("#") else { continue }
            let candidate: String
            if trimmed.hasPrefix("- ") {
                candidate = String(trimmed.dropFirst(2))
                    .trimmingCharacters(in: .whitespaces)
            } else if trimmed == "-" {
                continue
            } else {
                candidate = trimmed
            }
            if keyValue(candidate, key: "id") == includeEntryID {
                idLines.append(index)
            }
        }

        guard let start = idLines.first else {
            let mentionsPath = lines.contains { line in
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                return !trimmed.isEmpty
                    && !trimmed.hasPrefix("#")
                    && trimmed.contains(expectedPath)
            }
            return mentionsPath
                ? .conflicting(
                    "the profile already references the JTS Terminal include path without the expected '\(includeEntryID)' entry id"
                )
                : .missing
        }
        guard idLines.count == 1 else {
            return .conflicting(
                "the profile contains more than one '\(includeEntryID)' entry"
            )
        }

        let startIndent = indentation(of: lines[start])
        var name: String?
        var path: String?
        var index = start + 1
        while index < lines.count {
            let raw = lines[index]
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("#") {
                index += 1
                continue
            }
            if indentation(of: raw) <= startIndent {
                break
            }
            if let value = keyValue(trimmed, key: "name") {
                name = value
            }
            if let value = keyValue(trimmed, key: "path") {
                path = value
            }
            index += 1
        }

        guard name == "cordis:include" else {
            return .conflicting(
                "the '\(includeEntryID)' entry is not a cordis:include row"
            )
        }
        guard path == expectedPath else {
            return .conflicting(
                "the '\(includeEntryID)' entry points at \(path ?? "<missing path>") instead of \(expectedPath)"
            )
        }
        return .canonical
    }

    static func appendingIncludeRow(
        to text: String,
        configurationPath: String,
        patchPath: String
    ) throws -> String {
        let block = includePatchText(configurationPath: configurationPath)
        let meaningful = text
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("#") }
        if meaningful.isEmpty || meaningful == ["[]"] {
            return block + "\n"
        }
        guard let first = meaningful.first,
              first == "-" || first.hasPrefix("- ") else {
            throw MCPClientRegistrationError.unsupportedDeepSeekHarnessProfile(
                path: patchPath
            )
        }

        var updated = text
        if !updated.hasSuffix("\n") {
            updated += "\n"
        }
        if !updated.hasSuffix("\n\n") {
            updated += "\n"
        }
        return updated + block + "\n"
    }

    static func includePatchText(configurationPath: String) -> String {
        """
        # JTS Terminal: DeepSeek Harness MCP bridge (managed by JTS Terminal)
        - insert:
            - id: \(includeEntryID)
              name: cordis:include
              config:
                path: \(yamlDoubleQuoted(configurationPath))
                initial: []
        """
    }

    static func yamlDoubleQuoted(_ value: String) -> String {
        var escaped = "\""
        for scalar in value.unicodeScalars {
            switch scalar.value {
            case 92:
                escaped += "\\\\"
            case 34:
                escaped += "\\\""
            case 10:
                escaped += "\\n"
            case 13:
                escaped += "\\r"
            case 9:
                escaped += "\\t"
            default:
                escaped.unicodeScalars.append(scalar)
            }
        }
        return escaped + "\""
    }

    private static func keyValue(_ line: String, key: String) -> String? {
        let prefix = "\(key):"
        guard line.hasPrefix(prefix) else { return nil }
        let rawValue = line
            .dropFirst(prefix.count)
            .trimmingCharacters(in: .whitespaces)
        return yamlScalar(rawValue)
    }

    private static func yamlScalar(_ value: String) -> String {
        if value.count >= 2,
           value.hasPrefix("\""),
           value.hasSuffix("\"") {
            return unescapeDoubleQuoted(
                String(value.dropFirst().dropLast())
            )
        }
        if value.count >= 2,
           value.hasPrefix("'"),
           value.hasSuffix("'") {
            return String(value.dropFirst().dropLast())
                .replacingOccurrences(of: "''", with: "'")
        }
        if let comment = value.range(of: " #") {
            return String(value[..<comment.lowerBound])
                .trimmingCharacters(in: .whitespaces)
        }
        return value
    }

    private static func unescapeDoubleQuoted(_ value: String) -> String {
        var output = ""
        var iterator = value.makeIterator()
        while let character = iterator.next() {
            guard character == "\\" else {
                output.append(character)
                continue
            }
            guard let escaped = iterator.next() else {
                output.append(character)
                continue
            }
            switch escaped {
            case "\\":
                output.append("\\")
            case "\"":
                output.append("\"")
            case "/":
                output.append("/")
            case "n":
                output.append("\n")
            case "r":
                output.append("\r")
            case "t":
                output.append("\t")
            default:
                output.append(escaped)
            }
        }
        return output
    }

    private static func indentation(of line: String) -> Int {
        line.prefix { $0 == " " || $0 == "\t" }.count
    }
}

nonisolated enum MCPClientRegistrationError: LocalizedError {
    case invalidJSON(path: String)
    case invalidConfigShape(path: String)
    case invalidJSONArray(path: String)
    case unsafeConfigurationTopology(path: String)
    case insecurePermissions(path: String)
    case commitRecoveryRequired(path: String, recoveryPath: String)
    case unexpectedConfigurationAuthorization(
        expectedDirectory: String,
        selectedDirectory: String
    )
    case deepSeekHarnessProfileMissing(path: String)
    case deepSeekHarnessConfigurationConflict(path: String, reason: String)
    case unsupportedDeepSeekHarnessProfile(path: String)
    case unsupportedTOMLEntry(path: String)

    var errorDescription: String? {
        switch self {
        case .unsupportedTOMLEntry(let path):
            return AppLanguage.localizedForStoredLanguage(
                "\(path) already defines jts-terminal as an inline table or with dotted keys, so JTS Terminal left it unchanged. Change it to a [mcp_servers.jts-terminal] table or delete it, then choose Configure again.",
                "\(path) 已经用行内表或点号键的写法定义了 jts-terminal，JTS Terminal 未修改该文件。请把它改成 [mcp_servers.jts-terminal] 表或删除它，然后再选择“配置”。"
            )
        case .invalidJSON(let path):
            return AppLanguage.localizedForStoredLanguage(
                "MCP config is not valid JSON, so JTS Terminal left it unchanged: \(path). Remove comments or trailing commas, then choose Configure again.",
                "MCP 配置不是有效的 JSON，JTS Terminal 未修改它：\(path)。请删除其中的注释或多余逗号后再选择“配置”。"
            )
        case .invalidConfigShape(let path):
            return AppLanguage.localizedForStoredLanguage(
                "MCP config has an unexpected structure, so JTS Terminal left it unchanged: \(path). The file and its mcpServers or permissions entries must be JSON objects.",
                "MCP 配置结构不符合预期，JTS Terminal 未修改它：\(path)。文件本身以及其中的 mcpServers 或 permissions 都必须是 JSON 对象。"
            )
        case .invalidJSONArray(let path):
            return AppLanguage.localizedForStoredLanguage(
                "DeepSeek Harness MCP config must be a JSON array of plugin entries: \(path)",
                "DeepSeek Harness MCP 配置必须是插件条目的 JSON 数组：\(path)"
            )
        case .unsafeConfigurationTopology(let path):
            return AppLanguage.localizedForStoredLanguage(
                "MCP config must be a regular file with exactly one hard link, not a symbolic link or linked alias: \(path). If a dotfile manager links this file, add the jts-terminal entry by hand.",
                "MCP 配置必须是只有一个硬链接的普通文件，不能是符号链接或替身：\(path)。如果它由 dotfile 管理工具链接而来，请手动添加 jts-terminal 条目。"
            )
        case .insecurePermissions(let path):
            return AppLanguage.localizedForStoredLanguage(
                "MCP config permissions could not be restricted to the current user: \(path)",
                "无法把 MCP 配置的权限限制为仅当前用户：\(path)"
            )
        case .commitRecoveryRequired(let path, let recoveryPath):
            return AppLanguage.localizedForStoredLanguage(
                "MCP config changed during atomic commit and could not be restored safely: \(path). The displaced file was preserved at \(recoveryPath).",
                "MCP 配置在原子写入过程中被修改，无法安全恢复：\(path)。被替换的文件已保留在 \(recoveryPath)。"
            )
        case .unexpectedConfigurationAuthorization(
            let expectedDirectory,
            let selectedDirectory
        ):
            return AppLanguage.localizedForStoredLanguage(
                "JTS Terminal only accepts the MCP client's canonical configuration directory. Expected \(expectedDirectory), received \(selectedDirectory). If that folder does not exist yet, open the AI client once so it creates it, then choose Configure again.",
                "JTS Terminal 只接受 MCP 客户端的标准配置目录。应为 \(expectedDirectory)，实际为 \(selectedDirectory)。如果该目录还不存在，请先打开一次对应的 AI 客户端让它创建目录，然后再选择“配置”。"
            )
        case .deepSeekHarnessProfileMissing(let path):
            return AppLanguage.localizedForStoredLanguage(
                "DeepSeek Harness has not created its desktop profile at \(path) yet. Launch DeepSeek Harness once, then choose Configure again.",
                "DeepSeek Harness 尚未在 \(path) 创建桌面配置目录。请先启动一次 DeepSeek Harness，然后再选择“配置”。"
            )
        case .deepSeekHarnessConfigurationConflict(let path, let reason):
            return AppLanguage.localizedForStoredLanguage(
                "JTS Terminal will not rewrite the DeepSeek Harness profile \(path): \(reason). Remove or repair the existing jts-terminal-mcp entry, then choose Configure again.",
                "JTS Terminal 不会覆盖 DeepSeek Harness 配置文件 \(path)：\(reason)。请删除或修复现有的 jts-terminal-mcp 条目，然后再选择“配置”。"
            )
        case .unsupportedDeepSeekHarnessProfile(let path):
            return AppLanguage.localizedForStoredLanguage(
                "The DeepSeek Harness profile patch must be a YAML list of Loader patches: \(path)",
                "DeepSeek Harness 配置补丁必须是 Loader 补丁的 YAML 列表：\(path)"
            )
        }
    }
}

nonisolated struct MCPClientRegistrar {
    private struct ConfigurationFileState {
        let data: Data?
        let snapshot: MCPClientConfigurationSnapshot
    }

    static let serverName = "jts-terminal"
    /// Bootstrap-only arguments. A process started with these arguments can
    /// initialize and list tool schemas, but cannot discover targets or invoke
    /// tools until an issued registration ID is also present.
    static let directArguments = ["--mcp"]
    static var allowsUnregisteredDirectConfiguration: Bool {
        !AppReleasePolicy.includesNativeRDP
    }

    var homeDirectory: URL
    var fileManager: FileManager
    var registrationRegistryURL: URL
    var configurationAccessStore: MCPClientConfigurationAccessStore
    var registrationEvidenceStore: MCPClientRegistrationEvidenceStore
    /// Deterministic test seam for changing the destination between preparation
    /// and registry activation.
    var beforeRegistrationActivationForTesting: (() throws -> Void)?
    /// Deterministic test seam for changing the destination after the reusable
    /// registry record is active but before the final configuration write.
    var afterRegistrationActivationForTesting: (() throws -> Void)?
    /// Deterministic test seam immediately before the atomic filesystem install.
    var beforeConfigurationInstallForTesting: (() throws -> Void)?
    /// Deterministic test seam after the atomic install but before the installed
    /// object is verified private and bound to the staged inode.
    var afterConfigurationInstallForTesting: (() throws -> Void)?

    init(
        homeDirectory: URL? = nil,
        fileManager: FileManager = .default,
        registrationRegistryURL: URL? = nil,
        configurationAccessStore: MCPClientConfigurationAccessStore? = nil,
        registrationEvidenceStore: MCPClientRegistrationEvidenceStore? = nil,
        beforeRegistrationActivationForTesting: (() throws -> Void)? = nil,
        afterRegistrationActivationForTesting: (() throws -> Void)? = nil,
        beforeConfigurationInstallForTesting: (() throws -> Void)? = nil,
        afterConfigurationInstallForTesting: (() throws -> Void)? = nil
    ) {
        let isUsingProductionLocations = homeDirectory == nil
        let resolvedHomeDirectory = homeDirectory
            ?? MCPClientHostEnvironment.accountHomeDirectory(fileManager: fileManager)
        self.homeDirectory = resolvedHomeDirectory
        self.fileManager = fileManager
        if let registrationRegistryURL {
            self.registrationRegistryURL = registrationRegistryURL
        } else if isUsingProductionLocations {
            self.registrationRegistryURL = MCPClientHostEnvironment
                .privateRegistrationRegistryURL(fileManager: fileManager)
        } else {
            self.registrationRegistryURL = resolvedHomeDirectory
                .appendingPathComponent(
                    "Library/Application Support/JTS Terminal/Security",
                    isDirectory: true
                )
                .appendingPathComponent("mcp-client-registrations-v1.json")
        }
        self.configurationAccessStore = configurationAccessStore
            ?? (isUsingProductionLocations ? MCPClientConfigurationAccessStore() : .disabled)
        self.registrationEvidenceStore = registrationEvidenceStore
            ?? MCPClientRegistrationEvidenceStore(
                rootURL: self.registrationRegistryURL
                    .deletingLastPathComponent()
                    .appendingPathComponent(
                        "MCPRegistrationEvidence",
                        isDirectory: true
                    ),
                fileManager: fileManager
            )
        self.beforeRegistrationActivationForTesting = beforeRegistrationActivationForTesting
        self.afterRegistrationActivationForTesting = afterRegistrationActivationForTesting
        self.beforeConfigurationInstallForTesting = beforeConfigurationInstallForTesting
        self.afterConfigurationInstallForTesting = afterConfigurationInstallForTesting
    }

    var registrationRegistry: MCPClientRegistrationRegistry {
        MCPClientRegistrationRegistry(storageURL: registrationRegistryURL, fileManager: fileManager)
    }

    static func arguments(registrationID: String) -> [String] {
        ["--mcp", "--mcp-client-registration", registrationID]
    }

    var codexConfigURL: URL {
        homeDirectory
            .appendingPathComponent(".codex", isDirectory: true)
            .appendingPathComponent("config.toml")
    }

    /// User-scope Grok Build / Grok CLI config (`grok`).
    /// Official MCP entries live under `[mcp_servers.<name>]` in
    /// `~/.grok/config.toml` (or `$GROK_HOME/config.toml` when set by the user
    /// outside this sandboxed registrar path).
    var grokCLIConfigURL: URL {
        homeDirectory
            .appendingPathComponent(".grok", isDirectory: true)
            .appendingPathComponent("config.toml")
    }

    var claudeDesktopConfigURL: URL {
        homeDirectory
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("Application Support", isDirectory: true)
            .appendingPathComponent("Claude", isDirectory: true)
            .appendingPathComponent("claude_desktop_config.json")
    }

    /// User-scope MCP config for the Claude Code CLI (`claude`).
    /// A single large JSON object that also holds theme, startup counters,
    /// project state, etc. — registration must merge, never overwrite.
    var claudeCLIConfigURL: URL {
        homeDirectory
            .appendingPathComponent(".claude.json")
    }

    /// Canonical MCP config shared by Antigravity 2.0 and Gemini Desktop
    /// (`~/.gemini/config/mcp_config.json`). Both clients consume the same
    /// stdio `mcpServers.jts-terminal` entry; Gemini Desktop requires the
    /// non-sandboxed Direct edition because `Gemini.app` runs stdio servers
    /// inside `/usr/bin/sandbox-exec`.
    var geminiDesktopConfigURL: URL {
        homeDirectory
            .appendingPathComponent(".gemini", isDirectory: true)
            .appendingPathComponent("config", isDirectory: true)
            .appendingPathComponent("mcp_config.json")
    }

    var antigravityConfigURL: URL {
        geminiDesktopConfigURL
    }

    /// User-scope Cursor MCP config for the Cursor IDE and Cursor Agent CLI.
    /// Official global stdio entries live under `mcpServers` in `~/.cursor/mcp.json`.
    var cursorConfigURL: URL {
        homeDirectory
            .appendingPathComponent(".cursor", isDirectory: true)
            .appendingPathComponent("mcp.json")
    }

    /// DSH's desktop profile manages MCP servers as Loader rows. JTS Terminal
    /// registers itself through a JTS-owned JSON entry list plus one stable
    /// `cordis:include` pointer in the profile patch.
    var deepSeekHarnessProfileDirectoryURL: URL {
        MCPDeepSeekHarnessConfiguration.profileDirectoryURL(
            homeDirectory: homeDirectory
        )
    }

    var deepSeekHarnessPatchURL: URL {
        MCPDeepSeekHarnessConfiguration.patchURL(
            homeDirectory: homeDirectory
        )
    }

    var deepSeekHarnessConfigURL: URL {
        MCPDeepSeekHarnessConfiguration.configurationURL(
            homeDirectory: homeDirectory
        )
    }

    func register(_ client: MCPClientKind, commandPath: String) throws -> MCPClientRegistrationResult {
        try register(client, commandPath: commandPath, destinationURL: defaultConfigURL(for: client))
    }

    func register(
        _ client: MCPClientKind,
        commandPath: String,
        destinationURL: URL
    ) throws -> MCPClientRegistrationResult {
        let preview = try registrationPreview(
            for: client,
            commandPath: commandPath,
            destinationURL: destinationURL
        )
        return try register(preview)
    }

    func register(_ preview: MCPClientRegistrationPreview) throws -> MCPClientRegistrationResult {
        let verifiedState = try requireCurrentConfigurationSnapshot(for: preview)
        let updatedData = try registeredConfigurationData(
            for: preview,
            existingData: verifiedState.data
        )

        if preview.client == .deepSeekHarness {
            // DSH creates its own profile on first launch. JTS Terminal only
            // registers into an existing profile and never creates ~/.dsh.
            try requireDeepSeekHarnessProfileDirectory(
                preview.destinationURL.deletingLastPathComponent()
            )
            // Reject a conflicting or unparseable profile patch before the
            // registration identity is activated or the include JSON is written.
            try validateDeepSeekHarnessIncludeRow(
                configurationURL: preview.destinationURL
            )
        }
        try fileManager.createDirectory(
            at: preview.destinationURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try beforeRegistrationActivationForTesting?()
        try requireCurrentConfigurationSnapshot(for: preview)
        _ = try registrationRegistry.activate(preview.registration)
        try afterRegistrationActivationForTesting?()
        try requireCurrentConfigurationSnapshot(for: preview)
        if let previousData = verifiedState.data {
            try backUpConfiguration(previousData, for: preview.destinationURL)
        }
        try write(
            updatedData,
            to: preview.destinationURL,
            expectedSnapshot: preview.configurationSnapshot
        )
        if preview.client == .deepSeekHarness {
            try ensureDeepSeekHarnessIncludeRow(
                configurationURL: preview.destinationURL
            )
        }
        // The external config may not remain readable after this Powerbox
        // scope ends. A private completion receipt lets the menu remember that
        // this exact validated command and identity finished installing.
        try? registrationEvidenceStore.recordCompletedInstall(
            registration: preview.registration,
            commandPath: preview.commandPath,
            installedConfiguration: updatedData
        )

        return MCPClientRegistrationResult(
            client: preview.client,
            configPath: preview.destinationURL.path,
            registrationID: preview.registration.registrationID
        )
    }

    /// One private copy of the previous file, replaced on each change, so a
    /// user can restore what JTS Terminal changed.
    static func backupURL(for configurationURL: URL) -> URL {
        configurationURL.deletingLastPathComponent()
            .appendingPathComponent(configurationURL.lastPathComponent + ".jts-terminal-backup")
    }

    private func backUpConfiguration(_ data: Data, for configurationURL: URL) throws {
        let backupURL = Self.backupURL(for: configurationURL)
        let state = try configurationFileState(at: backupURL)
        guard state.data != data else { return }
        try write(data, to: backupURL, expectedSnapshot: state.snapshot, runsTestSeams: false)
    }

    /// Removes the jts-terminal entry from the client's configuration and
    /// revokes its registration ID, so a client still holding the old ID is
    /// refused. Codex Desktop and Codex CLI share one file and one ID.
    /// Returns whether an entry was removed from the file.
    @discardableResult
    func unregister(_ client: MCPClientKind, destinationURL: URL? = nil) throws -> Bool {
        let url = (destinationURL ?? defaultConfigURL(for: client)).standardizedFileURL
        let state = try configurationFileState(at: url)
        var didRemoveEntry = false
        if let data = state.data,
           let updated = try configurationDataRemovingEntry(for: client, data: data, path: url.path) {
            try backUpConfiguration(data, for: url)
            try write(updated, to: url, expectedSnapshot: state.snapshot)
            didRemoveEntry = true
        }
        _ = try registrationRegistry.remove(configurationURL: url)
        return didRemoveEntry
    }

    private func configurationDataRemovingEntry(
        for client: MCPClientKind,
        data: Data,
        path: String
    ) throws -> Data? {
        switch client {
        case .codexDesktop, .codexCLI, .grokCLI:
            guard let text = String(data: data, encoding: .utf8) else {
                throw CocoaError(.fileReadInapplicableStringEncoding)
            }
            let header = "[mcp_servers.\(Self.serverName)]"
            guard Self.tomlSection(named: header, in: text) != nil else { return nil }
            return Data(Self.replacingTOMLSection(named: header, in: text, with: "").utf8)
        case .antigravity, .claudeDesktop, .claudeCLI, .cursor, .geminiDesktop:
            var root = try readJSONObject(data: data, path: path)
            guard var servers = root["mcpServers"] as? [String: Any],
                  servers[Self.serverName] != nil else {
                return nil
            }
            servers.removeValue(forKey: Self.serverName)
            root["mcpServers"] = servers
            var updated = try JSONSerialization.data(
                withJSONObject: root,
                options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            )
            updated.append(0x0A)
            return updated
        case .deepSeekHarness:
            guard !data.isEmpty else { return nil }
            let object: Any
            do {
                object = try JSONSerialization.jsonObject(with: data)
            } catch {
                throw MCPClientRegistrationError.invalidJSON(path: path)
            }
            guard var entries = object as? [[String: Any]] else {
                throw MCPClientRegistrationError.invalidJSONArray(path: path)
            }
            let originalCount = entries.count
            entries.removeAll {
                $0["id"] as? String == MCPDeepSeekHarnessConfiguration.serverEntryID
            }
            guard entries.count != originalCount else { return nil }
            var updated = try JSONSerialization.data(
                withJSONObject: entries,
                options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            )
            updated.append(0x0A)
            return updated
        }
    }

    func activateRegistration(_ preview: MCPClientRegistrationPreview) throws {
        try requireCurrentConfigurationSnapshot(for: preview)
        _ = try registrationRegistry.activate(preview.registration)
    }

    func defaultConfigURL(for client: MCPClientKind) -> URL {
        switch client {
        case .codexDesktop, .codexCLI: return codexConfigURL
        case .grokCLI: return grokCLIConfigURL
        case .antigravity: return antigravityConfigURL
        case .claudeDesktop: return claudeDesktopConfigURL
        case .claudeCLI: return claudeCLIConfigURL
        case .cursor: return cursorConfigURL
        case .geminiDesktop: return geminiDesktopConfigURL
        case .deepSeekHarness: return deepSeekHarnessConfigURL
        }
    }

    func canonicalConfigurationDirectoryURL(
        for client: MCPClientKind
    ) -> URL {
        defaultConfigURL(for: client)
            .deletingLastPathComponent()
            .standardizedFileURL
    }

    func validateCanonicalConfigurationDirectory(
        _ selectedURL: URL,
        for configurationURL: URL
    ) throws -> URL {
        let expectedDirectory = configurationURL
            .standardizedFileURL
            .deletingLastPathComponent()
        let selectedDirectory = selectedURL.standardizedFileURL
        guard selectedDirectory == expectedDirectory else {
            throw MCPClientRegistrationError
                .unexpectedConfigurationAuthorization(
                    expectedDirectory: expectedDirectory.path,
                    selectedDirectory: selectedDirectory.path
                )
        }
        return selectedDirectory
    }

    func registrationPreview(
        for client: MCPClientKind,
        commandPath: String,
        destinationURL: URL? = nil
    ) throws -> MCPClientRegistrationPreview {
        let url = destinationURL ?? defaultConfigURL(for: client)
        let configurationState = try configurationFileState(at: url)
        let registration = try registrationRegistry.previewRecord(for: client, configurationURL: url)
        let arguments = Self.arguments(registrationID: registration.registrationID)
        let proposed = focusedEntryText(
            for: client,
            commandPath: commandPath,
            arguments: arguments
        )
        let current = try focusedExistingEntry(
            for: client,
            data: configurationState.data,
            path: url.path
        ) ?? "<not configured>"
        return MCPClientRegistrationPreview(
            client: client,
            destinationURL: url,
            registration: registration,
            configurationSnapshot: configurationState.snapshot,
            commandPath: commandPath,
            arguments: arguments,
            configurationSnippet: proposed,
            focusedDiff: """
            Target: \(url.path)
            Target exists: \(configurationState.snapshot.exists)
            Target SHA-256: \(configurationState.snapshot.sha256)
            Target bytes: \(configurationState.snapshot.byteCount)
            Command: \(commandPath)
            Args: \(arguments)

            --- current jts-terminal entry
            \(current)
            +++ proposed jts-terminal entry
            \(proposed)
            """
        )
    }

    @discardableResult
    private func requireCurrentConfigurationSnapshot(
        for preview: MCPClientRegistrationPreview
    ) throws -> ConfigurationFileState {
        let state = try configurationFileState(at: preview.destinationURL)
        guard state.snapshot == preview.configurationSnapshot else {
            throw MCPClientRegistrationRegistryError.previewChanged
        }
        return state
    }

    private func configurationFileState(at url: URL) throws -> ConfigurationFileState {
        var pathStatus = stat()
        let statusResult = url.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else {
                errno = EINVAL
                return -1
            }
            return lstat(path, &pathStatus)
        }
        if statusResult != 0 {
            let code = errno
            if code == ENOENT {
                return ConfigurationFileState(
                    data: nil,
                    snapshot: configurationSnapshot(data: Data(), exists: false)
                )
            }
            throw PrivateFileSecurityError.operationFailed(path: url.path, code: code)
        }
        try requireSafeConfigurationTopology(pathStatus, path: url.path)

        let descriptor = url.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else {
                errno = EINVAL
                return -1
            }
            return open(path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        }
        guard descriptor >= 0 else {
            let code = errno
            if code == ENOENT {
                return ConfigurationFileState(
                    data: nil,
                    snapshot: configurationSnapshot(data: Data(), exists: false)
                )
            }
            if code == ELOOP {
                throw MCPClientRegistrationError.unsafeConfigurationTopology(path: url.path)
            }
            throw PrivateFileSecurityError.operationFailed(path: url.path, code: code)
        }
        defer { close(descriptor) }

        var openedStatus = stat()
        guard fstat(descriptor, &openedStatus) == 0 else {
            throw PrivateFileSecurityError.operationFailed(
                path: url.path,
                code: errno == 0 ? EIO : errno
            )
        }
        try requireSafeConfigurationTopology(openedStatus, path: url.path)

        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: false)
        let data = try handle.readToEnd() ?? Data()

        var finalStatus = stat()
        guard fstat(descriptor, &finalStatus) == 0 else {
            throw PrivateFileSecurityError.operationFailed(
                path: url.path,
                code: errno == 0 ? EIO : errno
            )
        }
        try requireSafeConfigurationTopology(finalStatus, path: url.path)
        return ConfigurationFileState(
            data: data,
            snapshot: configurationSnapshot(data: data, exists: true)
        )
    }

    private func requireSafeConfigurationTopology(
        _ status: stat,
        path: String
    ) throws {
        guard status.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG),
              status.st_nlink == 1 else {
            throw MCPClientRegistrationError.unsafeConfigurationTopology(path: path)
        }
    }

    private func configurationSnapshot(
        data: Data,
        exists: Bool
    ) -> MCPClientConfigurationSnapshot {
        let sha256 = SHA256.hash(data: data)
            .map { String(format: "%02x", $0) }
            .joined()
        return MCPClientConfigurationSnapshot(
            exists: exists,
            sha256: sha256,
            byteCount: data.count
        )
    }

    func registrationStatuses(commandPath: String) -> [MCPClientRegistrationStatus] {
        MCPClientKind.registrationDisplayOrder.map {
            registrationStatus(for: $0, commandPath: commandPath)
        }
    }

    func registrationStatus(
        for client: MCPClientKind,
        commandPath: String
    ) -> MCPClientRegistrationStatus {
        let defaultURL = defaultConfigURL(for: client)
            .standardizedFileURL
        let canonicalConfigurationKey = defaultURL.path
        var unavailablePath: String?
        let scopedStatus = configurationAccessStore.withAccess(for: client) {
            url -> MCPClientRegistrationStatus? in
            guard url.standardizedFileURL == defaultURL else {
                return nil
            }
            return registrationStatus(
                for: client,
                commandPath: commandPath,
                configurationURL: url
            )
        }
        switch scopedStatus {
        case .value(let status):
            if let status {
                return status
            }
        case .accessRequired(let path):
            if URL(fileURLWithPath: path).standardizedFileURL.path
                == canonicalConfigurationKey {
                unavailablePath = canonicalConfigurationKey
            }
        case .invalid(let message):
            return MCPClientRegistrationStatus(
                client: client,
                configPath: canonicalConfigurationKey,
                state: .invalidConfiguration(message)
            )
        case .notStored:
            break
        }

        let directStatus = registrationStatus(
            for: client,
            commandPath: commandPath,
            configurationURL: defaultURL
        )
        if directStatus.state != .notRegistered &&
            directStatus.state != .accessRequired {
            return directStatus
        }
        if directStatus.state == .notRegistered,
           let state = try? configurationFileState(at: defaultURL),
           state.data != nil {
            return directStatus
        }

        do {
            let records = try registrationRegistry.records(for: client)
                .filter {
                    $0.configurationKey == canonicalConfigurationKey
                }
            let prioritizedRecords = records.sorted { lhs, rhs in
                let preferredPaths = [
                    unavailablePath,
                    canonicalConfigurationKey
                ].compactMap { $0 }
                let lhsIndex = preferredPaths.firstIndex(
                    of: lhs.configurationKey
                ) ?? preferredPaths.count
                let rhsIndex = preferredPaths.firstIndex(
                    of: rhs.configurationKey
                ) ?? preferredPaths.count
                if lhsIndex != rhsIndex {
                    return lhsIndex < rhsIndex
                }
                return lhs.createdAt > rhs.createdAt
            }
            for record in prioritizedRecords {
                if let verification = try registrationEvidenceStore
                    .verification(
                        for: record,
                        commandPath: commandPath
                    ) {
                    return MCPClientRegistrationStatus(
                        client: client,
                        configPath: record.configurationKey,
                        state: .registered,
                        verification: verification
                    )
                }
            }
            if let candidate = prioritizedRecords.first {
                if directStatus.state == .notRegistered,
                   candidate.configurationKey == canonicalConfigurationKey {
                    return directStatus
                }
                return MCPClientRegistrationStatus(
                    client: client,
                    configPath: candidate.configurationKey,
                    state: .accessRequired
                )
            }
        } catch {
            return MCPClientRegistrationStatus(
                client: client,
                configPath: canonicalConfigurationKey,
                state: .invalidConfiguration(error.localizedDescription)
            )
        }
        if directStatus.state == .accessRequired {
            return directStatus
        }
        return MCPClientRegistrationStatus(
            client: client,
            configPath: canonicalConfigurationKey,
            state: .notRegistered
        )
    }

    func recordObservedRuntime(
        registration: MCPClientRegistrationRecord,
        commandPath: String
    ) throws {
        try registrationEvidenceStore.recordObservedRuntime(
            registration: registration,
            commandPath: commandPath
        )
    }

    func registrationStatus(
        for client: MCPClientKind,
        commandPath: String,
        configurationURL: URL
    ) -> MCPClientRegistrationStatus {
        switch client {
        case .codexDesktop:
            return tomlRegistrationStatus(
                client: .codexDesktop,
                url: configurationURL,
                commandPath: commandPath
            )
        case .codexCLI:
            return tomlRegistrationStatus(
                client: .codexCLI,
                url: configurationURL,
                commandPath: commandPath
            )
        case .grokCLI:
            return tomlRegistrationStatus(
                client: .grokCLI,
                url: configurationURL,
                commandPath: commandPath
            )
        case .antigravity:
            return jsonRegistrationStatus(
                client: .antigravity,
                url: configurationURL,
                commandPath: commandPath,
                requiresType: false
            )
        case .claudeDesktop:
            return jsonRegistrationStatus(
                client: .claudeDesktop,
                url: configurationURL,
                commandPath: commandPath,
                requiresType: true
            )
        case .claudeCLI:
            return jsonRegistrationStatus(
                client: .claudeCLI,
                url: configurationURL,
                commandPath: commandPath,
                requiresType: true
            )
        case .cursor:
            return jsonRegistrationStatus(
                client: .cursor,
                url: configurationURL,
                commandPath: commandPath,
                requiresType: true
            )
        case .geminiDesktop:
            return jsonRegistrationStatus(
                client: .geminiDesktop,
                url: configurationURL,
                commandPath: commandPath,
                requiresType: false
            )
        case .deepSeekHarness:
            return deepSeekHarnessRegistrationStatus(
                client: .deepSeekHarness,
                url: configurationURL,
                commandPath: commandPath
            )
        }
    }

    private func deepSeekHarnessRegistrationStatus(
        client: MCPClientKind,
        url: URL,
        commandPath: String
    ) -> MCPClientRegistrationStatus {
        let path = url.path
        let patchURL = url
            .deletingLastPathComponent()
            .appendingPathComponent(
                MCPDeepSeekHarnessConfiguration.profilePatchFileName
            )

        let configurationState: ConfigurationFileState
        do {
            configurationState = try configurationFileState(at: url)
        } catch PrivateFileSecurityError.operationFailed(_, let code)
            where code == EACCES || code == EPERM {
            return MCPClientRegistrationStatus(
                client: client,
                configPath: path,
                state: .accessRequired
            )
        } catch {
            return MCPClientRegistrationStatus(
                client: client,
                configPath: path,
                state: .invalidConfiguration(error.localizedDescription)
            )
        }

        let patchState: ConfigurationFileState
        do {
            patchState = try configurationFileState(at: patchURL)
        } catch PrivateFileSecurityError.operationFailed(_, let code)
            where code == EACCES || code == EPERM {
            return MCPClientRegistrationStatus(
                client: client,
                configPath: path,
                state: .accessRequired
            )
        } catch {
            return MCPClientRegistrationStatus(
                client: client,
                configPath: path,
                state: .invalidConfiguration(error.localizedDescription)
            )
        }
        guard let configurationData = configurationState.data else {
            return MCPClientRegistrationStatus(
                client: client,
                configPath: path,
                state: .notRegistered
            )
        }

        let entries: [[String: Any]]
        do {
            let object = try JSONSerialization.jsonObject(
                with: configurationData
            )
            guard let array = object as? [[String: Any]] else {
                return MCPClientRegistrationStatus(
                    client: client,
                    configPath: path,
                    state: .invalidConfiguration(
                        MCPClientRegistrationError.invalidJSONArray(path: path)
                            .localizedDescription
                    )
                )
            }
            entries = array
        } catch {
            return MCPClientRegistrationStatus(
                client: client,
                configPath: path,
                state: .invalidConfiguration(error.localizedDescription)
            )
        }

        guard let entry = entries.first(where: {
            $0["id"] as? String
                == MCPDeepSeekHarnessConfiguration.serverEntryID
        }) else {
            return MCPClientRegistrationStatus(
                client: client,
                configPath: path,
                state: .notRegistered
            )
        }

        let patchText = patchState.data.flatMap {
            String(data: $0, encoding: .utf8)
        } ?? ""
        let includeMatches: Bool
        switch MCPDeepSeekHarnessConfiguration.includeRowState(
            in: patchText,
            expectedPath: path
        ) {
        case .canonical:
            includeMatches = true
        case .missing, .conflicting:
            includeMatches = false
        }

        guard let configuration = entry["config"] as? [String: Any],
              entry["name"] as? String
                == MCPDeepSeekHarnessConfiguration.clientPackage,
              configuration["serverName"] as? String == Self.serverName,
              configuration["transport"] as? String == "stdio",
              entry["disabled"] as? Bool != true else {
            return MCPClientRegistrationStatus(
                client: client,
                configPath: path,
                state: .needsUpdate
            )
        }

        let expectedArguments: [String]
        do {
            guard let registration = try registrationRegistry.record(for: url)
            else {
                return MCPClientRegistrationStatus(
                    client: client,
                    configPath: path,
                    state: .needsUpdate
                )
            }
            expectedArguments = Self.arguments(
                registrationID: registration.registrationID
            )
        } catch {
            return MCPClientRegistrationStatus(
                client: client,
                configPath: path,
                state: .invalidConfiguration(error.localizedDescription)
            )
        }

        let configuredCommand = configuration["command"] as? String
        let commandMatches = configuredCommand.map {
            Self.commandMatchesRegistration(
                configuredCommand: $0,
                expectedCommand: commandPath,
                fileManager: fileManager
            )
        } ?? false
        let argsMatch = configuration["args"] as? [String] == expectedArguments
        let isRegistered = includeMatches && commandMatches && argsMatch
        return MCPClientRegistrationStatus(
            client: client,
            configPath: path,
            state: isRegistered ? .registered : .needsUpdate,
            verification: isRegistered ? .configuration : nil
        )
    }

    func registerCodex(commandPath: String) throws -> MCPClientRegistrationResult {
        try register(.codexDesktop, commandPath: commandPath)
    }

    /// Codex CLI reads the same `~/.codex/config.toml` as Codex Desktop, so this
    /// writes the identical `[mcp_servers.jts-terminal]` section. It exists as a
    /// distinct menu entry so users can register by the name they know the tool by.
    func registerCodexCLI(commandPath: String) throws -> MCPClientRegistrationResult {
        try register(.codexCLI, commandPath: commandPath)
    }

    /// Registers jts-terminal into Grok Build / Grok CLI user config
    /// (`~/.grok/config.toml`) under `[mcp_servers.jts-terminal]`.
    func registerGrokCLI(commandPath: String) throws -> MCPClientRegistrationResult {
        try register(.grokCLI, commandPath: commandPath)
    }

    private func registeredConfigurationData(
        for preview: MCPClientRegistrationPreview,
        existingData: Data?
    ) throws -> Data {
        switch preview.client {
        case .codexDesktop, .codexCLI, .grokCLI:
            let existingText: String
            if let existingData {
                guard let decoded = String(data: existingData, encoding: .utf8) else {
                    throw CocoaError(.fileReadInapplicableStringEncoding)
                }
                existingText = decoded
            } else {
                existingText = ""
            }
            return Data(try registeredTOMLText(for: preview, existingText: existingText).utf8)
        case .antigravity, .claudeDesktop, .claudeCLI, .cursor, .geminiDesktop:
            return try registeredJSONData(for: preview, existingData: existingData)
        case .deepSeekHarness:
            return try deepSeekHarnessConfigurationData(
                for: preview,
                existingData: existingData
            )
        }
    }

    private func deepSeekHarnessConfigurationData(
        for preview: MCPClientRegistrationPreview,
        existingData: Data?
    ) throws -> Data {
        var entries: [[String: Any]] = []
        if let existingData, !existingData.isEmpty {
            let object: Any
            do {
                object = try JSONSerialization.jsonObject(with: existingData)
            } catch {
                throw MCPClientRegistrationError.invalidJSON(
                    path: preview.destinationURL.path
                )
            }
            guard let array = object as? [[String: Any]] else {
                throw MCPClientRegistrationError.invalidJSONArray(
                    path: preview.destinationURL.path
                )
            }
            entries = array
        }

        let entry = MCPDeepSeekHarnessConfiguration.serverEntry(
            commandPath: preview.commandPath,
            arguments: preview.arguments
        )
        if let index = entries.firstIndex(where: {
            $0["id"] as? String
                == MCPDeepSeekHarnessConfiguration.serverEntryID
        }) {
            entries[index] = entry
        } else {
            entries.append(entry)
        }

        var data = try JSONSerialization.data(
            withJSONObject: entries,
            options: [.prettyPrinted, .sortedKeys]
        )
        data.append(0x0A)
        return data
    }

    /// DSH owns the creation of `~/.dsh/profiles/desktop`. Registration only
    /// proceeds when that profile already exists; an EACCES here is deliberately
    /// surfaced as an authorization error so the menu can request the one
    /// canonical-directory Powerbox grant instead of creating a parallel profile.
    private func requireDeepSeekHarnessProfileDirectory(
        _ directoryURL: URL
    ) throws {
        var status = stat()
        let result = directoryURL.withUnsafeFileSystemRepresentation {
            path -> Int32 in
            guard let path else {
                errno = EINVAL
                return -1
            }
            return lstat(path, &status)
        }
        if result == 0 {
            guard status.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR) else {
                throw MCPClientRegistrationError
                    .deepSeekHarnessProfileMissing(path: directoryURL.path)
            }
            return
        }
        let code = errno
        if code == ENOENT {
            throw MCPClientRegistrationError
                .deepSeekHarnessProfileMissing(path: directoryURL.path)
        }
        throw PrivateFileSecurityError.operationFailed(
            path: directoryURL.path,
            code: code
        )
    }

    /// Validates the profile patch without writing it. A conflicting entry or a
    /// non-list document must fail before JTS Terminal touches any file.
    private func validateDeepSeekHarnessIncludeRow(
        configurationURL: URL
    ) throws {
        let patchURL = configurationURL
            .deletingLastPathComponent()
            .appendingPathComponent(
                MCPDeepSeekHarnessConfiguration.profilePatchFileName
            )
        let state = try configurationFileState(at: patchURL)
        let text: String
        if let data = state.data {
            guard let decoded = String(data: data, encoding: .utf8) else {
                throw MCPClientRegistrationError
                    .unsupportedDeepSeekHarnessProfile(path: patchURL.path)
            }
            text = decoded
        } else {
            text = ""
        }

        switch MCPDeepSeekHarnessConfiguration.includeRowState(
            in: text,
            expectedPath: configurationURL.path
        ) {
        case .canonical:
            return
        case .conflicting(let reason):
            throw MCPClientRegistrationError
                .deepSeekHarnessConfigurationConflict(
                    path: patchURL.path,
                    reason: reason
                )
        case .missing:
            // Validate the document shape now; the actual append happens after
            // the include JSON carries a valid registration identity.
            _ = try MCPDeepSeekHarnessConfiguration.appendingIncludeRow(
                to: text,
                configurationPath: configurationURL.path,
                patchPath: patchURL.path
            )
        }
    }

    /// Adds the single stable `cordis:include` pointer to the DSH profile
    /// patch. The include file itself is rewritten on every registration, so
    /// this YAML is only touched once and unrelated patches are preserved.
    private func ensureDeepSeekHarnessIncludeRow(
        configurationURL: URL
    ) throws {
        let patchURL = configurationURL
            .deletingLastPathComponent()
            .appendingPathComponent(
                MCPDeepSeekHarnessConfiguration.profilePatchFileName
            )
        let state = try configurationFileState(at: patchURL)
        let text: String
        if let data = state.data {
            guard let decoded = String(data: data, encoding: .utf8) else {
                throw MCPClientRegistrationError
                    .unsupportedDeepSeekHarnessProfile(path: patchURL.path)
            }
            text = decoded
        } else {
            text = ""
        }

        switch MCPDeepSeekHarnessConfiguration.includeRowState(
            in: text,
            expectedPath: configurationURL.path
        ) {
        case .canonical:
            return
        case .conflicting(let reason):
            throw MCPClientRegistrationError
                .deepSeekHarnessConfigurationConflict(
                    path: patchURL.path,
                    reason: reason
                )
        case .missing:
            let updated = try MCPDeepSeekHarnessConfiguration
                .appendingIncludeRow(
                    to: text,
                    configurationPath: configurationURL.path,
                    patchPath: patchURL.path
                )
            try write(
                Data(updated.utf8),
                to: patchURL,
                expectedSnapshot: state.snapshot
            )
        }
    }

    private func registeredTOMLText(
        for preview: MCPClientRegistrationPreview,
        existingText: String
    ) throws -> String {
        let header = "[mcp_servers.\(Self.serverName)]"
        guard !Self.definesServerOutsideTOMLTable(existingText) else {
            throw MCPClientRegistrationError.unsupportedTOMLEntry(path: preview.destinationURL.path)
        }
        // Keep keys the user added to this table (env, enabled, timeouts);
        // registration owns only command and args.
        let preserved = Self.tomlSection(named: header, in: existingText)
            .map(Self.tomlLinesKeepingUserKeys) ?? []
        let replacement = ([
            header,
            "command = \(Self.tomlStringLiteral(preview.commandPath))",
            "args = [\(preview.arguments.map(Self.tomlStringLiteral).joined(separator: ", "))]",
        ] + preserved).joined(separator: "\n")
        return Self.replacingTOMLSection(
            named: header,
            in: existingText,
            with: replacement
        )
    }

    /// The jts-terminal table's lines without `command` and `args` (including
    /// a multi-line args array), comments and blank lines kept in place.
    static func tomlLinesKeepingUserKeys(_ section: [String]) -> [String] {
        var kept: [String] = []
        var isSkippingArray = false
        for line in section {
            if isSkippingArray {
                if line.contains("]") { isSkippingArray = false }
                continue
            }
            let key = tomlKey(of: line)
            if key == "command" || key == "args" {
                let value = line.split(separator: "=", maxSplits: 1).dropFirst().first ?? ""
                if key == "args", value.contains("["), !value.contains("]") {
                    isSkippingArray = true
                }
                continue
            }
            kept.append(line)
        }
        while kept.last?.trimmingCharacters(in: .whitespaces).isEmpty == true {
            kept.removeLast()
        }
        return kept
    }

    /// Whether the file defines jts-terminal in a form this registrar cannot
    /// merge: an inline table under `[mcp_servers]`, dotted keys, or a root
    /// `mcp_servers = { ... }`. Appending a table would define the server
    /// twice, which TOML readers reject.
    static func definesServerOutsideTOMLTable(_ text: String) -> Bool {
        let ownTable = "mcp_servers.\(serverName)"
        var currentTable = ""
        for line in tomlLines(text) {
            if let header = normalizedTOMLTableHeader(line) {
                currentTable = header
                    .trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
                continue
            }
            guard let key = tomlKey(of: line) else { continue }
            if currentTable == ownTable || currentTable.hasPrefix(ownTable + ".") {
                continue
            }
            let fullKey = currentTable.isEmpty ? key : "\(currentTable).\(key)"
            if fullKey == ownTable || fullKey.hasPrefix(ownTable + ".") {
                return true
            }
            if fullKey == "mcp_servers", line.contains(serverName) {
                return true
            }
        }
        return false
    }

    /// The dotted key of a `key = value` line with quotes and spaces removed,
    /// or nil for comments, blank lines and array continuations.
    static func tomlKey(of line: String) -> String? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, !trimmed.hasPrefix("#"),
              let equals = trimmed.firstIndex(of: "=") else {
            return nil
        }
        let key = trimmed[..<equals]
            .filter { $0 != "\"" && $0 != "'" && !$0.isWhitespace }
        guard !key.isEmpty,
              key.allSatisfy({ $0.isLetter || $0.isNumber || "_-.".contains($0) }) else {
            return nil
        }
        return String(key)
    }

    func registerClaudeDesktop(commandPath: String) throws -> MCPClientRegistrationResult {
        try register(.claudeDesktop, commandPath: commandPath)
    }

    /// Registers the jts-terminal MCP server into the Claude Code CLI's user-scope
    /// config (`~/.claude.json`). Registration merges the verified JSON bytes and
    /// only replaces the `mcpServers.jts-terminal` entry, so unrelated keys
    /// (theme, numStartups, projects, etc.) are preserved.
    func registerClaudeCLI(commandPath: String) throws -> MCPClientRegistrationResult {
        try register(.claudeCLI, commandPath: commandPath)
    }

    /// Claude Code permission rule that matches every tool of this server.
    static let claudeCodeToolAllowRule = "mcp__\(serverName)"

    /// Claude Code reads permission rules from its user settings file, not
    /// from `~/.claude.json` where the server itself is registered.
    var claudeCodeSettingsURL: URL {
        Self.claudeCodeSettingsURL(besideClaudeCLIConfiguration: claudeCLIConfigURL)
    }

    /// `~/.claude/settings.json` next to a resolved `~/.claude.json`, so the
    /// Claude CLI folder authorization (the home folder) also covers it.
    static func claudeCodeSettingsURL(besideClaudeCLIConfiguration url: URL) -> URL {
        url.standardizedFileURL
            .deletingLastPathComponent()
            .appendingPathComponent(".claude", isDirectory: true)
            .appendingPathComponent("settings.json")
    }

    /// Whether Claude Code already runs every jts-terminal tool without asking.
    func claudeCodeAllowsAllTools(settingsURL: URL? = nil) throws -> Bool {
        let url = settingsURL ?? claudeCodeSettingsURL
        let state = try configurationFileState(at: url)
        let root = try readJSONObject(data: state.data ?? Data(), path: url.path)
        return Self.claudeCodeAllowRulesCoverServer(root)
    }

    /// Adds the server-wide allow rule to Claude Code's user settings after
    /// the user explicitly chose it. Every other setting and rule is kept, and
    /// a deny rule the user wrote still wins in Claude Code. Returns false when
    /// an equivalent rule already exists.
    @discardableResult
    func allowAllToolsInClaudeCode(settingsURL: URL? = nil) throws -> Bool {
        let url = settingsURL ?? claudeCodeSettingsURL
        let state = try configurationFileState(at: url)
        var root = try readJSONObject(data: state.data ?? Data(), path: url.path)
        guard !Self.claudeCodeAllowRulesCoverServer(root) else { return false }

        var permissions: [String: Any] = [:]
        if let existing = root["permissions"] {
            guard let dictionary = existing as? [String: Any] else {
                throw MCPClientRegistrationError.invalidConfigShape(path: url.path)
            }
            permissions = dictionary
        }
        var allow: [Any] = []
        if let existing = permissions["allow"] {
            guard let rules = existing as? [Any] else {
                throw MCPClientRegistrationError.invalidConfigShape(path: url.path)
            }
            allow = rules
        }
        allow.append(Self.claudeCodeToolAllowRule)
        permissions["allow"] = allow
        root["permissions"] = permissions

        var data = try JSONSerialization.data(
            withJSONObject: root,
            options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        )
        data.append(0x0A)
        try fileManager.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try write(data, to: url, expectedSnapshot: state.snapshot)
        return true
    }

    static func claudeCodeAllowRulesCoverServer(_ root: [String: Any]) -> Bool {
        guard let permissions = root["permissions"] as? [String: Any],
              let allow = permissions["allow"] as? [Any] else {
            return false
        }
        let rules = Set(allow.compactMap {
            ($0 as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        })
        return rules.contains(claudeCodeToolAllowRule)
            || rules.contains("\(claudeCodeToolAllowRule)__*")
    }

    func registerAntigravity(commandPath: String) throws -> MCPClientRegistrationResult {
        try register(.antigravity, commandPath: commandPath)
    }

    /// Registers the jts-terminal stdio MCP server into the canonical config
    /// shared by Gemini Desktop and Antigravity 2.0
    /// (`~/.gemini/config/mcp_config.json`), preserving unrelated entries such
    /// as `colab-mcp`.
    func registerGeminiDesktop(commandPath: String) throws -> MCPClientRegistrationResult {
        try register(.geminiDesktop, commandPath: commandPath)
    }

    /// Registers the jts-terminal MCP server into Cursor's user-scope global
    /// config (`~/.cursor/mcp.json`). Registration merges the verified JSON
    /// bytes and only replaces the `mcpServers.jts-terminal` entry.
    func registerCursor(commandPath: String) throws -> MCPClientRegistrationResult {
        try register(.cursor, commandPath: commandPath)
    }

    private func registeredJSONData(
        for preview: MCPClientRegistrationPreview,
        existingData: Data?
    ) throws -> Data {
        var root = try readJSONObject(
            data: existingData ?? Data(),
            path: preview.destinationURL.path
        )
        var mcpServers: [String: Any] = [:]
        if let existing = root["mcpServers"] {
            guard let servers = existing as? [String: Any] else {
                throw MCPClientRegistrationError.invalidConfigShape(path: preview.destinationURL.path)
            }
            mcpServers = servers
        }
        // Keep keys the user added to this entry (env, disabled, timeouts);
        // registration owns only how the server is launched. Strip legacy HTTP
        // fields so migrating from an older HTTP entry never leaves a stray URL
        // or Bearer authorization header alongside the stdio command.
        var server = mcpServers[Self.serverName] as? [String: Any] ?? [:]
        server.removeValue(forKey: "url")
        server.removeValue(forKey: "serverUrl")
        server.removeValue(forKey: "httpUrl")
        if var headers = server["headers"] as? [String: Any] {
            for key in Array(headers.keys) where key.lowercased() == "authorization" {
                headers.removeValue(forKey: key)
            }
            if headers.isEmpty {
                server.removeValue(forKey: "headers")
            } else {
                server["headers"] = headers
            }
        }
        server["command"] = preview.commandPath
        server["args"] = preview.arguments
        if Self.jsonEntryRequiresType(preview.client) {
            server["type"] = "stdio"
        }
        mcpServers[Self.serverName] = server
        root["mcpServers"] = mcpServers

        var data = try JSONSerialization.data(
            withJSONObject: root,
            options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        )
        data.append(0x0A)
        return data
    }

    private func readJSONObject(from url: URL) throws -> [String: Any] {
        guard fileManager.fileExists(atPath: url.path) else {
            return [:]
        }

        let data = try Data(contentsOf: url)
        return try readJSONObject(data: data, path: url.path)
    }

    private func readJSONObject(data: Data, path: String) throws -> [String: Any] {
        guard !data.isEmpty else {
            return [:]
        }

        let object: Any
        do {
            object = try JSONSerialization.jsonObject(with: data)
        } catch {
            throw MCPClientRegistrationError.invalidJSON(path: path)
        }

        guard let dictionary = object as? [String: Any] else {
            throw MCPClientRegistrationError.invalidConfigShape(path: path)
        }
        return dictionary
    }

    private func tomlRegistrationStatus(
        client: MCPClientKind,
        url: URL,
        commandPath: String
    ) -> MCPClientRegistrationStatus {
        let path = url.path
        let configurationState: ConfigurationFileState
        do {
            configurationState = try configurationFileState(at: url)
        } catch PrivateFileSecurityError.operationFailed(_, let code)
            where code == EACCES || code == EPERM {
            return MCPClientRegistrationStatus(
                client: client,
                configPath: path,
                state: .accessRequired
            )
        } catch {
            return MCPClientRegistrationStatus(
                client: client,
                configPath: path,
                state: .invalidConfiguration(error.localizedDescription)
            )
        }
        guard let data = configurationState.data else {
            return MCPClientRegistrationStatus(
                client: client,
                configPath: path,
                state: .notRegistered
            )
        }
        guard let text = String(data: data, encoding: .utf8) else {
            return MCPClientRegistrationStatus(
                client: client,
                configPath: path,
                state: .invalidConfiguration(
                    CocoaError(.fileReadInapplicableStringEncoding).localizedDescription
                )
            )
        }

        guard let section = Self.tomlSection(named: "[mcp_servers.\(Self.serverName)]", in: text) else {
            return MCPClientRegistrationStatus(client: client, configPath: path, state: .notRegistered)
        }

        let expectedArguments: [String]
        do {
            guard let registration = try registrationRegistry.record(for: url) else {
                return MCPClientRegistrationStatus(client: client, configPath: path, state: .needsUpdate)
            }
            expectedArguments = Self.arguments(registrationID: registration.registrationID)
        } catch {
            return MCPClientRegistrationStatus(
                client: client,
                configPath: path,
                state: .invalidConfiguration(error.localizedDescription)
            )
        }

        let configuredCommand = Self.tomlStringValue(for: "command", in: section)
        let commandMatches = configuredCommand.map {
            Self.commandMatchesRegistration(
                configuredCommand: $0,
                expectedCommand: commandPath,
                fileManager: fileManager
            )
        } ?? false
        let hasExpectedArgs = section.contains {
            $0.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: " ", with: "")
                == "args=[\(expectedArguments.map(Self.tomlStringLiteral).joined(separator: ","))]"
        }
        return MCPClientRegistrationStatus(
            client: client,
            configPath: path,
            state: commandMatches && hasExpectedArgs ? .registered : .needsUpdate,
            verification: commandMatches && hasExpectedArgs
                ? .configuration
                : nil
        )
    }

    private func jsonRegistrationStatus(
        client: MCPClientKind,
        url: URL,
        commandPath: String,
        requiresType: Bool
    ) -> MCPClientRegistrationStatus {
        let path = url.path
        let configurationState: ConfigurationFileState
        do {
            configurationState = try configurationFileState(at: url)
        } catch PrivateFileSecurityError.operationFailed(_, let code)
            where code == EACCES || code == EPERM {
            return MCPClientRegistrationStatus(
                client: client,
                configPath: path,
                state: .accessRequired
            )
        } catch {
            return MCPClientRegistrationStatus(
                client: client,
                configPath: path,
                state: .invalidConfiguration(error.localizedDescription)
            )
        }
        guard let data = configurationState.data else {
            return MCPClientRegistrationStatus(
                client: client,
                configPath: path,
                state: .notRegistered
            )
        }

        let root: [String: Any]
        do {
            root = try readJSONObject(data: data, path: path)
        } catch {
            return MCPClientRegistrationStatus(
                client: client,
                configPath: path,
                state: .invalidConfiguration(error.localizedDescription)
            )
        }

        guard let mcpServers = root["mcpServers"] as? [String: Any],
              let server = mcpServers[Self.serverName] as? [String: Any] else {
            return MCPClientRegistrationStatus(client: client, configPath: path, state: .notRegistered)
        }

        let configuredCommand = server["command"] as? String
        let commandMatches = configuredCommand.map {
            Self.commandMatchesRegistration(
                configuredCommand: $0,
                expectedCommand: commandPath,
                fileManager: fileManager
            )
        } ?? false
        let expectedArguments: [String]
        do {
            guard let registration = try registrationRegistry.record(for: url) else {
                return MCPClientRegistrationStatus(client: client, configPath: path, state: .needsUpdate)
            }
            expectedArguments = Self.arguments(registrationID: registration.registrationID)
        } catch {
            return MCPClientRegistrationStatus(
                client: client,
                configPath: path,
                state: .invalidConfiguration(error.localizedDescription)
            )
        }
        let argsMatch = server["args"] as? [String] == expectedArguments
        let configuredType = server["type"] as? String
        let typeMatches = !requiresType || configuredType == nil || configuredType == "stdio"
        let hasLegacyHTTPFields = server["url"] != nil
            || server["serverUrl"] != nil
            || server["httpUrl"] != nil
            || Self.hasAuthorizationHeader(in: server)
        let isRegistered = commandMatches && argsMatch && typeMatches && !hasLegacyHTTPFields
        return MCPClientRegistrationStatus(
            client: client,
            configPath: path,
            state: isRegistered ? .registered : .needsUpdate,
            verification: isRegistered ? .configuration : nil
        )
    }

    private func write(
        _ data: Data,
        to url: URL,
        expectedSnapshot: MCPClientConfigurationSnapshot,
        runsTestSeams: Bool = true
    ) throws {
        let installedSnapshot = configurationSnapshot(data: data, exists: true)
        let stagedFile = try PrivateFileSecurity.createReplacementStagedFile(
            for: url,
            fileManager: fileManager
        )
        var shouldRemoveStaging = true
        defer {
            if shouldRemoveStaging {
                PrivateFileSecurity.removeStaging(
                    stagedFile,
                    fileManager: fileManager
                )
            }
        }

        do {
            try stagedFile.handle.write(contentsOf: data)
            try stagedFile.handle.synchronize()
            try stagedFile.handle.close()
        } catch {
            try? stagedFile.handle.close()
            throw error
        }
        if runsTestSeams {
            try beforeConfigurationInstallForTesting?()
        }
        let currentState = try configurationFileState(at: url)
        guard currentState.snapshot == expectedSnapshot else {
            throw MCPClientRegistrationRegistryError.previewChanged
        }

        if expectedSnapshot.exists {
            if let code = PrivateFileSecurity.renameError(
                from: stagedFile.fileURL,
                to: url,
                flags: UInt32(RENAME_SWAP)
            ) {
                if code == ENOENT {
                    throw MCPClientRegistrationRegistryError.previewChanged
                }
                throw PrivateFileSecurityError.operationFailed(
                    path: url.path,
                    code: code
                )
            }

            let displacedState: ConfigurationFileState
            do {
                displacedState = try configurationFileState(at: stagedFile.fileURL)
            } catch {
                try restoreDisplacedConfiguration(
                    stagedFile,
                    destinationURL: url,
                    installedSnapshot: installedSnapshot,
                    shouldRemoveStaging: &shouldRemoveStaging
                )
                throw error
            }
            guard displacedState.snapshot == expectedSnapshot else {
                try restoreDisplacedConfiguration(
                    stagedFile,
                    destinationURL: url,
                    installedSnapshot: installedSnapshot,
                    shouldRemoveStaging: &shouldRemoveStaging
                )
                throw MCPClientRegistrationRegistryError.previewChanged
            }
        } else {
            if let code = PrivateFileSecurity.renameError(
                from: stagedFile.fileURL,
                to: url,
                flags: UInt32(RENAME_EXCL)
            ) {
                if code == EEXIST {
                    throw MCPClientRegistrationRegistryError.previewChanged
                }
                throw PrivateFileSecurityError.operationFailed(
                    path: url.path,
                    code: code
                )
            }
        }

        do {
            if runsTestSeams {
                try afterConfigurationInstallForTesting?()
            }
            try PrivateFileSecurity.verifyPrivateFile(at: url)
            guard try PrivateFileSecurity.identity(at: url) == stagedFile.identity else {
                throw MCPClientRegistrationError.insecurePermissions(path: url.path)
            }
        } catch {
            if expectedSnapshot.exists {
                try restoreDisplacedConfiguration(
                    stagedFile,
                    destinationURL: url,
                    installedSnapshot: installedSnapshot,
                    shouldRemoveStaging: &shouldRemoveStaging
                )
            } else {
                try removeNewConfigurationAfterFailedVerification(
                    stagedFile,
                    destinationURL: url,
                    installedSnapshot: installedSnapshot,
                    shouldRemoveStaging: &shouldRemoveStaging
                )
            }
            throw MCPClientRegistrationError.insecurePermissions(path: url.path)
        }
    }

    private func removeNewConfigurationAfterFailedVerification(
        _ stagedFile: PrivateStagedFile,
        destinationURL: URL,
        installedSnapshot: MCPClientConfigurationSnapshot,
        shouldRemoveStaging: inout Bool
    ) throws {
        guard (try? PrivateFileSecurity.identity(at: destinationURL))
                == stagedFile.identity,
              (try? configurationFileState(at: destinationURL).snapshot)
                == installedSnapshot else {
            throw MCPClientRegistrationError.insecurePermissions(
                path: destinationURL.path
            )
        }

        if let code = PrivateFileSecurity.renameError(
            from: destinationURL,
            to: stagedFile.fileURL,
            flags: UInt32(RENAME_EXCL)
        ) {
            if code == ENOENT {
                return
            }
            throw PrivateFileSecurityError.operationFailed(
                path: destinationURL.path,
                code: code
            )
        }

        let movedIdentity = try? PrivateFileSecurity.identity(at: stagedFile.fileURL)
        let movedSnapshot = try? configurationFileState(at: stagedFile.fileURL).snapshot
        guard movedIdentity == stagedFile.identity,
              movedSnapshot == installedSnapshot else {
            if PrivateFileSecurity.renameError(
                from: stagedFile.fileURL,
                to: destinationURL,
                flags: UInt32(RENAME_EXCL)
            ) != nil {
                shouldRemoveStaging = false
                throw MCPClientRegistrationError.commitRecoveryRequired(
                    path: destinationURL.path,
                    recoveryPath: stagedFile.fileURL.path
                )
            }
            throw MCPClientRegistrationError.insecurePermissions(
                path: destinationURL.path
            )
        }
    }

    private func restoreDisplacedConfiguration(
        _ stagedFile: PrivateStagedFile,
        destinationURL: URL,
        installedSnapshot: MCPClientConfigurationSnapshot,
        shouldRemoveStaging: inout Bool
    ) throws {
        guard let displacedIdentity = try? PrivateFileSecurity.identity(at: stagedFile.fileURL) else {
            shouldRemoveStaging = false
            throw MCPClientRegistrationError.commitRecoveryRequired(
                path: destinationURL.path,
                recoveryPath: stagedFile.fileURL.path
            )
        }
        let destinationIdentity = try? PrivateFileSecurity.identity(at: destinationURL)
        let destinationSnapshot = try? configurationFileState(at: destinationURL).snapshot
        guard destinationIdentity == stagedFile.identity,
              destinationSnapshot == installedSnapshot else {
            shouldRemoveStaging = false
            throw MCPClientRegistrationError.commitRecoveryRequired(
                path: destinationURL.path,
                recoveryPath: stagedFile.fileURL.path
            )
        }
        if let _ = PrivateFileSecurity.renameError(
            from: stagedFile.fileURL,
            to: destinationURL,
            flags: UInt32(RENAME_SWAP)
        ) {
            shouldRemoveStaging = false
            throw MCPClientRegistrationError.commitRecoveryRequired(
                path: destinationURL.path,
                recoveryPath: stagedFile.fileURL.path
            )
        }
        guard (try? PrivateFileSecurity.identity(at: stagedFile.fileURL))
                == stagedFile.identity,
              (try? PrivateFileSecurity.identity(at: destinationURL))
                == displacedIdentity else {
            shouldRemoveStaging = false
            throw MCPClientRegistrationError.commitRecoveryRequired(
                path: destinationURL.path,
                recoveryPath: stagedFile.fileURL.path
            )
        }
    }

    static func replacingTOMLSection(
        named sectionHeader: String,
        in text: String,
        with replacement: String
    ) -> String {
        let lines = tomlLines(text)
        let lineBreak = text.contains("\r\n") ? "\r\n" : "\n"
        let targetHeader = normalizedTOMLTableHeader(sectionHeader) ?? sectionHeader
        var output: [String] = []
        var index = 0
        var didReplace = false

        while index < lines.count {
            if normalizedTOMLTableHeader(lines[index]) == targetHeader {
                if !didReplace {
                    if !output.isEmpty, output.last?.isEmpty == false {
                        output.append("")
                    }
                    output.append(contentsOf: tomlLines(replacement).filter { !$0.isEmpty })
                    didReplace = true
                }
                index += 1

                while index < lines.count {
                    if normalizedTOMLTableHeader(lines[index]) != nil {
                        break
                    }
                    index += 1
                }
            } else {
                output.append(lines[index])
                index += 1
            }
        }

        if !didReplace {
            if !output.isEmpty, output.last?.isEmpty == false {
                output.append("")
            }
            output.append(contentsOf: tomlLines(replacement).filter { !$0.isEmpty })
        }

        while output.last?.isEmpty == true {
            output.removeLast()
        }
        return output.joined(separator: lineBreak) + lineBreak
    }

    /// TOML allows LF and CRLF line endings. Swift treats CRLF as a single
    /// Character, so splitting on "\n" alone would leave a CRLF file as one
    /// line, miss the existing table and append a duplicate one.
    static func tomlLines(_ text: String) -> [String] {
        text.split(
            omittingEmptySubsequences: false,
            whereSeparator: { $0 == "\n" || $0 == "\r\n" }
        ).map(String.init)
    }

    static func tomlSection(named sectionHeader: String, in text: String) -> [String]? {
        let lines = tomlLines(text)
        let targetHeader = normalizedTOMLTableHeader(sectionHeader) ?? sectionHeader
        guard let start = lines.firstIndex(where: { normalizedTOMLTableHeader($0) == targetHeader }) else {
            return nil
        }

        var section: [String] = []
        var index = start + 1
        while index < lines.count {
            if normalizedTOMLTableHeader(lines[index]) != nil {
                break
            }
            section.append(lines[index])
            index += 1
        }
        return section
    }

    /// Canonical form of a TOML table header line, or nil for any other line.
    ///
    /// Equivalent spellings of the same table — a quoted bare key such as
    /// `[mcp_servers."jts-terminal"]`, whitespace inside the brackets, or a
    /// trailing comment — map to one value. Registration therefore replaces a
    /// hand-written entry instead of appending a duplicate table, which TOML
    /// readers reject, and a commented header is still seen as the start of
    /// the next table, so its content is never swallowed by a replacement.
    static func normalizedTOMLTableHeader(_ line: String) -> String? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("[") else { return nil }
        let isArrayTable = trimmed.hasPrefix("[[")
        let opening = isArrayTable ? "[[" : "["
        let closing = isArrayTable ? "]]" : "]"

        var segments: [String] = []
        var current = ""
        var quote: Character?
        var index = trimmed.index(trimmed.startIndex, offsetBy: opening.count)
        var keyEnd: String.Index?
        while index < trimmed.endIndex {
            let character = trimmed[index]
            if let activeQuote = quote {
                current.append(character)
                if character == activeQuote {
                    quote = nil
                }
            } else if character == "\"" || character == "'" {
                quote = character
                current.append(character)
            } else if character == "]" {
                keyEnd = index
                break
            } else if character == "." {
                segments.append(current)
                current = ""
            } else if character != " " && character != "\t" {
                current.append(character)
            }
            index = trimmed.index(after: index)
        }
        guard let keyEnd, quote == nil else { return nil }
        segments.append(current)

        let afterKey = trimmed[keyEnd...]
        guard afterKey.hasPrefix(closing) else { return nil }
        let remainder = afterKey.dropFirst(closing.count).trimmingCharacters(in: .whitespaces)
        guard remainder.isEmpty || remainder.hasPrefix("#") else { return nil }

        let bareKeyCharacters = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_-")
        let normalizedSegments = segments.map { segment -> String in
            guard segment.count >= 2,
                  let first = segment.first, let last = segment.last,
                  first == last, first == "\"" || first == "'" else {
                return segment
            }
            let inner = String(segment.dropFirst().dropLast())
            guard !inner.isEmpty,
                  inner.unicodeScalars.allSatisfy({ bareKeyCharacters.contains($0) }) else {
                return segment
            }
            return inner
        }
        return opening + normalizedSegments.joined(separator: ".") + closing
    }

    static func tomlStringValue(for key: String, in section: [String]) -> String? {
        let keyPrefix = "\(key) ="
        guard let assignment = section
            .map({ $0.trimmingCharacters(in: .whitespaces) })
            .first(where: { $0.hasPrefix(keyPrefix) }) else {
            return nil
        }

        let value = assignment
            .dropFirst(keyPrefix.count)
            .trimmingCharacters(in: .whitespaces)
        return decodeTOMLStringLiteral(value)
    }

    private static func decodeTOMLStringLiteral(_ literal: String) -> String? {
        guard literal.first == "\"" else { return nil }

        var output = ""
        var index = literal.index(after: literal.startIndex)
        while index < literal.endIndex {
            let character = literal[index]
            if character == "\"" {
                return output
            }
            if character == "\\" {
                let nextIndex = literal.index(after: index)
                guard nextIndex < literal.endIndex else { return nil }
                switch literal[nextIndex] {
                case "\\":
                    output.append("\\")
                case "\"":
                    output.append("\"")
                case "n":
                    output.append("\n")
                case "r":
                    output.append("\r")
                case "t":
                    output.append("\t")
                default:
                    return nil
                }
                index = literal.index(after: nextIndex)
            } else {
                output.append(character)
                index = literal.index(after: index)
            }
        }

        return nil
    }

    private static func commandMatchesRegistration(
        configuredCommand: String,
        expectedCommand: String,
        fileManager: FileManager
    ) -> Bool {
        configuredCommand == expectedCommand &&
            fileManager.isExecutableFile(atPath: configuredCommand)
    }

    private func focusedEntryText(
        for client: MCPClientKind,
        commandPath: String,
        arguments: [String]
    ) -> String {
        switch client {
        case .codexDesktop, .codexCLI, .grokCLI:
            return """
            [mcp_servers.\(Self.serverName)]
            command = \(Self.tomlStringLiteral(commandPath))
            args = [\(arguments.map(Self.tomlStringLiteral).joined(separator: ", "))]
            """
        case .antigravity, .claudeDesktop, .claudeCLI, .cursor, .geminiDesktop:
            var server: [String: Any] = [
                "command": commandPath,
                "args": arguments,
            ]
            if Self.jsonEntryRequiresType(client) {
                server["type"] = "stdio"
            }
            let data = (try? JSONSerialization.data(withJSONObject: server, options: [.prettyPrinted, .sortedKeys])) ?? Data()
            return String(decoding: data, as: UTF8.self)
        case .deepSeekHarness:
            let entry = MCPDeepSeekHarnessConfiguration.serverEntry(
                commandPath: commandPath,
                arguments: arguments
            )
            let data = (try? JSONSerialization.data(withJSONObject: entry, options: [.prettyPrinted, .sortedKeys])) ?? Data()
            return String(decoding: data, as: UTF8.self)
        }
    }

    private func focusedExistingEntry(
        for client: MCPClientKind,
        data: Data?,
        path: String
    ) throws -> String? {
        guard let data else { return nil }
        switch client {
        case .codexDesktop, .codexCLI, .grokCLI:
            guard let text = String(data: data, encoding: .utf8) else {
                throw CocoaError(.fileReadInapplicableStringEncoding)
            }
            guard let section = Self.tomlSection(named: "[mcp_servers.\(Self.serverName)]", in: text) else {
                return nil
            }
            return (["[mcp_servers.\(Self.serverName)]"] + section).joined(separator: "\n")
        case .antigravity, .claudeDesktop, .claudeCLI, .cursor, .geminiDesktop:
            let root = try readJSONObject(data: data, path: path)
            guard let servers = root["mcpServers"] as? [String: Any],
                  let server = servers[Self.serverName] else { return nil }
            let sanitizedServer: Any
            if let dictionary = server as? [String: Any] {
                sanitizedServer = Self.redactingSensitiveHeaders(in: dictionary)
            } else {
                sanitizedServer = server
            }
            let data = try JSONSerialization.data(
                withJSONObject: sanitizedServer,
                options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            )
            return String(decoding: data, as: UTF8.self)
        case .deepSeekHarness:
            let object: Any
            do {
                object = try JSONSerialization.jsonObject(with: data)
            } catch {
                throw MCPClientRegistrationError.invalidJSON(path: path)
            }
            guard let entries = object as? [[String: Any]],
                  let entry = entries.first(where: {
                      $0["id"] as? String
                          == MCPDeepSeekHarnessConfiguration.serverEntryID
                  }) else {
                return nil
            }
            let entryData = try JSONSerialization.data(
                withJSONObject: entry,
                options: [.prettyPrinted, .sortedKeys]
            )
            return String(decoding: entryData, as: UTF8.self)
        }
    }

    private static func hasAuthorizationHeader(in server: [String: Any]) -> Bool {
        guard let headers = server["headers"] as? [String: Any] else {
            return false
        }
        return headers.keys.contains { $0.lowercased() == "authorization" }
    }

    private static func redactingSensitiveHeaders(in server: [String: Any]) -> [String: Any] {
        guard var headers = server["headers"] as? [String: Any] else {
            return server
        }
        var copy = server
        for (key, value) in headers where key.lowercased() == "authorization" {
            if let headerValue = value as? String,
               headerValue.trimmingCharacters(in: .whitespaces).lowercased().hasPrefix("bearer ") {
                headers[key] = "Bearer ••••"
            } else {
                headers[key] = "••••"
            }
        }
        copy["headers"] = headers
        return copy
    }

    private static func jsonEntryRequiresType(_ client: MCPClientKind) -> Bool {
        switch client {
        case .claudeDesktop, .claudeCLI, .cursor:
            return true
        case .antigravity, .codexDesktop, .codexCLI, .grokCLI, .geminiDesktop, .deepSeekHarness:
            return false
        }
    }

    static func shellDisplayLiteral(_ value: String) -> String {
        guard !value.isEmpty else { return "''" }
        let safe = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._/:"))
        if value.unicodeScalars.allSatisfy({ safe.contains($0) }) {
            return value
        }
        return "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    static func tomlStringLiteral(_ value: String) -> String {
        var escaped = "\""
        for scalar in value.unicodeScalars {
            switch scalar.value {
            case 92:
                escaped += "\\\\"
            case 34:
                escaped += "\\\""
            case 10:
                escaped += "\\n"
            case 13:
                escaped += "\\r"
            case 9:
                escaped += "\\t"
            default:
                escaped.unicodeScalars.append(scalar)
            }
        }
        escaped += "\""
        return escaped
    }
}
