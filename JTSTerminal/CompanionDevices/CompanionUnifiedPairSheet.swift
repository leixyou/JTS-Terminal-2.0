#if ENABLE_RDP_2
import AppKit
import Foundation
import JTSCompanionDevices
import JTSCompanionIPC
import JTSRelayEnrollment
import RemoteDesktopCore
import SwiftData
import SwiftUI

/// Unified Obsidian Slate modal for pairing ANY Companion device:
/// 1) LAN Direct — Zero-Paste Bonjour/mDNS Auto-Discovery (`_jts-direct._tcp.local.`) + 6-Digit SAS Verification,
///    with a collapsible Manual Pairing Code fallback (`jtswin://pair/...`, `jtsmac://pair/...`, `jts-pair://enroll?...`)
/// 2) Relay Access Code (Windows over HTTPS relay)
/// 3) Import Public Bundle (manual / JSON SPKI trust)
struct CompanionUnifiedPairSheet: View {
    enum PairMode: String, CaseIterable, Identifiable {
        case lanInvitation
        case relayCode
        case publicBundle

        var id: String { rawValue }
        func title(language: AppLanguage) -> String {
            switch self {
            case .lanInvitation: return language.localized("LAN Direct", "局域网直连")
            case .relayCode: return language.localized("Relay Access Code", "公网接入码")
            case .publicBundle: return language.localized("Import Bundle", "导入配对包")
            }
        }
    }

