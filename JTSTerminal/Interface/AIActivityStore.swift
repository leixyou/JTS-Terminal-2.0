//
//  AIActivityStore.swift
//  JTSTerminal
//

import Combine
import Foundation
import SwiftData

/// Top-level workspace interaction mode: strictly separates human interactive
/// terminals from AI-controlled PTYs and MCP automation.
nonisolated enum AppWorkspaceMode: String, CaseIterable, Identifiable, Sendable {
    case human
    case ai

    static let storageKey = "app.workspaceMode.v1"

    var id: String { rawValue }

    @MainActor
    func title(language: AppLanguage) -> String {
        switch self {
        case .human:
            return language.localized("Human", "人工")
        case .ai:
            return language.localized("AI", "AI")
        }
    }

    @MainActor
    func fullTitle(language: AppLanguage) -> String {
        switch self {
        case .human:
            return language.localized("Human Mode", "人工模式")
        case .ai:
            return language.localized("AI Mode", "AI 模式")
        }
    }

    var systemImage: String {
        switch self {
        case .human:
            return "terminal"
        case .ai:
            return "sparkles"
        }
    }
}

/// Live in-memory record of an AI MCP operation displayed in AI Mode's
/// structured execution feed. Never written to disk or system logs.
struct AIActivityEvent: Identifiable, Equatable {
    enum Category: String, CaseIterable, Identifiable, Sendable {
        case command
        case file
        case session
        case desktop

        var id: String { rawValue }

        static func inferred(from toolName: String) -> Category {
            switch toolName {
            case "jts_exec", "jts_terminal_exec", "jts_sudo_exec", "jts_windows_exec", "jts_device_exec":
                return .command
            case "jts_list_dir", "jts_read_file", "jts_write_file",
                 "jts_upload_file", "jts_download_file", "jts_stat",
                 "jts_mkdir", "jts_rename", "jts_remove",
                 "jts_windows_files", "jts_device_files":
                return .file
            case "jts_open_terminal", "jts_terminal_read", "jts_list_open_terminals":
                return .session
            default:
                if toolName.hasPrefix("jts_desktop_") || toolName.contains("desktop") {
                    return .desktop
                }
                return .command
            }
        }
    }

    enum Status: Equatable, Sendable {
        case running
        case succeeded(exitCode: Int?)
        case failed(exitCode: Int?, message: String?)
        case timedOut

        var isRunning: Bool {
            if case .running = self { return true }
            return false
        }
    }

    let id: UUID
    let displayID: String
    let serverAlias: String
    let clientName: String
    let toolName: String
    let category: Category
    let summary: String
    var outputPreview: String
    var status: Status
    let startedAt: Date
    var durationMs: Int?
    let terminalID: String?
}

enum AIExecutionFeedFilter: String, CaseIterable, Identifiable {
    case all
    case commands
    case files

    var id: String { rawValue }

    func title(language: AppLanguage) -> String {
        switch self {
        case .all:
            return language.localized("All", "全部")
        case .commands:
            return language.localized("Commands", "命令")
        case .files:
            return language.localized("Files", "文件")
        }
    }

    func matches(_ event: AIActivityEvent) -> Bool {
        switch self {
        case .all:
            return true
        case .commands:
            return event.category == .command || event.category == .session || event.category == .desktop
        case .files:
            return event.category == .file
        }
    }
}

/// Keeps a bounded in-memory timeline of live AI MCP tool executions so AI Mode
/// renders clean structured cards instead of mixing wrapper lines into human PTYs.
@MainActor
final class AIActivityStore: ObservableObject {
    static let maximumEvents = 200
    static let maximumPreviewCharacters = 8_192

    @Published private(set) var events: [AIActivityEvent] = []

    var runningCount: Int {
        events.reduce(into: 0) { count, event in
            if event.status.isRunning {
                count += 1
            }
        }
    }

    func runningCount(forServerAlias alias: String) -> Int {
        let normalized = MCPAlias.normalized(alias)
        return events.reduce(into: 0) { count, event in
            if event.serverAlias == normalized && event.status.isRunning {
                count += 1
            }
        }
    }

    func events(
        forServerAlias alias: String,
        filter: AIExecutionFeedFilter = .all
    ) -> [AIActivityEvent] {
        let normalized = MCPAlias.normalized(alias)
        return events.filter { event in
            event.serverAlias == normalized && filter.matches(event)
        }
    }

