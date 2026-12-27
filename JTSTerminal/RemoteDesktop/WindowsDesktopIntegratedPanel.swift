#if ENABLE_RDP_2
import AppKit
import Combine
import Foundation
import SwiftData
import SwiftUI
import JTSCompanionDevices
import JTSCompanionIPC
import JTSRelayEnrollment

/// Unified Obsidian Slate workspace for a Windows Desktop target, symmetric with `MacDesktopIntegratedPanel`.
/// Lets the user switch cleanly between `Companion · LAN Direct`, `Companion · Relay`, and `RDP`,
/// pair directly with `jtswin://pair/...` without any relay, or open the independent desktop window.
struct WindowsDesktopIntegratedPanel: View {
    enum ConnectionTab: String, CaseIterable, Identifiable {
        case lanDirect
        case relay
        case rdp

        var id: String { rawValue }

        func title(language: AppLanguage) -> String {
            switch self {
            case .lanDirect:
                return language.localized("Companion · LAN Direct", "Companion · 局域网直连")
            case .relay:
                return language.localized("Companion · Relay", "Companion · 公网中继")
            case .rdp:
                return "RDP"
            }
        }
    }

    @Environment(\.appLanguage) private var language
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.modelContext) private var modelContext
    @Environment(\.openWindow) private var openWindow
    @Bindable var target: RemoteSession
    let openProperties: () -> Void

    @ObservedObject private var windows = RDPDesktopWindowCoordinator.shared
    @ObservedObject private var rdpRuntime = RDPDesktopRuntimeStore.shared
    @State private var devices = CompanionDevicesModel.shared
    @State private var directEnrollment = CompanionDirectEnrollmentModel.shared
    @State private var relayEnrollment = CompanionEnrollmentModel.shared

    @State private var selectedTab: ConnectionTab = .lanDirect
    @State private var targetBinding: CompanionTargetRouteBinding?
    @State private var unlinkedCandidateDevice: CompanionSavedDevice?
    @State private var invitationCode = ""
    @State private var invitationError: String?
    @State private var isEditingDirectAddress = false
    @State private var directHostDraft = ""
    @State private var directPortDraft = String(CompanionIPCOpen.defaultDirectPort)
    @State private var directAddressFeedback: String?
    @State private var relayURL = ""
    @State private var relayCompatibility = false
    @State private var selectedRelayAttemptID: String?
    @State private var didSelectInitialTab = false

    private var palette: WorkspacePalette { WorkspacePalette(colorScheme: colorScheme) }
    private func t(_ en: String, _ zh: String) -> String { language.localized(en, zh) }

    private var boundDevice: CompanionSavedDevice? {
        guard let deviceID = targetBinding?.deviceID else { return nil }
        return devices.snapshot?.devices.first { $0.id == deviceID && $0.revokedAt == nil }
    }

    private var activeDeviceRoute: CompanionDeviceRoute? {
        guard let device = boundDevice else { return nil }
        return devices.routes[device.id]
    }

    private var rdpState: RDPDesktopSessionState? {
        rdpRuntime.statesByTargetID[target.targetID]
    }

    private var titleText: String {
        let trimmed = target.name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? t("Windows Desktop", "Windows 桌面") : trimmed
    }

    var body: some View {
        VStack(spacing: 0) {
            subHeaderBar
            Rectangle().fill(palette.hairline).frame(height: 1)

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    identityHeroHeader

                    switch selectedTab {
                    case .lanDirect:
                        lanDirectContent
                    case .relay:
                        relayContent
                    case .rdp:
                        rdpContent
                    }

                    capabilitiesStrip
                }
                .padding(24)
                .frame(maxWidth: 960, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .center)
            }
            .background(palette.windowBackground)

            footerStatusBar
        }
        .background(palette.windowBackground)
        .task(id: target.mcpGrantTargetBinding) {
            await reloadBinding(chooseInitialTab: !didSelectInitialTab)
        }
        .onReceive(NotificationCenter.default.publisher(for: .jtsCompanionTargetRouteChanged)) { note in
            guard note.object as? UUID == target.targetID else { return }
            Task { await reloadBinding(chooseInitialTab: false) }
        }
        .onReceive(NotificationCenter.default.publisher(for: .jtsCompanionDeviceTrustChanged)) { _ in
            Task { await reloadBinding(chooseInitialTab: false) }
        }
    }

    // MARK: - Top Route Switcher Bar

    private var subHeaderBar: some View {
        HStack {
            Spacer(minLength: 8)
            WorkspaceSegmentedControl(
                options: ConnectionTab.allCases,
                selection: $selectedTab,
                title: { $0.title(language: language) },
                accent: palette.humanAccent
            )
            .accessibilityIdentifier("windows-desktop-route-tabs")
            Spacer(minLength: 8)
        }
        .padding(.vertical, 9)
        .padding(.horizontal, 16)
        .background(palette.subBarBackground)
    }

    // MARK: - Identity Hero Band

    private var identityHeroHeader: some View {
        HStack(alignment: .center, spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(palette.cardBackground)
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .stroke(palette.hairline, lineWidth: 1)
                    )
                Image(systemName: "pc")
                    .font(.system(size: 22, weight: .medium))
                    .foregroundStyle(palette.humanAccent)
            }
            .frame(width: 50, height: 50)

            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    Text(titleText)
                        .font(.system(size: 19, weight: .semibold))
                        .foregroundStyle(palette.primaryText)
                        .lineLimit(1)
                    heroStatusPill
                }
                Text(heroEndpointSummary)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(palette.secondaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
            }

            Spacer(minLength: 12)

            HStack(spacing: 8) {
                Button {
                    openPreferredDesktopWindow()
                } label: {
                    Label(t("Open Desktop Window", "打开桌面窗口"), systemImage: "macwindow")
                }
                .buttonStyle(ObsidianButtonStyle(tone: .humanAccent))
                .accessibilityIdentifier("rdp-open-window-button")

                Button {
                    openProperties()
                } label: {
                    Text(t("Server Properties", "服务器属性"))
                }
                .buttonStyle(ObsidianButtonStyle(tone: .neutral))
            }
        }
    }

    private var heroStatusPill: some View {
        Group {
            switch selectedTab {
            case .lanDirect:
                if let device = boundDevice, device.hasDirect {
                    let isLive = activeDeviceRoute?.hasRoute == true && activeDeviceRoute?.activeResolvedRoute == .direct
                    ObsidianStatusPill(
                        text: isLive ? t("LAN Direct Connected", "局域网直连已连接") : t("LAN Direct Ready", "局域网直连就绪"),
                        tone: .emerald,
                        dot: true
                    )
                } else {
                    ObsidianStatusPill(text: t("Not Paired", "未配对"), tone: .neutral, dot: true)
                }
            case .relay:
                if let device = boundDevice, device.hasRelay {
                    let isLive = activeDeviceRoute?.hasRoute == true && activeDeviceRoute?.activeResolvedRoute == .relay
                    ObsidianStatusPill(
                        text: isLive ? t("Relay Connected", "中转已连接") : t("Relay Bound", "已绑定中转"),
                        tone: .ai,
                        dot: true
                    )
                } else {
                    ObsidianStatusPill(text: t("Not Bound", "未绑定"), tone: .neutral, dot: true)
                }
            case .rdp:
                if let state = rdpState {
                    ObsidianStatusPill(
                        text: state.phase.title(language: language),
                        tone: state.phase == .connected ? .emerald : (state.phase == .failed ? .rose : .neutral),
                        dot: true
                    )
                    .accessibilityIdentifier("rdp-launcher-connection-status")
                } else {
                    ObsidianStatusPill(text: t("Ready to Connect", "准备连接"), tone: .neutral, dot: true)
                }
            }
        }
    }

    private var heroEndpointSummary: String {
        switch selectedTab {
        case .lanDirect:
            if let device = boundDevice, let host = device.directHost, let port = device.directPort {
                return "\(host):\(port)"
            }
            if !target.host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return "\(target.host):\(CompanionIPCOpen.defaultDirectPort)"
            }
            return t("No direct LAN endpoint configured", "尚未配置局域网直连地址")
        case .relay:
            if let device = boundDevice, device.hasRelay { return device.relayURL }
            return t("No relay station bound", "尚未绑定中转站")
        case .rdp:
            return target.isConnectable ? target.address : t("Configure host and username in Server Properties", "请在服务器属性中配置主机与用户名")
        }
    }

    // MARK: - Tab 1: Companion · LAN Direct

    private var lanDirectContent: some View {
        VStack(alignment: .leading, spacing: 14) {
            if boundDevice == nil, let candidate = unlinkedCandidateDevice {
                ObsidianCard(padding: 16) {
                    HStack(spacing: 12) {
                        Image(systemName: "checkmark.shield.fill")
                            .font(.system(size: 18))
                            .foregroundStyle(palette.emerald)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(t("Paired Windows Companion Found: \(candidate.name)",
                                   "检测到已配对的 Windows Companion：\(candidate.name)"))
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(palette.primaryText)
                            Text(t("Link this profile to activate Non-RDP Desktop streaming and interactive PowerShell commands immediately.",
                                   "一键关联此配置，即可立即启用无 RDP 远程桌面画面流与交互式 PowerShell 命令执行。"))
                                .font(.system(size: 11.5))
                                .foregroundStyle(palette.secondaryText)
                        }
                        Spacer()
                        Button(t("Link & Activate", "一键关联并启用")) {
                            linkExistingPairedDevice(candidate)
                        }
                        .buttonStyle(ObsidianButtonStyle(tone: .humanAccent))
                        .accessibilityIdentifier("windows-link-paired-companion-button")
                    }
                }
            }

            ObsidianCard(padding: 18) {
                VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        Label(t("Pairing & Direct LAN Trust", "局域网直连配对与信任"), systemImage: "lock.shield")
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(palette.primaryText)
                        Spacer()
                        if let device = boundDevice {
                            Button {
                                directHostDraft = device.directHost ?? target.host
                                directPortDraft = String(device.directPort ?? CompanionIPCOpen.defaultDirectPort)
                                directAddressFeedback = nil
                                isEditingDirectAddress.toggle()
                            } label: {
                                Label(isEditingDirectAddress ? t("Hide Address", "收起地址") : t("Edit Address", "编辑直连地址"),
                                      systemImage: "slider.horizontal.3")
                            }
                            .buttonStyle(ObsidianButtonStyle(tone: .neutral, compact: true))

                            Button {
                                devices.select(device.id)
                                openWindow(id: CompanionDevicesModel.windowID)
                            } label: {
                                Label(t("Companion Center", "设备管理"), systemImage: "link.circle")
                            }
                            .buttonStyle(ObsidianButtonStyle(tone: .neutral, compact: true))
                        }
                    }

                    if let device = boundDevice {
                        ObsidianCopyableValueWell(
                            label: t("Pinned Windows Identity (SHA-256 SPKI)", "固定的 Windows 身份指纹（SHA-256 SPKI）"),
                            value: device.peerDeviceID,
                            trailingSymbol: "checkmark.shield.fill",
                            trailingTint: palette.emerald,
                            copyHelp: t("Copy Fingerprint", "复制指纹")
                        )

                        HStack(spacing: 12) {
                            Text(device.allowWindows10TLS12
                                 ? t("TLS 1.2 (Win10/2019 Compat) · Pinned mTLS · jts-direct-v1", "TLS 1.2（Win10/2019 兼容）· 双向固定 mTLS · jts-direct-v1")
                                 : t("TLS 1.3 · Pinned mTLS · jts-direct-v1", "TLS 1.3 · 双向固定 mTLS · jts-direct-v1"))
                                .font(.system(size: 11.5, design: .monospaced))
                                .foregroundStyle(palette.mutedText)
                            Spacer()
                            if device.hasDirect {
                                if activeDeviceRoute?.hasRoute == true && activeDeviceRoute?.verifiedGrant != nil {
                                    Button(t("Disconnect Control", "断开控制")) {
                                        devices.routes[device.id]?.disconnect()
                                    }
                                    .buttonStyle(ObsidianButtonStyle(tone: .neutral, compact: true))
                                } else {
                                    Button(t("Connect & Verify", "连接并核验通道")) {
                                        Task {
                                            _ = await devices.updateTransportPreference(deviceID: device.id, preference: .direct)
                                            await devices.connectAndVerifySavedGrant(deviceID: device.id)
                                        }
                                    }
                                    .buttonStyle(ObsidianButtonStyle(tone: .humanAccent, compact: true))
                                    .disabled(devices.busy)
                                }
                            }
                        }

                        if isEditingDirectAddress || !device.hasDirect {
                            Rectangle().fill(palette.hairline).frame(height: 1)
                            directEndpointEditor(for: device)
                        }
                    }

                    // Inline jtswin://pair/... direct LAN pairing bar (no relay required)
                    if boundDevice == nil || !boundDevice!.hasDirect {
                        if boundDevice != nil {
                            Rectangle().fill(palette.hairline).frame(height: 1)
                        }
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text(t("Pair directly over LAN without a relay station. Use Zero-Paste LAN Auto-Discovery or paste a `jtswin://pair/...` code below:",
                                       "无需中转站即可局域网直连。可使用免粘贴局域网自动发现，或在下方粘贴 `jtswin://pair/...` 邀请码："))
                                    .font(.system(size: 12))
                                    .foregroundStyle(palette.secondaryText)
                                    .fixedSize(horizontal: false, vertical: true)
                                Spacer(minLength: 8)
                                Button {
                                    openWindow(id: CompanionDevicesModel.windowID)
                                } label: {
                                    Label(t("Auto-Discover on LAN…", "局域网自动发现配对…"),
                                          systemImage: "antenna.radiowaves.left.and.right")
                                }
                                .buttonStyle(ObsidianButtonStyle(tone: .humanAccent, compact: true))
                            }

                            HStack(spacing: 10) {
                                ObsidianInputWell(
                                    placeholder: t("Paste jtswin://pair/... invitation", "粘贴 jtswin://pair/... 局域网配对邀请"),
                                    text: $invitationCode,
                                    monospaced: true,
                                    isSecure: true,
                                    isDisabled: directEnrollment.isBusy,
                                    onSubmit: startDirectInvitationPairing
                                )
                                .accessibilityIdentifier("windows-direct-invitation-field")

                                if directEnrollment.isBusy {
                                    Button(t("Cancel", "取消")) {
                                        directEnrollment.cancel()
                                    }
                                    .buttonStyle(ObsidianButtonStyle(tone: .danger))
                                } else {
                                    Button(t("Pair & Connect", "配对并连接")) {
                                        startDirectInvitationPairing()
                                    }
                                    .buttonStyle(ObsidianButtonStyle(tone: .humanAccent))
                                    .disabled(invitationCode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                                    .accessibilityIdentifier("windows-direct-pair-button")
                                }
                            }

                            directEnrollmentFeedback
                        }
                    }
                }
            }

            if boundDevice != nil {
                CompanionPowerShellConsoleView(target: target)
            }
        }
    }

    @ViewBuilder
    private func directEndpointEditor(for device: CompanionSavedDevice) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(device.hasDirect
                 ? t("Update LAN Direct Address", "更新局域网直连地址")
                 : t("Already paired via Relay? Add its LAN IP & port to connect directly without re-pairing:",
                     "此设备已通过中转站配对。填入局域网 IP 和端口即可直接启用局域网直连，无需重新配对："))
                .font(.system(size: 12))
                .foregroundStyle(palette.secondaryText)

            HStack(spacing: 8) {
                ObsidianInputWell(
                    placeholder: t("Windows LAN IP (e.g. 192.168.10.20)", "Windows 局域网 IP（如 192.168.10.20）"),
                    text: $directHostDraft,
                    monospaced: true
                )
                ObsidianInputWell(
                    placeholder: "49872",
                    text: $directPortDraft,
                    monospaced: true
                )
                .frame(width: 96)

                Button(t("Verify & Save", "验证并保存")) {
                    let host = directHostDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                    let port = UInt16(directPortDraft.trimmingCharacters(in: .whitespacesAndNewlines)) ?? CompanionIPCOpen.defaultDirectPort
                    directAddressFeedback = nil
                    Task {
                        let ok = await devices.verifyAndSaveDirectEndpoint(deviceID: device.id, host: host, port: port, preference: .direct)
                        if ok {
                            directAddressFeedback = t("Verified pinned mTLS over LAN and saved.", "已通过局域网双向固定 mTLS 验证并保存。")
                            isEditingDirectAddress = false
                        } else {
                            directAddressFeedback = t("Could not reach Windows on \(host):\(port). Ensure LAN Direct is enabled on Windows Companion.",
                                                      "无法连上 \(host):\(port)，请确认 Windows Companion 已启用局域网直连监听。")
                        }
                    }
                }
                .buttonStyle(ObsidianButtonStyle(tone: .humanAccent))
                .disabled(devices.busy || directHostDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }

            if let directAddressFeedback {
                Text(directAddressFeedback)
                    .font(.system(size: 11.5))
                    .foregroundStyle(palette.secondaryText)
            }
        }
    }

    @ViewBuilder
    private var directEnrollmentFeedback: some View {
        if let invitationError {
            Label(invitationError, systemImage: "exclamationmark.triangle.fill")
                .font(.system(size: 11.5))
                .foregroundStyle(palette.rose)
        }
        switch directEnrollment.phase {
        case .idle:
            EmptyView()
        case .requesting:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(t("Connecting over pinned TLS to Windows…", "正在通过固定指纹 TLS 连接 Windows…"))
                    .font(.system(size: 12))
                    .foregroundStyle(palette.secondaryText)
            }
        case .awaitingApproval:
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(t("Verify 6-digit code on Windows desktop and click “Approve”:",
                           "请核对 Windows 桌面弹出的 6 位数字是否一致，并在 Windows 端点击「批准」："))
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(palette.amber)
                }
                if let sas = directEnrollment.sasCode {
                    Text(sas)
                        .font(.system(size: 20, weight: .bold, design: .monospaced))
                        .tracking(2.0)
                        .foregroundStyle(palette.humanAccent)
                        .textSelection(.enabled)
                }
            }
        case .verifyingControl:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(t("Approved! Verifying pinned mTLS control channel…", "已批准，正在验证局域网控制通道…"))
                    .font(.system(size: 12))
                    .foregroundStyle(palette.emerald)
            }
        case .complete:
            Label(t("LAN Direct Companion paired and verified.", "局域网直连 Companion 已配对并验证就绪。"),
                  systemImage: "checkmark.circle.fill")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(palette.emerald)
        case .rejected:
            Label(t("Pairing request was rejected on Windows.", "Windows 端拒绝了本次配对请求。"),
                  systemImage: "xmark.circle.fill")
                .font(.system(size: 12))
                .foregroundStyle(palette.rose)
        case .expired:
            Label(t("This invitation has expired. Generate a new one on Windows.", "此邀请码已过期，请在 Windows 端重新生成。"),
                  systemImage: "clock.badge.exclamationmark")
                .font(.system(size: 12))
                .foregroundStyle(palette.amber)
        case .failed(let code):
            let diag = CompanionDirectEnrollmentModel.failureDiagnostic(
                forCode: code,
                host: directEnrollment.activeInvitation?.host,
                port: directEnrollment.activeInvitation?.port,
                language: language
            )
            VStack(alignment: .leading, spacing: 6) {
                Label("\(diag.title): \(diag.detail)", systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(palette.rose)
                    .fixedSize(horizontal: false, vertical: true)
                if diag.suggestLocalNetworkSettings {
                    Button(t("Open Local Network Settings…", "打开「本地网络」设置…")) {
                        _ = RDPLocalNetworkSystemSettings.open()
                    }
                    .buttonStyle(ObsidianButtonStyle(tone: .humanAccent, compact: true))
                }
            }
        }
    }

    // MARK: - Tab 2: Companion · Relay

    private var relayContent: some View {
        VStack(alignment: .leading, spacing: 14) {
            ObsidianCard(padding: 18) {
                VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        Label(t("Relay Access Code & Binding", "公网中继接入码与绑定"), systemImage: "network")
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(palette.primaryText)
                        Spacer()
                        if let device = boundDevice, device.hasRelay {
                            Button {
                                devices.select(device.id)
                                openWindow(id: CompanionDevicesModel.windowID)
                            } label: {
                                Label(t("Manage in Companion Devices", "在 Companion 设备中管理"), systemImage: "macwindow")
                            }
                            .buttonStyle(ObsidianButtonStyle(tone: .neutral, compact: true))
                        }
                    }

                    Text(t("For a Windows PC on another network, generate a one-use access code through a saved HTTPS relay station and paste it into Windows Companion.",
                           "用于跨公网连接另一网络中的 Windows。选择已保存的 HTTPS 中转站生成一次性接入码，粘贴到 Windows Companion 即可完成端到端加密绑定。"))
                        .font(.system(size: 12))
                        .foregroundStyle(palette.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)

                    if let device = boundDevice, device.hasRelay {
                        ObsidianCopyableValueWell(
                            label: t("Bound Relay Station", "已绑定的中转站"),
                            value: device.relayURL,
                            trailingSymbol: "checkmark.circle.fill",
                            trailingTint: palette.aiAccent,
                            copyHelp: t("Copy Relay Address", "复制中转站地址")
                        )

                        if device.hasDirect {
                            HStack {
                                Text(t("Transport priority", "传输线路优先级"))
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(palette.secondaryText)
                                Spacer()
                                WorkspaceSegmentedControl(
                                    options: TransportPrefOption.allCases,
                                    selection: Binding(
                                        get: { TransportPrefOption(device.transportPreference) },
                                        set: { option in
                                            Task { _ = await devices.updateTransportPreference(deviceID: device.id, preference: option.value) }
                                        }
                                    ),
                                    title: { $0.title(language: language) },
                                    accent: palette.humanAccent
                                )
                            }
                        }
                    } else {
                        RelayStationPicker(origin: $relayURL, language: language)
                        Toggle(t("Windows 10 / Server 2019 TLS 1.2 compatibility", "Windows 10 / Server 2019 TLS 1.2 兼容模式"), isOn: $relayCompatibility)
                            .font(.system(size: 12))
                            .foregroundStyle(palette.secondaryText)

                        HStack(spacing: 10) {
                            Button(t("Create Access Code", "生成接入码")) {
                                Task {
                                    do {
                                        let rec = try await relayEnrollment.create(
                                            relayURL: relayURL, compatibility: relayCompatibility,
                                            targetID: target.targetID, targetBinding: target.mcpGrantTargetBinding,
                                            authorize: ownerCheck
                                        )
                                        selectedRelayAttemptID = rec.id
                                    } catch {
                                        relayEnrollment.present(error)
                                    }
                                }
                            }
                            .buttonStyle(ObsidianButtonStyle(tone: .aiAccent))
                            .disabled(relayEnrollment.busy || relayURL.isEmpty)

                            if let rec = activeRelayRecord, ["creating", "pending", "claimed"].contains(rec.state) {
                                Button(t("Cancel Code", "取消接入码")) {
                                    Task {
                                        do { _ = try await relayEnrollment.cancel(id: rec.id, targetID: target.targetID, targetBinding: target.mcpGrantTargetBinding, authorize: ownerCheck) }
                                        catch { relayEnrollment.present(error) }
                                    }
                                }
                                .buttonStyle(ObsidianButtonStyle(tone: .danger))
                            }
                        }

                        if let rec = activeRelayRecord, ["creating", "pending", "claimed"].contains(rec.state) {
                            ObsidianCopyableValueWell(
                                label: t("One-use Access Code (paste in Windows Companion)", "一次性接入码（粘贴到 Windows Companion）"),
                                value: rec.attempt.code,
                                copyHelp: t("Copy Access Code", "复制接入码")
                            )
                        }
                        if let error = relayEnrollment.errorCode {
                            Text(error).font(.system(size: 11.5, design: .monospaced)).foregroundStyle(palette.amber)
                        }
                    }
                }
            }

            if let device = boundDevice, device.hasRelay {
                CompanionPowerShellConsoleView(target: target)
            }
        }
    }

    private var activeRelayRecord: CompanionEnrollmentRecord? {
        relayEnrollment.records.last {
            ($0.id == selectedRelayAttemptID || selectedRelayAttemptID == nil)
            && $0.targetID == target.targetID && $0.targetBinding == target.mcpGrantTargetBinding
        }
    }

    // MARK: - Tab 3: Native RDP

    private var rdpContent: some View {
        ObsidianCard(padding: 18) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Label(t("Native Windows Remote Desktop (RDP)", "原生 Windows 远程桌面（RDP）"), systemImage: "display")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(palette.primaryText)
                    Spacer()
                    if let device = boundDevice, device.hasRelay {
                        ObsidianStatusPill(text: t("Via Relay Tunnel", "经中转隧道"), tone: .ai)
                    } else {
                        ObsidianStatusPill(text: t("Direct LAN :\(target.port)", "局域网直连 :\(target.port)"), tone: .human)
                    }
                }
                Text(t("Open this Windows desktop in its own window using native FreeRDP. Closing that window keeps the connection and authorized work running; use Disconnect to end the session. Optional same-LAN DVC Companion pairing is handled automatically inside the RDP window.",
                       "通过原生 FreeRDP 在独立窗口中打开此 Windows 桌面。关闭窗口会保留连接和已授权的工作；使用“断开”结束桌面会话。同局域网 RDP 内的 DVC Companion 配对会在桌面窗口中自动检测。"))
                    .font(.system(size: 12))
                    .foregroundStyle(palette.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)

                if target.isConnectable {
                    ObsidianCopyableValueWell(
                        label: t("RDP Endpoint", "RDP 连接地址"),
                        value: target.connectionKey,
                        copyHelp: t("Copy RDP Address", "复制 RDP 地址")
                    )
                }
            }
        }
    }

    // MARK: - Capabilities Strip & Footer

    private var capabilitiesStrip: some View {
        let companionReady = boundDevice != nil
        let mcpReady = target.mcpEnabled && companionReady
        return HStack(spacing: 20) {
            capabilityItem(t("Desktop Stream", "桌面画面流"), active: companionReady || selectedTab == .rdp)
            capabilityItem(t("PowerShell & Tasks", "PowerShell 与任务"), active: companionReady)
            capabilityItem(t("File Transfer", "文件传输"), active: companionReady)
            capabilityItem(t("MCP AI Access", "MCP AI 控制"), active: mcpReady)
            Spacer(minLength: 0)
            HStack(spacing: 6) {
                Text(t("Allow AI / MCP", "允许 AI / MCP"))
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(palette.secondaryText)
                Toggle("", isOn: Binding(
                    get: { target.mcpEnabled },
                    set: { enabled in
                        target.mcpEnabled = enabled
                        target.mcpUpdatedAt = Date()
                        try? modelContext.save()
                    }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.mini)
                .tint(palette.aiBarAccent)
                .accessibilityIdentifier("windows-panel-mcp-toggle")
            }
        }
        .padding(.horizontal, 4)
    }

    private func capabilityItem(_ label: String, active: Bool) -> some View {
        HStack(spacing: 6) {
            Image(systemName: active ? "checkmark" : "minus")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(active ? palette.emerald : palette.mutedText)
            Text(label)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(active ? palette.primaryText : palette.mutedText)
        }
    }

    private var footerStatusBar: some View {
        ObsidianFooterBar {
            HStack(spacing: 6) {
                Image(systemName: "lock.fill")
                    .font(.system(size: 10.5))
                    .foregroundStyle(palette.mutedText)
                Text(selectedTab == .rdp
                     ? t("Native FreeRDP · NLA & Certificate Pinning", "原生 FreeRDP · NLA 与证书指纹固定")
                     : t("Encrypted Pinned mTLS · End-to-End", "端到端双向固定 mTLS 加密"))
            }
            Spacer()
            HStack(spacing: 6) {
                Circle()
                    .fill(boundDevice != nil ? palette.emeraldDot : palette.mutedText)
                    .frame(width: 6, height: 6)
                Text(heroEndpointSummary)
                    .font(.system(size: 11, design: .monospaced))
            }
        }
    }

    // MARK: - Actions

    private func startDirectInvitationPairing() {
        invitationError = nil
        let raw = invitationCode.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            let invite = try DirectPairingInvitation(code: raw)
            if target.host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                target.host = invite.host
            }
            directEnrollment.startPairing(
                invitation: invite,
                targetID: target.targetID,
                targetBinding: target.mcpGrantTargetBinding,
                authorize: ownerCheck
            )
            invitationCode = ""
        } catch {
            invitationError = t("Invalid or expired jtswin://pair/... invitation code.",
                                "无效或已过期的 jtswin://pair/... 邀请码，请重新复制。")
        }
    }

    private func linkExistingPairedDevice(_ candidate: CompanionSavedDevice) {
        Task { @MainActor in
            if target.host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               let directHost = candidate.directHost {
                target.host = directHost
                target.updatedAt = Date()
                try? modelContext.save()
            }
            let fallbackGrant = await devices.recoverableControlGrantID(deviceID: candidate.id)
            _ = try? await CompanionTargetRouteStore.shared.bindSavedDeviceToTarget(
                targetID: target.targetID,
                targetBinding: target.mcpGrantTargetBinding,
                deviceID: candidate.id,
                fallbackGrantID: fallbackGrant,
                desktopRoute: .companion,
                allowOwnerUpdate: true
            )
            CompanionDesktopRuntime.shared.cacheRoutePreference(.companion, for: target.targetID)
            await reloadBinding(chooseInitialTab: true)
            await devices.connectAndVerifySavedGrant(deviceID: candidate.id)
        }
    }

    private func openPreferredDesktopWindow() {
        Task {
            if selectedTab == .rdp {
                if let current = try? await CompanionDesktopRuntime.shared.route(for: target),
                   current.effectiveDesktopRoute != .rdp {
                    try? await CompanionDesktopRuntime.shared.choose(.rdp, target: target)
                }
                CompanionDesktopRuntime.shared.cacheRoutePreference(.rdp, for: target.targetID)
                windows.open(target, openProperties: openProperties)
            } else if let device = boundDevice ?? unlinkedCandidateDevice {
                if boundDevice == nil {
                    let fallbackGrant = await devices.recoverableControlGrantID(deviceID: device.id)
                    _ = try? await CompanionTargetRouteStore.shared.bindSavedDeviceToTarget(
                        targetID: target.targetID,
                        targetBinding: target.mcpGrantTargetBinding,
                        deviceID: device.id,
                        fallbackGrantID: fallbackGrant,
                        desktopRoute: .companion,
                        allowOwnerUpdate: true
                    )
                }
                let desiredPref: CompanionTransportPreference = (selectedTab == .lanDirect && device.hasDirect)
                    ? .direct
                    : (device.hasRelay ? .relay : .direct)
                if device.transportPreference != desiredPref && device.transportPreference != .autoDirectFirst {
                    _ = await devices.updateTransportPreference(deviceID: device.id, preference: desiredPref)
                }
                if let current = try? await CompanionDesktopRuntime.shared.route(for: target),
                   current.effectiveDesktopRoute != .companion {
                    try? await CompanionDesktopRuntime.shared.choose(.companion, target: target)
                }
                CompanionDesktopRuntime.shared.cacheRoutePreference(.companion, for: target.targetID)
                windows.open(target, openProperties: openProperties)
                _ = try? await CompanionDesktopRuntime.shared.open(target: target)
            } else {
                windows.open(target, openProperties: openProperties)
            }
        }
    }

    private func reloadBinding(chooseInitialTab: Bool) async {
        await devices.refresh()
        try? await relayEnrollment.refresh()
        targetBinding = try? await CompanionTargetRouteStore.shared.binding(
            targetID: target.targetID,
            targetBinding: target.mcpGrantTargetBinding
        )
        if let targetBinding {
            CompanionDesktopRuntime.shared.cacheRoutePreference(
                targetBinding.effectiveDesktopRoute,
                for: target.targetID
            )
            unlinkedCandidateDevice = nil
        } else {
            let trimmedHost = target.host.trimmingCharacters(in: .whitespacesAndNewlines)
            var foundCandidate: CompanionSavedDevice?
            for candidate in devices.snapshot?.devices ?? [] where candidate.revokedAt == nil {
                let matchesEndpoint = (!trimmedHost.isEmpty && candidate.directHost?.caseInsensitiveCompare(trimmedHost) == .orderedSame)
                    || candidate.name.caseInsensitiveCompare(target.name) == .orderedSame
                guard matchesEndpoint else { continue }
                if await devices.recoverableControlGrantID(deviceID: candidate.id) != nil {
                    foundCandidate = candidate
                    break
                }
            }
            unlinkedCandidateDevice = foundCandidate
        }
        if chooseInitialTab {
            didSelectInitialTab = true
            if let device = boundDevice ?? unlinkedCandidateDevice {
                if device.hasDirect && device.transportPreference != .relay {
                    selectedTab = .lanDirect
                } else if device.hasRelay {
                    selectedTab = .relay
                } else {
                    selectedTab = .rdp
                }
            } else {
                selectedTab = .lanDirect
            }
        }
    }

    private var ownerCheck: CompanionDevicesModel.MCPAuthorityCheck {
        let expected = target.mcpGrantTargetBinding
        return {
            guard target.connectionType == .rdp, target.mcpGrantTargetBinding == expected else {
                throw CompanionTargetRouteError.changed
            }
        }
    }
}

private enum TransportPrefOption: String, CaseIterable, Identifiable {
    case direct
    case relay
    case auto

    var id: String { rawValue }

    init(_ pref: CompanionTransportPreference) {
        switch pref {
        case .direct: self = .direct
        case .relay: self = .relay
        case .autoDirectFirst: self = .auto
        }
    }

    var value: CompanionTransportPreference {
        switch self {
        case .direct: return .direct
        case .relay: return .relay
        case .auto: return .autoDirectFirst
        }
    }

    func title(language: AppLanguage) -> String {
        switch self {
        case .direct: return language.localized("LAN Direct", "局域网直连")
        case .relay: return language.localized("Relay", "公网中继")
        case .auto: return language.localized("Auto", "自动优先直连")
        }
    }
}
#endif
