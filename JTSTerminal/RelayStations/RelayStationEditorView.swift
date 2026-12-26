#if ENABLE_RDP_2
import SwiftUI
import JTSCompanionDevices

struct RelayStationEditorView: View {
    let model: RelayStationsModel
    let station: RelayStation?
    let language: AppLanguage
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @State private var name: String
    @State private var relayURL: String
    @State private var submitted = false
    @State private var testing = false
    @FocusState private var focusedField: Field?

    private enum Field: Hashable { case name, address }
    private var palette: WorkspacePalette { WorkspacePalette(colorScheme: colorScheme) }
    private var normalizedName: String? { try? RelayStationRegistry.normalizedName(name) }
    private var normalizedOrigin: String? { try? RelayStationRegistry.normalizedOrigin(relayURL) }
    private var changesOrigin: Bool { normalizedOrigin != nil && normalizedOrigin != station?.relayURL }
    private var affectedDevices: [CompanionSavedDevice] {
        guard let station, changesOrigin else { return [] }
        return model.affectedDevices(origin: station.relayURL)
    }
    private var duplicateOrigin: Bool {
        guard station == nil, let normalizedOrigin else { return false }
        return model.stations.contains { $0.id != station?.id && $0.relayURL == normalizedOrigin }
    }
    private var canSave: Bool {
        normalizedName != nil && normalizedOrigin != nil && !duplicateOrigin && !model.busy
    }
    private func t(_ en: String, _ zh: String) -> String { language.localized(en, zh) }

    init(model: RelayStationsModel, station: RelayStation? = nil, language: AppLanguage) {
        self.model = model
        self.station = station
        self.language = language
        _name = State(initialValue: station?.name ?? "")
        _relayURL = State(initialValue: station?.relayURL ?? "")
    }

