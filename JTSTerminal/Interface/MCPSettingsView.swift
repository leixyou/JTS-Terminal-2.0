//
//  MCPSettingsView.swift
//  JTSTerminal
//

import AppKit
import SwiftUI

/// Settings > MCP: AI client registration, Claude Code permission, the
/// terminal bridge and folders MCP may transfer files to and from.
struct MCPSettingsView: View {
    @Environment(\.appLanguage) private var language
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage(MCPClientRegistrationStatusRefresh.storageKey) private var refreshToken = ""
    @AppStorage(TerminalMCPBridgeLaunchPolicy.userDefaultsKey) private var isTerminalBridgeEnabled = false
    @State private var statuses: [MCPClientRegistrationStatus] = []
    @State private var claudeCodeAllowsAllTools: Bool?
    @State private var folders: [LocalTransferAccessStore.Folder] = []
    @State private var selectedFolderID: UUID?
    @State private var folderError: String?

    private var palette: WorkspacePalette { WorkspacePalette(colorScheme: colorScheme) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                // AI Clients Card
                ObsidianCard(padding: 16) {
                    VStack(alignment: .leading, spacing: 12) {
                        ObsidianSectionHeader(title: language.localized("AI Clients", "AI 客户端"))
                        VStack(spacing: 0) {
                            ForEach(Array(statuses.enumerated()), id: \.element.client) { idx, status in
                                if idx > 0 { Rectangle().fill(palette.hairline).frame(height: 1) }
                                MCPClientStatusRow(status: status)
                                    .padding(.vertical, 8)
                            }
                        }
                        Text(language.localized(
                            "JTS Terminal adds only its own jts-terminal entry and shows the change before saving it. Restart a client after configuring it.",
                            "JTS Terminal 只添加自己的 jts-terminal 条目，并在保存前显示改动。配置后请重启对应客户端。"
                        ))
                        .font(.system(size: 11.5))
                        .foregroundStyle(palette.mutedText)
                    }
                }
                .accessibilityIdentifier("mcp-client-registration-section")

                // Claude Code & Terminal Bridge Card
                ObsidianCard(padding: 16) {
                    VStack(alignment: .leading, spacing: 14) {
                        ObsidianSectionHeader(title: language.localized("Runtime & Permissions", "运行时与权限"))

                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Claude Code")
                                    .font(.system(size: 13, weight: .medium))
                                    .foregroundStyle(palette.primaryText)
                                Text(language.localized(
                                    "Claude Code asks before each tool call unless you allow it. Remove later with /permissions.",
                                    "除非允许，否则 Claude Code 每次调用工具前都会询问。以后可在 Claude Code 中用 /permissions 移除。"
                                ))
                                .font(.system(size: 11.5))
                                .foregroundStyle(palette.secondaryText)
                            }
                            Spacer()
                            if claudeCodeAllowsAllTools == true {
                                ObsidianStatusPill(
                                    text: language.localized("Allowed", "已自动允许"),
                                    tone: .emerald,
                                    systemImage: "checkmark.circle.fill"
                                )
                            } else {
                                Button(language.localized("Allow JTS Tools…", "允许 JTS 工具…")) {
                                    MCPMenuActions.allowAllToolsInClaudeCode(language: language)
                                    refreshClaudeCodePermission()
                                }
                                .buttonStyle(ObsidianButtonStyle(tone: .aiAccent, compact: true))
                                .disabled(!isRegistered(.claudeCLI))
                                .accessibilityIdentifier("mcp-settings-claude-code-allow-button")
                            }
                        }

                        Rectangle().fill(palette.hairline).frame(height: 1)

                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(language.localized("Terminal Bridge", "终端 Bridge"))
                                    .font(.system(size: 13, weight: .medium))
                                    .foregroundStyle(palette.primaryText)
                                Text(language.localized(
                                    "Lets AI clients see and use terminals that are open in JTS Terminal and allowed for AI.",
                                    "让 AI 客户端看到并使用在 JTS Terminal 中打开、且允许 AI 控制的终端。"
                                ))
                                .font(.system(size: 11.5))
                                .foregroundStyle(palette.secondaryText)
                            }
                            Spacer()
                            Toggle("", isOn: $isTerminalBridgeEnabled)
                                .labelsHidden()
                                .toggleStyle(.switch)
                                .accessibilityIdentifier("mcp-settings-terminal-bridge-toggle")
                        }
                    }
                }

                // Local Transfer Folders Card
                ObsidianCard(padding: 16) {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            ObsidianSectionHeader(title: language.localized("Local Transfer Folders", "本地传输文件夹"))
                            Spacer()
                            if AppSandboxRuntime.isSandboxed {
                                HStack(spacing: 6) {
                                    Button(action: addFolder) {
                                        Label(language.localized("Add Folder…", "添加文件夹…"), systemImage: "plus")
                                    }
                                    .buttonStyle(ObsidianButtonStyle(tone: .neutral, compact: true))
                                    .accessibilityIdentifier("mcp-settings-add-folder-button")

                                    Button(action: removeSelectedFolder) {
                                        Image(systemName: "minus")
                                            .frame(width: 14, height: 14)
                                    }
                                    .buttonStyle(ObsidianButtonStyle(tone: .danger, compact: true))
                                    .disabled(selectedFolder == nil)
                                    .accessibilityIdentifier("mcp-settings-remove-folder-button")
                                }
                            }
                        }

                        if AppSandboxRuntime.isSandboxed {
                            ObsidianInsetWell(paddingHorizontal: 10, paddingVertical: 8) {
                                VStack(spacing: 6) {
                                    HStack {
                                        Label(language.localized("Downloads", "下载"), systemImage: "folder.fill")
                                            .font(.system(size: 12))
                                            .foregroundStyle(palette.primaryText)
                                        Spacer()
                                        ObsidianStatusPill(text: language.localized("Always available", "始终可用"), tone: .emerald)
                                    }
                                    ForEach(folders) { folder in
                                        Rectangle().fill(palette.hairline).frame(height: 1)
                                        Button {
                                            selectedFolderID = selectedFolderID == folder.id ? nil : folder.id
                                        } label: {
                                            HStack {
                                                Label(folder.path, systemImage: "folder")
                                                    .font(.system(size: 12, design: .monospaced))
                                                    .foregroundStyle(selectedFolderID == folder.id ? palette.humanAccent : palette.primaryText)
                                                    .lineLimit(1)
                                                    .truncationMode(.middle)
                                                Spacer()
                                            }
                                            .padding(.vertical, 3)
                                            .contentShape(Rectangle())
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                            }
                            if let folderError {
                                Label(folderError, systemImage: "exclamationmark.triangle.fill")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(palette.amber)
                            }
                        } else {
                            HStack {
                                Text(language.localized("All local folders", "所有本机目录"))
                                    .font(.system(size: 12.5, weight: .medium))
                                    .foregroundStyle(palette.primaryText)
                                Spacer()
                                ObsidianStatusPill(
                                    text: language.localized("Direct Edition (Full Access)", "直装版（完整权限）"),
                                    tone: .emerald
                                )
                            }
                        }
                    }
                }

                // Recovery Card
                ObsidianCard(padding: 16) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(language.localized("Registration Recovery", "注册记录恢复"))
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(palette.primaryText)
                            Text(language.localized(
                                "Use only if every AI client is refused or records are damaged.",
                                "仅在所有 AI 客户端都被拒绝或注册记录损坏时使用。"
                            ))
                            .font(.system(size: 11.5))
                            .foregroundStyle(palette.secondaryText)
                        }
                        Spacer()
                        Button(language.localized("Reset MCP Registrations…", "重置 MCP 注册…")) {
                            MCPMenuActions.resetRegistrations(language: language)
                        }
                        .buttonStyle(ObsidianButtonStyle(tone: .danger, compact: true))
                        .accessibilityIdentifier("mcp-settings-reset-registrations-button")
                    }
                }
            }
            .padding(24)
            .frame(maxWidth: 700, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .center)
        }
        .background(palette.windowBackground)
        .task(id: refreshToken) {
            await refreshStatuses()
            refreshClaudeCodePermission()
            reloadFolders()
        }
    }

    private var selectedFolder: LocalTransferAccessStore.Folder? {
        guard let selectedFolderID else { return nil }
        return folders.first { $0.id == selectedFolderID }
    }

    private func isRegistered(_ client: MCPClientKind) -> Bool {
        statuses.first { $0.client == client }?.isRegistered == true
    }

    private func refreshStatuses() async {
        #if JTS_UI_TEST_SUPPORT
        let fixtures = MCPClientKind.registrationDisplayOrder.compactMap {
            UITestMCPRegistrationEnvironment.registrationStatus(for: $0)
        }
        if fixtures.count == MCPClientKind.registrationDisplayOrder.count {
            statuses = fixtures
            return
        }
        #endif
        let commandPath = MCPClientConfiguration.commandPath()
        statuses = await Task.detached(priority: .userInitiated) {
            MCPClientRegistrar().registrationStatuses(commandPath: commandPath)
        }.value
    }

    private func refreshClaudeCodePermission() {
        claudeCodeAllowsAllTools = MCPMenuActions.claudeCodeToolsAllowed()
    }

    private func reloadFolders() {
        do {
            folders = try LocalTransferAccessStore().folders()
            folderError = nil
        } catch {
            folders = []
            folderError = error.localizedDescription
        }
    }

    private func addFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = language.localized("Allow", "允许")
        panel.message = language.localized(
            "Choose a folder AI uploads and downloads may use.",
            "选择允许 AI 上传和下载使用的文件夹。"
        )
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try LocalTransferAccessStore().authorize(url)
        } catch {
            folderError = error.localizedDescription
        }
        reloadFolders()
    }

    private func removeSelectedFolder() {
        guard let selectedFolder else { return }
        do {
            try LocalTransferAccessStore().revoke(selectedFolder)
            selectedFolderID = nil
        } catch {
            folderError = error.localizedDescription
        }
        reloadFolders()
    }
}

