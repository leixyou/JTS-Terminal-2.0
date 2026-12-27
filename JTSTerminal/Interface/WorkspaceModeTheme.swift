//
//  WorkspaceModeTheme.swift
//  JTSTerminal
//

import AppKit
import SwiftUI

/// Color and surface tokens extracted directly from the Nano Banana Human Mode
/// and AI Mode concepts, with crisp adaptive Light Mode equivalents.
struct WorkspacePalette {
    let colorScheme: ColorScheme

    private var isDark: Bool { colorScheme == .dark }

    var windowBackground: Color {
        isDark ? Color(hex: 0x12131A) : Color(hex: 0xF3F5F9)
    }

    var topBarBackground: Color {
        isDark ? Color(hex: 0x161820) : Color(hex: 0xF8FAFC)
    }

    var sidebarBackground: Color {
        isDark ? Color(hex: 0x13151B) : Color(hex: 0xEEF1F6)
    }

    var subBarBackground: Color {
        isDark ? Color(hex: 0x171A23) : Color(hex: 0xF1F4F9)
    }

    var feedBackground: Color {
        isDark ? Color(hex: 0x101219) : Color(hex: 0xF7F8FB)
    }

    var cardBackground: Color {
        isDark ? Color(hex: 0x161923) : Color(hex: 0xFFFFFF)
    }

    var insetSurface: Color {
        isDark ? Color(hex: 0x0D0F15) : Color(hex: 0xF1F5F9)
    }

    var terminalCanvas: Color {
        isDark ? Color(hex: 0x0B0D12) : Color(hex: 0xFFFFFF)
    }

    var footerBackground: Color {
        isDark ? Color(hex: 0x12141B) : Color(hex: 0xF1F4F9)
    }

    var hairline: Color {
        isDark ? Color(hex: 0x252836) : Color(hex: 0xDCE1EA)
    }

    var subtleBorder: Color {
        isDark ? Color(hex: 0x2B3040) : Color(hex: 0xD0D7E3)
    }

    var controlRecess: Color {
        isDark ? Color(hex: 0x0E1016) : Color(hex: 0xE6EBF3)
    }

    var buttonSurface: Color {
        isDark ? Color(hex: 0x1C202B) : Color(hex: 0xFFFFFF)
    }

    var buttonHoverSurface: Color {
        isDark ? Color(hex: 0x242938) : Color(hex: 0xEDF2F7)
    }

    var primaryText: Color {
        isDark ? Color(hex: 0xF1F5F9) : Color(hex: 0x0F172A)
    }

    var secondaryText: Color {
        isDark ? Color(hex: 0x94A3B8) : Color(hex: 0x475569)
    }

    var mutedText: Color {
        isDark ? Color(hex: 0x64748B) : Color(hex: 0x64748B)
    }

    // Human Mode accent tokens (cool ice-blue)
    var humanAccent: Color {
        isDark ? Color(hex: 0x56CCF2) : Color(hex: 0x0284C7)
    }

    var humanBarAccent: Color {
        isDark ? Color(hex: 0x38BDF8) : Color(hex: 0x0284C7)
    }

    var humanPillFill: Color {
        isDark ? Color(hex: 0x19314D) : Color(hex: 0xE0F2FE)
    }

    var humanPillBorder: Color {
        isDark ? Color(hex: 0x2E6DA4) : Color(hex: 0x7DD3FC)
    }

    var humanSelectedRow: Color {
        isDark ? Color(hex: 0x1A2536) : Color(hex: 0xE0F2FE).opacity(0.7)
    }

    // AI Mode accent tokens (luminous violet)
    var aiAccent: Color {
        isDark ? Color(hex: 0xC4B5FD) : Color(hex: 0x6D28D9)
    }

    var aiBarAccent: Color {
        isDark ? Color(hex: 0x8B5CF6) : Color(hex: 0x7C3AED)
    }

    var aiPillFill: Color {
        isDark ? Color(hex: 0x2E2154) : Color(hex: 0xEDE9FE)
    }

    var aiPillBorder: Color {
        isDark ? Color(hex: 0x7353E5) : Color(hex: 0xC4B5FD)
    }