    var body: some View {
        VStack(spacing: 0) {
            ObsidianWindowHeader(
                title: station == nil ? t("Add Relay Station", "添加中转站") : t("Edit Relay Station", "编辑中转站"),
                systemImage: "point.3.connected.trianglepath.dotted",
                subtitle: t("Configure an HTTPS relay origin for cross-network Companions", "配置用于跨网 Companion 连接的 HTTPS 中转站地址")
            ) {
                EmptyView()
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    fieldsCard

                    if !affectedDevices.isEmpty {
                        migrationCard
                    }

                    if let origin = normalizedOrigin {
                        ObsidianCard(padding: 16) {
                            VStack(alignment: .leading, spacing: 10) {
                                HStack {
                                    ObsidianSectionHeader(title: t("Service Connectivity", "服务连通性"))
                                    Spacer()
                                    Button {
                                        testing = true
                                        Task {
                                            _ = await model.check(origin: origin)
                                            testing = false
                                        }
                                    } label: {
                                        Label(t("Test Connection", "测试连通性"), systemImage: "wave.3.right")
                                    }
                                    .buttonStyle(ObsidianButtonStyle(tone: .neutral, compact: true))
                                    .disabled(model.busy)
                                    .accessibilityIdentifier("relay-editor-test")
                                }

                                RelayStationProbeStatusView(
                                    result: model.probes[origin],
                                    errorCode: model.probeErrors[origin],
                                    language: language
                                )

                                Text(t("A connection test checks the relay service only. Device identity and access are verified separately.",
                                       "连通性测试仅检查中转服务。设备身份与访问权限需单独验证。"))
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(palette.mutedText)
                            }
                        }
                    } else {
                        Text(t("A connection test checks the relay service only. Device identity and access are verified separately.",
                               "连通性测试仅检查中转服务。设备身份与访问权限需单独验证。"))
                            .font(.system(size: 11.5))
                            .foregroundStyle(palette.mutedText)
                    }

                    if submitted, let code = model.errorCode {
                        HStack(spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(palette.rose)
                            Text(RelayStationMessage.text(code, language: language))
                                .font(.system(size: 12))
                                .foregroundStyle(palette.rose)
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(palette.rosePillFill)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .stroke(palette.rosePillBorder, lineWidth: 1)
                        )
                        .accessibilityIdentifier("relay-editor-error")
                    }
                }
                .padding(18)
            }

            ObsidianFooterBar {
                if model.busy {
                    ProgressView().controlSize(.small)
                    Text(testing ? t("Testing connection…", "正在测试连通性…") :
                            changesOrigin ? t("Verifying relay…", "正在验证中转站…") : t("Saving…", "正在保存…"))
                        .font(.system(size: 11.5))
                        .foregroundStyle(palette.secondaryText)
                }
                Spacer()
                Button(t("Cancel", "取消")) { dismiss() }
                    .buttonStyle(ObsidianButtonStyle(tone: .neutral))
                    .keyboardShortcut(.cancelAction)
                    .disabled(model.busy)
                    .accessibilityIdentifier("relay-editor-cancel")
                Button(changesOrigin ? t("Verify and Save", "验证并保存") : t("Save", "保存")) {
                    submitted = true
                    Task {
                        if await model.save(id: station?.id, name: name, relayURL: relayURL) { dismiss() }
                    }
                }
                .buttonStyle(ObsidianButtonStyle(tone: .humanAccent))
                .keyboardShortcut(.defaultAction)
                .disabled(!canSave)
                .accessibilityIdentifier("relay-editor-save")
            }
        }
        .frame(width: 580)
        .frame(minHeight: 360, maxHeight: 580)
        .background(palette.windowBackground)
        .accessibilityIdentifier("relay-station-editor")
        .interactiveDismissDisabled(model.busy)
        .onAppear { focusedField = station == nil ? .name : .address }
    }

    private var fieldsCard: some View {
        ObsidianCard(padding: 16) {
            VStack(alignment: .leading, spacing: 14) {
                ObsidianSectionHeader(title: t("Station Details", "中转站详情"))

                VStack(alignment: .leading, spacing: 6) {
                    Text(t("Name", "名称"))
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(palette.secondaryText)
                    ObsidianInsetWell(paddingHorizontal: 10, paddingVertical: 7, isFocused: focusedField == .name) {
                        TextField(t("My relay", "我的中转站"), text: $name)
                            .textFieldStyle(.plain)
                            .font(.system(size: 12.5))
                            .foregroundStyle(palette.primaryText)
                            .focused($focusedField, equals: .name)
                            .disabled(model.busy)
                            .accessibilityIdentifier("relay-editor-name")
                    }
                    if !name.isEmpty && normalizedName == nil {
                        Text(t("The name is too long or contains unsupported characters. Use a shorter, plain-text name.",
                               "名称过长或包含不支持的字符，请使用较短的普通文本名称。"))
                            .font(.system(size: 11.5))
                            .foregroundStyle(palette.rose)
                    }
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text(t("HTTPS Address", "HTTPS 地址"))
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(palette.secondaryText)
                    ObsidianInsetWell(paddingHorizontal: 10, paddingVertical: 7, isFocused: focusedField == .address) {
                        TextField("https://relay.example.com:8443", text: $relayURL)
                            .textFieldStyle(.plain)
                            .font(.system(size: 12.5, design: .monospaced))
                            .foregroundStyle(palette.primaryText)
                            .focused($focusedField, equals: .address)
                            .disabled(model.busy)
                            .autocorrectionDisabled()
                            .accessibilityIdentifier("relay-editor-address")
                    }
                    Text(t("Use https:// followed by the host and optional port, without a path, username or query.",
                           "填写 https:// 开头的主机地址，可包含端口，不要添加路径、用户名或查询参数。"))
                        .font(.system(size: 11.5))
                        .foregroundStyle(palette.mutedText)
                    if !relayURL.isEmpty && normalizedOrigin == nil {
                        Text(t("Enter a valid HTTPS relay address.", "请输入有效的 HTTPS 中转站地址。"))
                            .font(.system(size: 11.5))
                            .foregroundStyle(palette.rose)
                    } else if duplicateOrigin {
                        Text(t("This address is already saved. Edit the existing relay station instead.",
                               "此地址已保存，请编辑已有中转站。"))
                            .font(.system(size: 11.5))
                            .foregroundStyle(palette.rose)
                    }
                }
            }
        }
    }

    private var migrationCard: some View {
        ObsidianCard(padding: 16) {
            VStack(alignment: .leading, spacing: 10) {
                ObsidianSectionHeader(title: t("Devices to Update (\(affectedDevices.count))", "将更新的设备（\(affectedDevices.count)）"))
                ObsidianInsetWell(paddingHorizontal: 10, paddingVertical: 8) {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(affectedDevices) { device in
                                HStack(spacing: 8) {
                                    Image(systemName: "desktopcomputer")
                                        .font(.system(size: 12))
                                        .foregroundStyle(palette.humanAccent)
                                    Text(device.name)
                                        .font(.system(size: 12.5, weight: .medium))
                                        .foregroundStyle(palette.primaryText)
                                    Spacer()
                                }
                            }
                        }
                    }
                    .frame(height: min(CGFloat(affectedDevices.count) * 26, 104))
                }
                Text(t("Each device identity will be verified through the new relay before its saved address changes. Reconnect these devices after saving.",
                       "会先通过新中转站验证每台设备的身份，再更改已保存的地址。保存后请重新连接这些设备。"))
                    .font(.system(size: 11.5))
                    .foregroundStyle(palette.secondaryText)
            }
        }
        .accessibilityIdentifier("relay-editor-affected-devices")
    }
}
#endif
