#if ENABLE_RDP_2
import SwiftData
import SwiftUI

struct MacDesktopPanel: View {
    @Environment(\.appLanguage) private var language
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.modelContext) private var modelContext
    @Environment(\.scenePhase) private var scenePhase
    @Bindable var session: RemoteSession
    @ObservedObject var workspace: MacDesktopWorkspaceState
    @State private var hasInputFocus = false
    @State private var showsPairing = false

    private var palette: WorkspacePalette { WorkspacePalette(colorScheme: colorScheme) }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "display.2")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(palette.humanAccent)
                Text(workspace.hostName)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(palette.primaryText)
                    .lineLimit(1)
                ObsidianStatusPill(
                    text: workspace.status.title,
                    tone: workspace.isConnected ? .emerald : (workspace.isBusy ? .amber : .neutral),
                    dot: true
                )
                .accessibilityIdentifier("mac-desktop-status")

                Spacer(minLength: 8)

                if workspace.hasSavedPairing {
                    Toggle(language.localized("Auto Reconnect", "自动重连"), isOn: Binding(get: { workspace.autoReconnect }, set: workspace.setAutoReconnect))
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        .font(.system(size: 11.5))
                        .foregroundStyle(palette.secondaryText)
                        .accessibilityIdentifier("mac-desktop-auto-reconnect-toggle")
                }
                if workspace.isConnected {
                    Toggle(language.localized("Control", "控制"), isOn: $workspace.controlsEnabled)
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        .font(.system(size: 11.5))
                        .foregroundStyle(palette.secondaryText)
                        .disabled(!workspace.canControl)
                    Button(language.localized("Disconnect", "断开")) { workspace.disconnect() }
                        .buttonStyle(ObsidianButtonStyle(tone: .danger, compact: true))
                        .accessibilityIdentifier("mac-desktop-disconnect-button")
                } else if workspace.isBusy {
                    ProgressView().controlSize(.small)
                    Button(language.localized("Cancel", "取消")) { workspace.disconnect() }
                        .buttonStyle(ObsidianButtonStyle(tone: .neutral, compact: true))
                } else if workspace.hasSavedPairing {
                    Button {
                        connect()
                    } label: {
                        Label(language.localized("Connect Desktop", "连接桌面"), systemImage: "display.2")
                    }
                    .buttonStyle(ObsidianButtonStyle(tone: .humanAccent, compact: true))
                    .accessibilityIdentifier("mac-desktop-connect-button")
                }
                Button {
                    showsPairing.toggle()
                } label: {
                    Label(language.localized("Pairing", "配对"), systemImage: "link")
                }
                .buttonStyle(ObsidianButtonStyle(tone: .neutral, compact: true))
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .background(palette.topBarBackground)

            Rectangle().fill(palette.hairline).frame(height: 1)

            if let error = workspace.errorMessage {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(palette.rose)
                    Text(error)
                        .font(.system(size: 12))
                        .foregroundStyle(palette.rose)
                    Spacer()
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(palette.rosePillFill.opacity(0.45))
                .accessibilityIdentifier("mac-desktop-error")
                Rectangle().fill(palette.hairline).frame(height: 1)
            }
            if let notice = workspace.notice {
                Text(notice)
                    .font(.system(size: 11.5))
                    .foregroundStyle(palette.secondaryText)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .background(palette.subBarBackground)
            }

            if let image = workspace.image {
                if showsPairing {
                    MacDesktopPairingPanel(session: session, workspace: workspace)
                        .padding(16)
                        .background(palette.windowBackground)
                    Rectangle().fill(palette.hairline).frame(height: 1)
                }
                MacDesktopSurface(
                    image: image,
                    acceptsInput: workspace.acceptsInput,
                    onInput: workspace.send,
                    onRelease: workspace.releaseInput,
                    onFocusChange: { hasInputFocus = $0 }
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityIdentifier("mac-desktop-surface")
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        if workspace.isBusy || workspace.isConnected {
                            ObsidianCard(padding: 28) {
                                VStack(spacing: 12) {
                                    ProgressView()
                                    Text(waitingMessage)
                                        .font(.system(size: 13.5, weight: .medium))
                                        .foregroundStyle(palette.primaryText)
                                }
                                .frame(maxWidth: .infinity)
                            }
                        }
                        if showsPairing || (!workspace.hasSavedPairing && !workspace.isConnected) {
                            MacDesktopPairingPanel(session: session, workspace: workspace)
                        } else if workspace.hasSavedPairing && !workspace.isBusy && !workspace.isConnected {
                            ObsidianCard(padding: 22) {
                                HStack(spacing: 14) {
                                    Image(systemName: "checkmark.shield.fill")
                                        .font(.system(size: 24))
                                        .foregroundStyle(palette.emerald)
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(language.localized("LAN Direct Pairing Saved", "已保存局域网直连配对"))
                                            .font(.system(size: 14, weight: .semibold))
                                            .foregroundStyle(palette.primaryText)
                                        Text("\(session.host):\(session.port)")
                                            .font(.system(size: 12, design: .monospaced))
                                            .foregroundStyle(palette.secondaryText)
                                    }
                                    Spacer()
                                    Button {
                                        connect()
                                    } label: {
                                        Label(language.localized("Connect Desktop", "连接桌面"), systemImage: "display.2")
                                    }
                                    .buttonStyle(ObsidianButtonStyle(tone: .humanAccent))
                                }
                            }
                        }
                    }
                    .padding(24)
                    .frame(maxWidth: 920, alignment: .leading)
                    .frame(maxWidth: .infinity, alignment: .center)
                }
                .background(palette.windowBackground)
            }

            ObsidianFooterBar {
                Label(inputStatus, systemImage: hasInputFocus ? "keyboard" : "cursorarrow")
                Spacer()
                if workspace.frameSize.width > 0 {
                    Text("\(Int(workspace.frameSize.width)) × \(Int(workspace.frameSize.height))")
                        .font(.system(size: 11, design: .monospaced))
                }
                Label(language.localized("Encrypted LAN · TLS-PSK", "局域网加密直连 · TLS-PSK"), systemImage: "lock.shield")
            }
        }
        .background(palette.windowBackground)
        .onAppear { workspace.prepare(for: session) }
        .onChange(of: session.connectionKey) { _, _ in workspace.prepare(for: session) }
        .onChange(of: workspace.controlsEnabled) { _, enabled in if !enabled { workspace.releaseInput() } }
        .onChange(of: scenePhase) { _, phase in if phase != .active { workspace.releaseInput() } }
        .onDisappear { workspace.releaseInput() }
    }

    private var waitingMessage: String {
        switch workspace.status {
        case .awaitingApproval:
            return language.localized("Approve the request on the other Mac.", "请在对方 Mac 点击批准。")
        case .reconnecting:
            return language.localized("Waiting to reconnect to the other Mac…", "正在等待重连对方 Mac…")
        default:
            return language.localized("Waiting for the other Mac's desktop image…", "等待对方 Mac 的桌面画面…")
        }
    }

    private var inputStatus: String {
        if workspace.isConnected && !workspace.canControl {
            return language.localized(
                "View only · Grant Accessibility access on the other Mac to control it",
                "仅查看 · 在对方 Mac 授予辅助功能权限后可控制"
            )
        }
        if !workspace.controlsEnabled { return language.localized("View only", "仅查看桌面") }
        return hasInputFocus
            ? language.localized("Keyboard controls the other Mac · Control-Option-Esc releases it", "键盘正在控制对方 · Control Option Esc 释放")
            : language.localized("Click the desktop to control the other Mac", "点击桌面控制对方 Mac")
    }

    private func connect() { workspace.connect(session: session, persistEndpoint: { try modelContext.save() }) }
}

