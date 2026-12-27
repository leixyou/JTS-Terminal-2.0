#if ENABLE_RDP_2
import SwiftUI
import JTSCompanionDevices

struct CompanionDeviceRelaySettings: View {
    let device: CompanionSavedDevice
    let model: CompanionDevicesModel
    let language: AppLanguage
    @Environment(\.colorScheme) private var colorScheme
    @State private var origin = ""
    @State private var expandingOptionalRelay = false
    @State private var stations = RelayStationsModel.shared

    private var palette: WorkspacePalette { WorkspacePalette(colorScheme: colorScheme) }
    private func t(_ en: String, _ zh: String) -> String { language.localized(en, zh) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !device.hasRelay && !expandingOptionalRelay {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(t("Relay Fallback (Optional)", "公网中继回退（可选）"))
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(palette.secondaryText)
                        Text(t("Not required for LAN Direct. Add a relay only if you also want cross-network access.",
                               "局域网直连无需中转站；仅在需要跨公网访问或自动回退时才需绑定。"))
                            .font(.system(size: 11))
                            .foregroundStyle(palette.mutedText)
                    }
                    Spacer()
                    Button(t("Add Relay…", "添加中转站…")) {
                        expandingOptionalRelay = true
                    }
                    .buttonStyle(ObsidianButtonStyle(tone: .neutral, compact: true))
                    .disabled(model.busy)
                }
            } else {
                HStack(spacing: 10) {
                    Text(device.hasRelay ? t("Relay Station", "中转站") : t("Relay Fallback (Optional)", "公网中继回退（可选）"))
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(palette.secondaryText)
                    Spacer()
                    RelayStationPicker(origin: $origin, language: language)
                        .labelsHidden()
                        .frame(maxWidth: 320)
                }
                if !device.hasRelay || (origin != device.relayURL && !origin.isEmpty) {
                    HStack(spacing: 8) {
                        Text(device.hasRelay
                             ? t("Verify this Windows identity on the new station before migrating.", "迁移前会先在新中转站验证 Windows 身份。")
                             : t("Attach this relay station to enable fallback or remote access.", "绑定此中转站后可用于跨公网或自动回退连接。"))
                            .font(.system(size: 11))
                            .foregroundStyle(palette.mutedText)
                        Spacer()
                        if !device.hasRelay {
                            Button(t("Cancel", "取消")) {
                                expandingOptionalRelay = false
                                origin = ""
                            }
                            .buttonStyle(ObsidianButtonStyle(tone: .neutral, compact: true))
                        }
                        if origin != device.relayURL && !origin.isEmpty {
                            Button(device.hasRelay ? t("Verify & Apply", "验证并应用") : t("Attach Relay", "绑定中转站")) {
                                Task {
                                    if device.hasRelay {
                                        _ = await stations.moveDevice(id: device.id, to: origin)
                                    } else {
                                        let ok = await model.attachRelay(deviceID: device.id, relayURL: origin)
                                        if ok { expandingOptionalRelay = false }
                                    }
                                }
                            }
                            .buttonStyle(ObsidianButtonStyle(tone: .aiAccent, compact: true))
                            .disabled(stations.busy || model.busy || !stations.stations.contains { $0.relayURL == origin })
                        }
                    }
                }
            }
        }
        .onAppear {
            origin = device.relayURL
            expandingOptionalRelay = false
        }
        .onChange(of: device.id) { _, _ in
            origin = device.relayURL
            expandingOptionalRelay = false
        }
        .onChange(of: device.relayURL) { _, value in
            origin = value
            if !value.isEmpty { expandingOptionalRelay = false }
        }
    }
}
#endif