private struct MCPClientStatusRow: View {
    @Environment(\.appLanguage) private var language
    @Environment(\.colorScheme) private var colorScheme
    let status: MCPClientRegistrationStatus

    private var palette: WorkspacePalette { WorkspacePalette(colorScheme: colorScheme) }

    var body: some View {
        HStack(spacing: 10) {
            Text(status.client.displayName)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(palette.primaryText)
                .accessibilityIdentifier("mcp-registration-status-\(status.client.identifier)")

            Spacer(minLength: 8)

            ObsidianStatusPill(text: stateTitle, tone: stateTone, systemImage: stateSymbol)
                .accessibilityIdentifier("mcp-registration-state-\(status.client.identifier)")

            if !isSupportedInCurrentRuntime {
                Button(language.localized("Details…", "查看说明…")) {
                    MCPMenuActions.configure(status.client, language: language)
                }
                .buttonStyle(ObsidianButtonStyle(tone: .neutral, compact: true))
            } else if status.isRegistered {
                Menu(language.localized("Manage", "管理")) {
                    Button(language.localized("Reconfigure", "重新配置")) {
                        MCPMenuActions.configure(status.client, language: language)
                    }
                    Button(language.localized("Remove Registration…", "移除注册…")) {
                        MCPMenuActions.remove(status.client, language: language)
                    }
                }
                .fixedSize()
            } else {
                Button(actionTitle) {
                    MCPMenuActions.configure(status.client, language: language)
                }
                .buttonStyle(ObsidianButtonStyle(tone: .aiAccent, compact: true))
            }
        }
        .help(helpText)
    }

