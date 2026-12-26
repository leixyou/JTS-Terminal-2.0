//
//  AppSettingsView.swift
//  JTSTerminal
//

import SwiftUI

/// The app's Settings window (JTS Terminal > Settings…, ⌘,) styled in Obsidian Slate
/// matching the Nano Banana Settings & Relay Stations concept.
struct AppSettingsView: View {
    private enum SettingsTab: String, CaseIterable, Identifiable {
        case general
        case terminal
        case mcp
        #if ENABLE_RDP_2
        case relayStations
        #endif

        var id: String { rawValue }

        func title(language: AppLanguage) -> String {
            switch self {
            case .general: return language.localized("General", "通用")
            case .terminal: return language.localized("Terminal", "终端")
            case .mcp: return "MCP"
            #if ENABLE_RDP_2
            case .relayStations: return language.localized("Relay Stations", "中转站")
            #endif
            }
        }

        var systemImage: String {
            switch self {
            case .general: return "slider.horizontal.3"
            case .terminal: return "apple.terminal"
            case .mcp: return "point.3.connected.trianglepath.dotted"
            #if ENABLE_RDP_2
            case .relayStations: return "network"
            #endif
            }
        }
    }

    @AppStorage(AppLanguage.storageKey) private var languageRawValue = AppLanguage.defaultLanguage.rawValue
    @Environment(\.colorScheme) private var colorScheme
    @State private var selectedTab: SettingsTab = .general

    private var language: AppLanguage { AppLanguage.resolved(from: languageRawValue) }
    private var palette: WorkspacePalette { WorkspacePalette(colorScheme: colorScheme) }

    var body: some View {
        VStack(spacing: 0) {
            tabBar
            Rectangle().fill(palette.hairline).frame(height: 1)

            Group {
                switch selectedTab {
                case .general:
                    GeneralSettingsView()
                case .terminal:
                    TerminalSettingsView()
                case .mcp:
                    MCPSettingsView()
                #if ENABLE_RDP_2
                case .relayStations:
                    RelayStationsSettingsView()
                #endif
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 760, idealWidth: 820, minHeight: 560, idealHeight: 620)
        .background(palette.windowBackground)
        .environment(\.appLanguage, language)
        .environment(\.locale, Locale(identifier: language.localeIdentifier))
    }

    private var tabBar: some View {
        HStack(spacing: 6) {
            Spacer(minLength: 8)
            ForEach(SettingsTab.allCases) { tab in
                let isSelected = selectedTab == tab
                let isMCP = tab == .mcp
                Button {
                    withAnimation(.easeInOut(duration: 0.14)) {
                        selectedTab = tab
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: tab.systemImage)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(
                                isSelected
                                    ? (isMCP ? palette.aiAccent : palette.humanAccent)
                                    : (isMCP ? palette.aiAccent.opacity(0.8) : palette.secondaryText)
                            )
                        Text(tab.title(language: language))
                            .font(.system(size: 12.5, weight: isSelected ? .semibold : .medium))
                            .foregroundStyle(
                                isSelected
                                    ? (isMCP ? palette.aiAccent : palette.humanAccent)
                                    : palette.secondaryText
                            )
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background {
                        if isSelected {
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(isMCP ? palette.aiPillFill : palette.humanPillFill)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                                        .stroke(isMCP ? palette.aiPillBorder : palette.humanPillBorder, lineWidth: 1)
                                )
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
                .accessibilityIdentifier("settings-tab-\(tab.rawValue)")
            }
            Spacer(minLength: 8)
        }
        .padding(.vertical, 10)
        .padding(.horizontal, 16)
        .background(palette.topBarBackground)
    }
}

struct GeneralSettingsView: View {
    @AppStorage(AppLanguage.storageKey) private var languageRawValue = AppLanguage.defaultLanguage.rawValue
    @AppStorage(WelcomeGuidePolicy.storageKey) private var hasSeenWelcomeGuide = false
    @Environment(\.colorScheme) private var colorScheme
    @State private var isShowingOpenSourceLicenses = false

    private var language: AppLanguage { AppLanguage.resolved(from: languageRawValue) }
    private var palette: WorkspacePalette { WorkspacePalette(colorScheme: colorScheme) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                ObsidianCard(padding: 16) {
                    VStack(alignment: .leading, spacing: 14) {
                        ObsidianSectionHeader(title: language.localized("Interface & Language", "界面与语言"))

                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(language.localized("Language", "语言"))
                                    .font(.system(size: 13, weight: .medium))
                                    .foregroundStyle(palette.primaryText)
                                Text(language.localized("Switch interface language immediately.", "立即切换应用界面语言。"))
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(palette.secondaryText)
                            }
                            Spacer()
                            Picker("", selection: $languageRawValue) {
                                ForEach(AppLanguage.allCases) { option in
                                    Text(option.displayName).tag(option.rawValue)
                                }
                            }
                            .labelsHidden()
                            .frame(width: 180)
                            .accessibilityIdentifier("settings-language-picker")
                        }

                        Rectangle().fill(palette.hairline).frame(height: 1)

                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(language.localized("Welcome Guide", "欢迎指南"))
                                    .font(.system(size: 13, weight: .medium))
                                    .foregroundStyle(palette.primaryText)
                                Text(language.localized("Show onboarding tips on the next launch.", "下次启动时重新显示入门引导。"))
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(palette.secondaryText)
                            }
                            Spacer()
                            Button(language.localized("Show Again at Next Launch", "下次启动时再次显示")) {
                                hasSeenWelcomeGuide = false
                            }
                            .buttonStyle(ObsidianButtonStyle(tone: .neutral, compact: true))
                            .disabled(!hasSeenWelcomeGuide)
                        }
                    }
                }

                ObsidianCard(padding: 16) {
                    VStack(alignment: .leading, spacing: 12) {
                        ObsidianSectionHeader(title: language.localized("Support & Legal", "支持与合规"))

                        supportRow(
                            title: language.localized("Privacy Policy", "隐私政策"),
                            actionTitle: language.localized("Open on GitHub", "在 GitHub 打开"),
                            identifier: "settings-privacy-policy-button"
                        ) { AppStoreReviewLinks.open(.privacyPolicy) }

                        Rectangle().fill(palette.hairline).frame(height: 1)

                        supportRow(
                            title: language.localized("Support & Issues", "技术支持与反馈"),
                            actionTitle: language.localized("Open on GitHub", "在 GitHub 打开"),
                            identifier: "settings-support-button"
                        ) { AppStoreReviewLinks.open(.support) }

                        Rectangle().fill(palette.hairline).frame(height: 1)

                        supportRow(
                            title: language.localized("Companion Downloads", "Companion 下载"),
                            actionTitle: "GitHub Releases",
                            identifier: "settings-companion-releases-button"
                        ) { AppStoreReviewLinks.open(.companionReleases) }

                        Rectangle().fill(palette.hairline).frame(height: 1)

                        supportRow(
                            title: language.localized("Third-Party Notices", "第三方开源许可"),
                            actionTitle: language.localized("View Licenses…", "查看许可…"),
                            identifier: "settings-open-source-licenses-button"
                        ) { isShowingOpenSourceLicenses = true }
                    }
                }
            }
            .padding(24)
            .frame(maxWidth: 680, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .center)
        }
        .background(palette.windowBackground)
        .sheet(isPresented: $isShowingOpenSourceLicenses) {
            OpenSourceLicensesSheet(language: language)
        }
    }

    private func supportRow(title: String, actionTitle: String, identifier: String, action: @escaping () -> Void) -> some View {
        HStack {
            Text(title)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(palette.primaryText)
            Spacer()
            Button(actionTitle, action: action)
                .buttonStyle(ObsidianButtonStyle(tone: .neutral, compact: true))
                .accessibilityIdentifier(identifier)
        }
    }
}

