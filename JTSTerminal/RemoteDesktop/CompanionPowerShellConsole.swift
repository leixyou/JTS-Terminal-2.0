#if ENABLE_RDP_2
import AppKit
import Combine
import Foundation
import JTSCompanionClient
import JTSCompanionDevices
import JTSCompanionIPC
import Observation
import SwiftUI

enum CompanionPowerShellExecutionMode: String, CaseIterable, Identifiable {
    case auto
    case desktopUser
    case backgroundWorker

    var id: String { rawValue }

    func title(language: AppLanguage) -> String {
        switch self {
        case .auto:
            return language.localized("Auto", "自动路由")
        case .desktopUser:
            return language.localized("Desktop User", "桌面用户")
        case .backgroundWorker:
            return language.localized("Worker", "后台服务")
        }
    }
}

struct CompanionPowerShellEntry: Identifiable, Equatable {
    enum Status: Equatable, Sendable {
        case running
        case succeeded(exitCode: Int?)
        case failed(code: String)

        var isRunning: Bool {
            if case .running = self { return true }
            return false
        }
    }

    let id: UUID
    let command: String
    let directory: String
    let startedAt: Date
    var durationMs: Int?
    var channelLabel: String
    var stdout: String
    var stderr: String
    var status: Status
}

@Observable @MainActor
final class CompanionPowerShellSessionModel {
    let targetID: UUID
    var draftCommand = ""
    var workingDirectory = "."
    var mode: CompanionPowerShellExecutionMode = .auto
    private(set) var entries: [CompanionPowerShellEntry] = []
    private(set) var isRunning = false
    private(set) var lastError: String?
    @ObservationIgnored private var runningTask: Task<Void, Never>?

    init(targetID: UUID) {
        self.targetID = targetID
    }

    func clearHistory() {
        entries.removeAll { !$0.status.isRunning }
        lastError = nil
    }

    func cancelRunning() {
        runningTask?.cancel()
        runningTask = nil
    }

    func submitQuickCommand(_ command: String,
                            target: RemoteSession,
                            devices: CompanionDevicesModel = .shared,
                            bindings: CompanionTargetRouteStore = .shared,
                            desktopRuntime: CompanionDesktopRuntime = .shared) {
        draftCommand = command
        submitCurrentCommand(
            target: target,
            devices: devices,
            bindings: bindings,
            desktopRuntime: desktopRuntime
        )
    }

