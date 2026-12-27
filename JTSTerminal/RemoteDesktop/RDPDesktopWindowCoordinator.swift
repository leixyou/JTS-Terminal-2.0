#if ENABLE_RDP_2
import AppKit
import Combine
import JTSCompanionDevices
import SwiftUI

/// Windows present app-owned sessions. Closing a window never tears down a
/// connection; app termination and the explicit Disconnect command own that.
@MainActor
final class RDPDesktopWindowCoordinator: ObservableObject {
    static let shared = RDPDesktopWindowCoordinator(runtime: .shared)
    @Published private(set) var targets: [RemoteSession] = []
    private var controllers: [UUID: NSWindowController] = [:]
    private var delegates: [UUID: RDPDesktopWindowDelegate] = [:]
    let runtime: RDPDesktopRuntimeStore

    init(runtime: RDPDesktopRuntimeStore) { self.runtime = runtime }
    var hasWindows: Bool { !controllers.isEmpty }
    func window(for targetID: UUID) -> NSWindow? { controllers[targetID]?.window }

    func open(_ target: RemoteSession, activate: Bool = true, openProperties: @escaping () -> Void = {}) {
        guard target.connectionType == .rdp else { return }
        let id = target.targetID
        if controllers[id] == nil {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1_120, height: 760),
                styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
            window.identifier = NSUserInterfaceItemIdentifier("jts.rdp.desktop.\(id.uuidString.lowercased())")
            window.title = "\(target.name) — Windows"
            window.isReleasedWhenClosed = false
            window.collectionBehavior = [.fullScreenPrimary]
            window.tabbingMode = .disallowed
            window.minSize = NSSize(width: 640, height: 480)
            window.center()
            let frameName = "JTS.RDP.Desktop.\(id.uuidString.lowercased())"
            window.setFrameUsingName(frameName)
            let initialFrame = window.frame
            let delegate = RDPDesktopWindowDelegate(frameName: frameName)
            window.delegate = delegate
            delegates[id] = delegate
            let content = RDPDesktopWindowContent(target: target, runtime: runtime,
                openProperties: openProperties, toggleFullScreen: { [weak self] in self?.toggleFullScreen(targetID: id) })
            window.contentViewController = Self.hostingController(rootView: content)
            // Attaching a flexible hosting controller can briefly adopt its
            // zero ideal size. Restore the chosen native frame before enabling
            // autosave, so that temporary minimum size never replaces it.
            window.setFrame(initialFrame, display: false)
            window.setFrameAutosaveName(frameName)
            controllers[id] = NSWindowController(window: window)
            targets.append(target)
        }
        guard let window = controllers[id]?.window else { return }
        delegates[id]?.cancelPendingHide()
        if !window.styleMask.contains(.fullScreen), delegates[id]?.isTransitioning != true,
           let screen = window.screen ?? NSScreen.main {
            let frame = Self.frameWithinVisibleScreen(window.frame, visible: screen.visibleFrame)
            if frame != window.frame { window.setFrame(frame, display: false) }
        }
        window.title = "\(target.name) — Windows"
        if activate {
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        } else if !window.isVisible && !window.isMiniaturized {
            // Never deminiaturize, activate, change key window or order above the
            // user's current app for a background MCP open.
            window.orderBack(nil)
        }
    }

    func show(targetID: UUID) {
        guard let target = targets.first(where: { $0.targetID == targetID }) else { return }
        open(target)
    }

    func toggleFullScreen(targetID: UUID) {
        guard let window = window(for: targetID), let delegate = delegates[targetID],
              !delegate.isTransitioning else { return }
        delegate.cancelPendingHide()
        window.toggleFullScreen(nil)
    }

    func reconcile(validTargetIDs: Set<UUID>) {
        for id in Array(controllers.keys) where !validTargetIDs.contains(id) {
            if let window = controllers[id]?.window {
                delegates[id]?.prepareForClose(window)
            }
            controllers[id]?.window?.delegate = nil
            controllers.removeValue(forKey: id)?.close()
            delegates.removeValue(forKey: id)
        }
        targets.removeAll { !validTargetIDs.contains($0.targetID) }
    }

    func closeAllWindows() { reconcile(validTargetIDs: []) }

    /// Freeze ordinary window placement before session shutdown swaps the live
    /// desktop for a smaller state view and before AppKit tears down hosting.
    func prepareForTermination() {
        for (id, controller) in controllers {
            if let window = controller.window { delegates[id]?.prepareForClose(window) }
        }
    }

    /// AppKit owns the viewport. A changing remote framebuffer must not feed
    /// SwiftUI's ideal/preferred content size back into the native window.
    static func hostingController<Content: View>(rootView: Content) -> NSHostingController<Content> {
        let controller = NSHostingController(rootView: rootView)
        controller.sizingOptions = []
        return controller
    }

    static func frameWithinVisibleScreen(_ frame: CGRect, visible: CGRect) -> CGRect {
        guard visible.width > 0, visible.height > 0 else { return frame }
        let width = min(frame.width, visible.width)
        let height = min(frame.height, visible.height)
        return CGRect(x: min(max(frame.minX, visible.minX), visible.maxX - width),
            y: min(max(frame.minY, visible.minY), visible.maxY - height), width: width, height: height)
    }
}