    var aiSelectedRow: Color {
        isDark ? Color(hex: 0x1E1A30) : Color(hex: 0xEDE9FE).opacity(0.75)
    }

    // Semantic status tokens
    var emerald: Color {
        isDark ? Color(hex: 0x34D399) : Color(hex: 0x059669)
    }

    var emeraldDot: Color {
        isDark ? Color(hex: 0x10B981) : Color(hex: 0x10B981)
    }

    var emeraldPillFill: Color {
        isDark ? Color(hex: 0x0F2E26) : Color(hex: 0xD1FAE5)
    }

    var emeraldPillBorder: Color {
        isDark ? Color(hex: 0x1E5E4B) : Color(hex: 0x6EE7B7)
    }

    var amber: Color {
        isDark ? Color(hex: 0xFBBF24) : Color(hex: 0xB45309)
    }

    var amberPillFill: Color {
        isDark ? Color(hex: 0x332611) : Color(hex: 0xFEF3C7)
    }

    var rose: Color {
        isDark ? Color(hex: 0xFB7185) : Color(hex: 0xBE123C)
    }

    var rosePillFill: Color {
        isDark ? Color(hex: 0x381924) : Color(hex: 0xFFE4E6)
    }

    var rosePillBorder: Color {
        isDark ? Color(hex: 0x7B2A42) : Color(hex: 0xFDA4AF)
    }
}

extension Color {
    init(hex: UInt32, opacity: Double = 1.0) {
        let red = Double((hex >> 16) & 0xFF) / 255.0
        let green = Double((hex >> 8) & 0xFF) / 255.0
        let blue = Double(hex & 0xFF) / 255.0
        self.init(.sRGB, red: red, green: green, blue: blue, opacity: opacity)
    }
}

/// The signature dual-mode top-bar switcher: Human (cool ice-blue) vs AI (luminous violet).
struct ModeSwitcherPill: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.appLanguage) private var language
    @Binding var mode: AppWorkspaceMode
    let hasActiveAIWork: Bool
    let runningAICount: Int

    private var palette: WorkspacePalette { WorkspacePalette(colorScheme: colorScheme) }

    var body: some View {
        HStack(spacing: 2) {
            modeButton(for: .human)
            modeButton(for: .ai)
        }
        .padding(3)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(palette.controlRecess)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(palette.subtleBorder, lineWidth: 1)
        )
        .fixedSize()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("app-mode-switcher")
    }

    private func modeButton(for candidate: AppWorkspaceMode) -> some View {
        let isSelected = mode == candidate
        let activeFill = candidate == .human ? palette.humanPillFill : palette.aiPillFill
        let activeBorder = candidate == .human ? palette.humanPillBorder : palette.aiPillBorder
        let activeForeground = candidate == .human ? palette.humanAccent : palette.aiAccent

        return Button {
            withAnimation(.easeInOut(duration: 0.14)) {
                mode = candidate
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: candidate.systemImage)
                    .font(.system(size: 11, weight: .semibold))
                Text(candidate.title(language: language))
                    .font(.system(size: 12, weight: isSelected ? .semibold : .medium))
                if candidate == .ai && !isSelected && hasActiveAIWork {
                    Circle()
                        .fill(palette.emeraldDot)
                        .frame(width: 5, height: 5)
                        .accessibilityLabel(language.localized("AI activity running", "AI 正在后台运行"))
                }
            }
            .foregroundStyle(isSelected ? activeForeground : palette.secondaryText)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background {
                if isSelected {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(activeFill)
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .stroke(activeBorder, lineWidth: 1)
                        )
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(helpText(for: candidate))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier(
            candidate == .human ? "app-mode-human-button" : "app-mode-ai-button"
        )
    }

    private func helpText(for candidate: AppWorkspaceMode) -> String {
        switch candidate {
        case .human:
            return language.localized(
                "Human Mode (⌥⌘1): interactive SSH, Files, Tunnels and Desktops isolated from AI commands.",
                "人工模式 (⌥⌘1)：交互式 SSH、文件、隧道与桌面工作区，与 AI 命令完全隔离。"
            )
        case .ai:
            if runningAICount > 0 {
                return language.localized(
                    "AI Mode (⌥⌘2): \(runningAICount) isolated AI shell(s) running. View live command feed, isolated AI PTY and MCP controls.",
                    "AI 模式 (⌥⌘2)：当前有 \(runningAICount) 个隔离的 AI 终端运行中。查看实时命令流、独立 AI 终端与 MCP 控制。"
                )
            }
            return language.localized(
                "AI Mode (⌥⌘2): isolated AI terminals, structured MCP execution feed and access controls.",
                "AI 模式 (⌥⌘2)：隔离的 AI 终端、结构化 MCP 命令流与访问权限控制。"
            )
        }
    }
}

