#if ENABLE_RDP_2
import AppKit
import SwiftData
import SwiftUI
import RemoteDesktopCore
import JTSCompanionDevices
import JTSCompanionIPC

/// Unified Obsidian Slate modal for pairing ANY Companion device:
/// 1) LAN Direct Invitation — automatically detects `jtswin://pair/...` (Windows) or `jtsmac://pair/...` (Mac)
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
            case .lanInvitation: return language.localized("LAN Direct Invitation", "局域网直连邀请")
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
    @State private var selectedWindowsTargetID: UUID? = nil
    @State private var macHandedOffNotice: String?
    @State private var directEnrollment = CompanionDirectEnrollmentModel.shared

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
        sessions.filter { $0.connectionType == .rdp }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    var body: some View {
        VStack(spacing: 0) {
            ObsidianWindowHeader(
                title: t("Pair Companion Device", "配对 Companion 设备"),
                systemImage: "link.badge.plus",
                subtitle: t("Supports Windows and Mac Companions over LAN Direct or Relay", "支持 Windows 与 Mac Companion（局域网直连或公网中继）")
            ) {
                Button(t("Close", "关闭")) {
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
                    lanInvitationBody
                case .relayCode:
                    CompanionEnrollmentView(language: language, embedded: true)
                case .publicBundle:
                    CompanionAddDeviceView(model: model, language: language, embedded: true)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: 660, height: 560)
        .background(palette.windowBackground)
        .environment(\.appLanguage, language)
    }

    private var lanInvitationBody: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                ObsidianCard(padding: 16) {
                    VStack(alignment: .leading, spacing: 10) {
                        ObsidianSectionHeader(title: t("Paste Invitation Code", "粘贴局域网配对邀请"))
                        Text(t("Paste a jtswin://pair/... code from Windows Companion or a jtsmac://pair/... code from JTS Mac Companion. Platform and endpoint are detected automatically.",
                               "粘贴 Windows Companion 生成的 jtswin://pair/... 或 JTS Mac Companion 生成的 jtsmac://pair/...，系统将自动识别平台与局域网地址。"))
                            .font(.system(size: 12))
                            .foregroundStyle(palette.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)

                        ObsidianInputWell(
                            placeholder: "jtswin://pair/...  /  jtsmac://pair/...",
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
                    }
                }

                if let parsedInvitation {
                    switch parsedInvitation {
                    case .windowsDirect(let invite):
                        windowsInvitationPreview(invite)
                    case .macDirect(let invite):
                        macInvitationPreview(invite)
                    }
                }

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

    private func windowsInvitationPreview(_ invite: DirectPairingInvitation) -> some View {
        ObsidianCard(padding: 16) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 10) {
                    Image(systemName: "pc")
                        .font(.system(size: 18, weight: .medium))
                        .foregroundStyle(palette.humanAccent)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(invite.name)
                            .font(.system(size: 14, weight: .semibold))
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
                            Text(target.name).tag(Optional(target.targetID))
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 320)
                }

                HStack {
                    directStatusBadge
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
        ObsidianCard(padding: 16) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 10) {
                    Image(systemName: "desktopcomputer")
                        .font(.system(size: 18, weight: .medium))
                        .foregroundStyle(palette.humanAccent)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(t("Mac Desktop Companion", "Mac 桌面 Companion"))
                            .font(.system(size: 14, weight: .semibold))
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

    @ViewBuilder
    private var directStatusBadge: some View {
        switch directEnrollment.phase {
        case .idle:
            Text(t("Expires at ", "有效期至 ") + (parsedInvitation.flatMap {
                if case .windowsDirect(let inv) = $0 { return inv.expiresAt.formatted(date: .omitted, time: .shortened) }
                return nil
            } ?? ""))
                .font(.system(size: 11))
                .foregroundStyle(palette.mutedText)
        case .requesting:
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text(t("Connecting over pinned TLS…", "正在建立固定指纹 TLS…")).font(.system(size: 11.5)).foregroundStyle(palette.secondaryText)
            }
        case .awaitingApproval:
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text(t("Waiting for approval on Windows…", "等待 Windows 端点击批准…")).font(.system(size: 11.5, weight: .medium)).foregroundStyle(palette.amber)
            }
        case .verifyingControl:
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text(t("Verifying control channel…", "正在验证控制通道…")).font(.system(size: 11.5)).foregroundStyle(palette.emerald)
            }
        case .complete:
            ObsidianStatusPill(text: t("Paired & Connected", "已配对并连接"), tone: .emerald, systemImage: "checkmark.circle.fill")
        case .rejected:
            ObsidianStatusPill(text: t("Rejected on Windows", "Windows 已拒绝"), tone: .rose)
        case .expired:
            ObsidianStatusPill(text: t("Invitation Expired", "邀请已过期"), tone: .amber)
        case .failed(let code):
            Text(code).font(.system(size: 11, design: .monospaced)).foregroundStyle(palette.rose)
        }
    }

    private func pairWindowsDirect(_ invite: DirectPairingInvitation) {
        let target: RemoteSession
        if let selectedWindowsTargetID, let existing = windowsTargets.first(where: { $0.targetID == selectedWindowsTargetID }) {
            target = existing
        } else {
            let created = RemoteSession(name: invite.name, host: invite.host, username: "Administrator", port: 3389, connectionType: .rdp)
            modelContext.insert(created)
            try? modelContext.save()
            target = created
        }
        let expectedBinding = target.mcpGrantTargetBinding
        directEnrollment.startPairing(
            invitation: invite,
            targetID: target.targetID,
            targetBinding: expectedBinding,
            authorize: {
                guard target.connectionType == .rdp, target.mcpGrantTargetBinding == expectedBinding else {
                    throw CompanionTargetRouteError.changed
                }
            }
        )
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
