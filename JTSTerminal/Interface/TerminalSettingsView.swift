//
//  TerminalSettingsView.swift
//  JTSTerminal
//

import SwiftUI

/// Terminal colors: always dark (the previous look), always light, or
/// following the system appearance.
enum TerminalColorScheme: String, CaseIterable, Identifiable {
    case dark
    case light
    case system

    var id: String { rawValue }

    func title(language: AppLanguage) -> String {
        switch self {
        case .dark:
            return language.localized("Dark", "深色")
        case .light:
            return language.localized("Light", "浅色")
        case .system:
            return language.localized("Match System", "跟随系统")
        }
    }

    func usesDarkColors(systemScheme: ColorScheme) -> Bool {
        switch self {
        case .dark:
            return true
        case .light:
            return false
        case .system:
            return systemScheme == .dark
        }
    }
}

enum TerminalAppearanceSettings {
    static let fontSizeKey = "terminal.fontSize.v1"
    static let colorSchemeKey = "terminal.colorScheme.v1"
    static let defaultFontSize: Double = 13
    static let fontSizeRange: ClosedRange<Double> = 10...24

    static func clampedFontSize(_ value: Double) -> Double {
        min(max(value.rounded(), fontSizeRange.lowerBound), fontSizeRange.upperBound)
    }

    static func colorScheme(rawValue: String) -> TerminalColorScheme {
        TerminalColorScheme(rawValue: rawValue) ?? .dark
    }
}

struct TerminalSettingsView: View {
    @Environment(\.appLanguage) private var language
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage(TerminalAppearanceSettings.fontSizeKey) private var fontSize = TerminalAppearanceSettings.defaultFontSize
    @AppStorage(TerminalAppearanceSettings.colorSchemeKey) private var colorSchemeRawValue = TerminalColorScheme.dark.rawValue

    private var palette: WorkspacePalette { WorkspacePalette(colorScheme: colorScheme) }
    private var resolvedScheme: TerminalColorScheme { TerminalAppearanceSettings.colorScheme(rawValue: colorSchemeRawValue) }
    private var previewDark: Bool { resolvedScheme.usesDarkColors(systemScheme: colorScheme) }
    private var clampedSize: Double { TerminalAppearanceSettings.clampedFontSize(fontSize) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                ObsidianCard(padding: 18) {
                    VStack(alignment: .leading, spacing: 16) {
                        ObsidianSectionHeader(title: language.localized("Terminal Appearance", "终端外观"))

                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(language.localized("Colors", "配色"))
                                    .font(.system(size: 13, weight: .medium))
                                    .foregroundStyle(palette.primaryText)
                                Text(language.localized("Applies immediately to all open and new terminals.", "立即应用于所有已打开和新打开的终端。"))
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(palette.secondaryText)
                            }
                            Spacer()
                            WorkspaceSegmentedControl(
                                options: TerminalColorScheme.allCases,
                                selection: Binding(
                                    get: { resolvedScheme },
                                    set: { colorSchemeRawValue = $0.rawValue }
                                ),
                                title: { $0.title(language: language) },
                                accent: palette.humanAccent
                            )
                            .accessibilityIdentifier("settings-terminal-color-scheme-picker")
                        }

                        Rectangle().fill(palette.hairline).frame(height: 1)

                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(language.localized("Font size", "字号"))
                                    .font(.system(size: 13, weight: .medium))
                                    .foregroundStyle(palette.primaryText)
                                Text(language.localized("10 pt – 24 pt monospaced font scale.", "10 pt – 24 pt 等宽字体缩放。"))
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(palette.secondaryText)
                            }
                            Spacer()
                            Stepper(
                                value: Binding(
                                    get: { clampedSize },
                                    set: { fontSize = TerminalAppearanceSettings.clampedFontSize($0) }
                                ),
                                in: TerminalAppearanceSettings.fontSizeRange,
                                step: 1
                            ) {
                                Text("\(Int(clampedSize)) pt")
                                    .font(.system(size: 12.5, weight: .medium, design: .monospaced))
                                    .foregroundStyle(palette.primaryText)
                                    .monospacedDigit()
                            }
                            .accessibilityIdentifier("settings-terminal-font-size-stepper")
                        }
                    }
                }

                // Live terminal preview canvas
                ObsidianCard(padding: 16) {
                    VStack(alignment: .leading, spacing: 10) {
                        ObsidianSectionHeader(title: language.localized("Live Preview", "实时预览"))
                        VStack(alignment: .leading, spacing: 5) {
                            HStack(spacing: 6) {
                                Text("deploy@prod-hk-01")
                                    .foregroundStyle(previewDark ? Color(hex: 0x34D399) : Color(hex: 0x059669))
                                Text("~/app")
                                    .foregroundStyle(previewDark ? Color(hex: 0x56CCF2) : Color(hex: 0x0284C7))
                                Text("$ systemctl status jts-relay --no-pager")
                                    .foregroundStyle(previewDark ? Color(hex: 0xF1F5F9) : Color(hex: 0x0F172A))
                            }
                            Text("● jts-relay.service - active (running) · 28 ms RTT")
                                .foregroundStyle(previewDark ? Color(hex: 0x94A3B8) : Color(hex: 0x475569))
                        }
                        .font(.system(size: clampedSize, design: .monospaced))
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(previewDark ? Color(hex: 0x0B0D12) : Color.white)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .stroke(palette.hairline, lineWidth: 1)
                        )
                    }
                }
            }
            .padding(24)
            .frame(maxWidth: 680, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .center)
        }
        .background(palette.windowBackground)
    }
}
