//
//  RemotePathBar.swift
//  JTSTerminal
//

import SwiftUI

/// Splits a remote path into clickable breadcrumb components. Each
/// component's `path` is the folder that clicking it lists.
nonisolated enum RemotePathComponents {
    struct Component: Equatable, Identifiable {
        let title: String
        let path: String

        var id: String { path }
    }

    static func components(of rawPath: String) -> [Component] {
        let path = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !path.isEmpty, path != "~" else {
            return [Component(title: "~", path: "~")]
        }

        var result: [Component] = []
        var current = ""
        var remainder = Substring(path)
        if path.hasPrefix("~/") {
            current = "~"
            remainder = path.dropFirst(2)
            result.append(Component(title: "~", path: "~"))
        } else if path.hasPrefix("/") {
            current = "/"
            remainder = path.dropFirst()
            result.append(Component(title: "/", path: "/"))
        }

        for part in remainder.split(separator: "/", omittingEmptySubsequences: true) {
            let name = String(part)
            if current.isEmpty {
                current = name
            } else if current.hasSuffix("/") {
                current += name
            } else {
                current += "/" + name
            }
            result.append(Component(title: name, path: current))
        }
        return result
    }
}

/// The Files path bar: breadcrumbs like Finder's path bar; click the empty
/// part of the bar to type a path instead. A typed path is used only when
/// you press Return; Escape or clicking away keeps the current folder.
struct RemotePathBar: View {
    @Environment(\.appLanguage) private var language
    @Environment(\.colorScheme) private var colorScheme
    let path: String
    let isEnabled: Bool
    let navigate: (String) -> Void
    @State private var isEditing = false
    @State private var draft = ""
    @FocusState private var isFieldFocused: Bool

    private var palette: WorkspacePalette { WorkspacePalette(colorScheme: colorScheme) }

    var body: some View {
        Group {
            if isEditing {
                HStack(spacing: 6) {
                    Image(systemName: "folder")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(palette.humanAccent)
                    TextField(language.localized("Remote path", "远程路径"), text: $draft)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(palette.primaryText)
                        .focused($isFieldFocused)
                        .onSubmit {
                            isEditing = false
                            navigate(draft)
                        }
                        .onExitCommand {
                            isEditing = false
                        }
                        .onChange(of: isFieldFocused) { _, isFocused in
                            if !isFocused {
                                isEditing = false
                            }
                        }
                        .task {
                            isFieldFocused = true
                        }
                        .accessibilityIdentifier("remote-files-path-field")
                }
                .padding(.horizontal, 9)
                .frame(height: 26)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(palette.insetSurface)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .stroke(palette.humanPillBorder, lineWidth: 1)
                )
            } else {
                breadcrumbs
            }
        }
        .frame(maxWidth: .infinity)
    }

    private var breadcrumbs: some View {
        let components = RemotePathComponents.components(of: path)
        return ScrollView(.horizontal) {
            HStack(spacing: 3) {
                ForEach(components) { component in
                    let isLast = component == components.last
                    Button {
                        navigate(component.path)
                    } label: {
                        if component.path == "~" {
                            Label(language.localized("Home", "主目录"), systemImage: "house")
                                .labelStyle(.iconOnly)
                                .font(.system(size: 11, weight: isLast ? .semibold : .regular))
                        } else {
                            Text(component.title)
                                .font(.system(size: 12, weight: isLast ? .semibold : .regular, design: .monospaced))
                                .lineLimit(1)
                        }
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(isLast ? palette.primaryText : palette.secondaryText)
                    .disabled(!isEnabled)
                    .help(component.path)

                    if !isLast {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(palette.mutedText)
                            .accessibilityHidden(true)
                    }
                }
            }
            .padding(.horizontal, 10)
        }
        .scrollIndicators(.hidden)
        .defaultScrollAnchor(.trailing)
        .frame(height: 26)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(palette.insetSurface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .stroke(palette.hairline, lineWidth: 1)
        )
        .contentShape(Rectangle())
        .onTapGesture {
            guard isEnabled else { return }
            beginEditing()
        }
        .help(language.localized(
            "Click a folder to open it, or click the empty part of the bar to type a path.",
            "点按文件夹即可打开；点按路径栏空白处可以输入路径。"
        ))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("remote-files-path-bar")
        .accessibilityAction(named: Text(language.localized("Edit Path", "编辑路径"))) {
            beginEditing()
        }
    }

    private func beginEditing() {
        draft = path
        isEditing = true
    }
}
