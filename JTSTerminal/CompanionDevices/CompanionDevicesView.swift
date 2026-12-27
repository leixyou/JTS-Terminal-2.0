#if ENABLE_RDP_2
import AppKit
import Combine
import Foundation
import SwiftData
import SwiftUI
import JTSCompanionDevices
import JTSCompanionIPC

/// Window root that bridges live SwiftData Mac Companion profiles into the
/// testable, container-independent `CompanionDevicesView`.
struct CompanionDevicesWindow: View {
    @Environment(\.modelContext) private var modelContext
    @Query private var sessions: [RemoteSession]

    var body: some View {
        CompanionDevicesView(model: .shared, sessions: sessions, modelContext: modelContext)
    }
}

/// Unified Companion Devices Center matching the Nano Banana Obsidian Slate concept:
/// manages both Windows Companions (LAN Direct & Relay) and Mac Companions in one sidebar
/// while strictly keeping Mac Desktop isolated from Windows/MCP command execution.
struct CompanionDevicesView: View {
    private enum SelectionItem: Hashable {
        case windows(UUID)
        case mac(PersistentIdentifier)
    }

    @State var model: CompanionDevicesModel = .shared
    var sessions: [RemoteSession] = []
    var modelContext: ModelContext? = nil
    @State private var revocations: CompanionRevocationModel = .shared
    @State private var enrollment: CompanionEnrollmentModel = .shared
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage(AppLanguage.storageKey) private var languageRawValue = AppLanguage.defaultLanguage.rawValue

    @State private var selection: SelectionItem?
    @State private var showingUnifiedPair = false
    @State private var pairInitialMode: CompanionUnifiedPairSheet.PairMode = .lanInvitation
    @State private var initializing = false
    @State private var revoking = false
    @State private var grantID = ""
    @State private var editingDirect = false
    @State private var directHostDraft = ""
    @State private var directPortDraft = String(CompanionIPCOpen.defaultDirectPort)
    @State private var directSaveMessage: String?
    @State private var boundTargetIDsByDevice: [UUID: Set<UUID>] = [:]

    init(model: CompanionDevicesModel = .shared, sessions: [RemoteSession] = [], modelContext: ModelContext? = nil) {
        _model = State(initialValue: model)
        self.sessions = sessions
        self.modelContext = modelContext
        if let initialWindowsID = model.selectedID ?? model.snapshot?.devices.first?.id {
            _selection = State(initialValue: .windows(initialWindowsID))
        } else if let initialMac = sessions.first(where: { $0.connectionType == .macDesktop }) {
            _selection = State(initialValue: .mac(initialMac.persistentModelID))
        } else {
            _selection = State(initialValue: nil)
        }
    }

    private var palette: WorkspacePalette { WorkspacePalette(colorScheme: colorScheme) }
    private var language: AppLanguage { .resolved(from: languageRawValue) }
    private func t(_ en: String, _ zh: String) -> String { language.localized(en, zh) }

