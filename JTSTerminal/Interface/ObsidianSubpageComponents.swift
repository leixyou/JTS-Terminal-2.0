//
//  ObsidianSubpageComponents.swift
//  JTSTerminal
//

import AppKit
import SwiftUI

/// Shared Obsidian Slate subpage primitives extracted from the Nano Banana
/// concepts and aligned with `WorkspacePalette` (adaptive Dark & Light).

enum ObsidianBadgeTone {
    case neutral
    case human
    case ai
    case emerald
    case amber
    case rose
}

struct ObsidianSectionHeader: View {
    @Environment(\.colorScheme) private var colorScheme
    let title: String

    private var palette: WorkspacePalette { WorkspacePalette(colorScheme: colorScheme) }

    var body: some View {
        Text(title.uppercased())
            .font(.system(size: 10.5, weight: .semibold))
            .tracking(0.7)
            .foregroundStyle(palette.mutedText)
    }
}

struct ObsidianCard<Content: View>: View {
    @Environment(\.colorScheme) private var colorScheme
    var padding: CGFloat = 16
    var cornerRadius: CGFloat = 10
    @ViewBuilder var content: Content

    private var palette: WorkspacePalette { WorkspacePalette(colorScheme: colorScheme) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            content
        }
        .padding(padding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(palette.cardBackground)
        )
        .overlay(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .stroke(palette.hairline, lineWidth: 1)
        )
    }
}

struct ObsidianInsetWell<Content: View>: View {
    @Environment(\.colorScheme) private var colorScheme
    var paddingHorizontal: CGFloat = 12
    var paddingVertical: CGFloat = 10
    var cornerRadius: CGFloat = 8
    var isFocused: Bool = false
    @ViewBuilder var content: Content

    private var palette: WorkspacePalette { WorkspacePalette(colorScheme: colorScheme) }

    var body: some View {
        content
            .padding(.horizontal, paddingHorizontal)
            .padding(.vertical, paddingVertical)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(palette.insetSurface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .stroke(isFocused ? palette.humanPillBorder : palette.hairline, lineWidth: 1)
            )
    }
}

struct ObsidianStatusPill: View {
    @Environment(\.colorScheme) private var colorScheme
    let text: String
    var tone: ObsidianBadgeTone = .neutral
    var dot: Bool = false
    var systemImage: String? = nil

    private var palette: WorkspacePalette { WorkspacePalette(colorScheme: colorScheme) }

    var body: some View {
        HStack(spacing: 5) {
            if dot {
                Circle()
                    .fill(foreground)
                    .frame(width: 6, height: 6)
            } else if let systemImage {
                Image(systemName: systemImage)
                    .font(.system(size: 10, weight: .semibold))
            }
            Text(text)
                .font(.system(size: 11, weight: .medium))
                .lineLimit(1)
        }
        .foregroundStyle(foreground)
        .padding(.horizontal, 8)
        .padding(.vertical, 3.5)
        .background(
            Capsule(style: .continuous)
                .fill(background)
        )
        .overlay(
            Capsule(style: .continuous)
                .stroke(border, lineWidth: 1)
        )
        .fixedSize()
    }

    private var foreground: Color {
        switch tone {
        case .neutral: return palette.secondaryText
        case .human: return palette.humanAccent
        case .ai: return palette.aiAccent
        case .emerald: return palette.emerald
        case .amber: return palette.amber
        case .rose: return palette.rose
        }
    }

    private var background: Color {
        switch tone {
        case .neutral: return palette.buttonSurface
        case .human: return palette.humanPillFill
        case .ai: return palette.aiPillFill
        case .emerald: return palette.emeraldPillFill
        case .amber: return palette.amberPillFill
        case .rose: return palette.rosePillFill
        }
    }

    private var border: Color {
        switch tone {
        case .neutral: return palette.hairline
        case .human: return palette.humanPillBorder
        case .ai: return palette.aiPillBorder
        case .emerald: return palette.emeraldPillBorder
        case .amber: return palette.amber.opacity(0.35)
        case .rose: return palette.rosePillBorder
        }
    }
}