    private var isSupportedInCurrentRuntime: Bool {
        status.client.isSupported(isSandboxed: AppSandboxRuntime.isSandboxed)
    }

    private var actionTitle: String {
        status.state == .needsUpdate
            ? language.localized("Update", "更新")
            : language.localized("Configure…", "配置…")
    }

    private var stateTitle: String {
        guard isSupportedInCurrentRuntime else {
            return language.localized("Direct Edition Only", "仅限直装版")
        }
        switch status.state {
        case .registered: return language.localized("Registered", "已注册")
        case .needsUpdate: return language.localized("Needs Update", "需要更新")
        case .accessRequired: return language.localized("Needs Access", "需要授权")
        case .invalidConfiguration: return language.localized("Config Invalid", "配置无效")
        case .notRegistered: return language.localized("Not Configured", "未配置")
        }
    }

    private var stateSymbol: String {
        guard isSupportedInCurrentRuntime else { return "info.circle" }
        switch status.state {
        case .registered: return "checkmark.circle.fill"
        case .needsUpdate: return "arrow.triangle.2.circlepath"
        case .accessRequired: return "folder.badge.questionmark"
        case .invalidConfiguration: return "exclamationmark.triangle.fill"
        case .notRegistered: return "circle.dashed"
        }
    }

    private var stateTone: ObsidianBadgeTone {
        guard isSupportedInCurrentRuntime else { return .neutral }
        switch status.state {
        case .registered: return .emerald
        case .needsUpdate, .accessRequired: return .amber
        case .invalidConfiguration: return .rose
        case .notRegistered: return .neutral
        }
    }

    private var helpText: String {
        guard isSupportedInCurrentRuntime else {
            return language.localized(
                "Gemini Desktop runs stdio MCP commands inside macOS /usr/bin/sandbox-exec, which terminates App Sandbox builds. Use the non-sandboxed GitHub Releases Direct edition to connect Gemini Desktop.",
                "Gemini Desktop 会在 macOS /usr/bin/sandbox-exec 中启动 stdio MCP 命令，会终止开启 App Sandbox 的版本。请使用非沙盒的 GitHub Releases 直装版连接 Gemini Desktop。"
            )
        }
        if case .invalidConfiguration(let message) = status.state { return message }
        return status.configPath
    }
}
