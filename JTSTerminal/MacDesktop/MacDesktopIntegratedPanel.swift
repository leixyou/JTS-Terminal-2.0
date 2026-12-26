#if ENABLE_RDP_2
import AppKit
import SwiftUI
import SwiftData
import JTSCompanionDevices
import JTSRelayEnrollment

struct MacDesktopIntegratedPanel: View {
    private enum MacMode: Int, CaseIterable, Identifiable {
        case lanDirect = 0
        case relayScreenSharing = 1
        var id: Int { rawValue }
        func title(language: AppLanguage) -> String {
            switch self {
            case .lanDirect:
                return language.localized("Companion · LAN Direct", "Companion · 局域网直连")
            case .relayScreenSharing:
                return language.localized("Screen Sharing · Relay", "屏幕共享 · 公网中继")
            }
        }
    }

    @Environment(\.appLanguage) private var language
    @Environment(\.colorScheme) private var colorScheme
    let session: RemoteSession
    @State private var mode: MacMode = .lanDirect

    private var palette: WorkspacePalette { WorkspacePalette(colorScheme: colorScheme) }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Spacer(minLength: 8)
                WorkspaceSegmentedControl(
                    options: MacMode.allCases,
                    selection: $mode,
                    title: { $0.title(language: language) },
                    accent: palette.humanAccent
                )
                Spacer(minLength: 8)
            }
            .padding(.vertical, 9)
            .padding(.horizontal, 16)
            .background(palette.subBarBackground)

            Rectangle().fill(palette.hairline).frame(height: 1)

            if mode == .lanDirect {
                MacDesktopPanel(session: session, workspace: ApplicationWorkspaceRuntime.shared.macDesktops.workspace(for: session.persistentModelID))
                    .id(session.mcpGrantTargetBinding)
            } else {
                MacNativeScreenSharingPanel(session: session)
                    .id(session.mcpGrantTargetBinding)
            }
        }
        .background(palette.windowBackground)
        .onChange(of: session.mcpGrantTargetBinding) { _, _ in
            MacSystemScreenSharingStore.shared.state(for: session.targetID).stop()
        }
    }
}

private struct MacNativeScreenSharingPanel: View {
    @Environment(\.appLanguage) private var language
    @Environment(\.colorScheme) private var colorScheme
    let session: RemoteSession
    @StateObject private var state: MacSystemScreenSharingState
    @ObservedObject private var enrollment = NativeScreenSharingEnrollmentModel.shared
    @State private var relayURL = ""
    @State private var selected: String?
    @State private var paired = false

    private var palette: WorkspacePalette { WorkspacePalette(colorScheme: colorScheme) }

    init(session: RemoteSession) {
        self.session = session
        _state = StateObject(wrappedValue: MacSystemScreenSharingStore.shared.state(for: session.targetID))
    }