@MainActor
final class RDPDesktopWindowDelegate: NSObject, NSWindowDelegate {
    private let frameName: String
    private(set) var isTransitioning = false
    private var hideAfterExit = false
    private var isPreparedForClose = false
    private var isFullScreen = false

    init(frameName: String) { self.frameName = frameName }

    func prepareForClose(_ window: NSWindow) {
        guard !isPreparedForClose else { return }
        isPreparedForClose = true
        hideAfterExit = false
        if !window.styleMask.contains(.fullScreen), !isFullScreen, !isTransitioning {
            window.saveFrame(usingName: frameName)
        }
        window.setFrameAutosaveName("")
    }

    func cancelPendingHide() { hideAfterExit = false }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if sender.styleMask.contains(.fullScreen) || isTransitioning {
            hideAfterExit = true
            if !isTransitioning { sender.toggleFullScreen(nil) }
        } else {
            saveOrdinaryFrame(sender)
            sender.orderOut(nil)
        }
        return false
    }

    func windowWillEnterFullScreen(_ notification: Notification) {
        if let window = notification.object as? NSWindow {
            // willEnter still carries the ordinary frame. Persist it before
            // any animation can feed full-screen geometry to autosave.
            if !isPreparedForClose, !isFullScreen, !isTransitioning {
                window.saveFrame(usingName: frameName)
            }
            isTransitioning = true
            window.setFrameAutosaveName("")
        } else { isTransitioning = true }
    }
    func windowWillExitFullScreen(_ notification: Notification) {
        isTransitioning = true
        (notification.object as? NSWindow)?.setFrameAutosaveName("")
    }
    func windowDidEnterFullScreen(_ notification: Notification) {
        isFullScreen = true
        isTransitioning = false
        if !isPreparedForClose, hideAfterExit, let window = notification.object as? NSWindow {
            window.toggleFullScreen(nil)
        }
    }
    func windowDidExitFullScreen(_ notification: Notification) {
        isFullScreen = false
        isTransitioning = false
        if let window = notification.object as? NSWindow { resumeOrdinaryAutosave(window) }
        if hideAfterExit { (notification.object as? NSWindow)?.orderOut(nil); hideAfterExit = false }
    }
    func windowDidFailToEnterFullScreen(_ window: NSWindow) {
        isFullScreen = false
        isTransitioning = false
        resumeOrdinaryAutosave(window)
        if hideAfterExit { window.orderOut(nil); hideAfterExit = false }
    }
    func windowDidFailToExitFullScreen(_ window: NSWindow) {
        isFullScreen = true
        isTransitioning = false
        hideAfterExit = false
    }

    func windowDidEndLiveResize(_ notification: Notification) {
        if let window = notification.object as? NSWindow { saveOrdinaryFrame(window) }
    }

    func windowDidMove(_ notification: Notification) {
        if let window = notification.object as? NSWindow { saveOrdinaryFrame(window) }
    }

    private func saveOrdinaryFrame(_ window: NSWindow) {
        guard !isPreparedForClose, !isFullScreen, !isTransitioning,
              !window.styleMask.contains(.fullScreen) else { return }
        window.saveFrame(usingName: frameName)
    }

    private func resumeOrdinaryAutosave(_ window: NSWindow) {
        guard !isPreparedForClose, !window.styleMask.contains(.fullScreen) else { return }
        let ordinaryFrame = window.frame
        window.setFrameAutosaveName(frameName)
        if window.frame != ordinaryFrame { window.setFrame(ordinaryFrame, display: false) }
        saveOrdinaryFrame(window)
    }
}

private struct RDPDesktopWindowContent: View {
    let target: RemoteSession
    @ObservedObject var runtime: RDPDesktopRuntimeStore
    let openProperties: () -> Void
    let toggleFullScreen: () -> Void
    @ObservedObject private var companion = CompanionDesktopRuntime.shared
    @State private var devices = CompanionDevicesModel.shared
    @State private var route: CompanionDesktopRoutePreference
    @State private var isRouteResolved: Bool
    @State private var routeError: String?
    @State private var activeTransportLabel: String?
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage(AppLanguage.storageKey) private var languageRawValue = AppLanguage.defaultLanguage.rawValue

    init(target: RemoteSession,
         runtime: RDPDesktopRuntimeStore,
         openProperties: @escaping () -> Void,
         toggleFullScreen: @escaping () -> Void) {
        self.target = target
        self.runtime = runtime
        self.openProperties = openProperties
        self.toggleFullScreen = toggleFullScreen
        let cached = CompanionDesktopRuntime.shared.routes[target.targetID]
        _route = State(initialValue: cached ?? .rdp)
        _isRouteResolved = State(initialValue: cached != nil)
    }

