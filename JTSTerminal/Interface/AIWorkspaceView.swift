//
//  AIWorkspaceView.swift
//  JTSTerminal
//

import AppKit
import SwiftData
import SwiftUI

enum AIStageLayoutMode: String, CaseIterable, Identifiable {
    case split
    case feed
    case console

    var id: String { rawValue }

    func title(language: AppLanguage) -> String {
        switch self {
        case .split:
            return language.localized("Split", "分栏")
        case .feed:
            return language.localized("Feed", "命令流")
        case .console:
            return language.localized("Console", "终端")
        }
    }
}

/// Left sidebar for AI Mode: groups servers by MCP status and surfaces live
/// MCP runtime status (Terminal Bridge and AI clients).
struct AITargetSidebar: View {
    @Environment(\.appLanguage) private var language
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.modelContext) private var modelContext
    let sessions: [RemoteSession]
    @Binding var selectedSessionID: PersistentIdentifier?
    @Binding var searchText: String
    @ObservedObject var terminalWorkspaceStore: TerminalWorkspaceStore
    @ObservedObject var aiActivityStore: AIActivityStore
    @ObservedObject var terminalMCPBridgeServer: TerminalMCPBridgeServer
    let selectSession: (RemoteSession) -> Void
    let openProperties: (RemoteSession) -> Void

    private var palette: WorkspacePalette { WorkspacePalette(colorScheme: colorScheme) }

    var body: some View {
        VStack(spacing: 0) {
            searchBar
                .padding(.horizontal, 12)
                .padding(.top, 12)
                .padding(.bottom, 10)

            ScrollViewReader { scrollProxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 16) {
                        if !enabledSessions.isEmpty {
                            sectionBlock(
                                title: language.localized(
                                    "MCP ENABLED (\(enabledSessions.count))",
                                    "已启用 MCP (\(enabledSessions.count))"
                                ),
                                sessions: enabledSessions,
                                isDisabledSection: false
                            )
                        }

                        if !disabledSessions.isEmpty {
                            sectionBlock(
                                title: language.localized(
                                    "DISABLED (\(disabledSessions.count))",
                                    "未启用 (\(disabledSessions.count))"
                                ),
                                sessions: disabledSessions,
                                isDisabledSection: true
                            )
                        }

                        if enabledSessions.isEmpty && disabledSessions.isEmpty {
                            VStack(spacing: 8) {
                                Image(systemName: "sparkles")
                                    .font(.system(size: 22))
                                    .foregroundStyle(palette.mutedText)
                                Text(language.localized("No matching targets", "没有匹配的目标"))
                                    .font(.system(size: 12.5, weight: .semibold))
                                    .foregroundStyle(palette.primaryText)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 32)
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                }
                .scrollIndicators(.hidden)
                .onAppear {
                    if let selectedSessionID {
                        scrollProxy.scrollTo(selectedSessionID, anchor: .center)
                    }
                }
                .onChange(of: selectedSessionID) { _, newID in
                    if let newID {
                        withAnimation(.easeInOut(duration: 0.15)) {
                            scrollProxy.scrollTo(newID, anchor: .center)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            mcpRuntimeCard
                .padding(.horizontal, 10)
                .padding(.vertical, 10)
        }
        .background(palette.sidebarBackground)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("ai-target-sidebar")
    }

    private var searchBar: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(palette.mutedText)

            TextField(
                language.localized("Filter AI targets...", "筛选 AI 目标..."),
                text: $searchText
            )
            .textFieldStyle(.plain)
            .font(.system(size: 12))
            .foregroundStyle(palette.primaryText)
            .accessibilityIdentifier("ai-sidebar-search-field")

            if !searchText.isEmpty {
                Button {
                    searchText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(palette.mutedText)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(palette.controlRecess)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .stroke(palette.hairline, lineWidth: 1)
        )
    }

    private func sectionBlock(
        title: String,
        sessions: [RemoteSession],
        isDisabledSection: Bool
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 10.5, weight: .semibold))
                .tracking(0.6)
                .foregroundStyle(palette.mutedText)
                .padding(.horizontal, 12)
                .padding(.bottom, 2)

            ForEach(sessions) { session in
                let isSelected = selectedSessionID == session.persistentModelID
                let aiShellCount = terminalWorkspaceStore.runningAITerminalCount(for: session.persistentModelID)
                let runningCommandCount = aiActivityStore.runningCount(forServerAlias: session.effectiveMCPAlias)
                let isRecoveryNeeded = terminalWorkspaceStore.hasAIRecoveryRequired(for: session.persistentModelID)

                AITargetSidebarRow(
                    session: session,
                    isSelected: isSelected,
                    isDisabledSection: isDisabledSection,
                    runningAIShellCount: aiShellCount,
                    runningCommandCount: runningCommandCount,
                    isRecoveryNeeded: isRecoveryNeeded,
                    onSelect: { selectSession(session) }
                )
                .id(session.persistentModelID)
                .contextMenu {
                    Button(
                        session.mcpEnabled
                            ? language.localized("Disable MCP", "禁用 MCP")
                            : language.localized("Enable MCP", "启用 MCP")
                    ) {
                        session.mcpEnabled.toggle()
                        session.mcpUpdatedAt = Date()
                        if !session.mcpEnabled {
                            session.mcpAlwaysAllowTerminalControl = false
                            session.mcpAllowSudo = false
                        }
                        try? modelContext.save()
                    }
                    Button(language.localized("Server Properties", "服务器属性")) {
                        openProperties(session)
                    }
                }
            }
        }
    }

    private var mcpRuntimeCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(language.localized("MCP Runtime", "MCP 运行状态"))
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(palette.primaryText)

            HStack {
                HStack(spacing: 6) {
                    Circle()
                        .fill(terminalMCPBridgeServer.isRunning ? palette.emeraldDot : palette.mutedText)
                        .frame(width: 6.5, height: 6.5)
                    Text(language.localized("Terminal Bridge", "终端 Bridge"))
                        .font(.system(size: 11.5))
                        .foregroundStyle(palette.secondaryText)
                }
                Spacer()
                Text(
                    terminalMCPBridgeServer.isRunning
                        ? language.localized("Active", "运行中")
                        : language.localized("Stopped", "未运行")
                )
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .foregroundStyle(terminalMCPBridgeServer.isRunning ? palette.primaryText : palette.mutedText)
            }

            Divider()
                .overlay(palette.hairline)

            HStack(spacing: 6) {
                Text("Claude Code · Codex · Gemini")
                    .font(.system(size: 10.5))
                    .foregroundStyle(palette.mutedText)
                    .lineLimit(1)
                    .truncationMode(.tail)

                Spacer(minLength: 4)

                SettingsLink {
                    Image(systemName: "gearshape")
                        .font(.system(size: 12))
                        .foregroundStyle(palette.secondaryText)
                }
                .buttonStyle(.plain)
                .help(language.localized("Open MCP Settings", "打开 MCP 设置"))
                .accessibilityIdentifier("ai-runtime-settings-button")
            }
        }
        .padding(11)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(palette.cardBackground)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(palette.hairline, lineWidth: 1)
        )
    }

    private var filteredSessions: [RemoteSession] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return sessions }
        return sessions.filter { session in
            [
                session.name,
                session.effectiveMCPAlias,
                session.host,
                session.username,
                session.connectionType.displayName,
            ].contains { $0.lowercased().contains(query) }
        }
    }

    private var enabledSessions: [RemoteSession] {
        filteredSessions
            .filter { $0.mcpEnabled && $0.isConnectable }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private var disabledSessions: [RemoteSession] {
        filteredSessions
            .filter { !$0.mcpEnabled || !$0.isConnectable }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}

private struct AITargetSidebarRow: View {
    @Environment(\.appLanguage) private var language
    @Environment(\.colorScheme) private var colorScheme
    let session: RemoteSession
    let isSelected: Bool
    let isDisabledSection: Bool
    let runningAIShellCount: Int
    let runningCommandCount: Int
    let isRecoveryNeeded: Bool
    let onSelect: () -> Void
    @State private var isHovering = false

    private var palette: WorkspacePalette { WorkspacePalette(colorScheme: colorScheme) }

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(displayName)
                        .font(.system(size: 12.5, weight: isSelected ? .semibold : .medium))
                        .foregroundStyle(isDisabledSection ? palette.secondaryText : palette.primaryText)
                        .lineLimit(1)

                    Spacer(minLength: 4)

                    if isSelected && !isDisabledSection {
                        Text(language.localized("ACTIVE", "当前"))
                            .font(.system(size: 9, weight: .bold))
                            .tracking(0.4)
                            .foregroundStyle(palette.aiAccent)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(
                                RoundedRectangle(cornerRadius: 4, style: .continuous)
                                    .fill(palette.aiPillFill)
                            )
                    }
                }

                HStack(spacing: 6) {
                    Text(subtitle)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(palette.mutedText)
                        .lineLimit(1)
                        .truncationMode(.middle)

                    Spacer(minLength: 4)

                    statusIndicator
                }
            }
        }
        .padding(.leading, 11)
        .padding(.trailing, 10)
        .padding(.vertical, 8)
        .background {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(rowBackground)
        }
        .overlay(alignment: .leading) {
            if isSelected {
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(palette.aiBarAccent)
                    .frame(width: 2.5)
                    .padding(.vertical, 4)
            }
        }
        .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        .onHover { isHovering = $0 }
        .onTapGesture(perform: onSelect)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("ai-target-row-\(session.effectiveMCPAlias)")
    }

    private var rowBackground: Color {
        if isSelected {
            return palette.aiSelectedRow
        }
        if isHovering {
            return palette.buttonSurface.opacity(0.65)
        }
        return .clear
    }

    @ViewBuilder
    private var statusIndicator: some View {
        if isDisabledSection {
            Text(language.localized("Off", "关闭"))
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(palette.mutedText)
        } else if isRecoveryNeeded {
            HStack(spacing: 4) {
                Circle()
                    .fill(palette.amber)
                    .frame(width: 6, height: 6)
                Text(language.localized("Paused", "暂停"))
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(palette.amber)
            }
        } else if runningAIShellCount > 0 || runningCommandCount > 0 {
            HStack(spacing: 4) {
                Circle()
                    .fill(palette.emeraldDot)
                    .frame(width: 6, height: 6)
                Text(language.localized("Running", "运行中"))
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(palette.emerald)
            }
        } else {
            Image(systemName: ServerSymbol.name(for: session.connectionType))
                .font(.system(size: 11))
                .foregroundStyle(palette.mutedText)
        }
    }

    private var displayName: String {
        let trimmed = session.name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? language.localized("Unnamed Server", "未命名服务器") : trimmed
    }

    private var subtitle: String {
        if isDisabledSection {
            return "@\(session.effectiveMCPAlias) · \(language.localized("MCP Off", "未启用"))"
        }
        switch session.connectionType {
        case .rdp:
            return "@\(session.effectiveMCPAlias) · RDP"
        case .macDesktop:
            return "@\(session.effectiveMCPAlias) · Mac"
        case .ssh, .localShell:
            if runningAIShellCount > 0 {
                let shellLabel = runningAIShellCount == 1
                    ? language.localized("1 AI shell", "1 个 AI 终端")
                    : language.localized("\(runningAIShellCount) AI shells", "\(runningAIShellCount) 个 AI 终端")
                return "@\(session.effectiveMCPAlias) · \(shellLabel)"
            }
            return "@\(session.effectiveMCPAlias) · \(language.localized("Idle", "空闲"))"
        }
    }
}

