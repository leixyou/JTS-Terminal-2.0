#if ENABLE_RDP_2
import SwiftUI
import JTSCompanionDevices

/// Relay Stations manager matching the Nano Banana Obsidian Slate Settings concept.
struct RelayStationsSettingsView: View {
    @State var model: RelayStationsModel = .shared
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage(AppLanguage.storageKey) private var languageRawValue = AppLanguage.defaultLanguage.rawValue
    @State private var selectedID: UUID?
    @State private var editor: RelayStationEditorRequest?
    @State private var deleting: RelayStation?

    private var palette: WorkspacePalette { WorkspacePalette(colorScheme: colorScheme) }
    private var language: AppLanguage { .resolved(from: languageRawValue) }
    private var selected: RelayStation? { model.stations.first { $0.id == selectedID } }
    private func t(_ en: String, _ zh: String) -> String { language.localized(en, zh) }

    var body: some View {
        VStack(spacing: 0) {
            subHeader
            Rectangle().fill(palette.hairline).frame(height: 1)

            if let code = model.errorCode {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(palette.rose)
                    Text(RelayStationMessage.text(code, language: language))
                        .font(.system(size: 12))
                        .foregroundStyle(palette.rose)
                    Spacer()
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(palette.rosePillFill.opacity(0.45))
                .accessibilityIdentifier("relay-stations-error")
                Rectangle().fill(palette.hairline).frame(height: 1)
            }

            if !model.loaded {
                if model.busy {
                    ProgressView(t("Loading relay stations…", "正在读取中转站…"))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    VStack(spacing: 12) {
                        Image(systemName: "exclamationmark.triangle").font(.system(size: 32)).foregroundStyle(palette.amber)
                        Text(t("Relay stations unavailable", "暂时无法读取中转站")).font(.system(size: 15, weight: .semibold)).foregroundStyle(palette.primaryText)
                        Button(t("Reload", "重新读取")) { Task { await model.refresh() } }
                            .buttonStyle(ObsidianButtonStyle(tone: .humanAccent))
                            .accessibilityIdentifier("relay-stations-retry")
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else if model.stations.isEmpty {
                emptyState
            } else {
                HStack(spacing: 0) {
                    stationList
                        .frame(width: 260)
                    Rectangle().fill(palette.hairline).frame(width: 1)
                    if let selected {
                        RelayStationDetailsView(
                            model: model, station: selected, language: language,
                            edit: { editor = RelayStationEditorRequest(station: selected) },
                            remove: { deleting = selected }
                        )
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        VStack(spacing: 10) {
                            Image(systemName: "network").font(.system(size: 32)).foregroundStyle(palette.mutedText)
                            Text(t("Select a relay station", "选择中转站")).font(.system(size: 13.5)).foregroundStyle(palette.secondaryText)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
            }

            ObsidianFooterBar {
                Image(systemName: "info.circle").font(.system(size: 11)).foregroundStyle(palette.mutedText)
                Text(t("Relay stations are reusable across Windows and Mac devices. LAN direct devices do not require a relay.",
                       "中转站可在 Windows 与 Mac 设备间复用。局域网直连设备无需配置中转站。"))
            }
        }
        .background(palette.windowBackground)
        .accessibilityIdentifier("relay-stations-settings")
        .task { await model.refresh() }
        .onChange(of: model.stations.map(\.id), initial: true) { _, ids in
            guard !ids.contains(where: { $0 == selectedID }) else { return }
            selectedID = model.defaultStationID.flatMap { ids.contains($0) ? $0 : nil } ?? ids.first
        }
        .sheet(item: $editor) { request in
            RelayStationEditorView(model: model, station: request.station, language: language)
        }
        .alert(t("Delete this relay station?", "删除这个中转站？"), isPresented: Binding(
            get: { deleting != nil }, set: { if !$0 { deleting = nil } }
        ), presenting: deleting) { station in
            Button(t("Cancel", "取消"), role: .cancel) { deleting = nil }
            Button(t("Delete", "删除"), role: .destructive) {
                deleting = nil
                Task { await model.remove(id: station.id) }
            }
        } message: { station in
            Text(t("Remove “\(station.name)” from saved relay stations? If it is the default, new devices will need a relay selection.",
                   "从已保存的中转站中移除“\(station.name)”？如果它是默认中转站，添加新设备时需要另选中转站。"))
        }
    }

    private var subHeader: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(t("Relay Stations", "中转站"))
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(palette.primaryText)
                Text(t("Manage remote HTTPS relays for cross-network Companion access", "管理用于跨网络 Companion 连接的 HTTPS 中转站"))
                    .font(.system(size: 11.5))
                    .foregroundStyle(palette.secondaryText)
            }
            Spacer()
            if model.busy {
                ProgressView().controlSize(.small).accessibilityLabel(t("Working", "处理中"))
            }
            Button {
                Task { await model.refresh() }
            } label: {
                Label(t("Reload", "重新读取"), systemImage: "arrow.clockwise")
            }
            .buttonStyle(ObsidianButtonStyle(tone: .neutral, compact: true))
            .disabled(model.busy)
            .accessibilityIdentifier("relay-stations-reload")

            Button {
                editor = RelayStationEditorRequest(station: nil)
            } label: {
                Label(t("Add Relay", "添加中转站"), systemImage: "plus")
            }
            .buttonStyle(ObsidianButtonStyle(tone: .humanAccent, compact: true))
            .disabled(!model.loaded || model.busy)
            .accessibilityIdentifier("relay-stations-add")
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .background(palette.subBarBackground)
    }

    private var stationList: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                ObsidianSectionHeader(title: t("Stations (\(model.stations.count))", "中转站 (\(model.stations.count))"))
                    .padding(.horizontal, 4)
                    .padding(.bottom, 2)

                ForEach(model.stations) { station in
                    ObsidianSelectableRowCard(isSelected: selectedID == station.id) {
                        selectedID = station.id
                    } content: {
                        VStack(alignment: .leading, spacing: 5) {
                            HStack(spacing: 6) {
                                Text(station.name)
                                    .font(.system(size: 12.5, weight: .semibold))
                                    .foregroundStyle(palette.primaryText)
                                    .lineLimit(1)
                                Spacer(minLength: 4)
                                if station.id == model.defaultStationID {
                                    ObsidianStatusPill(text: t("Default", "默认"), tone: .emerald)
                                        .accessibilityLabel(t("Default for new devices", "新设备默认中转站"))
                                }
                            }
                            Text(station.relayURL)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(palette.secondaryText)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }
                    .accessibilityIdentifier("relay-station-row-\(station.id.uuidString)")
                }
            }
            .padding(14)
        }
        .background(palette.sidebarBackground)
        .accessibilityIdentifier("relay-stations-list")
    }

    private var emptyState: some View {
        VStack(spacing: 14) {
            Image(systemName: "network").font(.system(size: 36)).foregroundStyle(palette.humanAccent)
            Text(t("No relay stations yet", "尚未添加中转站"))
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(palette.primaryText)
            Text(t("Save an HTTPS relay address to reuse it across Windows and Mac remote connections. LAN direct devices do not need a relay.",
                   "保存 HTTPS 中转站地址，供跨网络的 Windows 与 Mac 远程连接复用。局域网直连设备无需中转站。"))
                .font(.system(size: 12))
                .foregroundStyle(palette.secondaryText)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)
            Button(t("Add Relay…", "添加中转站…")) { editor = RelayStationEditorRequest(station: nil) }
                .buttonStyle(ObsidianButtonStyle(tone: .humanAccent))
                .disabled(model.busy)
                .accessibilityIdentifier("relay-stations-empty-add")
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(24)
    }
}

private struct RelayStationEditorRequest: Identifiable {
    let id = UUID()
    let station: RelayStation?
}
#endif