    private var macSessions: [RemoteSession] {
        sessions.filter { $0.connectionType == .macDesktop }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private var selectedWindowsDevice: CompanionSavedDevice? {
        if case .windows(let id) = selection {
            return model.snapshot?.devices.first { $0.id == id }
        }
        return nil
    }

    private var selectedMacSession: RemoteSession? {
        if case .mac(let id) = selection {
            return macSessions.first { $0.persistentModelID == id }
        }
        return nil
    }

    var body: some View {
        VStack(spacing: 0) {
            ObsidianWindowHeader(
                title: t("Companion Devices", "Companion 设备"),
                systemImage: "link.circle.fill",
                subtitle: t("Unified Windows & Mac Companion manager (LAN Direct & Relay)", "统一管理 Windows 与 Mac Companion（局域网直连与公网中继）")
            ) {
                HStack(spacing: 8) {
                    if model.busy {
                        ProgressView().controlSize(.small).accessibilityLabel(t("Working", "处理中"))
                    }
                    Button {
                        Task { await model.refresh() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .frame(width: 16, height: 16)
                    }
                    .buttonStyle(ObsidianButtonStyle(tone: .neutral, compact: true))
                    .disabled(model.busy)
                    .help(t("Reload", "重新读取"))

                    Button {
                        pairInitialMode = .relayCode
                        showingUnifiedPair = true
                    } label: {
                        Label(t("Access Code…", "接入码…"), systemImage: "key")
                    }
                    .buttonStyle(ObsidianButtonStyle(tone: .neutral, compact: true))
                    .disabled(model.busy)
                    .accessibilityIdentifier("companion-access-code")

                    Button {
                        pairInitialMode = .publicBundle
                        showingUnifiedPair = true
                    } label: {
                        Label(t("Import…", "导入…"), systemImage: "square.and.arrow.down")
                    }
                    .buttonStyle(ObsidianButtonStyle(tone: .neutral, compact: true))
                    .disabled(!model.loaded || model.snapshot == nil || model.busy)
                    .accessibilityIdentifier("companion-add-device")

                    Button {
                        pairInitialMode = .lanInvitation
                        showingUnifiedPair = true
                    } label: {
                        Label(t("Pair Device", "配对设备"), systemImage: "plus")
                    }
                    .buttonStyle(ObsidianButtonStyle(tone: .humanAccent, compact: true))
                    .disabled(model.busy)
                    .accessibilityIdentifier("companion-pair-device")
                }
            }

            if let code = model.errorCode {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(palette.rose)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(t("The operation could not be verified. Reload local state or check Windows approval and connectivity.",
                               "操作未能确认。请重新读取本机状态，或检查 Windows 授权与网络连通性。"))
                            .font(.system(size: 12))
                            .foregroundStyle(palette.rose)
                        Text(code).font(.system(size: 11, design: .monospaced)).foregroundStyle(palette.rose.opacity(0.85)).textSelection(.enabled)
                    }
                    Spacer()
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(palette.rosePillFill.opacity(0.45))
                Rectangle().fill(palette.hairline).frame(height: 1)
            }

            if let snapshot = model.snapshot {
                HStack(spacing: 0) {
                    leftRail(snapshot)
                        .frame(width: 268)
                    Rectangle().fill(palette.hairline).frame(width: 1)
                    rightInspector
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                uninitializedBody
            }

            ObsidianFooterBar {
                Text(t("Closing this window keeps \(model.connectedCount) control connection(s). Disconnect explicitly to close them. Saved target permissions apply to independent MCP operations.",
                       "关闭本窗口将保留 \(model.connectedCount) 个控制连接；请使用断开按钮结束连接。独立 MCP 操作继承已保存目标的权限。"))
            }
        }
        .frame(minWidth: 820, minHeight: 560)
        .background(palette.windowBackground)
        .navigationTitle(t("Companion Devices", "Companion 设备"))
        .environment(\.appLanguage, language)
        .task {
            await model.refresh()
            revocations.start()
            try? await enrollment.refresh()
            syncInitialSelection()
            await syncSavedGrantAndRoutes()
        }
        .onChange(of: model.selectedID) { _, newID in
            if let newID { selection = .windows(newID) }
            grantID = ""
            editingDirect = false
            directSaveMessage = nil
            Task { await syncSavedGrantAndRoutes() }
        }
        .onChange(of: selection) { _, newSelection in
            if case .windows(let id) = newSelection {
                model.select(id)
            }
            grantID = ""
            editingDirect = false
            directSaveMessage = nil
            Task { await syncSavedGrantAndRoutes() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .jtsCompanionDeviceTrustChanged)) { _ in
            Task { await syncSavedGrantAndRoutes() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .jtsCompanionTargetRouteChanged)) { _ in
            Task { await syncSavedGrantAndRoutes() }
        }
        .sheet(isPresented: $showingUnifiedPair) {
            CompanionUnifiedPairSheet(model: model, language: language, initialMode: pairInitialMode)
        }
        .alert(t("Create a new local identity?", "创建新的本机身份？"), isPresented: $initializing) {
            Button(t("Cancel", "取消"), role: .cancel) {}
            Button(t("Create identity", "创建身份")) { Task { await model.initialize() } }
        } message: {
            Text(t("Its private key stays in the encrypted local vault. This is not recovery of an old identity and does not authorize any Windows device.",
                   "私钥仅保存在本机加密凭据库中。此操作不会恢复旧身份，也不会授权任何 Windows 设备。"))
        }
        .alert(t("Revoke local trust?", "撤销本机信任？"), isPresented: $revoking) {
            Button(t("Cancel", "取消"), role: .cancel) {}
            Button(t("Revoke local trust", "撤销本机信任"), role: .destructive) { Task { await model.revokeSelected() } }
        } message: {
            Text(t("The local control connection will close and this record cannot reconnect. Windows permissions are NOT revoked here; revoke those permissions on Windows separately.",
                   "本机控制连接将关闭，此记录不能再次连接。这不会撤销 Windows 端权限；请另行在 Windows 上撤销权限。"))
        }
    }

    // MARK: - Uninitialized State

    private var uninitializedBody: some View {
        VStack(spacing: 16) {
            Image(systemName: "desktopcomputer.and.arrow.down")
                .font(.system(size: 38))
                .foregroundStyle(palette.humanAccent)
            Text(t("Independent Companion Connections", "独立的 Companion 连接"))
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(palette.primaryText)
            Text(t("Create this Mac's cryptographic device identity in the encrypted vault, then pair Windows or Mac Companions over LAN Direct or Relay.",
                   "先在本机加密凭据库中创建这台 Mac 的设备身份，然后通过局域网直连或公网中继配对 Windows 与 Mac Companion。"))
                .font(.system(size: 12.5))
                .foregroundStyle(palette.secondaryText)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 460)
            if model.loaded && model.errorCode == nil {
                Button(t("Create Local Identity…", "创建本机身份…")) { initializing = true }
                    .buttonStyle(ObsidianButtonStyle(tone: .humanAccent))
                    .disabled(model.busy)
                    .accessibilityIdentifier("companion-create-identity")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(32)
    }

    // MARK: - Left Rail (THIS MAC + Unified PAIRED COMPANIONS)

    private func leftRail(_ snapshot: CompanionDeviceSnapshot) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 8) {
                    ObsidianSectionHeader(title: t("This Mac", "本机身份"))
                        .padding(.horizontal, 4)

                    ObsidianCard(padding: 12, cornerRadius: 9) {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 9) {
                                Image(systemName: "laptopcomputer")
                                    .font(.system(size: 16, weight: .medium))
                                    .foregroundStyle(palette.humanAccent)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(Host.current().localizedName ?? "This Mac")
                                        .font(.system(size: 12.5, weight: .semibold))
                                        .foregroundStyle(palette.primaryText)
                                        .lineLimit(1)
                                    Text("spki:\(snapshot.deviceID.prefix(6))…\(snapshot.deviceID.suffix(6))")
                                        .font(.system(size: 10.5, design: .monospaced))
                                        .foregroundStyle(palette.mutedText)
                                }
                                Spacer(minLength: 4)
                            }
                            HStack(spacing: 6) {
                                Button(t("Copy ID", "复制指纹")) {
                                    copyToPasteboard(snapshot.deviceID)
                                }
                                .buttonStyle(ObsidianButtonStyle(tone: .neutral, compact: true))
                                Button(t("Copy SPKI", "复制公钥")) {
                                    copyToPasteboard(snapshot.publicSPKI.base64EncodedString())
                                }
                                .buttonStyle(ObsidianButtonStyle(tone: .neutral, compact: true))
                                .help(t("Only the public key is copied; the private key never leaves the vault.", "仅复制公钥，不导出私钥。"))
                            }
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 8) {
                    ObsidianSectionHeader(title: t("Paired Companions (\(snapshot.devices.count + macSessions.count))",
                                                   "已配对的 Companion (\(snapshot.devices.count + macSessions.count))"))
                        .padding(.horizontal, 4)

                    if snapshot.devices.isEmpty && macSessions.isEmpty {
                        ObsidianCard(padding: 14, cornerRadius: 9) {
                            Text(t("No Companion devices yet. Click “Pair Device” above to connect over LAN Direct or Relay.",
                                   "暂无已配对的 Companion 设备。点击右上角「配对设备」即可通过局域网直连或中转站接入。"))
                                .font(.system(size: 11.5))
                                .foregroundStyle(palette.secondaryText)
                        }
                    }

                    ForEach(snapshot.devices, id: \.id) { device in
                        windowsSidebarCard(device)
                    }

                    ForEach(macSessions) { mac in
                        macSidebarCard(mac)
                    }
                }
            }
            .padding(14)
        }
        .background(palette.sidebarBackground)
    }

    private func windowsSidebarCard(_ device: CompanionSavedDevice) -> some View {
        let isSelected = selection == .windows(device.id)
        let route = model.routes[device.id]
        let isConnected = route?.hasRoute == true
        return ObsidianSelectableRowCard(isSelected: isSelected) {
            selection = .windows(device.id)
        } content: {
            HStack(spacing: 10) {
                Image(systemName: device.revokedAt == nil ? "pc" : "lock.slash")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(device.revokedAt == nil ? palette.humanAccent : palette.mutedText)
                    .frame(width: 22)

                VStack(alignment: .leading, spacing: 4) {
                    Text(device.name)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(palette.primaryText)
                        .lineLimit(1)

                    if device.revokedAt != nil {
                        ObsidianStatusPill(text: t("Revoked", "已撤销"), tone: .rose)
                    } else if device.hasDirect && (!device.hasRelay || device.transportPreference != .relay) {
                        HStack(spacing: 5) {
                            Circle()
                                .fill(isConnected ? palette.emeraldDot : palette.mutedText)
                                .frame(width: 6, height: 6)
                            Text(isConnected
                                 ? t("LAN Direct · Connected", "局域网直连 · 已连接")
                                 : t("LAN Direct · Saved", "局域网直连 · 已保存"))
                                .font(.system(size: 10.5))
                                .foregroundStyle(isConnected ? palette.emerald : palette.secondaryText)
                                .lineLimit(1)
                        }
                    } else {
                        ObsidianStatusPill(
                            text: isConnected ? t("Relay · Connected", "中转 · 已连接") : t("Relay", "公网中继"),
                            tone: .ai,
                            dot: isConnected
                        )
                    }
                }
                Spacer(minLength: 0)
            }
        }
    }

    private func macSidebarCard(_ session: RemoteSession) -> some View {
        let isSelected = selection == .mac(session.persistentModelID)
        let workspace = ApplicationWorkspaceRuntime.shared.macDesktops.workspace(for: session.persistentModelID)
        let hasPairing = (try? MacDesktopPairingStore.read(host: session.host, port: session.port)) != nil
        return ObsidianSelectableRowCard(isSelected: isSelected) {
            selection = .mac(session.persistentModelID)
        } content: {
            HStack(spacing: 10) {
                Image(systemName: "desktopcomputer")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(palette.secondaryText)
                    .frame(width: 22)

                VStack(alignment: .leading, spacing: 4) {
                    Text(session.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? session.host : session.name)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(palette.primaryText)
                        .lineLimit(1)

                    HStack(spacing: 5) {
                        Circle()
                            .fill(workspace.isConnected ? palette.emeraldDot : palette.mutedText)
                            .frame(width: 6, height: 6)
                        Text(workspace.isConnected
                             ? t("Mac LAN · Connected", "Mac 直连 · 已连接")
                             : (hasPairing ? t("Mac LAN · Saved", "Mac 直连 · 已保存") : t("Mac Desktop", "Mac 桌面")))
                            .font(.system(size: 10.5))
                            .foregroundStyle(workspace.isConnected ? palette.emerald : palette.secondaryText)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
            }
        }
    }

    // MARK: - Right Inspector

    @ViewBuilder
    private var rightInspector: some View {
        if let device = selectedWindowsDevice {
            windowsDetailInspector(device)
        } else if let mac = selectedMacSession {
            macDetailInspector(mac)
        } else {
            VStack(spacing: 12) {
                Image(systemName: "desktopcomputer")
                    .font(.system(size: 36))
                    .foregroundStyle(palette.mutedText)
                Text(t("Select or pair a Companion device", "选择或配对一台 Companion 设备"))
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(palette.secondaryText)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(palette.windowBackground)
        }
    }

    private func windowsDetailInspector(_ device: CompanionSavedDevice) -> some View {
        let route = model.routes[device.id]
        let isConnected = route?.hasRoute == true
        let activeBadgeTone: ObsidianBadgeTone = device.revokedAt != nil ? .rose : (device.primaryRoute == .direct ? .emerald : .ai)
        let activeBadgeText: String = {
            if device.revokedAt != nil { return t("Trust Revoked", "信任已撤销") }
            if isConnected {
                return route?.activeResolvedRoute == .direct
                    ? t("LAN Direct", "局域网直连")
                    : t("Relay", "公网中继")
            }
            switch device.transportPreference {
            case .direct: return t("LAN Direct", "局域网直连")
            case .relay: return t("Relay", "公网中继")
            case .autoDirectFirst: return t("Auto · LAN First", "自动 · 局域网优先")
            }
        }()

        return ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                // Header strip matching Nano Banana Concept 2
                HStack(alignment: .center, spacing: 12) {
                    Text(device.name)
                        .font(.system(size: 22, weight: .bold))
                        .foregroundStyle(palette.primaryText)
                        .lineLimit(1)

                    ObsidianStatusPill(text: activeBadgeText, tone: activeBadgeTone, dot: isConnected)

                    Spacer(minLength: 8)

                    if device.revokedAt == nil {
                        if linkedWindowsSession(for: device) != nil || modelContext != nil {
                            Button {
                                openWindowsWorkspace(for: device)
                            } label: {
                                Label(t("Open Windows Workspace", "打开无 RDP 桌面与命令"),
                                      systemImage: "macwindow.and.cursorarrow")
                            }
                            .buttonStyle(ObsidianButtonStyle(tone: .humanAccent))
                            .accessibilityIdentifier("companion-open-windows-workspace")
                        }

                        if isConnected {
                            if route?.verifiedGrant == nil && !grantID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                Button(t("Verify Grant", "核验授权")) {
                                    Task { await model.connectAndVerifySavedGrant(deviceID: device.id) }
                                }
                                .buttonStyle(ObsidianButtonStyle(tone: .humanAccent))
                                .disabled(model.busy)
                            }
                            Button(t("Disconnect", "断开")) { model.disconnect() }
                                .buttonStyle(ObsidianButtonStyle(tone: .neutral))
                        } else {
                            Button(t("Connect Control", "连接控制")) {
                                Task { await model.connectAndVerifySavedGrant(deviceID: device.id) }
                            }
                            .buttonStyle(ObsidianButtonStyle(tone: .humanAccent))
                            .disabled(!model.canConnect || model.hasRoute)
                        }

                        Button(t("Revoke", "撤销")) { revoking = true }
                            .buttonStyle(ObsidianButtonStyle(tone: .danger))
                            .disabled(model.busy)
                    }
                }

                // Transport Mode card (LAN Direct | Relay | Auto + recessed Endpoint & Fingerprint wells)
                ObsidianCard(padding: 16) {
                    VStack(alignment: .leading, spacing: 14) {
                        HStack {
                            Text(t("Transport Mode", "传输路线"))
                                .font(.system(size: 13.5, weight: .semibold))
                                .foregroundStyle(palette.primaryText)
                            Spacer()
                            if device.revokedAt == nil {
                                transportModePicker(for: device)
                            }
                        }

                        Rectangle().fill(palette.hairline).frame(height: 1)

                        HStack(alignment: .top, spacing: 12) {
                            // Direct Endpoint Well
                            ObsidianInsetWell(paddingHorizontal: 12, paddingVertical: 10) {
                                HStack(spacing: 8) {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(t("Direct Endpoint", "局域网直连地址"))
                                            .font(.system(size: 11, weight: .medium))
                                            .foregroundStyle(palette.mutedText)
                                        Text(device.directHost.map { "\($0):\(device.directPort ?? CompanionIPCOpen.defaultDirectPort)" }
                                             ?? t("Not configured", "未配置"))
                                            .font(.system(size: 12, design: .monospaced))
                                            .foregroundStyle(device.hasDirect ? palette.primaryText : palette.mutedText)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                            .textSelection(.enabled)
                                    }
                                    Spacer(minLength: 4)
                                    if device.revokedAt == nil {
                                        Button {
                                            directHostDraft = device.directHost ?? ""
                                            directPortDraft = String(device.directPort ?? CompanionIPCOpen.defaultDirectPort)
                                            directSaveMessage = nil
                                            editingDirect.toggle()
                                        } label: {
                                            Image(systemName: "pencil")
                                                .font(.system(size: 12))
                                                .foregroundStyle(palette.secondaryText)
                                        }
                                        .buttonStyle(.plain)
                                        .help(t("Edit Direct LAN Address", "编辑局域网直连地址"))
                                    }
                                }
                            }

                            // Pinned SPKI Fingerprint Well
                            ObsidianCopyableValueWell(
                                label: t("Pinned SPKI Fingerprint", "固定 SPKI 身份指纹"),
                                value: "sha256/\(device.peerDeviceID.prefix(10))…\(device.peerDeviceID.suffix(8))",
                                trailingSymbol: "checkmark.shield",
                                trailingTint: palette.emerald,
                                copyHelp: t("Copy Full Fingerprint", "复制完整指纹")
                            )
                        }

                        if editingDirect && device.revokedAt == nil {
                            HStack(spacing: 8) {
                                ObsidianInputWell(placeholder: "192.168.10.20", text: $directHostDraft, monospaced: true)
                                ObsidianInputWell(placeholder: "49872", text: $directPortDraft, monospaced: true)
                                    .frame(width: 88)
                                Button(t("Verify & Save", "验证并保存")) {
                                    let host = directHostDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                                    let port = UInt16(directPortDraft.trimmingCharacters(in: .whitespacesAndNewlines)) ?? CompanionIPCOpen.defaultDirectPort
                                    Task {
                                        let ok = await model.verifyAndSaveDirectEndpoint(deviceID: device.id, host: host, port: port)
                                        directSaveMessage = ok
                                            ? t("Direct LAN verified and saved.", "局域网直连已验证并保存。")
                                            : t("Verification failed. Check host/port and Windows LAN Direct listener.", "验证失败，请检查地址端口和 Windows 直连监听。")
                                        if ok { editingDirect = false }
                                    }
                                }
                                .buttonStyle(ObsidianButtonStyle(tone: .humanAccent, compact: true))
                                .disabled(model.busy || directHostDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                                Button(t("Save Only", "仅保存")) {
                                    let host = directHostDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                                    let port = UInt16(directPortDraft.trimmingCharacters(in: .whitespacesAndNewlines)) ?? CompanionIPCOpen.defaultDirectPort
                                    Task {
                                        let ok = await model.saveDirectEndpointUnverified(deviceID: device.id, host: host, port: port)
                                        if ok { editingDirect = false }
                                    }
                                }
                                .buttonStyle(ObsidianButtonStyle(tone: .neutral, compact: true))
                                .disabled(model.busy || directHostDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            }
                            if let directSaveMessage {
                                Text(directSaveMessage).font(.system(size: 11.5)).foregroundStyle(palette.secondaryText)
                            }
                        }

                        // Relay station configuration row
                        if device.revokedAt == nil {
                            CompanionDeviceRelaySettings(device: device, model: model, language: language)
                                .id(device.id)
                        } else if device.hasRelay {
                            Text("\(t("Relay station", "中转站")): \(device.relayURL)")
                                .font(.system(size: 11.5, design: .monospaced))
                                .foregroundStyle(palette.mutedText)
                        }

                        HStack(spacing: 12) {
                            Text(device.allowWindows10TLS12 ? "TLS 1.2 (Win10/2019)" : "TLS 1.3")
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(palette.mutedText)
                            if let opened = model.openedAt {
                                Text("· \(t("Connected", "上次连接")): \(opened.formatted(date: .omitted, time: .shortened))")
                                    .font(.system(size: 11))
                                    .foregroundStyle(palette.mutedText)
                            }
                            Spacer()
                            Button(t("Copy Full SHA-256", "复制完整指纹")) { copyToPasteboard(device.peerDeviceID) }
                                .buttonStyle(.plain)
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(palette.humanAccent)
                        }
                    }
                }

                // Revocation status / remote revoke
                if let revocation = revocations.records.last(where: { $0.deviceID == device.id }) {
                    ObsidianCard(padding: 14) {
                        Label(revocation.receipt == nil
                              ? t("Waiting for Windows to revoke permissions and stop tasks. Reconnect retries automatically.", "等待 Windows 撤销权限并停止任务，恢复联网后会自动继续。")
                              : t("Windows confirmed that this binding was revoked and its tasks stopped.", "Windows 已确认本次绑定权限撤销，相关任务已停止。"),
                              systemImage: revocation.receipt == nil ? "clock" : "checkmark.shield")
                        .font(.system(size: 12))
                        .foregroundStyle(revocation.receipt == nil ? palette.amber : palette.emerald)
                    }
                }

                if device.revokedAt == nil {
                    // Grant Check card
                    ObsidianCard(padding: 16) {
                        VStack(alignment: .leading, spacing: 10) {
                            ObsidianSectionHeader(title: t("Control Grant Verification", "控制授权核验"))
                            HStack(spacing: 8) {
                                ObsidianInputWell(
                                    placeholder: t("Control grant ID issued by Windows", "Windows 签发的控制授权 ID"),
                                    text: $grantID,
                                    monospaced: true,
                                    isDisabled: model.busy
                                )
                                Button(t("Verify Grant", "验证授权")) {
                                    Task {
                                        await model.checkGrant(grantID, deviceID: device.id)
                                        if let verified = model.routes[device.id]?.verifiedGrant {
                                            try? await CompanionTargetRouteStore.shared.saveVerifiedControlGrant(
                                                deviceID: device.id,
                                                grantID: verified
                                            )
                                        }
                                    }
                                }
                                .buttonStyle(ObsidianButtonStyle(tone: .neutral))
                                .disabled(!model.hasRoute || model.busy || UUID(uuidString: grantID) == nil)
                            }
                            if let verified = model.verifiedAt, let verifiedGrant = model.verifiedGrant {
                                HStack(spacing: 8) {
                                    ObsidianStatusPill(text: t("Verified", "已核验"), tone: .emerald, systemImage: "checkmark")
                                    Text(verifiedGrant.uuidString.lowercased())
                                        .font(.system(size: 11, design: .monospaced))
                                        .foregroundStyle(palette.secondaryText)
                                        .textSelection(.enabled)
                                    Spacer()
                                    Text(verified.formatted(date: .omitted, time: .shortened))
                                        .font(.system(size: 11))
                                        .foregroundStyle(palette.mutedText)
                                }
                                Text(model.capabilities.joined(separator: " · "))
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(palette.secondaryText)
                            }
                        }
                    }

                    // Signed GitHub Releases Self-Update card
                    if let route = model.selectedRoute,
                       route.hasRoute || route.updateStatus != nil || route.updateApplying {
                        companionUpdateCard(device: device, route: route)
                    }

                    // PowerShell Tasks card
                    if let route = model.selectedRoute {
                        CompanionJobsView(model: model, route: route, language: language)
                            .id(route.deviceID)
                    }
                }
            }
            .padding(22)
        }
        .background(palette.windowBackground)
    }

    private func macDetailInspector(_ session: RemoteSession) -> some View {
        let workspace = ApplicationWorkspaceRuntime.shared.macDesktops.workspace(for: session.persistentModelID)
        let pairing = try? MacDesktopPairingStore.read(host: session.host, port: session.port)
        return ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(alignment: .center, spacing: 12) {
                    Text(session.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? session.host : session.name)
                        .font(.system(size: 22, weight: .bold))
                        .foregroundStyle(palette.primaryText)

                    ObsidianStatusPill(
                        text: workspace.isConnected ? t("LAN Direct · Connected", "局域网直连 · 已连接") : t("Mac Desktop", "Mac 桌面"),
                        tone: workspace.isConnected ? .emerald : .human,
                        dot: workspace.isConnected
                    )

                    Spacer(minLength: 8)

                    Button(t("Show Main Window", "前往主窗口打开")) {
                        MainWindowLifecycle.bringExistingMainWindowToFront()
                    }
                    .buttonStyle(ObsidianButtonStyle(tone: .humanAccent))

                    if pairing != nil {
                        Button(t("Forget LAN Pairing", "忘记局域网配对")) {
                            workspace.forgetPairing(session: session)
                        }
                        .buttonStyle(ObsidianButtonStyle(tone: .danger))
                    }
                }

                ObsidianCard(padding: 16) {
                    VStack(alignment: .leading, spacing: 12) {
                        ObsidianSectionHeader(title: t("Mac Companion Connection", "Mac Companion 连接"))
                        HStack(spacing: 12) {
                            ObsidianCopyableValueWell(
                                label: t("LAN Direct Endpoint", "局域网直连地址"),
                                value: "\(session.host):\(session.port)",
                                trailingSymbol: pairing != nil ? "checkmark.shield" : "link",
                                trailingTint: pairing != nil ? palette.emerald : palette.mutedText,
                                copyHelp: t("Copy Address", "复制地址")
                            )
                            ObsidianInsetWell(paddingHorizontal: 12, paddingVertical: 10) {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(t("Security Boundary", "安全权限边界"))
                                        .font(.system(size: 11, weight: .medium))
                                        .foregroundStyle(palette.mutedText)
                                    Text(t("Desktop sharing only · No SSH/MCP execution", "仅桌面共享 · 与 SSH/MCP 自动化隔离"))
                                        .font(.system(size: 12))
                                        .foregroundStyle(palette.secondaryText)
                                }
                            }
                        }
                        Text(t("Open this Mac profile in the main sidebar to view or control its embedded LAN desktop or pair macOS System Screen Sharing over a relay.",
                               "在主窗口左侧栏选中此 Mac 配置即可查看/操作嵌入式局域网桌面，或切换为通过中转站连接系统屏幕共享。"))
                            .font(.system(size: 12))
                            .foregroundStyle(palette.secondaryText)
                    }
                }
            }
            .padding(22)
        }
        .background(palette.windowBackground)
    }

    private func transportModePicker(for device: CompanionSavedDevice) -> some View {
        enum ModeOption: String, Identifiable, Hashable {
            case direct, relay, auto
            var id: String { rawValue }
        }
        var options: [ModeOption] = []
        if device.hasDirect { options.append(.direct) }
        if device.hasRelay { options.append(.relay) }
        if device.hasDirect && device.hasRelay { options.append(.auto) }
        let current: ModeOption = {
            switch device.transportPreference {
            case .direct: return .direct
            case .relay: return .relay
            case .autoDirectFirst: return .auto
            }
        }()
        return WorkspaceSegmentedControl(
            options: options.isEmpty ? [.relay] : options,
            selection: Binding(
                get: { current },
                set: { next in
                    let pref: CompanionTransportPreference = next == .direct ? .direct : (next == .relay ? .relay : .autoDirectFirst)
                    Task { _ = await model.updateTransportPreference(deviceID: device.id, preference: pref) }
                }
            ),
            title: { opt in
                switch opt {
                case .direct: return t("LAN Direct", "局域网直连")
                case .relay: return t("Relay", "中转")
                case .auto: return t("Auto", "自动")
                }
            },
            accent: palette.humanAccent
        )
    }

    static func preferredLinkedSession(for device: CompanionSavedDevice,
                                       in sessions: [RemoteSession],
                                       boundTargetIDs: Set<UUID>) -> RemoteSession? {
        let rdpSessions = sessions.filter { $0.connectionType == .rdp }
        if !boundTargetIDs.isEmpty,
           let exactBound = rdpSessions.first(where: { boundTargetIDs.contains($0.targetID) }) {
            return exactBound
        }
        let matching = rdpSessions.filter { session in
            device.directHost?.caseInsensitiveCompare(session.host) == .orderedSame ||
                session.name.caseInsensitiveCompare(device.name) == .orderedSame
        }
        return matching.max { lhs, rhs in
            let lhsHost = device.directHost?.caseInsensitiveCompare(lhs.host) == .orderedSame
            let rhsHost = device.directHost?.caseInsensitiveCompare(rhs.host) == .orderedSame
            if lhsHost != rhsHost { return !lhsHost && rhsHost }
            if lhs.mcpEnabled != rhs.mcpEnabled { return !lhs.mcpEnabled && rhs.mcpEnabled }
            if lhs.updatedAt != rhs.updatedAt { return lhs.updatedAt < rhs.updatedAt }
            return lhs.createdAt < rhs.createdAt
        }
    }

    static func preferredLinkedSession(for device: CompanionSavedDevice,
                                       in sessions: [RemoteSession],
                                       boundTargetID: UUID?) -> RemoteSession? {
        preferredLinkedSession(
            for: device,
            in: sessions,
            boundTargetIDs: boundTargetID.map { [$0] } ?? []
        )
    }

    private func linkedWindowsSession(for device: CompanionSavedDevice) -> RemoteSession? {
        Self.preferredLinkedSession(
            for: device,
            in: sessions,
            boundTargetIDs: boundTargetIDsByDevice[device.id] ?? []
        )
    }

    private func openWindowsWorkspace(for device: CompanionSavedDevice) {
        let typedGrant: UUID? = (selectedWindowsDevice?.id == device.id)
            ? UUID(uuidString: grantID.trimmingCharacters(in: .whitespacesAndNewlines))
            : nil
        Task { @MainActor in
            let fallbackGrant = await model.recoverableControlGrantID(
                deviceID: device.id,
                explicitGrantID: typedGrant
            )
            if let modelContext {
                do {
                    _ = try await CompanionWorkspaceLauncher.openCompanionWorkspace(
                        for: device,
                        fallbackGrantID: fallbackGrant,
                        in: modelContext,
                        sessions: sessions,
                        devices: model,
                        openDesktopWindow: true,
                        connectDesktopImmediately: true
                    )
                } catch {
                    pairInitialMode = (device.hasDirect || !device.hasRelay) ? .lanInvitation : .relayCode
                    showingUnifiedPair = true
                }
            } else if let linked = linkedWindowsSession(for: device) {
                if let fallbackGrant {
                    _ = try? await CompanionTargetRouteStore.shared.bindSavedDeviceToTarget(
                        targetID: linked.targetID,
                        targetBinding: linked.mcpGrantTargetBinding,
                        deviceID: device.id,
                        fallbackGrantID: fallbackGrant,
                        desktopRoute: .companion,
                        allowOwnerUpdate: true
                    )
                }
                CompanionDesktopRuntime.shared.cacheRoutePreference(.companion, for: linked.targetID)
                RDPDesktopWindowCoordinator.shared.open(linked, activate: true)
                _ = try? await CompanionDesktopRuntime.shared.open(target: linked)
            } else {
                pairInitialMode = (device.hasDirect || !device.hasRelay) ? .lanInvitation : .relayCode
                showingUnifiedPair = true
            }
        }
    }

    private func syncSavedGrantAndRoutes() async {
        var mapping: [UUID: Set<UUID>] = [:]
        for device in model.snapshot?.devices ?? [] {
            let routes = (try? await CompanionTargetRouteStore.shared.routesForDevice(deviceID: device.id)) ?? []
            if !routes.isEmpty {
                mapping[device.id] = Set(routes.map(\.targetID))
            }
        }
        boundTargetIDsByDevice = mapping

        guard let device = selectedWindowsDevice else { return }
        if grantID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           let savedGrant = await model.recoverableControlGrantID(deviceID: device.id) {
            grantID = savedGrant.uuidString.lowercased()
        }
    }

    private func syncInitialSelection() {
        if selection != nil { return }
        if let id = model.selectedID ?? model.snapshot?.devices.first?.id {
            selection = .windows(id)
        } else if let mac = macSessions.first {
            selection = .mac(mac.persistentModelID)
        }
    }

    private func companionUpdateCard(device: CompanionSavedDevice, route: CompanionDeviceRoute) -> some View {
        let canCheck = route.hasRoute && route.verifiedGrant != nil && route.capabilities.contains("update.check")
        let canApply = route.hasRoute && route.verifiedGrant != nil && route.capabilities.contains("update.apply")
        let status = route.updateStatus
        let isBusyUpdating = route.updateChecking || route.updateApplying || route.busy

        return ObsidianCard(padding: 16) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .center, spacing: 8) {
                    ObsidianSectionHeader(title: t("Companion Self-Update", "Companion 自动更新"))
                    Spacer()
                    if route.updateReconnecting {
                        ObsidianStatusPill(text: t("Restarting…", "服务重启中…"), tone: .amber, dot: true)
                    } else if let status {
                        if status.state == "downloading" {
                            ObsidianStatusPill(text: t("Downloading \(status.progressPercent)%", "下载中 \(status.progressPercent)%"), tone: .ai, dot: true)
                        } else if status.state == "verifying" {
                            ObsidianStatusPill(text: t("Verifying Signature…", "校验 P-256 签名…"), tone: .ai, dot: true)
                        } else if status.state == "applying" {
                            ObsidianStatusPill(text: t("Applying Update…", "正在替换并重启…"), tone: .amber, dot: true)
                        } else if status.state == "rolledBack" {
                            ObsidianStatusPill(text: t("Rolled Back", "已自动回滚"), tone: .rose)
                        } else if status.updateAvailable {
                            ObsidianStatusPill(text: t("Update Available", "有新版本"), tone: .amber, dot: true)
                        } else if status.state == "succeeded" {
                            ObsidianStatusPill(text: t("Updated", "已更新"), tone: .emerald, systemImage: "checkmark")
                        } else if status.lastErrorCode == nil {
                            ObsidianStatusPill(text: t("Up to Date", "已是最新"), tone: .emerald, systemImage: "checkmark")
                        }
                    }
                }

                if let status {
                    HStack(spacing: 12) {
                        ObsidianInsetWell(paddingHorizontal: 10, paddingVertical: 8) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(t("Installed", "当前版本"))
                                    .font(.system(size: 10.5, weight: .medium))
                                    .foregroundStyle(palette.mutedText)
                                Text("\(status.currentVersion) (\(status.currentReleaseId)) · #\(status.currentSequence)")
                                    .font(.system(size: 11.5, design: .monospaced))
                                    .foregroundStyle(palette.primaryText)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }

                        if let latest = status.latestVersion {
                            ObsidianInsetWell(paddingHorizontal: 10, paddingVertical: 8) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(t("GitHub Release", "GitHub 最新版"))
                                        .font(.system(size: 10.5, weight: .medium))
                                        .foregroundStyle(palette.mutedText)
                                    Text("\(latest)\(status.latestSequence.map { " · #\($0)" } ?? "")")
                                        .font(.system(size: 11.5, design: .monospaced))
                                        .foregroundStyle(status.updateAvailable ? palette.amber : palette.emerald)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }

                    if status.state == "downloading" || status.state == "verifying" || status.state == "applying" || route.updateReconnecting {
                        ProgressView(value: Double(status.progressPercent), total: 100)
                            .progressViewStyle(.linear)
                    }
                } else {
                    Text(t("Checks P-256 signed GitHub Releases from leixyou/JTS-Windows-Companion and applies updates without UAC, with automatic rollback if service startup fails.",
                           "从 leixyou/JTS-Windows-Companion 拉取经 P-256 签名的 GitHub Release，由受限 LocalSystem 服务免 UAC 原子替换并在启动异常时自动回滚。"))
                        .font(.system(size: 11.5))
                        .foregroundStyle(palette.secondaryText)
                }

                if let errorCode = route.updateErrorCode ?? status?.lastErrorCode {
                    Text(updateErrorHint(errorCode))
                        .font(.system(size: 11.5))
                        .foregroundStyle(palette.rose)
                }

                HStack(spacing: 8) {
                    Button {
                        Task { await model.checkForCompanionUpdate(deviceID: device.id) }
                    } label: {
                        Label(t("Check for Updates", "检查更新"), systemImage: "arrow.triangle.2.circlepath")
                    }
                    .buttonStyle(ObsidianButtonStyle(tone: .neutral, compact: true))
                    .disabled(!canCheck || isBusyUpdating)

                    if let status, status.updateAvailable {
                        Button {
                            Task { await model.applyCompanionUpdateAndMonitor(deviceID: device.id) }
                        } label: {
                            Label(t("Update Now (Zero-UAC)", "立即免 UAC 更新"), systemImage: "arrow.down.circle.fill")
                        }
                        .buttonStyle(ObsidianButtonStyle(tone: .humanAccent, compact: true))
                        .disabled(!canApply || isBusyUpdating)
                    }

                    Spacer()

                    if !canCheck && route.hasRoute && route.verifiedGrant == nil {
                        Text(t("Verify control grant above first.", "请先在上方验证控制授权。"))
                            .font(.system(size: 11))
                            .foregroundStyle(palette.mutedText)
                    } else if !canCheck && route.verifiedGrant != nil {
                        Text(t("Windows Companion needs a one-time upgrade to support self-updates.", "当前 Windows 端尚未包含自动更新服务，请先安装一次支持自动更新的 Release 版本。"))
                            .font(.system(size: 11))
                            .foregroundStyle(palette.mutedText)
                    }
                }
            }
        }
    }

    private func updateErrorHint(_ code: String) -> String {
        switch code {
        case "UPDATE_TRUST_KEY_MISSING", "REMOTE_UPDATE_TRUST_KEY_MISSING":
            return t("This Windows build has no embedded release public key (\(code)). Install an official GitHub Release once first.",
                     "当前 Windows 端缺少内置发布公钥（\(code)），需先手动安装一次官方 GitHub Release。")
        case "UPDATE_SIGNATURE_INVALID", "REMOTE_UPDATE_SIGNATURE_INVALID":
            return t("P-256 signature verification failed (\(code)). If Windows is running a disposable development build, install the official Release once to trust the release key.",
                     "P-256 签名校验未通过（\(code)）。若 Windows 当前是临时开发密钥版本，请先手动安装一次正式 GitHub Release 以切换信任公钥。")
        case "UPDATE_RELEASE_NOT_FOUND", "REMOTE_UPDATE_RELEASE_NOT_FOUND":
            return t("No signed GitHub Release is published yet (\(code)).", "GitHub Releases 尚未发布带签名的更新包（\(code)）。")
        case "UPDATE_ALREADY_CURRENT", "REMOTE_UPDATE_ALREADY_CURRENT":
            return t("Windows Companion is already running the latest signed release.", "Windows Companion 已是最新签名版本。")
        case "UPDATE_ROLLBACK_REJECTED", "REMOTE_UPDATE_ROLLBACK_REJECTED":
            return t("Rejected older update sequence (anti-rollback protection: \(code)).", "已拦截旧版本序列号（防降级保护：\(code)）。")
        case "UPDATE_ROLLED_BACK", "REMOTE_UPDATE_ROLLED_BACK":
            return t("Update failed post-start verification and was automatically rolled back (\(code)).", "更新后健康检查失败，已自动回滚到旧版本（\(code)）。")
        default:
            return t("Update status error: \(code)", "更新状态错误：\(code)")
        }
    }

    private func copyToPasteboard(_ value: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(value, forType: .string)
    }
}
#endif