    func submitCurrentCommand(target: RemoteSession,
                              devices: CompanionDevicesModel = .shared,
                              bindings: CompanionTargetRouteStore = .shared,
                              desktopRuntime: CompanionDesktopRuntime = .shared) {
        guard !isRunning else { return }
        let command = draftCommand.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !command.isEmpty else { return }
        guard command.utf8.count <= 48 * 1024, !command.contains("\0") else {
            lastError = "COMMAND_LENGTH_EXCEEDED"
            return
        }

        let normalizedDirectory = Self.normalizedWorkingDirectory(workingDirectory)
        guard normalizedDirectory == "." || CompanionPowerShellRequest.validDirectory(normalizedDirectory) else {
            lastError = "INVALID_WINDOWS_DIRECTORY"
            return
        }

        lastError = nil
        draftCommand = ""
        let entryID = UUID()
        let startedAt = Date()
        let initialEntry = CompanionPowerShellEntry(
            id: entryID,
            command: command,
            directory: normalizedDirectory,
            startedAt: startedAt,
            durationMs: nil,
            channelLabel: mode == .desktopUser ? "user.command" : "jts-direct-v1",
            stdout: "",
            stderr: "",
            status: .running
        )
        entries.insert(initialEntry, at: 0)
        if entries.count > 64 {
            entries.removeLast(entries.count - 64)
        }
        isRunning = true

        runningTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.isRunning = false
                self.runningTask = nil
            }
            do {
                let outcome = try await Self.executeCommand(
                    command: command,
                    directory: normalizedDirectory,
                    mode: self.mode,
                    target: target,
                    devices: devices,
                    bindings: bindings,
                    desktopRuntime: desktopRuntime
                )
                let elapsed = max(1, Int(Date().timeIntervalSince(startedAt) * 1_000))
                self.updateEntry(id: entryID) { item in
                    item.durationMs = outcome.durationMs ?? elapsed
                    item.channelLabel = outcome.channelLabel
                    item.stdout = outcome.stdout
                    item.stderr = outcome.stderr
                    item.status = outcome.status
                }
            } catch is CancellationError {
                let elapsed = max(1, Int(Date().timeIntervalSince(startedAt) * 1_000))
                self.updateEntry(id: entryID) { item in
                    item.durationMs = elapsed
                    item.status = .failed(code: "CANCELLED")
                }
            } catch {
                let code = Self.safeErrorCode(error)
                let elapsed = max(1, Int(Date().timeIntervalSince(startedAt) * 1_000))
                self.lastError = code
                self.updateEntry(id: entryID) { item in
                    item.durationMs = elapsed
                    item.stderr = error.localizedDescription
                    item.status = .failed(code: code)
                }
            }
        }
    }

    private func updateEntry(id: UUID, mutate: (inout CompanionPowerShellEntry) -> Void) {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        mutate(&entries[index])
    }

    nonisolated static func normalizedWorkingDirectory(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "." : trimmed
    }

    /// Adapts an optional absolute Windows working directory for `user.command` (whose wire `workingDirectory`
    /// is sandboxed relative to `rootId: "shared"`), prepending `Set-Location -LiteralPath '...'` inside PowerShell.
    nonisolated static func adaptedUserCommandScript(script: String, directory: String) -> String {
        guard directory != "." else { return script }
        let escaped = directory.replacingOccurrences(of: "'", with: "''")
        return "Set-Location -LiteralPath '\(escaped)'; \(script)"
    }

    private struct CommandOutcome {
        let channelLabel: String
        let stdout: String
        let stderr: String
        let durationMs: Int?
        let status: CompanionPowerShellEntry.Status
    }

    private static func executeCommand(
        command: String,
        directory: String,
        mode: CompanionPowerShellExecutionMode,
        target: RemoteSession,
        devices: CompanionDevicesModel,
        bindings: CompanionTargetRouteStore,
        desktopRuntime: CompanionDesktopRuntime
    ) async throws -> CommandOutcome {
        let binding = try await resolveOrRepairBinding(for: target, devices: devices, bindings: bindings)
        let savedDevice = devices.snapshot?.devices.first { $0.id == binding.deviceID }
        let routeTag = (savedDevice?.primaryRoute == .direct || savedDevice?.hasDirect == true) ? "direct" : "relay"

        switch mode {
        case .desktopUser:
            let desktopSession: CompanionDesktopSession
            if let existing = desktopRuntime.sessions[target.targetID], existing.status != "disconnected" {
                desktopSession = existing
            } else {
                desktopSession = try await desktopRuntime.open(target: target)
            }
            return try await runOnDesktopUserLane(
                command: command,
                directory: directory,
                routeTag: routeTag,
                desktopSession: desktopSession,
                desktopRuntime: desktopRuntime
            )

        case .auto:
            if let liveDesktop = desktopRuntime.sessions[target.targetID],
               liveDesktop.status == "ready",
               liveDesktop.windowsSessionID > 0 {
                do {
                    return try await runOnDesktopUserLane(
                        command: command,
                        directory: directory,
                        routeTag: routeTag,
                        desktopSession: liveDesktop,
                        desktopRuntime: desktopRuntime
                    )
                } catch CompanionDesktopError.remote(let remoteCode)
                    where ["USER_SESSION_UNAVAILABLE", "USER_IDENTITY_NOT_VERIFIED", "SESSION_CHANGED"].contains(remoteCode) {
                    // Fall through cleanly to the control-lane PowerShell worker.
                }
            }
            return try await runOnControlWorkerLane(
                command: command,
                directory: directory,
                routeTag: routeTag,
                deviceID: binding.deviceID,
                devices: devices,
                bindings: bindings
            )

        case .backgroundWorker:
            return try await runOnControlWorkerLane(
                command: command,
                directory: directory,
                routeTag: routeTag,
                deviceID: binding.deviceID,
                devices: devices,
                bindings: bindings
            )
        }
    }

    private static func resolveOrRepairBinding(
        for target: RemoteSession,
        devices: CompanionDevicesModel,
        bindings: CompanionTargetRouteStore
    ) async throws -> CompanionTargetRouteBinding {
        if !devices.loaded {
            await devices.refresh()
        }
        if let existing = try? await bindings.binding(
            targetID: target.targetID,
            targetBinding: target.mcpGrantTargetBinding
        ) {
            return existing
        }

        // Auto-repair if a paired Windows Companion matches this target's host or name and has a saved or journaled grant.
        let targetHost = target.host.trimmingCharacters(in: .whitespacesAndNewlines)
        if let candidate = devices.snapshot?.devices.first(where: { device in
            device.revokedAt == nil && (
                (!targetHost.isEmpty && device.directHost?.caseInsensitiveCompare(targetHost) == .orderedSame) ||
                device.name.caseInsensitiveCompare(target.name) == .orderedSame
            )
        }), let fallbackGrant = await devices.recoverableControlGrantID(deviceID: candidate.id, routeStore: bindings) {
            return try await bindings.bindSavedDeviceToTarget(
                targetID: target.targetID,
                targetBinding: target.mcpGrantTargetBinding,
                deviceID: candidate.id,
                fallbackGrantID: fallbackGrant,
                desktopRoute: .companion,
                allowOwnerUpdate: true
            )
        }

        throw WindowsMCPToolError(
            code: .runtimeFailure,
            message: "No paired Windows Companion grant is bound to this workspace yet. Pair the Windows device over LAN Direct first.",
            details: ["deviceCode": "DEVICE_ROUTE_NOT_BOUND"]
        )
    }

    private static func runOnDesktopUserLane(
        command: String,
        directory: String,
        routeTag: String,
        desktopSession: CompanionDesktopSession,
        desktopRuntime: CompanionDesktopRuntime
    ) async throws -> CommandOutcome {
        let adaptedScript = adaptedUserCommandScript(script: command, directory: directory)
        let body: [String: DesktopJSONValue] = [
            "script": .string(adaptedScript),
            "rootId": .string("shared"),
            "workingDirectory": .string("."),
            "timeoutMilliseconds": .integer(120_000),
            "maximumOutputBytes": .integer(131_072),
            "requiresElevation": .bool(false)
        ]
        let reply = try await desktopRuntime.request("user.command", session: desktopSession, body: body)
        guard reply.body["executionIdentity"]?.stringValue == "interactive-user" else {
            throw CompanionDesktopError.remote("DESKTOP_USER_IDENTITY_NOT_VERIFIED")
        }
        let resultObj = reply.body["result"]?.objectValue ?? [:]
        let exitCode = resultObj["exitCode"]?.integerValue.map(Int.init) ?? -1
        let stdout = resultObj["standardOutput"]?.stringValue ?? ""
        let stderr = resultObj["standardError"]?.stringValue ?? ""
        let timedOut = resultObj["timedOut"]?.boolValue ?? false
        let duration = resultObj["durationMilliseconds"]?.integerValue.map(Int.init)
        let status: CompanionPowerShellEntry.Status = timedOut
            ? .failed(code: "TIMED_OUT")
            : (exitCode == 0 ? .succeeded(exitCode: 0) : .failed(code: "EXIT_\(exitCode)"))
        return CommandOutcome(
            channelLabel: "\(routeTag) · user.command",
            stdout: stdout,
            stderr: stderr,
            durationMs: duration,
            status: status
        )
    }

    private static func runOnControlWorkerLane(
        command: String,
        directory: String,
        routeTag: String,
        deviceID: UUID,
        devices: CompanionDevicesModel,
        bindings: CompanionTargetRouteStore
    ) async throws -> CommandOutcome {
        let output = try await devices.executeInteractivePowerShell(
            script: command,
            directory: directory,
            timeoutSeconds: 120,
            allowDisconnected: false,
            deviceID: deviceID,
            routeStore: bindings
        )
        let status: CompanionPowerShellEntry.Status
        switch output.state {
        case .succeeded:
            status = .succeeded(exitCode: 0)
        case .failed, .cancelled, .expired, .interrupted:
            status = .failed(code: output.resultCode ?? output.state.rawValue.uppercased())
        case .queued, .running, .cancelling:
            status = .failed(code: "STILL_\(output.state.rawValue.uppercased())")
        }
        return CommandOutcome(
            channelLabel: "\(routeTag) · powershell.v1",
            stdout: output.output,
            stderr: "",
            durationMs: nil,
            status: status
        )
    }

    private static func safeErrorCode(_ error: Error) -> String {
        if case CompanionDesktopError.remote(let code) = error { return code }
        if case CompanionClientError.remote(let code) = error { return code }
        if let toolError = error as? WindowsMCPToolError {
            if let deviceCode = toolError.details["deviceCode"] as? String { return deviceCode }
            if let desktopCode = toolError.details["desktopCode"] as? String { return desktopCode }
            return toolError.code.rawValue
        }
        return "COMMAND_EXECUTION_FAILED"
    }
}