/// Main AI Mode stage: Policy & Shell Control Strip + Structured AI Execution Feed
/// + Read-Only Isolated AI PTY Console (strictly separate from Human Mode).
struct AIMainStageView: View {
    @Environment(\.appLanguage) private var language
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.modelContext) private var modelContext
    @Bindable var session: RemoteSession
    @ObservedObject var terminalWorkspaceStore: TerminalWorkspaceStore
    @ObservedObject var aiActivityStore: AIActivityStore
    @ObservedObject var rdpDesktopRuntimeStore: RDPDesktopRuntimeStore
    let openServerProperties: () -> Void
    let openHumanTerminal: () -> Void

    @State private var layoutMode: AIStageLayoutMode = .split
    @State private var feedFilter: AIExecutionFeedFilter = .all
    @State private var saveError = ""

    private var palette: WorkspacePalette { WorkspacePalette(colorScheme: colorScheme) }

    private var supportsTerminal: Bool {
        TerminalWorkspaceState.Kind.preferredTerminalKind(for: session) != nil
    }

    var body: some View {
        Group {
            if supportsTerminal,
               let kind = TerminalWorkspaceState.Kind.preferredTerminalKind(for: session) {
                AITerminalStageContent(
                    session: session,
                    kind: kind,
                    aiWorkspace: terminalWorkspaceStore.aiWorkspace(
                        for: session.persistentModelID,
                        initialKind: kind
                    ),
                    aiActivityStore: aiActivityStore,
                    layoutMode: $layoutMode,
                    feedFilter: $feedFilter,
                    saveError: $saveError,
                    openServerProperties: openServerProperties,
                    openHumanTerminal: openHumanTerminal
                )
            } else {
                AIDesktopStageContent(
                    session: session,
                    aiActivityStore: aiActivityStore,
                    rdpDesktopRuntimeStore: rdpDesktopRuntimeStore,
                    feedFilter: $feedFilter,
                    openServerProperties: openServerProperties,
                    openHumanWorkspace: openHumanTerminal
                )
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(palette.feedBackground)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("ai-workspace-root")
    }
}

private struct AITerminalStageContent: View {
    @Environment(\.appLanguage) private var language
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.modelContext) private var modelContext
    @Bindable var session: RemoteSession
    let kind: TerminalWorkspaceState.Kind
    @ObservedObject var aiWorkspace: TerminalWorkspaceState
    @ObservedObject var aiActivityStore: AIActivityStore
    @Binding var layoutMode: AIStageLayoutMode
    @Binding var feedFilter: AIExecutionFeedFilter
    @Binding var saveError: String
    let openServerProperties: () -> Void
    let openHumanTerminal: () -> Void

    @State private var isShowingRenamePrompt = false
    @State private var renamePaneID: UUID?
    @State private var pendingPaneName = ""

    private var palette: WorkspacePalette { WorkspacePalette(colorScheme: colorScheme) }

    var body: some View {
        VStack(spacing: 0) {
            policyAndShellBar
            Divider().overlay(palette.hairline)

            if !saveError.isEmpty {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(palette.rose)
                    Text(saveError)
                        .font(.system(size: 11.5))
                        .foregroundStyle(palette.rose)
                    Spacer()
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .background(palette.rosePillFill.opacity(0.6))
                Divider().overlay(palette.hairline)
            }

            if !session.isConnectable {
                incompleteProfileView
            } else if !session.mcpEnabled {
                mcpDisabledView
            } else {
                activeSplitWorkspace
            }
        }
        .alert(
            language.localized("Rename AI Shell", "重命名 AI 终端"),
            isPresented: $isShowingRenamePrompt
        ) {
            TextField(
                language.localized("Name shown to AI tools", "显示给 AI 工具的名称"),
                text: $pendingPaneName
            )
            Button(language.localized("Save", "保存")) {
                if let renamePaneID {
                    aiWorkspace.setMCPName(pendingPaneName, for: renamePaneID)
                }
            }
            Button(language.localized("Clear", "清除")) {
                if let renamePaneID {
                    aiWorkspace.setMCPName("", for: renamePaneID)
                }
            }
            Button(language.localized("Cancel", "取消"), role: .cancel) {}
        } message: {
            Text(language.localized(
                "Give this isolated AI shell a short name such as prod-ops or build-agent.",
                "为这个独立的 AI 终端指定短名称（如 prod-ops 或 build-agent），便于 AI 工具识别。"
            ))
        }
    }

    private var policyAndShellBar: some View {
        HStack(spacing: 12) {
            // Left: Isolated AI shell tabs
            ScrollView(.horizontal) {
                HStack(spacing: 6) {
                    ForEach(Array(aiWorkspace.tabs.enumerated()), id: \.element.id) { index, tab in
                        let isSelected = aiWorkspace.selectedTabID == tab.id
                        let pane = tab.panes.first
                        let process = pane.flatMap { aiWorkspace.existingProcessSession(for: $0) }
                        let pidText = process?.pid.map { " · pid \($0)" } ?? ""
                        let customName = pane?.mcpName.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                        let labelTitle = customName.isEmpty
                            ? language.localized("AI Shell \(index + 1)", "AI 终端 \(index + 1)") + pidText
                            : "\(customName)\(pidText)"

                        aiShellTabButton(
                            tab: tab,
                            pane: pane,
                            title: labelTitle,
                            isSelected: isSelected,
                            isRunning: process?.isRunning == true
                        )
                    }

                    Button {
                        aiWorkspace.addTab(kind: kind)
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "plus")
                                .font(.system(size: 10.5, weight: .semibold))
                            Text(language.localized("New AI Shell", "新建 AI 终端"))
                                .font(.system(size: 11.5, weight: .medium))
                        }
                        .foregroundStyle(palette.secondaryText)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                    }
                    .buttonStyle(.plain)
                    .disabled(!session.isConnectable)
                    .accessibilityIdentifier("ai-new-shell-button")
                }
            }
            .scrollIndicators(.hidden)

            Spacer(minLength: 8)

            // Right: Inline policy switches + Split/Feed/Console selector
            HStack(spacing: 14) {
                inlineToggle(
                    title: "MCP",
                    isOn: Binding(
                        get: { session.mcpEnabled },
                        set: { updateMCPEnabled($0) }
                    ),
                    disabled: !session.isConnectable,
                    identifier: "ai-policy-mcp-toggle"
                )

                inlineToggle(
                    title: language.localized("Persistent", "长期控制"),
                    isOn: Binding(
                        get: { session.mcpEnabled && session.mcpAlwaysAllowTerminalControl },
                        set: { updatePersistentControl($0) }
                    ),
                    disabled: !session.mcpEnabled,
                    identifier: "ai-policy-persistent-toggle"
                )

                if session.connectionType == .ssh {
                    inlineToggle(
                        title: "Sudo",
                        isOn: Binding(
                            get: { session.mcpAllowSudo },
                            set: { updateSudoAllowed($0) }
                        ),
                        disabled: !session.mcpEnabled,
                        identifier: "ai-policy-sudo-toggle"
                    )
                }

                WorkspaceSegmentedControl(
                    options: AIStageLayoutMode.allCases,
                    selection: $layoutMode,
                    title: { $0.title(language: language) },
                    accent: palette.primaryText
                )
                .accessibilityIdentifier("ai-layout-mode-picker")
            }
            .fixedSize()
        }
        .padding(.horizontal, 14)
        .frame(height: 44)
        .background(palette.subBarBackground)
    }

    private func aiShellTabButton(
        tab: TerminalWorkspaceState.Tab,
        pane: TerminalWorkspaceState.Pane?,
        title: String,
        isSelected: Bool,
        isRunning: Bool
    ) -> some View {
        HStack(spacing: 6) {
            Image(systemName: isRunning ? "terminal.fill" : "terminal")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(isSelected ? palette.aiAccent : palette.mutedText)

            Text(title)
                .font(.system(size: 11.5, weight: isSelected ? .semibold : .medium, design: .monospaced))
                .foregroundStyle(isSelected ? palette.aiAccent : palette.secondaryText)
                .lineLimit(1)

            if aiWorkspace.tabs.count > 1 {
                Button {
                    aiWorkspace.closeTab(id: tab.id)
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 8.5, weight: .bold))
                        .foregroundStyle(palette.mutedText)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(isSelected ? palette.aiPillFill : palette.controlRecess)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .stroke(isSelected ? palette.aiPillBorder : palette.hairline, lineWidth: 1)
        )
        .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        .onTapGesture {
            aiWorkspace.selectedTabID = tab.id
        }
        .contextMenu {
            if let pane {
                Button(language.localized("Rename AI Shell…", "重命名 AI 终端…")) {
                    renamePaneID = pane.id
                    pendingPaneName = pane.mcpName
                    isShowingRenamePrompt = true
                }
                Button(language.localized("Copy MCP Shell Name", "复制 MCP 终端名称")) {
                    let name = aiWorkspace.mcpDisplayName(for: pane, session: session)
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(name, forType: .string)
                }
                Divider()
            }
            Button(language.localized("Close AI Shell", "关闭 AI 终端"), role: .destructive) {
                aiWorkspace.closeTab(id: tab.id)
            }
        }
    }

    private func inlineToggle(
        title: String,
        isOn: Binding<Bool>,
        disabled: Bool,
        identifier: String
    ) -> some View {
        HStack(spacing: 6) {
            Text(title)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(disabled ? palette.mutedText : palette.secondaryText)
            Toggle("", isOn: isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.mini)
                .tint(palette.aiBarAccent)
                .disabled(disabled)
                .accessibilityLabel(title)
                .accessibilityIdentifier(identifier)
        }
    }

    @ViewBuilder
    private var activeSplitWorkspace: some View {
        switch layoutMode {
        case .split:
            HSplitView {
                AIExecutionFeedView(
                    session: session,
                    aiActivityStore: aiActivityStore,
                    filter: $feedFilter,
                    onStartAIShell: startSelectedAIShell,
                    onStopRunningCommand: interruptSelectedAIShell
                )
                .frame(minWidth: 340, idealWidth: 520, maxWidth: .infinity, maxHeight: .infinity)

                selectedAIPTYConsole
                    .frame(minWidth: 300, idealWidth: 420, maxWidth: .infinity, maxHeight: .infinity)
            }
        case .feed:
            AIExecutionFeedView(
                session: session,
                aiActivityStore: aiActivityStore,
                filter: $feedFilter,
                onStartAIShell: startSelectedAIShell,
                onStopRunningCommand: interruptSelectedAIShell
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .console:
            selectedAIPTYConsole
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder
    private var selectedAIPTYConsole: some View {
        if let pane = aiWorkspace.selectedPane,
           let processSession = aiWorkspace.processSession(for: pane) {
            IsolatedAIPTYConsoleView(
                session: session,
                kind: pane.kind,
                pane: pane,
                aiWorkspace: aiWorkspace,
                interactiveSession: processSession
            )
            .id(pane.id)
        } else {
            VStack(spacing: 10) {
                Image(systemName: "terminal")
                    .font(.system(size: 24))
                    .foregroundStyle(palette.mutedText)
                Text(language.localized("No AI Shell Open", "尚未打开 AI 终端"))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(palette.primaryText)
                Button(language.localized("Create AI Shell", "新建 AI 终端")) {
                    aiWorkspace.addTab(kind: kind)
                }
                .buttonStyle(ObsidianButtonStyle(tone: .aiAccent))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(palette.terminalCanvas)
        }
    }

    private var mcpDisabledView: some View {
        VStack(spacing: 14) {
            ZStack {
                Circle()
                    .fill(palette.aiPillFill)
                    .frame(width: 48, height: 48)
                Image(systemName: "sparkles")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(palette.aiAccent)
            }

            let targetDisplayName = session.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? session.address
                : session.name
            Text(language.localized(
                "MCP is disabled for \(targetDisplayName)",
                "\(targetDisplayName) 尚未启用 MCP"
            ))
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(palette.primaryText)

            Text(language.localized(
                "Enable MCP to let registered AI clients run commands in an isolated AI PTY for this target. Your Human Mode terminals stay completely separate.",
                "启用 MCP 后，已注册的 AI 客户端可以在此目标的独立 AI 终端中执行命令，与您的人工模式终端完全隔离、互不干扰。"
            ))
            .font(.system(size: 12.5))
            .foregroundStyle(palette.secondaryText)
            .multilineTextAlignment(.center)
            .frame(maxWidth: 440)

            HStack(spacing: 10) {
                Button {
                    updateMCPEnabled(true)
                } label: {
                    Label(
                        language.localized("Enable MCP for AI Mode", "为 AI 模式启用 MCP"),
                        systemImage: "sparkles"
                    )
                }
                .buttonStyle(ObsidianButtonStyle(tone: .aiAccent))
                .accessibilityIdentifier("ai-enable-mcp-primary-button")

                Button(language.localized("Open Human PTY", "打开人工终端"), action: openHumanTerminal)
                    .buttonStyle(ObsidianButtonStyle(tone: .neutral))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(32)
    }

    private var incompleteProfileView: some View {
        VStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 24))
                .foregroundStyle(palette.amber)
            Text(language.localized("Server profile needs configuration", "服务器配置尚未完成"))
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(palette.primaryText)
            Button(language.localized("Server Properties", "服务器属性"), action: openServerProperties)
                .buttonStyle(ObsidianButtonStyle(tone: .neutral))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func startSelectedAIShell() {
        aiWorkspace.ensureTabIfEmpty(kind: kind)
        guard let pane = aiWorkspace.selectedPane,
              let processSession = aiWorkspace.processSession(for: pane) else { return }
        if !processSession.isRunning {
            switch kind {
            case .ssh:
                processSession.startSSH(session: session)
            case .localShell:
                processSession.startLocalShell()
            }
        }
    }

    private func interruptSelectedAIShell() {
        guard let pane = aiWorkspace.selectedPane,
              let processSession = aiWorkspace.existingProcessSession(for: pane),
              processSession.isRunning else { return }
        processSession.sendRaw("\u{3}")
    }

    private func updateMCPEnabled(_ enabled: Bool) {
        saveError = ""
        session.mcpEnabled = enabled
        session.mcpUpdatedAt = Date()
        if !enabled {
            session.mcpAlwaysAllowTerminalControl = false
            session.mcpAllowSudo = false
            aiWorkspace.revokeMCPControl()
        }
        do {
            try modelContext.save()
        } catch {
            saveError = error.localizedDescription
        }
    }

    private func updatePersistentControl(_ enabled: Bool) {
        saveError = ""
        session.mcpAlwaysAllowTerminalControl = enabled && session.mcpEnabled
        session.mcpUpdatedAt = Date()
        do {
            try modelContext.save()
        } catch {
            saveError = error.localizedDescription
        }
    }

    private func updateSudoAllowed(_ enabled: Bool) {
        saveError = ""
        session.mcpAllowSudo = enabled
        session.mcpUpdatedAt = Date()
        do {
            try modelContext.save()
        } catch {
            saveError = error.localizedDescription
        }
    }
}

/// Structured, noise-free execution feed replacing tangled `[JTS MCP ...]` lines.
struct AIExecutionFeedView: View {
    @Environment(\.appLanguage) private var language
    @Environment(\.colorScheme) private var colorScheme
    @Query(sort: \MCPAuditEntry.finishedAt, order: .reverse) private var auditEntries: [MCPAuditEntry]
    let session: RemoteSession
    @ObservedObject var aiActivityStore: AIActivityStore
    @Binding var filter: AIExecutionFeedFilter
    let onStartAIShell: () -> Void
    let onStopRunningCommand: () -> Void

    private var palette: WorkspacePalette { WorkspacePalette(colorScheme: colorScheme) }

    private var liveEvents: [AIActivityEvent] {
        aiActivityStore.events(forServerAlias: session.effectiveMCPAlias, filter: filter)
    }

    private var fallbackAuditEvents: [AIActivityEvent] {
        let alias = session.effectiveMCPAlias
        guard liveEvents.isEmpty else { return [] }
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return auditEntries
            .filter { MCPAlias.normalized($0.serverAlias) == alias }
            .prefix(24)
            .compactMap { entry -> AIActivityEvent? in
                let category = AIActivityEvent.Category.inferred(from: entry.toolName)
                let summaryText: String = {
                    switch entry.operationSummary {
                    case "command":
                        return language.localized("Remote command via \(entry.toolName)", "通过 \(entry.toolName) 执行远程命令")
                    case "transfer":
                        return language.localized("File transfer via \(entry.toolName)", "通过 \(entry.toolName) 传输文件")
                    case "read":
                        return language.localized("Read operation via \(entry.toolName)", "通过 \(entry.toolName) 读取数据")
                    case "mutation":
                        return language.localized("File update via \(entry.toolName)", "通过 \(entry.toolName) 修改文件")
                    case "elevation":
                        return language.localized("Elevated sudo command", "已提权 sudo 命令")
                    default:
                        return "\(entry.toolName) · \(entry.operationSummary)"
                    }
                }()
                let event = AIActivityEvent(
                    id: UUID(),
                    displayID: formatter.string(from: entry.startedAt),
                    serverAlias: alias,
                    clientName: AIActivityStore.friendlyClientName(from: entry.clientID),
                    toolName: entry.toolName,
                    category: category,
                    summary: summaryText,
                    outputPreview: entry.exitCode == 0
                        ? language.localized("Completed · recorded in MCP audit trail", "已完成 · 已记入 MCP 审计记录")
                        : language.localized("Exited with status \(entry.exitCode)", "退出码 \(entry.exitCode)"),
                    status: entry.exitCode == 0
                        ? .succeeded(exitCode: entry.exitCode)
                        : .failed(exitCode: entry.exitCode, message: nil),
                    startedAt: entry.startedAt,
                    durationMs: max(0, Int(entry.finishedAt.timeIntervalSince(entry.startedAt) * 1_000)),
                    terminalID: nil
                )
                return filter.matches(event) ? event : nil
            }
    }

    private var displayedEvents: [AIActivityEvent] {
        liveEvents.isEmpty ? fallbackAuditEvents : liveEvents
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text(language.localized("AI Execution Feed", "AI 执行流"))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(palette.primaryText)

                Spacer(minLength: 6)

                WorkspaceSegmentedControl(
                    options: AIExecutionFeedFilter.allCases,
                    selection: $filter,
                    title: { $0.title(language: language) }
                )

                Button(language.localized("Clear", "清空")) {
                    aiActivityStore.clear(forServerAlias: session.effectiveMCPAlias)
                }
                .buttonStyle(ObsidianButtonStyle(tone: .neutral, compact: true))
                .disabled(liveEvents.allSatisfy { $0.status.isRunning })
                .accessibilityIdentifier("ai-feed-clear-button")
            }
            .padding(.horizontal, 14)
            .frame(height: 38)
            .background(palette.feedBackground)

            Divider().overlay(palette.hairline)

            if displayedEvents.isEmpty {
                emptyFeedState
            } else {
                ScrollView {
                    LazyVStack(spacing: 10) {
                        ForEach(displayedEvents) { event in
                            AIExecutionCardView(
                                event: event,
                                onStop: event.status.isRunning ? onStopRunningCommand : nil
                            )
                        }
                    }
                    .padding(14)
                }
                .scrollIndicators(.automatic)
            }
        }
        .background(palette.feedBackground)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("ai-command-feed")
    }

    private var emptyFeedState: some View {
        VStack(spacing: 10) {
            Image(systemName: "waveform.path.ecg.rectangle")
                .font(.system(size: 24))
                .foregroundStyle(palette.aiBarAccent.opacity(0.75))

            Text(language.localized("Waiting for AI Commands", "等待 AI 命令"))
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(palette.primaryText)

            Text(language.localized(
                "MCP commands targeting @\(session.effectiveMCPAlias) appear here as structured execution cards — never mixed into your Human Mode terminal.",
                "针对 @\(session.effectiveMCPAlias) 的 MCP 命令会以结构化卡片显示在这里，绝不会混入您的人工模式终端。"
            ))
            .font(.system(size: 12))
            .foregroundStyle(palette.secondaryText)
            .multilineTextAlignment(.center)
            .frame(maxWidth: 360)

            if TerminalWorkspaceState.Kind.preferredTerminalKind(for: session) != nil {
                Button {
                    onStartAIShell()
                } label: {
                    Label(
                        language.localized("Warm Up Isolated AI Shell", "启动独立 AI 终端"),
                        systemImage: "play.fill"
                    )
                }
                .buttonStyle(ObsidianButtonStyle(tone: .aiAccent, compact: true))
                .padding(.top, 4)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(24)
    }
}

private struct AIExecutionCardView: View {
    @Environment(\.appLanguage) private var language
    @Environment(\.colorScheme) private var colorScheme
    let event: AIActivityEvent
    let onStop: (() -> Void)?
    @State private var didCopy = false

    private var palette: WorkspacePalette { WorkspacePalette(colorScheme: colorScheme) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // Top metadata row
            HStack(spacing: 7) {
                statusBadge

                Text(event.displayID)
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(palette.mutedText)

                metaTag(event.clientName)
                metaTag(event.toolName)

                Spacer(minLength: 6)

                if let durationText {
                    Text(durationText)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(palette.mutedText)
                }

                if let onStop {
                    Button(action: onStop) {
                        Image(systemName: "stop.fill")
                            .font(.system(size: 9))
                            .foregroundStyle(palette.rose)
                            .frame(width: 20, height: 20)
                            .background(
                                RoundedRectangle(cornerRadius: 5, style: .continuous)
                                    .fill(palette.rosePillFill)
                            )
                    }
                    .buttonStyle(.plain)
                    .help(language.localized("Interrupt running AI command (Ctrl-C)", "中断正在运行的 AI 命令 (Ctrl-C)"))
                } else {
                    Button {
                        copyOutput()
                    } label: {
                        Image(systemName: didCopy ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 10.5))
                            .foregroundStyle(didCopy ? palette.emerald : palette.mutedText)
                            .frame(width: 20, height: 20)
                    }
                    .buttonStyle(.plain)
                    .help(language.localized("Copy command and output", "复制命令与输出"))
                }
            }

            // Command / target inset strip
            HStack(spacing: 6) {
                if event.category == .command {
                    Text("$")
                        .font(.system(size: 12, weight: .semibold, design: .monospaced))
                        .foregroundStyle(palette.mutedText)
                }
                Text(event.summary)
                    .font(.system(size: 12, weight: .medium, design: .monospaced))
                    .foregroundStyle(palette.primaryText)
                    .textSelection(.enabled)
                    .lineLimit(3)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(palette.insetSurface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .stroke(palette.hairline.opacity(0.8), lineWidth: 1)
            )

            // Clean structured output preview
            if !event.outputPreview.isEmpty {
                Text(event.outputPreview)
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(palette.primaryText.opacity(0.88))
                    .textSelection(.enabled)
                    .lineLimit(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 2)
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(palette.cardBackground)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(
                    event.status.isRunning ? palette.aiPillBorder : palette.hairline,
                    lineWidth: 1
                )
        )
    }

    @ViewBuilder
    private var statusBadge: some View {
        switch event.status {
        case .running:
            HStack(spacing: 5) {
                ProgressView()
                    .controlSize(.mini)
                    .scaleEffect(0.65)
                Text("RUNNING")
            }
            .font(.system(size: 10, weight: .bold, design: .monospaced))
            .foregroundStyle(palette.aiAccent)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(palette.aiPillFill)
            )
        case .succeeded(let exitCode):
            Text(exitCode.map { "EXIT \($0)" } ?? "OK")
                .font(.system(size: 10, weight: .bold, design: .monospaced))
                .foregroundStyle(palette.emerald)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(palette.emeraldPillFill)
                )
        case .failed(let exitCode, _):
            Text(exitCode.map { "EXIT \($0)" } ?? "ERROR")
                .font(.system(size: 10, weight: .bold, design: .monospaced))
                .foregroundStyle(palette.rose)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(palette.rosePillFill)
                )
        case .timedOut:
            Text("TIMEOUT")
                .font(.system(size: 10, weight: .bold, design: .monospaced))
                .foregroundStyle(palette.amber)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(palette.amberPillFill)
                )
        }
    }

    private func metaTag(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 10.5, weight: .medium, design: .monospaced))
            .foregroundStyle(palette.secondaryText)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(palette.buttonSurface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .stroke(palette.hairline, lineWidth: 1)
            )
            .lineLimit(1)
    }

    private var durationText: String? {
        guard let durationMs = event.durationMs else {
            return event.status.isRunning ? "…" : nil
        }
        if durationMs >= 1_000 {
            return String(format: "%.1fs", Double(durationMs) / 1_000.0)
        }
        return "\(durationMs) ms"
    }

    private func copyOutput() {
        let payload = event.outputPreview.isEmpty
            ? event.summary
            : "$ \(event.summary)\n\(event.outputPreview)"
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(payload, forType: .string)
        didCopy = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            didCopy = false
        }
    }
}

