#if ENABLE_RDP_2
import SwiftUI
import JTSCompanionDevices

struct RelayStationDetailsView: View {
    let model: RelayStationsModel
    let station: RelayStation
    let language: AppLanguage
    let edit: () -> Void
    let remove: () -> Void
    @Environment(\.colorScheme) private var colorScheme

    private var palette: WorkspacePalette { WorkspacePalette(colorScheme: colorScheme) }
    private var devices: [CompanionSavedDevice] { model.affectedDevices(origin: station.relayURL) }
    private var isDefault: Bool { model.defaultStationID == station.id }
    private func t(_ en: String, _ zh: String) -> String { language.localized(en, zh) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .center, spacing: 10) {
                    Text(station.name)
                        .font(.system(size: 20, weight: .bold))
                        .foregroundStyle(palette.primaryText)
                        .textSelection(.enabled)
                    Spacer()
                    Button(t("Edit…", "编辑…"), action: edit)
                        .buttonStyle(ObsidianButtonStyle(tone: .neutral, compact: true))
                        .disabled(model.busy)
                        .accessibilityIdentifier("relay-station-edit")

                    Button(action: remove) {
                        Label(t("Delete", "删除"), systemImage: "trash")
                    }
                    .buttonStyle(ObsidianButtonStyle(tone: .danger, compact: true))
                    .disabled(model.busy || !devices.isEmpty)
                    .accessibilityIdentifier("relay-station-delete")
                }

                // Endpoint & Default Card
                ObsidianCard(padding: 16) {
                    VStack(alignment: .leading, spacing: 12) {
                        ObsidianSectionHeader(title: t("Endpoint & Default", "地址与默认设置"))

                        ObsidianCopyableValueWell(
                            label: t("HTTPS Address", "HTTPS 地址"),
                            value: station.relayURL,
                            copyHelp: t("Copy Address", "复制地址")
                        )
                        .accessibilityIdentifier("relay-station-address")

                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(t("Default Relay Station", "设为新设备默认中转站"))
                                    .font(.system(size: 12.5, weight: .medium))
                                    .foregroundStyle(palette.primaryText)
                                Text(t("Preselects this relay for new devices; existing devices keep their current relay.",
                                       "仅用于添加新设备时预选中转站，已有设备继续使用各自的中转站。"))
                                    .font(.system(size: 11))
                                    .foregroundStyle(palette.mutedText)
                            }
                            Spacer()
                            Toggle("", isOn: Binding(
                                get: { isDefault },
                                set: { enabled in Task { await model.setDefault(id: enabled ? station.id : nil) } }
                            ))
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .disabled(model.busy)
                            .accessibilityIdentifier("relay-station-default")
                        }
                    }
                }

                // Connectivity Card
                ObsidianCard(padding: 16) {
                    VStack(alignment: .leading, spacing: 12) {
                        ObsidianSectionHeader(title: t("Connectivity", "连通性"))
                        HStack(spacing: 12) {
                            Button(t("Test Connection", "测试连通性")) {
                                Task { _ = await model.check(origin: station.relayURL) }
                            }
                            .buttonStyle(ObsidianButtonStyle(tone: .neutral, compact: true))
                            .disabled(model.busy)
                            .accessibilityIdentifier("relay-station-test")

                            Spacer()

                            RelayStationProbeStatusView(
                                result: model.probes[station.relayURL],
                                errorCode: model.probeErrors[station.relayURL],
                                language: language
                            )
                        }
                    }
                }

                // Associated Devices Card
                ObsidianCard(padding: 16) {
                    VStack(alignment: .leading, spacing: 10) {
                        ObsidianSectionHeader(title: t("Associated Devices (\(devices.count))", "关联设备 (\(devices.count))"))
                        if devices.isEmpty {
                            Text(t("No saved devices use this relay.", "暂无设备使用此中转站。"))
                                .font(.system(size: 12))
                                .foregroundStyle(palette.mutedText)
                        } else {
                            VStack(spacing: 0) {
                                ForEach(Array(devices.enumerated()), id: \.element.id) { idx, device in
                                    if idx > 0 { Rectangle().fill(palette.hairline).frame(height: 1) }
                                    HStack(spacing: 10) {
                                        Image(systemName: "pc")
                                            .font(.system(size: 13))
                                            .foregroundStyle(palette.humanAccent)
                                        Text(device.name)
                                            .font(.system(size: 12.5, weight: .medium))
                                            .foregroundStyle(palette.primaryText)
                                        Spacer()
                                        ObsidianStatusPill(text: "Windows", tone: .neutral)
                                    }
                                    .padding(.vertical, 8)
                                }
                            }
                            Text(t("Move associated devices to another relay before deleting this station.",
                                   "删除此中转站前，请先将关联设备迁移到其他中转站。"))
                                .font(.system(size: 11))
                                .foregroundStyle(palette.mutedText)
                        }
                    }
                }
                .accessibilityIdentifier("relay-station-devices")
            }
            .padding(22)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(palette.windowBackground)
    }
}

struct RelayStationProbeStatusView: View {
    let result: RelayStationProbeResult?
    let errorCode: String?
    let language: AppLanguage
    @Environment(\.colorScheme) private var colorScheme

    private var palette: WorkspacePalette { WorkspacePalette(colorScheme: colorScheme) }

    var body: some View {
        Group {
            if let errorCode {
                ObsidianStatusPill(
                    text: RelayStationMessage.text(errorCode, language: language),
                    tone: .rose,
                    systemImage: "exclamationmark.triangle"
                )
            } else if let result {
                ObsidianStatusPill(
                    text: language.localized("Reachable · \(result.latencyMilliseconds) ms", "连通正常 · \(result.latencyMilliseconds) ms"),
                    tone: .emerald,
                    dot: true
                )
            } else {
                ObsidianStatusPill(
                    text: language.localized("Not tested yet", "尚未测试"),
                    tone: .neutral
                )
            }
        }
        .accessibilityIdentifier("relay-station-probe-result")
    }
}
#endif