struct ObsidianSelectableRowCard<Content: View>: View {
    @Environment(\.colorScheme) private var colorScheme
    let isSelected: Bool
    var accent: ObsidianBadgeTone = .human
    let onSelect: () -> Void
    @ViewBuilder var content: Content
    @State private var isHovering = false

    private var palette: WorkspacePalette { WorkspacePalette(colorScheme: colorScheme) }

    var body: some View {
        Button(action: onSelect) {
            content
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(rowFill)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .stroke(rowBorder, lineWidth: 1)
                )
                .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
    }

    private var rowFill: Color {
        if isSelected {
            return accent == .ai ? palette.aiSelectedRow : palette.humanSelectedRow
        }
        return isHovering ? palette.buttonHoverSurface.opacity(0.6) : palette.cardBackground
    }

    private var rowBorder: Color {
        if isSelected {
            return accent == .ai ? palette.aiPillBorder : palette.humanPillBorder
        }
        return palette.hairline
    }
}

struct ObsidianInputWell: View {
    @Environment(\.colorScheme) private var colorScheme
    let placeholder: String
    @Binding var text: String
    var monospaced: Bool = false
    var isSecure: Bool = false
    var isDisabled: Bool = false
    var onSubmit: (() -> Void)? = nil
    @FocusState private var isFocused: Bool

    private var palette: WorkspacePalette { WorkspacePalette(colorScheme: colorScheme) }

    var body: some View {
        ObsidianInsetWell(paddingHorizontal: 10, paddingVertical: 7, isFocused: isFocused) {
            Group {
                if isSecure {
                    SecureField(placeholder, text: $text)
                } else {
                    TextField(placeholder, text: $text)
                }
            }
            .textFieldStyle(.plain)
            .font(monospaced ? .system(size: 12, design: .monospaced) : .system(size: 12.5))
            .foregroundStyle(palette.primaryText)
            .disabled(isDisabled)
            .focused($isFocused)
            .onSubmit { onSubmit?() }
        }
    }
}

struct ObsidianCopyableValueWell: View {
    @Environment(\.colorScheme) private var colorScheme
    let label: String
    let value: String
    var trailingSymbol: String? = nil
    var trailingTint: Color? = nil
    var copyHelp: String = "Copy"
    @State private var copied = false

    private var palette: WorkspacePalette { WorkspacePalette(colorScheme: colorScheme) }

    var body: some View {
        ObsidianInsetWell(paddingHorizontal: 12, paddingVertical: 10) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(label)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(palette.mutedText)
                    Text(value)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(palette.primaryText)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                }
                Spacer(minLength: 6)
                if let trailingSymbol {
                    Image(systemName: trailingSymbol)
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(trailingTint ?? palette.emerald)
                }
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(value, forType: .string)
                    copied = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { copied = false }
                } label: {
                    Image(systemName: copied ? "checkmark" : "doc.on.doc")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(copied ? palette.emerald : palette.secondaryText)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(copyHelp)
            }
        }
    }
}

struct ObsidianWindowHeader<Trailing: View>: View {
    @Environment(\.colorScheme) private var colorScheme
    let title: String
    var systemImage: String? = nil
    var subtitle: String? = nil
    @ViewBuilder var trailing: Trailing

    private var palette: WorkspacePalette { WorkspacePalette(colorScheme: colorScheme) }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(palette.humanAccent)
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(palette.primaryText)
                    if let subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.system(size: 11))
                            .foregroundStyle(palette.secondaryText)
                    }
                }
                Spacer(minLength: 12)
                trailing
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            .background(palette.topBarBackground)

            Rectangle()
                .fill(palette.hairline)
                .frame(height: 1)
        }
    }
}

struct ObsidianFooterBar<Content: View>: View {
    @Environment(\.colorScheme) private var colorScheme
    @ViewBuilder var content: Content

    private var palette: WorkspacePalette { WorkspacePalette(colorScheme: colorScheme) }

    var body: some View {
        VStack(spacing: 0) {
            Rectangle()
                .fill(palette.hairline)
                .frame(height: 1)
            HStack(spacing: 10) {
                content
            }
            .font(.system(size: 11))
            .foregroundStyle(palette.secondaryText)
            .padding(.horizontal, 16)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(palette.footerBackground)
        }
    }
}
