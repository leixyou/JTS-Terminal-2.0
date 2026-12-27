//
//  ServerSidebar.swift
//  JTSTerminal
//

import SwiftData
import SwiftUI

/// The Human Mode server sidebar: obsidian slate rail with folder sections,
/// live human/AI status dots, search, context menu, Delete key and double-click.
struct ServerSidebar: View {
    @Environment(\.appLanguage) private var language
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.openWindow) private var openWindow
    let sessions: [RemoteSession]
    @Binding var selectedSessionID: PersistentIdentifier?
    @Binding var searchText: String
    @ObservedObject var terminalWorkspaceStore: TerminalWorkspaceStore
    let addSession: () -> Void
    let addGroup: () -> Void
    let deleteSessions: ([RemoteSession]) -> Void
    let selectSession: (RemoteSession) -> Void
    let openProperties: (RemoteSession) -> Void
    let openSession: (RemoteSession) -> Void
    @State private var sessionsPendingDeletion: [RemoteSession] = []

    private var palette: WorkspacePalette { WorkspacePalette(colorScheme: colorScheme) }

    var body: some View {
        VStack(spacing: 0) {
            searchBar
                .padding(.horizontal, 12)
                .padding(.top, 12)
                .padding(.bottom, 10)

            Group {
                if groupedSessions.isEmpty {
                    emptyState
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .accessibilityIdentifier("sidebar-empty-state")
                } else {
                    ScrollViewReader { scrollProxy in
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 14) {
                                ForEach(groupedSessions, id: \.folder) { group in
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(sectionTitle(for: group.folder).uppercased())
                                            .font(.system(size: 10.5, weight: .semibold))
                                            .tracking(0.6)
                                            .foregroundStyle(palette.mutedText)
                                            .padding(.horizontal, 12)
                                            .padding(.bottom, 2)

                                        ForEach(group.sessions) { session in
                                            let isSelected = selectedSessionID == session.persistentModelID
                                            ServerSidebarRow(
                                                session: session,
                                                isSelected: isSelected,
                                                isHumanRunning: terminalWorkspaceStore.hasRunningHumanProcesses(for: session.persistentModelID),
                                                isAIRunning: terminalWorkspaceStore.hasRunningAIProcesses(for: session.persistentModelID),
                                                onSelect: { selectSession(session) },
                                                onOpen: {
                                                    if session.isConnectable {
                                                        openSession(session)
                                                    } else {
                                                        openProperties(session)
                                                    }
                                                }
                                            )
                                            .id(session.persistentModelID)
                                            .contextMenu {
                                                rowContextMenu(for: session)
                                            }
                                        }
                                    }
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
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contextMenu {
                Button(language.localized("New Server", "新建服务器"), action: addSession)
                    .accessibilityIdentifier("sidebar-context-new-server-button")
                Button(language.localized("New Group", "新建分组"), action: addGroup)
                    .accessibilityIdentifier("sidebar-context-new-group-button")
            }

            Divider()
                .overlay(palette.hairline)

            bottomBar
        }
        .background(palette.sidebarBackground)
        .onDeleteCommand {
            if let selectedSession {
                sessionsPendingDeletion = [selectedSession]
            }
        }
        .confirmationDialog(
            deletionTitle,
            isPresented: Binding(
                get: { !sessionsPendingDeletion.isEmpty },
                set: { if !$0 { sessionsPendingDeletion = [] } }
            ),
            titleVisibility: .visible
        ) {
            Button(language.localized("Delete", "删除"), role: .destructive) {
                let pending = sessionsPendingDeletion
                sessionsPendingDeletion = []
                deleteSessions(pending)
            }
            Button(language.localized("Cancel", "取消"), role: .cancel) {
                sessionsPendingDeletion = []
            }
        } message: {
            Text(language.localized(
                "Its open terminals, tunnels and desktops are closed. Saved passwords stay available to other profiles that use the same account.",
                "该服务器打开的终端、隧道和桌面会被关闭。保存的密码会保留，供使用同一账号的其他配置继续使用。"
            ))
        }
    }

    private var searchBar: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(palette.mutedText)

            TextField(
                language.localized("Search servers...", "搜索服务器..."),
                text: $searchText
            )
            .textFieldStyle(.plain)
            .font(.system(size: 12))
            .foregroundStyle(palette.primaryText)
            .accessibilityIdentifier("sidebar-search-field")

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

    private var selectedSession: RemoteSession? {
        guard let selectedSessionID else { return nil }
        return sessions.first { $0.persistentModelID == selectedSessionID }
    }

    private var hasSearch: Bool {
        !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var filteredSessions: [RemoteSession] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return sessions }
        return sessions.filter { session in
            [
                session.name,
                session.host,
                session.username,
                session.address,
                session.folder,
                session.connectionType.displayName,
                session.rdpProfile.domain,
            ]
            .contains { $0.lowercased().contains(query) }
        }
    }

    private var groupedSessions: [(folder: String, sessions: [RemoteSession])] {
        Dictionary(grouping: filteredSessions, by: \.folderDisplayName)
            .map { (folder: $0.key, sessions: $0.value.sorted { Self.isOrderedBefore($0, $1) }) }
            .sorted { lhs, rhs in
                if lhs.folder == Self.ungroupedFolder { return false }
                if rhs.folder == Self.ungroupedFolder { return true }
                return lhs.folder.localizedCaseInsensitiveCompare(rhs.folder) == .orderedAscending
            }
    }

    private static let ungroupedFolder = "Ungrouped"

    private static func isOrderedBefore(_ lhs: RemoteSession, _ rhs: RemoteSession) -> Bool {
        let order = displayName(lhs).localizedStandardCompare(displayName(rhs))
        if order != .orderedSame {
            return order == .orderedAscending
        }
        return lhs.createdAt < rhs.createdAt
    }

    private static func displayName(_ session: RemoteSession) -> String {
        session.name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func sectionTitle(for folder: String) -> String {
        folder == Self.ungroupedFolder
            ? language.localized("Ungrouped", "未分组")
            : folder
    }

    @ViewBuilder
    private func rowContextMenu(for session: RemoteSession) -> some View {
        if session.isConnectable {
            Button(language.localized("Open", "打开")) {
                openSession(session)
            }
        }
        Button(language.localized("Server Properties", "服务器属性")) {
            openProperties(session)
        }
        Divider()
        Button(language.localized("Delete Server…", "删除服务器…"), role: .destructive) {
            sessionsPendingDeletion = [session]
        }
        .accessibilityIdentifier("server-row-delete-button")
    }

    @ViewBuilder
    private var emptyState: some View {
        if hasSearch {
            ContentUnavailableView.search(text: searchText)
        } else {
            VStack(spacing: 8) {
                Image(systemName: "server.rack")
                    .font(.system(size: 24))
                    .foregroundStyle(palette.mutedText)
                Text(language.localized("No Servers", "还没有服务器"))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(palette.primaryText)
                Text(language.localized(
                    "Add an SSH server, a Local Shell or a remote desktop.",
                    "添加 SSH 服务器、本地 Shell 或远程桌面。"
                ))
                .font(.system(size: 11.5))
                .foregroundStyle(palette.secondaryText)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 16)
            }
        }
    }

    private var bottomBar: some View {
        HStack(spacing: 8) {
            Button(action: addSession) {
                HStack(spacing: 5) {
                    Image(systemName: "plus")
                        .font(.system(size: 11, weight: .semibold))
                    Text(language.localized("New Server", "新建服务器"))
                        .font(.system(size: 12, weight: .medium))
                }
            }
            .buttonStyle(ObsidianButtonStyle(tone: .neutral, compact: true))
            .help(language.localized("New Server", "新建服务器"))
            .accessibilityLabel(language.localized("New Server", "新建服务器"))
            .accessibilityIdentifier("add-server-button")

            Spacer(minLength: 4)

            #if ENABLE_RDP_2
            Button {
                openWindow(id: CompanionDevicesModel.windowID)
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "link.circle")
                        .font(.system(size: 11.5, weight: .medium))
                    Text(language.localized("Companions", "Companion"))
                        .font(.system(size: 11.5, weight: .medium))
                }
            }
            .buttonStyle(ObsidianButtonStyle(tone: .neutral, compact: true))
            .help(language.localized("Manage paired Windows & Mac Companions (LAN Direct & Relay)", "管理已配对的 Windows 与 Mac Companion（局域网直连与中转）"))
            .accessibilityIdentifier("sidebar-companions-button")
            #endif

            Button(action: addGroup) {
                Image(systemName: "folder.badge.plus")
                    .font(.system(size: 12, weight: .medium))
                    .frame(width: 18, height: 16)
            }
            .buttonStyle(ObsidianButtonStyle(tone: .neutral, compact: true))
            .help(language.localized("New Group", "新建分组"))
            .accessibilityLabel(language.localized("New Group", "新建分组"))
            .accessibilityIdentifier("add-group-button")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    private var deletionTitle: String {
        if sessionsPendingDeletion.count == 1, let session = sessionsPendingDeletion.first {
            let trimmed = session.name.trimmingCharacters(in: .whitespacesAndNewlines)
            let name = trimmed.isEmpty ? language.localized("Unnamed Server", "未命名服务器") : trimmed
            return language.localized("Delete “\(name)”?", "删除“\(name)”？")
        }
        return language.localized(
            "Delete \(sessionsPendingDeletion.count) servers?",
            "删除 \(sessionsPendingDeletion.count) 台服务器？"
        )
    }
}

/// One server row in the redesigned Human Mode sidebar.
struct ServerSidebarRow: View {
    @Environment(\.appLanguage) private var language
    @Environment(\.colorScheme) private var colorScheme
    let session: RemoteSession
    let isSelected: Bool
    let isHumanRunning: Bool
    let isAIRunning: Bool
    let onSelect: () -> Void
    let onOpen: () -> Void
    @State private var isHovering = false

    private var palette: WorkspacePalette { WorkspacePalette(colorScheme: colorScheme) }

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 12.5, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(isSelected ? palette.primaryText : palette.primaryText.opacity(0.88))
                    .lineLimit(1)

                Text(subtitle)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(isSelected ? palette.secondaryText : palette.mutedText)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer(minLength: 6)

            HStack(spacing: 6) {
                if isHumanRunning {
                    Circle()
                        .fill(palette.emeraldDot)
                        .frame(width: 6.5, height: 6.5)
                        .help(language.localized("Human session connected", "人工会话已连接"))
                }

                if isAIRunning {
                    Image(systemName: "sparkles")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(palette.aiBarAccent)
                        .help(language.localized(
                            "Isolated AI shell running in AI Mode",
                            "AI 模式中有独立 AI 终端正在运行"
                        ))
                } else if !session.isConnectable {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(palette.amber)
                } else if !isHumanRunning {
                    Image(systemName: ServerSymbol.name(for: session.connectionType))
                        .font(.system(size: 11.5))
                        .foregroundStyle(palette.mutedText)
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
                    .fill(palette.humanBarAccent)
                    .frame(width: 2.5)
                    .padding(.vertical, 4)
            }
        }
        .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        .onHover { isHovering = $0 }
        .onTapGesture(count: 2) {
            onOpen()
        }
        .onTapGesture(count: 1) {
            onSelect()
        }
        .help(session.isConnectable
            ? session.localizedAddress(language: language)
            : language.localized("Needs setup", "待配置"))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("server-row")
    }

    private var rowBackground: Color {
        if isSelected {
            return palette.humanSelectedRow
        }
        if isHovering {
            return palette.buttonSurface.opacity(0.65)
        }
        return .clear
    }

    private var title: String {
        let trimmed = session.name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? language.localized("Unnamed Server", "未命名服务器") : trimmed
    }

    private var subtitle: String {
        guard session.isConnectable else {
            return language.localized("Needs setup", "待配置")
        }
        switch session.connectionType {
        case .ssh:
            return session.address
        case .localShell:
            return language.localized("Local shell", "本地 Shell")
        case .rdp:
            #if ENABLE_RDP_2
            if session.port != 3_389 || CompanionDesktopRuntime.shared.routes[session.targetID] == .companion {
                return "Companion · \(session.host)"
            }
            #endif
            return "RDP · \(session.host)"
        case .macDesktop:
            return "Mac · \(session.host)"
        }
    }
}

/// SF Symbols for each connection type, shared by the sidebar and toolbar.
enum ServerSymbol {
    static func name(for connectionType: RemoteConnectionType) -> String {
        switch connectionType {
        case .ssh:
            return "server.rack"
        case .localShell:
            return "apple.terminal"
        case .macDesktop:
            return "desktopcomputer"
        case .rdp:
            return "pc"
        }
    }
}