/// Crisp segmented pill control matching the Nano Banana dark chrome aesthetic.
struct WorkspaceSegmentedControl<Option: Identifiable & Hashable>: View {
    @Environment(\.colorScheme) private var colorScheme
    let options: [Option]
    @Binding var selection: Option
    let title: (Option) -> String
    var accent: Color? = nil

    private var palette: WorkspacePalette { WorkspacePalette(colorScheme: colorScheme) }

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options) { option in
                let isSelected = selection == option
                Button {
                    selection = option
                } label: {
                    Text(title(option))
                        .font(.system(size: 11.5, weight: isSelected ? .semibold : .medium))
                        .foregroundStyle(isSelected ? (accent ?? palette.primaryText) : palette.secondaryText)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background {
                            if isSelected {
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(palette.buttonHoverSurface)
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                                            .stroke(palette.subtleBorder, lineWidth: 1)
                                    )
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .padding(3)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(palette.controlRecess)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(palette.hairline, lineWidth: 1)
        )
        .fixedSize()
    }
}

/// Subtle outlined top-bar / pane action button matching the Nano Banana concepts.
struct ObsidianButtonStyle: ButtonStyle {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.isEnabled) private var isEnabled
    enum Tone {
        case neutral
        case humanAccent
        case aiAccent
        case danger
    }

    var tone: Tone = .neutral
    var compact: Bool = false

    func makeBody(configuration: Configuration) -> some View {
        let palette = WorkspacePalette(colorScheme: colorScheme)
        let pressed = isEnabled && configuration.isPressed
        let (fill, border, fg): (Color, Color, Color) = {
            if !isEnabled {
                return (
                    palette.buttonSurface.opacity(0.45),
                    palette.hairline.opacity(0.7),
                    palette.mutedText
                )
            }
            switch tone {
            case .neutral:
                return (
                    pressed ? palette.buttonHoverSurface : palette.buttonSurface,
                    palette.subtleBorder,
                    palette.primaryText
                )
            case .humanAccent:
                return (
                    palette.humanPillFill.opacity(pressed ? 0.85 : 1),
                    palette.humanPillBorder,
                    palette.humanAccent
                )
            case .aiAccent:
                return (
                    palette.aiPillFill.opacity(pressed ? 0.85 : 1),
                    palette.aiPillBorder,
                    palette.aiAccent
                )
            case .danger:
                return (
                    palette.rosePillFill.opacity(pressed ? 0.85 : 1),
                    palette.rosePillBorder,
                    palette.rose
                )
            }
        }()

        configuration.label
            .font(.system(size: compact ? 11.5 : 12, weight: .medium))
            .foregroundStyle(fg)
            .padding(.horizontal, compact ? 8 : 10)
            .padding(.vertical, compact ? 4 : 5)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(fill)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .stroke(border, lineWidth: 1)
            )
            .opacity(isEnabled ? 1.0 : 0.6)
            .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
    }
}

/// Allows dragging the macOS window from empty space inside the custom unified top bar.
struct WindowDragArea: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        DraggableWindowBarView()
    }

    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class DraggableWindowBarView: NSView {
        override var mouseDownCanMoveWindow: Bool { true }

        override func mouseDown(with event: NSEvent) {
            if event.clickCount == 2 {
                window?.zoom(nil)
            } else {
                window?.performDrag(with: event)
            }
        }
    }
}