/// Isolated AI PTY console: read-only (input locked) by default so human keystrokes
/// never collide with AI automation. Users explicitly click Unlock Input to intervene.
struct IsolatedAIPTYConsoleView: View {
    @Environment(\.appLanguage) private var language
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage(TerminalAppearanceSettings.fontSizeKey) private var terminalFontSize = TerminalAppearanceSettings.defaultFontSize
    @AppStorage(TerminalAppearanceSettings.colorSchemeKey) private var terminalColorSchemeRawValue = TerminalColorScheme.dark.rawValue

    let session: RemoteSession
    let kind: TerminalWorkspaceState.Kind
    let pane: TerminalWorkspaceState.Pane
    @ObservedObject var aiWorkspace: TerminalWorkspaceState
    @ObservedObject var interactiveSession: InteractiveProcessSession

    @State private var isManualInputUnlocked = false

    private var palette: WorkspacePalette { WorkspacePalette(colorScheme: colorScheme) }

    var body: some View {
        VStack(spacing: 0) {
            consoleHeader
            Divider().overlay(palette.hairline)

            if let recovery = interactiveSession.structuredCommandRecovery {
                recoveryBanner(recovery)
                Divider().overlay(palette.hairline)
            }

            if !interactiveSession.isRunning && !interactiveSession.hasStarted {
                aiShellIdlePlaceholder
            } else {
                ZStack(alignment: .bottomTrailing) {
                    SwiftTermPTYView(
                        transcript: interactiveSession.transcript,
                        isRunning: interactiveSession.isRunning,
                        isFocused: isManualInputUnlocked,
                        copyMenuTitle: language.localized("Copy", "复制"),
                        sendRaw: { text in
                            guard isManualInputUnlocked else { return }
                            interactiveSession.sendRaw(text)
                        },
                        resize: { columns, rows in
                            guard (1...Int(UInt16.max)).contains(columns),
                                  (1...Int(UInt16.max)).contains(rows) else {
                                return
                            }
                            interactiveSession.resize(
                                columns: UInt16(columns),
                                rows: UInt16(rows)
                            )
                        },
                        onFocus: {},
                        fontSize: TerminalAppearanceSettings.clampedFontSize(terminalFontSize),
                        usesDarkColors: TerminalAppearanceSettings
                            .colorScheme(rawValue: terminalColorSchemeRawValue)
                            .usesDarkColors(systemScheme: colorScheme),
                        surface: aiWorkspace.terminalSurface(for: pane) {
                            SwiftTermPersistentSurface()
                        } as? SwiftTermPersistentSurface,
                        isInputLocked: !isManualInputUnlocked
                    )
                    .padding(.horizontal, 10)
                    .padding(.top, 8)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            Divider().overlay(palette.hairline)
            consoleFooter
        }
        .background(palette.terminalCanvas)
        .sheet(item: sshCredentialPromptBinding) { descriptor in
            SSHCredentialPromptSheet(
                descriptor: descriptor,
                purpose: .connect,
                isSubmitting: interactiveSession.isSubmittingSSHCredential,
                errorMessage: interactiveSession.sshCredentialPromptError,
                cancel: {
                    interactiveSession.cancelSSHCredentialPrompt(requestID: descriptor.id)
                },
                useKeyOrAgent: {
                    interactiveSession.continueSSHWithKeyOrAgent(requestID: descriptor.id)
                },
                submitOnce: { secret in
                    interactiveSession.connectOnceWithSSHPassword(secret, requestID: descriptor.id)
                },
                saveAndSubmit: { secret in
                    interactiveSession.saveAndConnectWithSSHPassword(secret, requestID: descriptor.id)
                }
            )
            .environment(\.appLanguage, language)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("ai-pty-console")
    }

    private var consoleHeader: some View {
        HStack(spacing: 8) {
            Image(systemName: isManualInputUnlocked ? "lock.open.fill" : "lock.fill")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(isManualInputUnlocked ? palette.amber : palette.aiBarAccent)

            Text(
                isManualInputUnlocked
                    ? language.localized("Manual Input Unlocked", "已解锁手动输入")
                    : language.localized("AI-Owned PTY · Input Locked", "AI 独占终端 · 输入已锁定")
            )
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(isManualInputUnlocked ? palette.amber : palette.primaryText)
            .lineLimit(1)

            Spacer(minLength: 6)

            if !session.mcpAlwaysAllowTerminalControl && interactiveSession.isRunning {
                Button {
                    interactiveSession.setMCPControlEnabled(!interactiveSession.isMCPControlEnabled)
                } label: {
                    HStack(spacing: 4) {
                        Circle()
                            .fill(interactiveSession.isMCPControlEnabled ? palette.emeraldDot : palette.mutedText)
                            .frame(width: 6, height: 6)
                        Text(
                            interactiveSession.isMCPControlEnabled
                                ? language.localized("Pane Allowed", "本窗格已允许")
                                : language.localized("Allow Pane", "允许本窗格")
                        )
                    }
                }
                .buttonStyle(ObsidianButtonStyle(
                    tone: interactiveSession.isMCPControlEnabled ? .aiAccent : .neutral,
                    compact: true
                ))
                .accessibilityIdentifier("ai-pty-pane-allow-button")
            }

            Button {
                isManualInputUnlocked.toggle()
            } label: {
                Text(
                    isManualInputUnlocked
                        ? language.localized("Lock Input", "锁定输入")
                        : language.localized("Unlock Input", "解锁输入")
                )
            }
            .buttonStyle(ObsidianButtonStyle(
                tone: isManualInputUnlocked ? .aiAccent : .neutral,
                compact: true
            ))
            .help(language.localized(
                "Input is locked by default so accidental typing never interrupts AI commands. Unlock only when you need to intervene manually.",
                "默认锁定输入，防止误触键盘干扰 AI 执行。仅在需要手动干预（如按 Ctrl-C）时解锁。"
            ))
            .accessibilityIdentifier("ai-pty-unlock-toggle")

            Button {
                restartAIShell()
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 11.5, weight: .medium))
                    .frame(width: 22, height: 22)
            }
            .buttonStyle(ObsidianButtonStyle(tone: .neutral, compact: true))
            .help(language.localized("Restart AI Shell", "重启 AI 终端"))
            .accessibilityIdentifier("ai-pty-restart-button")

            if interactiveSession.isRunning || interactiveSession.isSSHStartPending {
                Button {
                    interactiveSession.stop()
                } label: {
                    Image(systemName: "stop.fill")
                        .font(.system(size: 10.5))
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(ObsidianButtonStyle(tone: .danger, compact: true))
                .help(language.localized("Stop AI Shell", "停止 AI 终端"))
                .accessibilityIdentifier("ai-pty-stop-button")
            } else {
                Button {
                    startAIShell()
                } label: {
                    Image(systemName: "play.fill")
                        .font(.system(size: 10.5))
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(ObsidianButtonStyle(tone: .aiAccent, compact: true))
                .help(language.localized("Start AI Shell", "启动 AI 终端"))
                .accessibilityIdentifier("ai-pty-start-button")
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 38)
        .background(palette.subBarBackground.opacity(0.75))
    }

    private func recoveryBanner(_ recovery: InteractiveProcessSession.StructuredCommandRecovery) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(palette.amber)
            Text(language.localized(
                "AI automation paused after an interrupted command. Unlock input to return to a shell prompt, then resume.",
                "命令中断后 AI 自动化已暂停。可解锁输入让终端回到提示符，再点击恢复。"
            ))
            .font(.system(size: 11))
            .foregroundStyle(palette.amber)
            Spacer()
            Button(language.localized("I’m at the Prompt", "已回到提示符")) {
                _ = interactiveSession.confirmStructuredCommandRecovery(id: recovery.id)
                isManualInputUnlocked = false
            }
            .buttonStyle(ObsidianButtonStyle(tone: .aiAccent, compact: true))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(palette.amberPillFill)
    }

    private var aiShellIdlePlaceholder: some View {
        VStack(spacing: 10) {
            Image(systemName: "lock.shield")
                .font(.system(size: 24))
                .foregroundStyle(palette.aiBarAccent.opacity(0.7))
            Text(language.localized("Isolated AI PTY Ready", "独立 AI 终端就绪"))
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(palette.primaryText)
            Text(language.localized(
                "Starts automatically when an AI client calls jts_open_terminal, or launch it manually now.",
                "当 AI 客户端调用 jts_open_terminal 时会自动启动，您也可以现在手动启动。"
            ))
            .font(.system(size: 11.5))
            .foregroundStyle(palette.secondaryText)
            .multilineTextAlignment(.center)
            .frame(maxWidth: 300)

            Button {
                startAIShell()
            } label: {
                Label(language.localized("Start AI Shell", "启动 AI 终端"), systemImage: "play.fill")
            }
            .buttonStyle(ObsidianButtonStyle(tone: .aiAccent, compact: true))
            .padding(.top, 4)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(24)
        .background(palette.terminalCanvas)
    }

    private var consoleFooter: some View {
        HStack(spacing: 8) {
            Text(language.localized(
                "Isolated AI PTY · Human terminals unaffected",
                "独立 AI 终端 · 不影响人工终端"
            ))
            .font(.system(size: 10.5))
            .foregroundStyle(palette.mutedText)
            .lineLimit(1)

            Spacer()

            Text(authorizationSummary)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(palette.secondaryText)
                .lineLimit(1)
        }
        .padding(.horizontal, 12)
        .frame(height: 26)
        .background(palette.footerBackground)
    }

    private var authorizationSummary: String {
        if session.mcpAlwaysAllowTerminalControl {
            return language.localized("Persistent AI Control", "长期 AI 控制")
        }
        if interactiveSession.isMCPControlEnabled {
            return language.localized("Temporary Pane Control", "临时窗格控制")
        }
        return language.localized("Observation Only", "仅观察")
    }

    private var sshCredentialPromptBinding: Binding<SSHCredentialPromptDescriptor?> {
        Binding(
            get: {
                guard kind == .ssh else { return nil }
                return interactiveSession.pendingSSHCredentialPrompt
            },
            set: { newValue in
                guard newValue == nil,
                      !interactiveSession.isSubmittingSSHCredential,
                      let requestID = interactiveSession.pendingSSHCredentialPrompt?.id else { return }
                interactiveSession.cancelSSHCredentialPrompt(requestID: requestID)
            }
        )
    }

    private func startAIShell() {
        switch kind {
        case .ssh:
            interactiveSession.startSSH(session: session)
        case .localShell:
            interactiveSession.startLocalShell()
        }
    }

    private func restartAIShell() {
        interactiveSession.stop()
        startAIShell()
    }
}

/// AI Mode stage for Windows RDP and Mac Desktop targets: shows structured AI
/// feed alongside desktop AI viewing/control state and one-click safety controls.
private struct AIDesktopStageContent: View {
    @Environment(\.appLanguage) private var language
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.modelContext) private var modelContext
    @Bindable var session: RemoteSession
    @ObservedObject var aiActivityStore: AIActivityStore
    @ObservedObject var rdpDesktopRuntimeStore: RDPDesktopRuntimeStore
    @Binding var feedFilter: AIExecutionFeedFilter
    let openServerProperties: () -> Void
    let openHumanWorkspace: () -> Void

    private var palette: WorkspacePalette { WorkspacePalette(colorScheme: colorScheme) }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                HStack(spacing: 6) {
                    Image(systemName: ServerSymbol.name(for: session.connectionType))
                        .foregroundStyle(palette.aiAccent)
                    Text(
                        session.connectionType == .rdp
                            ? language.localized("Windows Desktop AI Target", "Windows 桌面 AI 目标")
                            : language.localized("Mac Desktop Target", "Mac 桌面目标")
                    )
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(palette.primaryText)
                }

                Spacer()

                HStack(spacing: 6) {
                    Text("MCP")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(palette.secondaryText)
                    Toggle("", isOn: Binding(
                        get: { session.mcpEnabled },
                        set: { enabled in
                            session.mcpEnabled = enabled
                            session.mcpUpdatedAt = Date()
                            try? modelContext.save()
                        }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                    .tint(palette.aiBarAccent)
                }
            }
            .padding(.horizontal, 14)
            .frame(height: 44)
            .background(palette.subBarBackground)

            Divider().overlay(palette.hairline)

            HSplitView {
                AIExecutionFeedView(
                    session: session,
                    aiActivityStore: aiActivityStore,
                    filter: $feedFilter,
                    onStartAIShell: {},
                    onStopRunningCommand: {
                        #if ENABLE_RDP_2
                        if session.connectionType == .rdp {
                            rdpDesktopRuntimeStore.takeManualControl(targetID: session.targetID)
                        }
                        #endif
                    }
                )
                .frame(minWidth: 340, maxWidth: .infinity, maxHeight: .infinity)

                desktopControlPanel
                    .frame(minWidth: 280, idealWidth: 360, maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private var desktopControlPanel: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(language.localized("Desktop AI Control", "桌面 AI 控制"))
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(palette.primaryText)

            #if ENABLE_RDP_2
            if session.connectionType == .rdp {
                let presentation = rdpDesktopRuntimeStore.presentation(for: session)
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Circle()
                            .fill(presentation.isAIControlActive ? palette.emeraldDot : palette.mutedText)
                            .frame(width: 7, height: 7)
                        Text(
                            presentation.isAIControlActive
                                ? language.localized("AI Control Active", "AI 正在控制桌面")
                                : presentation.isAIViewing
                                    ? language.localized("AI Viewing Active", "AI 正在查看桌面")
                                    : language.localized("Desktop AI Idle", "桌面 AI 空闲")
                        )
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(palette.primaryText)
                    }

                    Text(session.address)
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(palette.secondaryText)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(palette.cardBackground)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(palette.hairline, lineWidth: 1)
                )

                HStack(spacing: 8) {
                    Button(language.localized("Open Desktop Window", "打开桌面窗口")) {
                        RDPDesktopWindowCoordinator.shared.open(
                            session,
                            openProperties: openServerProperties
                        )
                    }
                    .buttonStyle(ObsidianButtonStyle(tone: .aiAccent))

                    Button(language.localized("Take Control", "接管控制")) {
                        rdpDesktopRuntimeStore.takeManualControl(targetID: session.targetID)
                    }
                    .buttonStyle(ObsidianButtonStyle(tone: .danger))
                }
            } else {
                Button(language.localized("Open in Human Mode", "在人工模式打开"), action: openHumanWorkspace)
                    .buttonStyle(ObsidianButtonStyle(tone: .neutral))
            }
            #else
            Button(language.localized("Open in Human Mode", "在人工模式打开"), action: openHumanWorkspace)
                .buttonStyle(ObsidianButtonStyle(tone: .neutral))
            #endif

            Spacer()
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(palette.terminalCanvas)
    }
}