@Observable @MainActor
final class CompanionPowerShellConsoleStore {
    static let shared = CompanionPowerShellConsoleStore()
    private var models: [UUID: CompanionPowerShellSessionModel] = [:]

    func session(for targetID: UUID) -> CompanionPowerShellSessionModel {
        if let existing = models[targetID] {
            return existing
        }
        let created = CompanionPowerShellSessionModel(targetID: targetID)
        models[targetID] = created
        return created
    }
}

/// Interactive Windows PowerShell Command Bar & Output Console embedded directly inside
/// `WindowsDesktopIntegratedPanel` (Main Window) and `CompanionDesktopWorkspace` (Non-RDP Desktop Window).
struct CompanionPowerShellConsoleView: View {
    let target: RemoteSession
    var compact: Bool = false

    @Environment(\.appLanguage) private var language
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject private var desktopRuntime = CompanionDesktopRuntime.shared
    @State private var consoleStore = CompanionPowerShellConsoleStore.shared

    private var palette: WorkspacePalette { WorkspacePalette(colorScheme: colorScheme) }
    private func t(_ en: String, _ zh: String) -> String { language.localized(en, zh) }
    private var model: CompanionPowerShellSessionModel { consoleStore.session(for: target.targetID) }

    private var isLiveDesktopUserReady: Bool {
        guard let session = desktopRuntime.sessions[target.targetID] else { return false }
        return session.status == "ready" && session.windowsSessionID > 0
    }

