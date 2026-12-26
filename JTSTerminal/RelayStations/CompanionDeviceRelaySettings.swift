#if ENABLE_RDP_2
import SwiftUI
import JTSCompanionDevices

struct CompanionDeviceRelaySettings: View {
    let device: CompanionSavedDevice
    let model: CompanionDevicesModel
    let language: AppLanguage
    @Environment(\.colorScheme) private var colorScheme
    @State private var origin = ""
    @State private var stations = RelayStationsModel.shared

    private var palette: WorkspacePalette { WorkspacePalette(colorScheme: colorScheme) }
    private func t(_ en: String, _ zh: String) -> String { language.localized(en, zh) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Text(t("Relay Station", "中转站"))
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(palette.secondaryText)
                Spacer()
                RelayStationPicker(origin: $origin, language: language)
                    .labelsHidden()
                    .frame(maxWidth: 320)
            }
            if origin != device.relayURL && !origin.isEmpty {
                HStack(spacing: 8) {
                    Text(device.hasRelay
                         ? t("Verify this Windows identity on the new station before migrating.", "迁移前会先在新中转站验证 Windows 身份。")
                         : t("Attach this relay station to enable fallback or remote access.", "绑定此中转站后可用于跨公网或自动回退连接。"))
                        .font(.system(size: 11))
                        .foregroundStyle(palette.mutedText)
                    Spacer()
                    Button(device.hasRelay ? t("Verify & Apply", "验证并应用") : t("Attach Relay", "绑定中转站")) {
                        Task {
                            if device.hasRelay {
                                _ = await stations.moveDevice(id: device.id, to: origin)
                            } else {
                                _ = await model.attachRelay(deviceID: device.id, relayURL: origin)
                            }
                        }
                    }
                    .buttonStyle(ObsidianButtonStyle(tone: .aiAccent, compact: true))
                    .disabled(stations.busy || model.busy || !stations.stations.contains { $0.relayURL == origin })
                }
            }
        }
        .onAppear { origin = device.relayURL }
        .onChange(of: device.relayURL) { _, value in origin = value }
    }
}
#endif