struct MacDesktopPairingPanel: View {
    @Environment(\.appLanguage) private var language
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.modelContext) private var modelContext
    @Bindable var session: RemoteSession
    @ObservedObject var workspace: MacDesktopWorkspaceState
    @State private var confirmsForget = false

    private var palette: WorkspacePalette { WorkspacePalette(colorScheme: colorScheme) }

    var body: some View {
        ObsidianCard(padding: 18) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Label(language.localized("Mac Desktop LAN Pairing", "Mac 桌面局域网直连配对"), systemImage: "link")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(palette.primaryText)
                    Spacer()
                    Button {
                        AppStoreReviewLinks.open(.companionReleases)
                    } label: {
                        Label(language.localized("Download Companion", "下载 Mac Companion"), systemImage: "arrow.down.circle")
                    }
                    .buttonStyle(ObsidianButtonStyle(tone: .neutral, compact: true))
                }

                Text(language.localized(
                    "In JTS Mac Companion on the other Mac, switch to “Embedded · LAN / VPN”, start sharing, and paste the jtsmac:// invitation below.",
                    "在对方 Mac 的 JTS Mac Companion 中切到「内嵌桌面 · 局域网/VPN」并开启共享，将 jtsmac:// 配对邀请粘贴到下方。"
                ))
                .font(.system(size: 12))
                .foregroundStyle(palette.secondaryText)
                .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: 10) {
                    ObsidianInputWell(
                        placeholder: language.localized("Paste the jtsmac:// pairing invitation", "粘贴 jtsmac:// 配对邀请"),
                        text: $workspace.invitationCode,
                        monospaced: true,
                        isSecure: true,
                        isDisabled: workspace.isBusy || workspace.isConnected,
                        onSubmit: connect
                    )
                    .accessibilityIdentifier("mac-desktop-invitation-field")

                    Button(language.localized("Pair and Connect", "配对并连接"), action: connect)
                        .buttonStyle(ObsidianButtonStyle(tone: .humanAccent))
                        .disabled(workspace.invitationCode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || workspace.isBusy || workspace.isConnected)
                        .accessibilityIdentifier("mac-desktop-pair-button")
                }

                HStack {
                    if workspace.hasSavedPairing {
                        ObsidianStatusPill(
                            text: language.localized("Device pairing saved", "已保存设备配对"),
                            tone: .emerald,
                            systemImage: "checkmark.shield.fill"
                        )
                        Spacer()
                        Button(language.localized("Forget Pairing", "忘记配对")) { confirmsForget = true }
                            .buttonStyle(ObsidianButtonStyle(tone: .danger, compact: true))
                            .disabled(workspace.isBusy && workspace.status != .reconnecting)
                    } else {
                        Text(language.localized(
                            "The invitation contains a temporary pairing key and expires in 5 minutes.",
                            "邀请包含临时配对密钥，5 分钟后自动过期，不会进入配置导出。"
                        ))
                        .font(.system(size: 11))
                        .foregroundStyle(palette.mutedText)
                    }
                }
            }
        }
        .onAppear { workspace.prepare(for: session) }
        .confirmationDialog(
            language.localized("Remove the pairing from this Mac?", "从此 Mac 移除配对？"),
            isPresented: $confirmsForget
        ) {
            Button(language.localized("Forget Pairing", "忘记配对"), role: .destructive) { workspace.forgetPairing(session: session) }
        } message: {
            Text(language.localized(
                "The current connection closes. Connecting again requires a new invitation and approval on the other Mac.",
                "当前连接将断开。之后连接需要对方 Mac 重新生成邀请并批准。"
            ))
        }
    }

    private func connect() { workspace.connect(session: session, persistEndpoint: { try modelContext.save() }) }
}

#endif