    private var record: CompanionEnrollmentRecord? {
        enrollment.records.first { $0.id == selected && $0.targetID == session.targetID && $0.targetBinding == session.mcpGrantTargetBinding }
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    HStack(alignment: .center, spacing: 14) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(palette.cardBackground)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .stroke(palette.hairline, lineWidth: 1)
                                )
                            Image(systemName: "display.2")
                                .font(.system(size: 22, weight: .medium))
                                .foregroundStyle(palette.aiAccent)
                        }
                        .frame(width: 50, height: 50)

                        VStack(alignment: .leading, spacing: 5) {
                            HStack(spacing: 8) {
                                Text(language.localized("System Screen Sharing", "系统屏幕共享"))
                                    .font(.system(size: 19, weight: .semibold))
                                    .foregroundStyle(palette.primaryText)
                                ObsidianStatusPill(
                                    text: paired
                                        ? language.localized("Relay Paired", "公网已配对")
                                        : language.localized("Not Paired", "未配对"),
                                    tone: paired ? .emerald : .neutral,
                                    dot: true
                                )
                            }
                            Text(state.status)
                                .font(.system(size: 12))
                                .foregroundStyle(palette.secondaryText)
                                .accessibilityIdentifier("mac-native-sharing-status")
                        }

                        Spacer(minLength: 12)

                        HStack(spacing: 8) {
                            Button(language.localized("Open Screen Sharing", "打开系统屏幕共享")) {
                                let authorize = ownerCheck
                                state.connect(targetBinding: session.mcpGrantTargetBinding) { try authorize() }
                            }
                            .buttonStyle(ObsidianButtonStyle(tone: .humanAccent))
                            .disabled(!paired || state.active)

                            if state.active {
                                Button(language.localized("Disconnect", "断开")) { state.stop() }
                                    .buttonStyle(ObsidianButtonStyle(tone: .danger))
                            }
                        }
                    }

                    ObsidianCard(padding: 18) {
                        VStack(alignment: .leading, spacing: 14) {
                            Text(language.localized(
                                "On the remote Mac, turn on System Settings → General → Sharing → Screen Sharing, then enter the access code in JTS Mac Companion and confirm the pairing. The connection opens in macOS Screen Sharing (standard mode).",
                                "在被控 Mac 开启系统设置 → 通用 → 共享 → 屏幕共享，再用 JTS Mac Companion 接收接入码并确认配对。连接将在系统屏幕共享窗口中打开（标准模式）。"
                            ))
                            .font(.system(size: 12))
                            .foregroundStyle(palette.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)

                            RelayStationPicker(origin: $relayURL, language: language)
                                .disabled(enrollment.busy || state.active)

                            HStack(spacing: 10) {
                                Button(language.localized("Create Access Code", "生成接入码")) {
                                    Task {
                                        do {
                                            selected = try await enrollment.create(relayURL: relayURL, targetID: session.targetID,
                                                targetBinding: session.mcpGrantTargetBinding, authorize: ownerCheck).id
                                        } catch { enrollment.present(error) }
                                    }
                                }
                                .buttonStyle(ObsidianButtonStyle(tone: .aiAccent))
                                .disabled(enrollment.busy || relayURL.isEmpty || state.active)

                                Button {
                                    AppStoreReviewLinks.open(.companionReleases)
                                } label: {
                                    Label(language.localized("Download JTS Mac Companion", "下载 JTS Mac Companion"),
                                          systemImage: "arrow.down.circle")
                                }
                                .buttonStyle(ObsidianButtonStyle(tone: .neutral))
                            }

                            if let record {
                                Rectangle().fill(palette.hairline).frame(height: 1)
                                HStack(spacing: 8) {
                                    ObsidianStatusPill(
                                        text: pairingStatus(record.state),
                                        tone: ["bound", "complete"].contains(record.state) ? .emerald : .human,
                                        dot: true
                                    )
                                    .accessibilityIdentifier("mac-native-sharing-pairing-status")
                                    Spacer()
                                    if !["complete", "cancelled", "expired"].contains(record.state) {
                                        Button(language.localized("Cancel Access Code", "取消接入码")) {
                                            Task {
                                                do { _ = try await enrollment.cancel(id: record.id, authorize: ownerCheck) }
                                                catch { enrollment.present(error) }
                                            }
                                        }
                                        .buttonStyle(ObsidianButtonStyle(tone: .danger, compact: true))
                                        .disabled(enrollment.busy)
                                    }
                                }
                                if !["complete", "cancelled", "expired"].contains(record.state) {
                                    ObsidianCopyableValueWell(
                                        label: language.localized("One-use Access Code", "一次性接入码"),
                                        value: record.attempt.code,
                                        copyHelp: language.localized("Copy Access Code", "复制接入码")
                                    )
                                }
                            }

                            if let error = enrollment.errorCode {
                                Label(error, systemImage: "exclamationmark.triangle")
                                    .font(.system(size: 12))
                                    .foregroundStyle(palette.rose)
                            }
                        }
                    }

                    ObsidianCard(padding: 16) {
                        Toggle(language.localized("Reconnect automatically after interruptions", "连接中断后自动重连"), isOn: $state.autoReconnect)
                            .font(.system(size: 12.5))
                            .foregroundStyle(palette.primaryText)
                    }
                }
                .padding(24)
                .frame(maxWidth: 920, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .center)
            }

            ObsidianFooterBar {
                Label(language.localized("Pinned mTLS Byte Bridge · 127.0.0.1:5900 Only", "双向固定 mTLS 桥接 · 仅限 127.0.0.1:5900"),
                      systemImage: "lock.shield")
                Spacer()
                Text(language.localized("Isolated from SSH / Windows / MCP permissions", "与 SSH / Windows / MCP 权限严格隔离"))
            }
        }
        .background(palette.windowBackground)
        .onChange(of: session.mcpGrantTargetBinding) { _, _ in state.stop() }
        .task(id: session.mcpGrantTargetBinding) {
            paired = false; selected = nil
            do {
                try await enrollment.refresh()
                selected = enrollment.records.last(where: { $0.targetID == session.targetID && $0.targetBinding == session.mcpGrantTargetBinding })?.id
            } catch { enrollment.present(error) }
            while !Task.isCancelled {
                if let record, !["complete", "cancelled", "expired"].contains(record.state), !enrollment.busy {
                    do {
                        _ = try await enrollment.advance(id: record.id, targetID: session.targetID,
                            targetBinding: session.mcpGrantTargetBinding, authorize: ownerCheck)
                    } catch { if !Task.isCancelled { enrollment.present(error) } }
                }
                paired = false
                if let route = try? await CompanionTargetRouteStore.shared.binding(targetID: session.targetID,
                    targetBinding: session.mcpGrantTargetBinding), let grant = route.rdpGrantID {
                    paired = (try? await CompanionDevicesModel.shared.relayConfiguration(deviceID: route.deviceID, grantID: grant)) != nil
                }
                do { try await Task.sleep(for: .seconds(3)) } catch { return }
            }
        }
    }

    private func pairingStatus(_ state: String) -> String {
        switch state {
        case "creating": return language.localized("Creating access code", "正在创建接入码")
        case "pending": return language.localized("Waiting for the Mac to enter the access code", "等待 Mac 输入接入码")
        case "claimed": return language.localized("Completing pairing", "正在完成配对")
        case "bound": return language.localized("Mac bound · verifying", "Mac 已绑定 · 正在验证")
        case "complete": return language.localized("Mac paired", "Mac 已配对")
        case "confirmationRequired": return language.localized("Update JTS Mac Companion and create a new code", "请更新 JTS Mac Companion 后重新生成接入码")
        case "cancelled": return language.localized("Access code cancelled", "接入码已取消")
        case "expired": return language.localized("Access code expired", "接入码已过期")
        default: return language.localized("Pairing status unknown", "配对状态未知")
        }
    }

    private var ownerCheck: @MainActor @Sendable () throws -> Void {
        let expected = session.mcpGrantTargetBinding
        return { guard session.connectionType == .macDesktop, session.mcpGrantTargetBinding == expected else { throw CompanionTargetRouteError.changed } }
    }
}
#endif