private struct OpenSourceLicensesSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    let language: AppLanguage

    private var palette: WorkspacePalette { WorkspacePalette(colorScheme: colorScheme) }

    private var noticesText: String {
        let resourceNames = [
            "THIRD_PARTY_NOTICES",
            "SwiftTerm-MIT",
            "FreeRDP-Apache-2.0",
            "FreeRDP-cpufeatures-NOTICE",
            "OpenSSL-Apache-2.0",
        ]
        let sections: [String] = resourceNames.compactMap { name in
            guard let url = Bundle.main.url(forResource: name, withExtension: "txt"),
                  let text = try? String(contentsOf: url, encoding: .utf8),
                  !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return nil
            }
            return "=== \(name).txt ===\n\n\(text)"
        }
        if sections.isEmpty {
            return language.localized(
                "License texts are included in the application bundle and at https://github.com/leixyou/JTS-Terminal-2.0.",
                "开源许可文本包含在应用包内及 https://github.com/leixyou/JTS-Terminal-2.0。"
            )
        }
        return sections.joined(separator: "\n\n----------------------------------------\n\n")
    }

    var body: some View {
        VStack(spacing: 0) {
            ObsidianWindowHeader(
                title: language.localized("Third-Party Open Source Licenses", "第三方开源许可"),
                systemImage: "doc.text"
            ) {
                Button(language.localized("Done", "完成")) { dismiss() }
                    .buttonStyle(ObsidianButtonStyle(tone: .humanAccent, compact: true))
                    .keyboardShortcut(.defaultAction)
            }
            ScrollView {
                Text(noticesText)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(palette.primaryText)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(18)
            }
            .background(palette.windowBackground)
        }
        .frame(minWidth: 620, idealWidth: 700, minHeight: 460, idealHeight: 540)
    }
}