    @discardableResult
    func beginEvent(
        id: UUID = UUID(),
        displayID: String? = nil,
        serverAlias: String,
        clientID: String?,
        toolName: String,
        summary: String,
        terminalID: String? = nil,
        startedAt: Date = Date()
    ) -> UUID {
        let normalizedAlias = MCPAlias.normalized(serverAlias)
        let resolvedDisplayID = displayID
            ?? String(id.uuidString.replacingOccurrences(of: "-", with: "").prefix(8)).lowercased()
        let event = AIActivityEvent(
            id: id,
            displayID: resolvedDisplayID,
            serverAlias: normalizedAlias,
            clientName: Self.friendlyClientName(from: clientID),
            toolName: toolName,
            category: .inferred(from: toolName),
            summary: Self.sanitizedSummary(summary),
            outputPreview: "",
            status: .running,
            startedAt: startedAt,
            durationMs: nil,
            terminalID: terminalID
        )
        events.insert(event, at: 0)
        trimIfNeeded()
        return id
    }

    func completeEvent(
        id: UUID,
        displayID: String? = nil,
        status: AIActivityEvent.Status,
        outputPreview: String,
        durationMs: Int
    ) {
        guard let index = events.firstIndex(where: { $0.id == id }) else { return }
        let boundedPreview = Self.boundedPreview(outputPreview)
        let current = events[index]
        events[index] = AIActivityEvent(
            id: current.id,
            displayID: displayID ?? current.displayID,
            serverAlias: current.serverAlias,
            clientName: current.clientName,
            toolName: current.toolName,
            category: current.category,
            summary: current.summary,
            outputPreview: boundedPreview,
            status: status,
            startedAt: current.startedAt,
            durationMs: max(0, durationMs),
            terminalID: current.terminalID
        )
    }

    func recordCompletedEvent(
        serverAlias: String,
        clientID: String?,
        toolName: String,
        summary: String,
        outputPreview: String,
        status: AIActivityEvent.Status,
        durationMs: Int,
        terminalID: String? = nil,
        startedAt: Date = Date()
    ) {
        let id = beginEvent(
            serverAlias: serverAlias,
            clientID: clientID,
            toolName: toolName,
            summary: summary,
            terminalID: terminalID,
            startedAt: startedAt
        )
        completeEvent(
            id: id,
            status: status,
            outputPreview: outputPreview,
            durationMs: durationMs
        )
    }

    func clear(forServerAlias alias: String) {
        let normalized = MCPAlias.normalized(alias)
        events.removeAll { $0.serverAlias == normalized && !$0.status.isRunning }
    }

    func clearAll() {
        events.removeAll { !$0.status.isRunning }
    }

    nonisolated static func friendlyClientName(from rawClientID: String?) -> String {
        let cleaned = MCPAuditRecordPolicy.clientIdentifier(rawClientID)
        let lower = cleaned.lowercased()
        if lower.contains("claude") { return "Claude Code" }
        if lower.contains("codex") { return "Codex" }
        if lower.contains("gemini") { return "Gemini" }
        if lower.contains("cursor") { return "Cursor" }
        if lower.contains("antigravity") { return "Antigravity" }
        if lower.contains("deepseek") { return "DeepSeek" }
        if cleaned == "unidentified-mcp-client" || cleaned == "unregistered-mcp-client" {
            return "MCP Client"
        }
        if lower.hasPrefix("mcp-registration:") {
            let uuidPart = String(cleaned.dropFirst("mcp-registration:".count))
            if let resolved = resolveRegisteredClientName(registrationID: uuidPart) {
                return resolved
            }
            return "MCP · \(String(uuidPart.prefix(8)))"
        }
        return cleaned.split(separator: "@").first.map(String.init) ?? cleaned
    }

    private nonisolated static func resolveRegisteredClientName(registrationID: String) -> String? {
        guard let record = try? MCPClientRegistrar().registrationRegistry.resolve(registrationID: registrationID) else {
            return nil
        }
        let label = record.clientLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        return label.isEmpty ? nil : label
    }

    private static func sanitizedSummary(_ value: String) -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > 512 else { return trimmed }
        return String(trimmed.prefix(512)) + "…"
    }

    private static func boundedPreview(_ value: String) -> String {
        let trimmed = value.trimmingCharacters(in: .newlines)
        guard trimmed.count > maximumPreviewCharacters else { return trimmed }
        return String(trimmed.prefix(maximumPreviewCharacters)) + "\n… (output truncated in preview)"
    }

    private func trimIfNeeded() {
        if events.count > Self.maximumEvents {
            events.removeLast(events.count - Self.maximumEvents)
        }
    }
}