    var body: some View {
        @Bindable var sessionModel = model
        ObsidianCard(padding: compact ? 12 : 18, cornerRadius: compact ? 0 : 10) {
            VStack(alignment: .leading, spacing: compact ? 10 : 12) {
                headerRow(sessionModel: sessionModel)
                commandBarRow(sessionModel: sessionModel)

                if let error = sessionModel.lastError {
                    HStack(spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(palette.rose)
                        Text(error)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(palette.rose)
                            .textSelection(.enabled)
                    }
                }

                if sessionModel.entries.isEmpty {
                    quickCommandsStrip
                } else {
                    outputFeed(entries: sessionModel.entries)
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("companion-powershell-console")
    }

    private func headerRow(sessionModel: CompanionPowerShellSessionModel) -> some View {
        @Bindable var bindableModel = sessionModel
        return HStack(spacing: 10) {
            Label(t("Windows PowerShell Console", "Windows PowerShell 交互命令台"),
                  systemImage: "terminal.fill")
                .font(.system(size: compact ? 12.5 : 13.5, weight: .semibold))
                .foregroundStyle(palette.primaryText)

            ObsidianStatusPill(
                text: isLiveDesktopUserReady
                    ? t("Desktop User Active", "桌面登录用户在线")
                    : t("Control Channel · No RDP Needed", "直连控制通道 · 无需 RDP"),
                tone: isLiveDesktopUserReady ? .emerald : .human,
                dot: true
            )

            Spacer(minLength: 8)

            WorkspaceSegmentedControl(
                options: CompanionPowerShellExecutionMode.allCases,
                selection: $bindableModel.mode,
                title: { $0.title(language: language) },
                accent: palette.humanAccent
            )
            .accessibilityIdentifier("companion-powershell-mode-picker")

            if !sessionModel.entries.isEmpty {
                Button(t("Clear", "清空")) {
                    sessionModel.clearHistory()
                }
                .buttonStyle(ObsidianButtonStyle(tone: .neutral, compact: true))
                .disabled(sessionModel.isRunning)
            }
        }
    }

    private func commandBarRow(sessionModel: CompanionPowerShellSessionModel) -> some View {
        @Bindable var bindableModel = sessionModel
        return HStack(spacing: 8) {
            ObsidianInputWell(
                placeholder: ".",
                text: $bindableModel.workingDirectory,
                monospaced: true,
                isDisabled: sessionModel.isRunning
            )
            .frame(width: 112)
            .help(t("Working directory (`.` for shared root, or an absolute Windows path such as `C:\\`)",
                    "工作目录（`.` 表示 Companion 共享目录，或填写 `C:\\` 等 Windows 绝对路径）"))
            .accessibilityIdentifier("companion-powershell-directory-field")

            ObsidianInputWell(
                placeholder: t("PS> Type a Windows PowerShell command (e.g. whoami, Get-Process, ipconfig) and press Return…",
                               "PS> 输入 Windows PowerShell 命令（如 whoami、hostname、Get-Process）并按回车执行…"),
                text: $bindableModel.draftCommand,
                monospaced: true,
                isDisabled: sessionModel.isRunning,
                onSubmit: {
                    sessionModel.submitCurrentCommand(target: target)
                }
            )
            .accessibilityIdentifier("companion-powershell-command-field")

            if sessionModel.isRunning {
                Button(t("Cancel", "取消")) {
                    sessionModel.cancelRunning()
                }
                .buttonStyle(ObsidianButtonStyle(tone: .danger, compact: compact))
                .accessibilityIdentifier("companion-powershell-cancel-button")
            } else {
                Button {
                    sessionModel.submitCurrentCommand(target: target)
                } label: {
                    Label(t("Run", "执行"), systemImage: "play.fill")
                }
                .buttonStyle(ObsidianButtonStyle(tone: .humanAccent, compact: compact))
                .disabled(sessionModel.draftCommand.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .accessibilityIdentifier("companion-powershell-run-button")
            }
        }
    }

    private var quickCommandsStrip: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(t("Execute PowerShell directly on Windows over pinned mTLS (`jts-direct-v1`) — no SSH server or RDP 3389 required. Try a quick command:",
                   "通过双向固定 mTLS（`jts-direct-v1`）直接在 Windows 上执行 PowerShell 命令，无需开启 SSH 或 RDP 3389。点击下方快捷命令即可一键验证连通："))
                .font(.system(size: 11.5))
                .foregroundStyle(palette.secondaryText)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                ForEach(["whoami", "hostname", "$PSVersionTable.PSVersion.ToString()", "Get-Location"], id: \.self) { sample in
                    Button(sample) {
                        model.submitQuickCommand(sample, target: target)
                    }
                    .buttonStyle(ObsidianButtonStyle(tone: .neutral, compact: true))
                    .disabled(model.isRunning)
                }
                Spacer(minLength: 0)
            }
        }
    }

    private func outputFeed(entries: [CompanionPowerShellEntry]) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 8) {
                ForEach(entries) { entry in
                    entryCard(entry)
                }
            }
        }
        .frame(minHeight: compact ? 130 : 180, maxHeight: compact ? 210 : 340)
    }

    private func entryCard(_ entry: CompanionPowerShellEntry) -> some View {
        ObsidianInsetWell(paddingHorizontal: 12, paddingVertical: 10, cornerRadius: 8) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    entryStatusPill(entry.status)

                    Text("PS \(entry.directory)> \(entry.command)")
                        .font(.system(size: 12, weight: .semibold, design: .monospaced))
                        .foregroundStyle(palette.primaryText)
                        .lineLimit(2)
                        .textSelection(.enabled)

                    Spacer(minLength: 6)

                    Text(entry.channelLabel)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(palette.mutedText)

                    if let ms = entry.durationMs {
                        Text(ms >= 1_000 ? String(format: "%.1fs", Double(ms) / 1_000.0) : "\(ms)ms")
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(palette.mutedText)
                    }

                    Button {
                        let combined = [entry.stdout, entry.stderr]
                            .filter { !$0.isEmpty }
                            .joined(separator: "\n")
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(
                            combined.isEmpty ? entry.command : "PS> \(entry.command)\n\(combined)",
                            forType: .string
                        )
                    } label: {
                        Image(systemName: "doc.on.doc")
                            .font(.system(size: 11))
                            .foregroundStyle(palette.secondaryText)
                    }
                    .buttonStyle(.plain)
                    .help(t("Copy Output", "复制输出"))
                }

                if !entry.stdout.isEmpty {
                    Text(entry.stdout.trimmingCharacters(in: .newlines))
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(palette.primaryText.opacity(0.92))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }

                if !entry.stderr.isEmpty {
                    Text(entry.stderr.trimmingCharacters(in: .newlines))
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(palette.rose)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }

                if !entry.status.isRunning && entry.stdout.isEmpty && entry.stderr.isEmpty {
                    Text(t("(completed with no output)", "（执行完成，无标准输出）"))
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(palette.mutedText)
                }
            }
        }
    }

    @ViewBuilder
    private func entryStatusPill(_ status: CompanionPowerShellEntry.Status) -> some View {
        switch status {
        case .running:
            HStack(spacing: 4) {
                ProgressView().controlSize(.mini).scaleEffect(0.7)
                Text(t("Running", "执行中"))
                    .font(.system(size: 10.5, weight: .semibold))
            }
            .foregroundStyle(palette.humanAccent)
        case .succeeded(let exitCode):
            ObsidianStatusPill(
                text: exitCode.map { "EXIT \($0)" } ?? "OK",
                tone: .emerald
            )
        case .failed(let code):
            ObsidianStatusPill(
                text: code,
                tone: .rose
            )
        }
    }
}
#endif