    private var palette: WorkspacePalette { WorkspacePalette(colorScheme: colorScheme) }

    private var language: AppLanguage {
        AppLanguage(rawValue: languageRawValue) ?? .defaultLanguage
    }

    var body: some View {
        VStack(spacing: 0) {
            // An in-window bar rather than a window toolbar: the coordinator
            // owns this window's frame and autosave, and a bridged toolbar
            // would change the content height it restores.
            HStack(spacing: 10) {
                Spacer(minLength: 8)
                routePicker
                if route == .companion, let activeTransportLabel {
                    ObsidianStatusPill(text: activeTransportLabel, tone: activeTransportLabel.contains("LAN") || activeTransportLabel.contains("局域网") ? .emerald : .ai, dot: true)
                }
                Spacer(minLength: 8)
            }
            .padding(.vertical, 7)
            .padding(.horizontal, 12)
            .background(palette.subBarBackground)
            Rectangle().fill(palette.hairline).frame(height: 1)
            if let routeError {
                Label(
                    language.localized(
                        "Could not switch the desktop route: \(routeError)",
                        "无法切换桌面线路：\(routeError)"
                    ),
                    systemImage: "exclamationmark.triangle.fill"
                )
                .font(.callout)
                .foregroundStyle(.orange)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(.bar)
                Divider()
            }
            if !isRouteResolved {
                VStack(spacing: 12) {
                    ProgressView().controlSize(.regular)
                    Text(language.localized("Loading Windows workspace…", "正在加载 Windows 工作区…"))
                        .font(.system(size: 12.5))
                        .foregroundStyle(palette.secondaryText)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(palette.windowBackground)
            } else if route == .companion {
                CompanionDesktopWorkspace(target: target, toggleFullScreen: toggleFullScreen)
            } else {
                RDPDesktopWindowSurface(target: target, presentation: runtime.presentation(for: target),
                    openServerProperties: openProperties, toggleFullScreen: toggleFullScreen)
            }
        }
            .environment(\.appLanguage, language)
            .accessibilityIdentifier("rdp-independent-desktop")
            .task { await syncRouteAndTransport() }
            .onReceive(NotificationCenter.default.publisher(for: .jtsCompanionTargetRouteChanged)) { notification in
                guard notification.object as? UUID == target.targetID else { return }
                Task { await syncRouteAndTransport() }
            }
    }

    private func syncRouteAndTransport() async {
        await devices.refresh()
        if let binding = try? await companion.route(for: target) {
            route = binding.effectiveDesktopRoute
            if let device = devices.snapshot?.devices.first(where: { $0.id == binding.deviceID }) {
                let resolved = devices.routes[device.id]?.activeResolvedRoute ?? device.primaryRoute
                activeTransportLabel = resolved == .direct
                    ? language.localized("LAN Direct", "局域网直连")
                    : language.localized("Relay", "公网中继")
            }
        }
        isRouteResolved = true
    }

    private var routePicker: some View {
        Picker(language.localized("Desktop Route", "桌面线路"), selection: Binding(get: { route }, set: { selected in
            Task {
                do {
                    await runtime.close(targetID: target.targetID)
                    try await companion.choose(selected, target: target)
                    route = selected; routeError = nil
                } catch { routeError = companion.safeCode(error) }
            }
        })) {
            Text(language.localized("RDP", "RDP"))
                .tag(CompanionDesktopRoutePreference.rdp)
            Text(language.localized("Companion Desktop", "Companion 桌面"))
                .tag(CompanionDesktopRoutePreference.companion)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .fixedSize()
        .help(language.localized(
            "RDP shows the Windows desktop over Remote Desktop and is the default. Companion (experimental) streams it through the paired Windows Companion. Switching closes the current desktop connection.",
            "RDP 通过远程桌面显示 Windows 桌面，是默认线路；Companion（实验性）通过已配对的 Windows Companion 传输画面。切换会关闭当前桌面连接。"
        ))
        .accessibilityIdentifier("rdp-desktop-route-picker")
    }
}

/// Give the independent window the same bounded, top-leading feature viewport
/// as the main workspace. In particular, full-screen and resize proposals must
/// reach the AppKit framebuffer instead of centering an ideal-sized child.
struct RDPDesktopWindowSurface: View {
    let target: RemoteSession
    let presentation: RDPDesktopWorkspacePresentation
    let openServerProperties: () -> Void
    let toggleFullScreen: () -> Void

    var body: some View {
        GeometryReader { proxy in
            RDPDesktopFeatureContainer {
                RDPDesktopWorkspace(session: target, presentation: presentation,
                    openServerProperties: openServerProperties, toggleFullScreen: toggleFullScreen)
            }
            .padding(8)
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
            .clipped()
        }
    }
}
#endif