    let model: CompanionDevicesModel
    let language: AppLanguage
    var initialMode: PairMode = .lanInvitation

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.modelContext) private var modelContext
    @Query private var sessions: [RemoteSession]

    @State private var mode: PairMode
    @State private var invitationText = ""
    @State private var isManualSectionExpanded = false
    @State private var selectedWindowsTargetID: UUID? = nil
    @State private var boundTargetIDs: Set<UUID> = []
    @State private var macHandedOffNotice: String?
    @State private var directEnrollment = CompanionDirectEnrollmentModel.shared
    @State private var discoveryBrowser = DirectLanDiscoveryBrowser()

    private var palette: WorkspacePalette { WorkspacePalette(colorScheme: colorScheme) }
    private func t(_ en: String, _ zh: String) -> String { language.localized(en, zh) }

    init(model: CompanionDevicesModel, language: AppLanguage, initialMode: PairMode = .lanInvitation) {
        self.model = model
        self.language = language
        self.initialMode = initialMode
        _mode = State(initialValue: initialMode)
    }

    private var parsedInvitation: UnifiedCompanionInvitation? {
        UnifiedCompanionInvitation.parse(invitationText)
    }

    private var windowsTargets: [RemoteSession] {
        sessions.filter { $0.connectionType == .rdp }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    var body: some View {
        VStack(spacing: 0) {
            ObsidianWindowHeader(
                title: t("Pair Companion Device", "配对 Companion 设备"),
                systemImage: "link.badge.plus",
                subtitle: t("Auto-discover on LAN with 6-digit SAS verification, or pair over Relay",
                            "局域网自动发现 · 6 位核对码免粘贴配对，或通过公网中继接入")
            ) {
                Button(t("Close", "关闭")) {
                    discoveryBrowser.stop()
                    directEnrollment.cancel()
                    dismiss()
                }
                .buttonStyle(ObsidianButtonStyle(tone: .neutral, compact: true))
                .keyboardShortcut(.cancelAction)
            }

            HStack {
                Spacer()
                WorkspaceSegmentedControl(
                    options: PairMode.allCases,
                    selection: $mode,
                    title: { $0.title(language: language) },
                    accent: palette.humanAccent
                )
                Spacer()
            }
            .padding(.vertical, 10)
            .background(palette.subBarBackground)
            Rectangle().fill(palette.hairline).frame(height: 1)

            Group {
                switch mode {
                case .lanInvitation:
                    lanDirectZeroPasteBody
                case .relayCode:
                    CompanionEnrollmentView(language: language, embedded: true)
                case .publicBundle:
                    CompanionAddDeviceView(model: model, language: language, embedded: true)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: 680, height: 610)
        .background(palette.windowBackground)
        .environment(\.appLanguage, language)
        .onAppear {
            syncDiscoveryLifecycle()
            Task { boundTargetIDs = await CompanionTargetRouteStore.shared.boundTargetIDs() }
        }
        .onChange(of: mode) { _, _ in
            syncDiscoveryLifecycle()
        }
        .onChange(of: model.snapshot?.deviceID) { _, _ in
            if mode == .lanInvitation {
                discoveryBrowser.start(excludingDeviceID: model.snapshot?.deviceID)
            }
        }
        .onChange(of: invitationText) { _, newValue in
            if !newValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !isManualSectionExpanded {
                isManualSectionExpanded = true
            }
        }
        .onDisappear {
            discoveryBrowser.stop()
        }
    }

    private func syncDiscoveryLifecycle() {
        if mode == .lanInvitation {
            discoveryBrowser.start(excludingDeviceID: model.snapshot?.deviceID)
        } else {
            discoveryBrowser.stop()
        }
    }

    // MARK: - Tab 1: Zero-Paste Auto-Discovery + SAS Verification + Collapsible Manual Fallback

    private var lanDirectZeroPasteBody: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if directEnrollment.phase != .idle {
                    activeDirectPairingCard
                }

                autoDiscoveryPrimarySection

                manualCodeFallbackSection

                if let macHandedOffNotice {
                    ObsidianCard(padding: 14) {
                        Label(macHandedOffNotice, systemImage: "checkmark.circle.fill")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(palette.emerald)
                    }
                }
            }
            .padding(20)
        }
    }

    // MARK: - Active Pending Approval / SAS Verification & Diagnostics Card

    @ViewBuilder
    private var activeDirectPairingCard: some View {
        let activeInvite = directEnrollment.activeInvitation
        switch directEnrollment.phase {
        case .idle:
            EmptyView()

        case .requesting:
            ObsidianCard(padding: 16) {
                HStack(spacing: 12) {
                    ProgressView().controlSize(.regular)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(t("Connecting to \(activeInvite?.name ?? "Windows") over pinned TLS…",
                               "正在与 \(activeInvite?.name ?? "Windows") 建立固定指纹 TLS 加密连接…"))
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(palette.primaryText)
                        if let activeInvite {
                            Text("\(activeInvite.host):\(activeInvite.port)")
                                .font(.system(size: 11.5, design: .monospaced))
                                .foregroundStyle(palette.secondaryText)
                        }
                    }
                    Spacer()
                    Button(t("Cancel", "取消")) { directEnrollment.cancel() }
                        .buttonStyle(ObsidianButtonStyle(tone: .danger, compact: true))
                }
            }

        case .awaitingApproval:
            ObsidianCard(padding: 18) {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 10) {
                        Image(systemName: "checkmark.shield.fill")
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundStyle(palette.humanAccent)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(activeInvite?.name ?? "Windows Companion")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(palette.primaryText)
                            if let activeInvite {
                                Text("\(activeInvite.host):\(activeInvite.port)")
                                    .font(.system(size: 11.5, design: .monospaced))
                                    .foregroundStyle(palette.secondaryText)
                            }
                        }
                        Spacer()
                        ObsidianStatusPill(
                            text: t("Awaiting Windows Approval", "等待 Windows 端批准"),
                            tone: .amber,
                            dot: true
                        )
                    }

                    ObsidianInsetWell(paddingHorizontal: 18, paddingVertical: 14, cornerRadius: 10, isFocused: true) {
                        VStack(spacing: 6) {
                            Text(t("6-DIGIT VERIFICATION CODE", "6 位安全核对码"))
                                .font(.system(size: 10.5, weight: .semibold))
                                .tracking(1.0)
                                .foregroundStyle(palette.mutedText)
                            Text(directEnrollment.sasCode ?? "••• •••")
                                .font(.system(size: 30, weight: .bold, design: .monospaced))
                                .tracking(3.0)
                                .foregroundStyle(palette.humanAccent)
                                .textSelection(.enabled)
                                .accessibilityIdentifier("direct-pairing-sas-code")
                        }
                        .frame(maxWidth: .infinity, alignment: .center)
                    }

                    Text(t("Verify that the 6-digit number automatically shown on the Windows desktop popup matches this code, then click “Approve” on Windows.",
                           "请核对 Windows 桌面自动弹出的 6 位数字是否一致，并在 Windows 端点击「批准」。"))
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(palette.primaryText)
                        .fixedSize(horizontal: false, vertical: true)

                    HStack {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.small)
                            Text(t("Polling encrypted pairing status every 2s…", "每 2 秒自动同步配对批准状态…"))
                                .font(.system(size: 11.5))
                                .foregroundStyle(palette.secondaryText)
                        }
                        Spacer()
                        Button(t("Cancel", "取消配对")) {
                            directEnrollment.cancel()
                        }
                        .buttonStyle(ObsidianButtonStyle(tone: .danger))
                        .accessibilityIdentifier("direct-pairing-cancel-button")
                    }
                }
            }

        case .verifyingControl:
            ObsidianCard(padding: 16) {
                HStack(spacing: 12) {
                    ProgressView().controlSize(.small)
                    Text(t("Approved on Windows! Verifying pinned mTLS control channel…",
                           "Windows 已批准！正在验证双向固定 mTLS 控制通道…"))
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(palette.emerald)
                    Spacer()
                }
            }

        case .complete(let deviceID):
            ObsidianCard(padding: 16) {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 10) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(palette.emerald)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(t("Paired & Connected to \(activeInvite?.name ?? "Windows Companion")",
                                   "已成功配对并连接 \(activeInvite?.name ?? "Windows Companion")"))
                                .font(.system(size: 13.5, weight: .semibold))
                                .foregroundStyle(palette.emerald)
                            HStack(spacing: 6) {
                                if let activeInvite {
                                    Text("\(activeInvite.host):\(activeInvite.port)")
                                        .font(.system(size: 11.5, design: .monospaced))
                                        .foregroundStyle(palette.secondaryText)
                                    Text("·")
                                        .foregroundStyle(palette.mutedText)
                                }
                                Text(t("Non-RDP Desktop & PowerShell ready", "无 RDP 远程桌面与 PowerShell 命令已就绪"))
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(palette.secondaryText)
                            }
                        }
                        Spacer()
                    }

                    HStack(spacing: 10) {
                        Button {
                            openPairedWindowsWorkspace(deviceID: deviceID)
                        } label: {
                            Label(
                                t("Open Windows Desktop & Commands", "立即打开 Windows 远程桌面与命令"),
                                systemImage: "macwindow.and.cursorarrow"
                            )
                        }
                        .buttonStyle(ObsidianButtonStyle(tone: .humanAccent))
                        .accessibilityIdentifier("direct-pairing-open-workspace-button")

                        Spacer()

                        Button(t("Done", "完成")) {
                            discoveryBrowser.stop()
                            directEnrollment.reset()
                            dismiss()
                        }
                        .buttonStyle(ObsidianButtonStyle(tone: .neutral, compact: true))
                    }
                }
            }

        case .rejected:
            ObsidianCard(padding: 16) {
                HStack(spacing: 10) {
                    Image(systemName: "xmark.octagon.fill")
                        .foregroundStyle(palette.rose)
                    Text(t("Pairing request was rejected on Windows (or another pairing popup is currently open).",
                           "Windows 端已拒绝本次配对请求（或当前已有另一个待批准弹窗）。"))
                        .font(.system(size: 12.5))
                        .foregroundStyle(palette.rose)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button(t("Dismiss", "关闭提示")) { directEnrollment.reset() }
                        .buttonStyle(ObsidianButtonStyle(tone: .neutral, compact: true))
                }
            }

        case .expired:
            ObsidianCard(padding: 16) {
                HStack(spacing: 10) {
                    Image(systemName: "clock.badge.exclamationmark")
                        .foregroundStyle(palette.amber)
                    Text(t("Pairing session expired before approval. Click Pair to try again.",
                           "配对请求已超时过期，请重新点击「一键配对」发起。"))
                        .font(.system(size: 12.5))
                        .foregroundStyle(palette.amber)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button(t("Dismiss", "关闭提示")) { directEnrollment.reset() }
                        .buttonStyle(ObsidianButtonStyle(tone: .neutral, compact: true))
                }
            }

        case .failed:
            if let diag = directEnrollment.failureDiagnostic(language: language) {
                ObsidianCard(padding: 16) {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(palette.rose)
                            Text(diag.title)
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(palette.rose)
                            Spacer()
                            Text(diag.code)
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(palette.mutedText)
                                .textSelection(.enabled)
                        }

                        Text(diag.detail)
                            .font(.system(size: 12))
                            .foregroundStyle(palette.primaryText)
                            .fixedSize(horizontal: false, vertical: true)

                        HStack(spacing: 8) {
                            if diag.suggestLocalNetworkSettings {
                                Button(t("Open Local Network Settings…", "打开「本地网络」设置…")) {
                                    _ = RDPLocalNetworkSystemSettings.open()
                                }
                                .buttonStyle(ObsidianButtonStyle(tone: .humanAccent, compact: true))
                            }
                            Spacer()
                            Button(t("Dismiss", "关闭提示")) {
                                directEnrollment.reset()
                            }
                            .buttonStyle(ObsidianButtonStyle(tone: .neutral, compact: true))
                        }
                    }
                }
            }
        }
    }

    // MARK: - Top Primary Section: LAN Auto-Discovery (Zero-Paste)

    private var autoDiscoveryPrimarySection: some View {
        ObsidianCard(padding: 16) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .center, spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        ObsidianSectionHeader(
                            title: t("LAN Auto-Discovery · Zero Paste", "局域网自动发现 · 免配对码")
                        )
                        HStack(spacing: 7) {
                            if discoveryBrowser.isScanning {
                                ProgressView()
                                    .controlSize(.small)
                            } else {
                                Circle()
                                    .fill(palette.mutedText)
                                    .frame(width: 6, height: 6)
                            }
                            Text(discoveryBrowser.isScanning
                                 ? t("Scanning for Windows devices on the same LAN…",
                                     "正在扫描同一局域网下的 Windows 设备…")
                                 : t("LAN scanner paused", "局域网扫描已暂停"))
                                .font(.system(size: 12))
                                .foregroundStyle(palette.secondaryText)
                        }
                    }
                    Spacer()
                    Button {
                        discoveryBrowser.restart(excludingDeviceID: model.snapshot?.deviceID)
                    } label: {
                        Label(t("Rescan", "重新扫描"), systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(ObsidianButtonStyle(tone: .neutral, compact: true))
                    .disabled(directEnrollment.isBusy)
                }

                if discoveryBrowser.isLocalNetworkBlocked {
                    ObsidianInsetWell(paddingHorizontal: 12, paddingVertical: 10) {
                        HStack(spacing: 10) {
                            Image(systemName: "network.slash")
                                .foregroundStyle(palette.amber)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(t("macOS Local Network Access Needed", "需要开启 macOS「本地网络」权限"))
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(palette.amber)
                                Text(t("Allow JTS Terminal in System Settings → Privacy & Security → Local Network to discover Windows devices via Bonjour.",
                                       "请在 macOS「系统设置 → 隐私与安全性 → 本地网络」中允许 JTS Terminal，以便自动发现同一局域网内的 Windows 设备。"))
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(palette.secondaryText)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer(minLength: 6)
                            Button(t("Open Settings…", "打开设置…")) {
                                _ = RDPLocalNetworkSystemSettings.open()
                            }
                            .buttonStyle(ObsidianButtonStyle(tone: .humanAccent, compact: true))
                        }
                    }
                }

                if !windowsTargets.isEmpty {
                    HStack {
                        Text(t("Link to Sidebar Profile", "关联侧栏主机配置"))
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(palette.secondaryText)
                        Spacer()
                        Picker("", selection: $selectedWindowsTargetID) {
                            Text(t("Create new Windows profile automatically", "自动新建对应的 Windows 桌面配置"))
                                .tag(UUID?.none)
                            ForEach(windowsTargets, id: \.targetID) { target in
                                Text(windowsTargetPickerLabel(target)).tag(Optional(target.targetID))
                            }
                        }
                        .labelsHidden()
                        .frame(maxWidth: 320)
                        .disabled(directEnrollment.isBusy)
                    }
                }

                if discoveryBrowser.discoveredDevices.isEmpty {
                    ObsidianInsetWell(paddingHorizontal: 14, paddingVertical: 14) {
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: "antenna.radiowaves.left.and.right")
                                .font(.system(size: 15, weight: .medium))
                                .foregroundStyle(palette.humanAccent)
                                .padding(.top, 1)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(t("No Windows Companions discovered yet",
                                       "暂未发现局域网内的 Windows Companion"))
                                    .font(.system(size: 12.5, weight: .medium))
                                    .foregroundStyle(palette.primaryText)
                                Text(t("Ensure JTS Windows Companion is running with LAN Direct enabled on the same Wi-Fi/Ethernet subnet. When found, click Pair and confirm the 6-digit code on Windows — no code copying required.",
                                       "请确认 Windows 端已运行 JTS Windows Companion 并开启「局域网直连」，且与 Mac 处于同一局域网。发现后点击「一键配对」，在 Windows 弹窗核对 6 位数字并点击批准即可。"))
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(palette.secondaryText)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                } else {
                    VStack(spacing: 10) {
                        ForEach(discoveryBrowser.discoveredDevices) { device in
                            discoveredWindowsRow(device)
                        }
                    }
                }
            }
        }
    }

    private func discoveredWindowsRow(_ device: DiscoveredWindowsCompanion) -> some View {
        let existingSaved = model.snapshot?.devices.first {
            $0.peerDeviceID == device.companionDeviceId && $0.revokedAt == nil
        }
        let isActiveTarget = directEnrollment.isBusy
            && directEnrollment.activeInvitation?.companionDeviceId == device.companionDeviceId

        return ObsidianInsetWell(paddingHorizontal: 14, paddingVertical: 11, cornerRadius: 9, isFocused: isActiveTarget) {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(palette.cardBackground)
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .stroke(palette.hairline, lineWidth: 1)
                        )
                    Image(systemName: "pc")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(palette.humanAccent)
                }
                .frame(width: 36, height: 36)

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text(device.name)
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(palette.primaryText)
                            .lineLimit(1)
                        if existingSaved != nil {
                            ObsidianStatusPill(text: t("Saved", "已保存"), tone: .emerald, dot: true)
                        } else {
                            ObsidianStatusPill(
                                text: device.allowWindows10TLS12 ? "TLS 1.2" : "TLS 1.3",
                                tone: .human
                            )
                        }
                    }
                    HStack(spacing: 8) {
                        Text("\(device.host):\(device.port)")
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundStyle(palette.secondaryText)
                        Text("·")
                            .foregroundStyle(palette.mutedText)
                        Text("spki:\(device.compactFingerprint)")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(palette.mutedText)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 8)

                if isActiveTarget {
                    ObsidianStatusPill(text: t("Pairing…", "配对中…"), tone: .amber, dot: true)
                } else {
                    Button(existingSaved != nil ? t("Re-pair", "重新配对") : t("Pair", "一键配对")) {
                        pairDiscoveredWindows(device)
                    }
                    .buttonStyle(ObsidianButtonStyle(tone: .humanAccent))
                    .disabled(directEnrollment.isBusy)
                    .accessibilityIdentifier("discovered-windows-pair-\(device.companionDeviceId.prefix(8))")
                }
            }
        }
    }

    // MARK: - Collapsible Secondary Section: Manual Pairing Code Fallback

    private var manualCodeFallbackSection: some View {
        ObsidianCard(padding: 16) {
            VStack(alignment: .leading, spacing: 12) {
                Button {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        isManualSectionExpanded.toggle()
                    }
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: isManualSectionExpanded ? "chevron.down" : "chevron.right")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(palette.secondaryText)
                            .frame(width: 12)
                        Text(t("Manual Pairing Code (Relay / Cross-Subnet Fallback)",
                               "手动输入配对码（外部中继 / 跨网段备用）"))
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(palette.primaryText)
                        Spacer()
                        Text("jtswin:// · jtsmac:// · jts-pair://")
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(palette.mutedText)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("companion-manual-code-disclosure")

                if isManualSectionExpanded {
                    Rectangle().fill(palette.hairline).frame(height: 1)

                    Text(t("Use when multicast mDNS cannot cross VLANs/VPNs or when pairing a JTS Mac Companion (`jtsmac://pair/...`). Paste the invitation code below:",
                           "当跨网段 / VPN 组网无法转发局域网广播，或需要连接 JTS Mac Companion（`jtsmac://pair/...`）时，可在下方粘贴配对码："))
                        .font(.system(size: 12))
                        .foregroundStyle(palette.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)

                    ObsidianInputWell(
                        placeholder: "jtswin://pair/...  /  jtsmac://pair/...  /  jts-pair://enroll?...",
                        text: $invitationText,
                        monospaced: true,
                        isSecure: true,
                        isDisabled: directEnrollment.isBusy
                    )
                    .accessibilityIdentifier("unified-lan-invitation-field")

                    if !invitationText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && parsedInvitation == nil {
                        Label(t("Unrecognized or expired pairing invitation.", "无法识别或已过期的配对邀请码。"),
                              systemImage: "exclamationmark.triangle.fill")
                            .font(.system(size: 11.5))
                            .foregroundStyle(palette.rose)
                    }

                    if let parsedInvitation {
                        switch parsedInvitation {
                        case .windowsDirect(let invite):
                            windowsInvitationPreview(invite)
                        case .macDirect(let invite):
                            macInvitationPreview(invite)
                        case .relayAccessCode(let relayOrigin, let invitationID):
                            relayCodeRedirectPreview(relayOrigin: relayOrigin, invitationID: invitationID)
                        }
                    }
                }
            }
        }
    }

    private func windowsInvitationPreview(_ invite: DirectPairingInvitation) -> some View {
        ObsidianInsetWell(paddingHorizontal: 14, paddingVertical: 12, cornerRadius: 9) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    Image(systemName: "pc")
                        .font(.system(size: 17, weight: .medium))
                        .foregroundStyle(palette.humanAccent)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(invite.name)
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(palette.primaryText)
                        Text("\(invite.host):\(invite.port)")
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundStyle(palette.secondaryText)
                    }
                    Spacer()
                    ObsidianStatusPill(text: t("Windows · LAN Direct", "Windows · 局域网直连"), tone: .emerald, dot: true)
                }

                ObsidianCopyableValueWell(
                    label: t("Windows Pinned SPKI Fingerprint", "Windows 固定 SPKI 指纹"),
                    value: invite.companionDeviceId,
                    trailingSymbol: "checkmark.shield",
                    trailingTint: palette.emerald,
                    copyHelp: t("Copy Fingerprint", "复制指纹")
                )

                HStack {
                    Text(t("Sidebar Profile", "关联侧栏主机"))
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(palette.secondaryText)
                    Spacer()
                    Picker("", selection: $selectedWindowsTargetID) {
                        Text(t("Create new “\(invite.name)” profile automatically", "自动新建“\(invite.name)”Windows 桌面配置"))
                            .tag(UUID?.none)
                        ForEach(windowsTargets, id: \.targetID) { target in
                            Text(windowsTargetPickerLabel(target)).tag(Optional(target.targetID))
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 320)
                }

                HStack {
                    Text(t("Expires at ", "有效期至 ") + invite.expiresAt.formatted(date: .omitted, time: .shortened))
                        .font(.system(size: 11))
                        .foregroundStyle(palette.mutedText)
                    Spacer()
                    if directEnrollment.isBusy {
                        Button(t("Cancel", "取消")) { directEnrollment.cancel() }
                            .buttonStyle(ObsidianButtonStyle(tone: .danger))
                    } else {
                        Button(t("Pair & Connect", "配对并连接")) {
                            pairWindowsDirect(invite)
                        }
                        .buttonStyle(ObsidianButtonStyle(tone: .humanAccent))
                    }
                }
            }
        }
    }

    private func macInvitationPreview(_ invite: DesktopPairingInvitation) -> some View {
        ObsidianInsetWell(paddingHorizontal: 14, paddingVertical: 12, cornerRadius: 9) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    Image(systemName: "desktopcomputer")
                        .font(.system(size: 17, weight: .medium))
                        .foregroundStyle(palette.humanAccent)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(t("Mac Desktop Companion", "Mac 桌面 Companion"))
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(palette.primaryText)
                        Text("\(invite.host):\(invite.port)")
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundStyle(palette.secondaryText)
                    }
                    Spacer()
                    ObsidianStatusPill(text: t("macOS · LAN Direct", "macOS · 局域网直连"), tone: .human, dot: true)
                }

                Text(t("A matching Mac Desktop sidebar profile will be created or reused, and the pairing request will be sent to the target Mac for approval.",
                       "将自动新建或复用匹配的 Mac 桌面侧栏配置，并立即向对方 Mac 发起配对请求等待批准。"))
                    .font(.system(size: 12))
                    .foregroundStyle(palette.secondaryText)

                HStack {
                    Spacer()
                    Button(t("Add Mac & Pair", "添加 Mac 并配对")) {
                        pairMacDirect(invite)
                    }
                    .buttonStyle(ObsidianButtonStyle(tone: .humanAccent))
                }
            }
        }
    }

    private func relayCodeRedirectPreview(relayOrigin: String, invitationID: String) -> some View {
        ObsidianInsetWell(paddingHorizontal: 14, paddingVertical: 12, cornerRadius: 9) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: "network")
                        .foregroundStyle(palette.aiAccent)
                    Text(t("Relay Access Code Detected", "已识别公网中继接入码"))
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(palette.primaryText)
                    Spacer()
                    ObsidianStatusPill(text: String(invitationID.prefix(8)), tone: .ai)
                }
                Text(t("`jts-pair://enroll?...` codes (\(relayOrigin)) are generated on this Mac and pasted into Windows / Mac Companion. Open the Relay Access Code tab to track or create relay bindings.",
                       "`jts-pair://enroll?...` 接入码（\(relayOrigin)）由本机生成并粘贴到被控 Windows / Mac Companion 端使用。可前往「公网接入码」页查看绑定进度或新建接入码。"))
                    .font(.system(size: 11.5))
                    .foregroundStyle(palette.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Spacer()
                    Button(t("Open Relay Access Code Tab", "切换到「公网接入码」")) {
                        invitationText = ""
                        mode = .relayCode
                    }
                    .buttonStyle(ObsidianButtonStyle(tone: .aiAccent, compact: true))
                }
            }
        }
    }

    // MARK: - Pairing Actions

    private func windowsTargetPickerLabel(_ target: RemoteSession) -> String {
        let folder = target.folder.trimmingCharacters(in: .whitespacesAndNewlines)
        var tags: [String] = []
        if !folder.isEmpty { tags.append(folder) }
        if target.mcpEnabled { tags.append("MCP") }
        if boundTargetIDs.contains(target.targetID) { tags.append(t("Bound", "已绑定")) }
        return tags.isEmpty ? target.name : "\(target.name) (\(tags.joined(separator: " · ")))"
    }

    static func preferredWindowsTarget(in candidates: [RemoteSession],
                                       selectedTargetID: UUID?,
                                       boundTargetIDs: Set<UUID>,
                                       name: String,
                                       host: String) -> RemoteSession? {
        let rdpCandidates = candidates.filter { $0.connectionType == .rdp }
        if let selectedTargetID,
           let explicit = rdpCandidates.first(where: { $0.targetID == selectedTargetID }) {
            return explicit
        }
        let matching = rdpCandidates.filter {
            (!host.isEmpty && $0.host.caseInsensitiveCompare(host) == .orderedSame)
                || $0.name.caseInsensitiveCompare(name) == .orderedSame
        }
        guard !matching.isEmpty else { return nil }
        return matching.max { lhs, rhs in
            let lhsHost = !host.isEmpty && lhs.host.caseInsensitiveCompare(host) == .orderedSame
            let rhsHost = !host.isEmpty && rhs.host.caseInsensitiveCompare(host) == .orderedSame
            if lhsHost != rhsHost { return !lhsHost && rhsHost }
            let lhsBound = boundTargetIDs.contains(lhs.targetID)
            let rhsBound = boundTargetIDs.contains(rhs.targetID)
            if lhsBound != rhsBound { return !lhsBound && rhsBound }
            if lhs.mcpEnabled != rhs.mcpEnabled { return !lhs.mcpEnabled && rhs.mcpEnabled }
            if lhs.updatedAt != rhs.updatedAt { return lhs.updatedAt < rhs.updatedAt }
            return lhs.createdAt < rhs.createdAt
        }
    }

    private func selectedExistingWindowsTarget(fallbackHost: String) -> RemoteSession? {
        guard let selectedWindowsTargetID,
              let existing = windowsTargets.first(where: { $0.targetID == selectedWindowsTargetID }) else {
            return nil
        }
        if existing.host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            existing.host = fallbackHost
            try? modelContext.save()
        }
        return existing
    }

    private func pairDiscoveredWindows(_ discovered: DiscoveredWindowsCompanion) {
        if let explicitTarget = selectedExistingWindowsTarget(fallbackHost: discovered.host) {
            let expectedBinding = explicitTarget.mcpGrantTargetBinding
            directEnrollment.startDiscoveryPairing(
                target: discovered,
                targetID: explicitTarget.targetID,
                targetBinding: expectedBinding,
                authorize: {
                    guard explicitTarget.connectionType == .rdp,
                          explicitTarget.mcpGrantTargetBinding == expectedBinding else {
                        throw CompanionTargetRouteError.changed
                    }
                }
            )
        } else {
            directEnrollment.startDiscoveryPairing(
                target: discovered,
                resolveTargetOnBound: { deviceID, invitation, grantBundle in
                    guard let savedDevice = model.snapshot?.devices.first(where: { $0.id == deviceID }) else {
                        return nil
                    }
                    let session = try await CompanionWorkspaceLauncher.ensureCompanionSession(
                        for: savedDevice,
                        fallbackHost: invitation.host,
                        bundle: grantBundle,
                        in: modelContext,
                        sessions: sessions,
                        devices: model
                    )
                    NotificationCenter.default.post(
                        name: .jtsSelectCompanionSession,
                        object: session.targetID,
                        userInfo: ["targetId": session.targetID.uuidString.lowercased()]
                    )
                    return (session.targetID, session.mcpGrantTargetBinding)
                }
            )
        }
    }

    private func pairWindowsDirect(_ invite: DirectPairingInvitation) {
        if let explicitTarget = selectedExistingWindowsTarget(fallbackHost: invite.host) {
            let expectedBinding = explicitTarget.mcpGrantTargetBinding
            directEnrollment.startPairing(
                invitation: invite,
                isDiscovery: false,
                targetID: explicitTarget.targetID,
                targetBinding: expectedBinding,
                authorize: {
                    guard explicitTarget.connectionType == .rdp,
                          explicitTarget.mcpGrantTargetBinding == expectedBinding else {
                        throw CompanionTargetRouteError.changed
                    }
                }
            )
        } else {
            directEnrollment.startPairing(
                invitation: invite,
                isDiscovery: false,
                resolveTargetOnBound: { deviceID, invitation, grantBundle in
                    guard let savedDevice = model.snapshot?.devices.first(where: { $0.id == deviceID }) else {
                        return nil
                    }
                    let session = try await CompanionWorkspaceLauncher.ensureCompanionSession(
                        for: savedDevice,
                        fallbackHost: invitation.host,
                        bundle: grantBundle,
                        in: modelContext,
                        sessions: sessions,
                        devices: model
                    )
                    NotificationCenter.default.post(
                        name: .jtsSelectCompanionSession,
                        object: session.targetID,
                        userInfo: ["targetId": session.targetID.uuidString.lowercased()]
                    )
                    return (session.targetID, session.mcpGrantTargetBinding)
                }
            )
        }
    }

    private func openPairedWindowsWorkspace(deviceID: UUID) {
        let inviteHost = directEnrollment.activeInvitation?.host
        let bundle = directEnrollment.lastBoundGrantBundle
        let explicitTargetID = directEnrollment.lastBoundTargetID ?? selectedWindowsTargetID
        Task { @MainActor in
            await model.refresh()
            if let device = model.snapshot?.devices.first(where: { $0.id == deviceID && $0.revokedAt == nil }) {
                _ = try? await CompanionWorkspaceLauncher.openCompanionWorkspace(
                    for: device,
                    explicitTargetID: explicitTargetID,
                    fallbackHost: inviteHost,
                    bundle: bundle,
                    in: modelContext,
                    sessions: sessions,
                    devices: model,
                    openDesktopWindow: true,
                    connectDesktopImmediately: true
                )
            }
            discoveryBrowser.stop()
            directEnrollment.reset()
            dismiss()
        }
    }

    private func pairMacDirect(_ invite: DesktopPairingInvitation) {
        let existing = sessions.first {
            $0.connectionType == .macDesktop &&
            $0.host.caseInsensitiveCompare(invite.host) == .orderedSame &&
            $0.port == Int(invite.port)
        }
        let session: RemoteSession
        if let existing {
            session = existing
        } else {
            let created = RemoteSession(name: "Mac (\(invite.host))", host: invite.host, port: Int(invite.port), connectionType: .macDesktop)
            modelContext.insert(created)
            try? modelContext.save()
            session = created
        }
        let workspace = ApplicationWorkspaceRuntime.shared.macDesktops.workspace(for: session.persistentModelID)
        workspace.prepare(for: session)
        workspace.invitationCode = invitationText.trimmingCharacters(in: .whitespacesAndNewlines)
        workspace.connect(session: session, persistEndpoint: { try modelContext.save() })
        macHandedOffNotice = t("Pairing request sent to \(invite.host):\(invite.port). Open “\(session.name)” in the main window and approve on that Mac.",
                               "已向 \(invite.host):\(invite.port) 发起配对请求。请在对方 Mac 批准，并在主窗口打开“\(session.name)”。")
        invitationText = ""
    }
}
#endif
