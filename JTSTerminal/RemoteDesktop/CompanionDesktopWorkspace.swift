#if ENABLE_RDP_2
import AppKit
import Combine
import CoreVideo
import Foundation
import QuartzCore
import SwiftUI
import JTSCompanionClient

struct CompanionDesktopWorkspace: View {
    let target: RemoteSession
    let toggleFullScreen: () -> Void
    @ObservedObject private var runtime = CompanionDesktopRuntime.shared
    @State private var fit = true
    @State private var showPowerShell = false
    @State private var didAutoConnect = false
    @State private var error: String?
    @Environment(\.appLanguage) private var language
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.openWindow) private var openWindow
    private var palette: WorkspacePalette { WorkspacePalette(colorScheme: colorScheme) }
    private var session: CompanionDesktopSession? { runtime.sessions[target.targetID] }
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Label(status, systemImage: session?.hasFrame == true ? "desktopcomputer" : "desktopcomputer.trianglebadge.exclamationmark")
                    .lineLimit(1)
                Spacer(minLength: 8)
                if let session {
                    Menu(language.localized("Session", "Windows 会话")) {
                        Button(language.localized("Refresh", "刷新会话")) { Task { await runtime.refreshSessions(session) } }
                        ForEach(Array(session.availableWindowsSessions.enumerated()), id: \.offset) { _, value in
                            if let id = value["sessionId"]?.integerValue {
                                Button("\(id) · \(value["state"]?.stringValue ?? "")") {
                                    Task { do { try await runtime.selectSession(Int(id), session: session) } catch { self.error = runtime.safeCode(error) } }
                                }
                            }
                        }
                    }
                    if let monitors = session.remoteState["monitors"]?.foundationValue as? [[String: Any]], monitors.count > 1 {
                        Menu(language.localized("Display", "显示器")) {
                            ForEach(Array(monitors.enumerated()), id: \.offset) { index, monitor in
                                if let id = monitor["id"] as? String {
                                    Button(language.localized("Display \(index + 1)", "显示器 \(index + 1)")) {
                                        Task { do { try await runtime.selectMonitor(id, session: session) } catch { self.error = runtime.safeCode(error) } }
                                    }
                                }
                            }
                        }
                    }
                }
                Button {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        showPowerShell.toggle()
                    }
                } label: {
                    Label("PowerShell", systemImage: "terminal.fill")
                }
                .buttonStyle(ObsidianButtonStyle(tone: showPowerShell ? .humanAccent : .neutral, compact: true))
                .accessibilityIdentifier("companion-desktop-powershell-toggle")

                Button(language.localized("Connect", "连接")) {
                    Task { do { _ = try await runtime.open(target: target); error = nil } catch { self.error = runtime.safeCode(error) } }
                }
                .buttonStyle(ObsidianButtonStyle(tone: .humanAccent, compact: true))
                .disabled(session != nil && session?.status != "disconnected")
                Toggle(language.localized("Fit", "适应窗口"), isOn: $fit).toggleStyle(.button)
                Button(language.localized("Full Screen", "全屏"), action: toggleFullScreen)
                    .buttonStyle(ObsidianButtonStyle(tone: .neutral, compact: true))
                Button(language.localized("Stop", "紧急停止")) { Task { await RDPDesktopRuntimeStore.shared.emergencyStop(targetID: target.targetID) } }
                    .buttonStyle(ObsidianButtonStyle(tone: .danger, compact: true))
                Button(language.localized("Disconnect", "断开")) { Task { await runtime.close(targetID: target.targetID) } }
                    .buttonStyle(ObsidianButtonStyle(tone: .neutral, compact: true))
                    .disabled(session == nil)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(palette.topBarBackground)
            Rectangle().fill(palette.hairline).frame(height: 1)
            if let message = error ?? session?.errorCode {
                VStack(alignment: .leading, spacing: 6) {
                    Text(message)
                        .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.orange)
                    if message == "DESKTOP_RELAY_NOT_BOUND" {
                        HStack(spacing: 10) {
                            Text(language.localized(
                                "PowerShell commands work immediately below. If this Windows PC was paired on an older version without a desktop session epoch, click Re-pair once in Companion Devices to activate live desktop streaming.",
                                "下方 PowerShell 命令台已可直接执行命令。若此 Windows 设备是在旧版本配对（缺少桌面会话授权周期），请前往 Companion 设备中心点击一次「局域网重新配对」即可激活实时桌面画面。"
                            ))
                            .font(.system(size: 11.5))
                            .foregroundStyle(palette.secondaryText)
                            Spacer(minLength: 8)
                            Button(language.localized("Open Companion Devices", "打开 Companion 设备中心")) {
                                openWindow(id: CompanionDevicesModel.windowID)
                            }
                            .buttonStyle(ObsidianButtonStyle(tone: .humanAccent, compact: true))
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            }
            GeometryReader { geometry in
                if let session, session.hasFrame {
                    CompanionDesktopViewport(
                        sink: session.frameSink,
                        fit: fit,
                        allowsHoverMove: { session.supportsDirectManualInput }
                    ) { body in
                        runtime.enqueueManualInput(body, session: session)
                    }
                    .frame(width: geometry.size.width, height: geometry.size.height)
                } else {
                    VStack(spacing: 12) {
                        if session != nil && session?.status != "disconnected" {
                            ProgressView().controlSize(.regular)
                        } else {
                            Image(systemName: "desktopcomputer").font(.system(size: 40)).foregroundStyle(palette.humanAccent)
                        }
                        Text(status).font(.system(size: 16, weight: .semibold)).foregroundStyle(palette.primaryText)
                        Text(language.localized("Companion desktop uses pinned mTLS over LAN Direct or an encrypted relay. Windows RDP is not required.",
                            "Companion 桌面通过局域网直连或加密中转的双向固定 mTLS 连接，无需开启 Windows RDP。"))
                            .font(.system(size: 12.5))
                            .foregroundStyle(palette.secondaryText)
                            .multilineTextAlignment(.center)
                    }.padding(24).frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            if showPowerShell {
                Rectangle().fill(palette.hairline).frame(height: 1)
                CompanionPowerShellConsoleView(target: target, compact: true)
            }
        }
        .background(palette.windowBackground)
        .task(id: target.targetID) {
            guard !didAutoConnect else { return }
            didAutoConnect = true
            if runtime.sessions[target.targetID] == nil {
                do {
                    _ = try await runtime.open(target: target)
                    error = nil
                } catch {
                    let code = runtime.safeCode(error)
                    self.error = code
                    if code == "DESKTOP_RELAY_NOT_BOUND" {
                        self.showPowerShell = true
                    }
                }
            }
        }
    }
    private var status: String {
        let code = session?.status ?? "disconnected"
        let descriptions = ["connecting": "正在连接", "awaitingFrame": "等待画面", "ready": "桌面就绪", "locked": "已锁定",
            "waitingForLogin": "等待登录", "uac": "UAC 安全桌面", "unavailable": "显示输出不可用", "disconnected": "未连接"]
        return language == .simplifiedChinese ? descriptions[code] ?? code : code
    }
}

private struct CompanionDesktopViewport: NSViewRepresentable {
    let sink: CompanionDesktopFrameSink
    let fit: Bool
    let allowsHoverMove: () -> Bool
    let input: ([String: DesktopJSONValue]) -> Void

    func makeNSView(context: Context) -> CompanionDesktopInputView {
        let view = CompanionDesktopInputView()
        view.attach(sink: sink)
        return view
    }

    func updateNSView(_ view: CompanionDesktopInputView, context: Context) {
        view.attach(sink: sink)
        view.fit = fit
        view.allowsHoverMove = allowsHoverMove
        view.input = input
    }

    static func dismantleNSView(_ view: CompanionDesktopInputView, coordinator: ()) {
        view.detachSink()
    }
}

private final class CompanionDesktopInputView: NSView, NSTextInputClient {
    private weak var attachedSink: CompanionDesktopFrameSink?
    private let videoLayer = CALayer()
    private var trackingArea: NSTrackingArea?
    private var lastHoverSent = ContinuousClock.now - .seconds(1)
    private var remoteSize = CGSize.zero
    var fit = true {
        didSet {
            if oldValue != fit { updateVideoLayerFrame() }
        }
    }
    var allowsHoverMove: (() -> Bool)?
    var input: (([String: DesktopJSONValue]) -> Void)?
    private var marked = NSAttributedString(string: "")
    private var selection = NSRange(location: 0, length: 0)

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        configureLayers()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configureLayers()
    }

    func detachSink() {
        attachedSink?.onFrame = nil
        attachedSink = nil
    }

    private func configureLayers() {
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        videoLayer.contentsGravity = .resize
        videoLayer.magnificationFilter = .linear
        videoLayer.minificationFilter = .trilinear
        videoLayer.isOpaque = true
        layer?.addSublayer(videoLayer)
    }

    func attach(sink: CompanionDesktopFrameSink) {
        if attachedSink === sink { return }
        attachedSink?.onFrame = nil
        attachedSink = sink
        sink.onFrame = { [weak self] surface, size in
            self?.present(surface, size: size)
        }
        if let surface = sink.latestSurface, sink.remoteSize != .zero {
            present(surface, size: sink.remoteSize)
        }
    }

    private func present(_ surface: CompanionDesktopSurface, size: CGSize) {
        let sizeChanged = remoteSize != size
        remoteSize = size
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if sizeChanged { videoLayer.frame = imageRect }
        switch surface {
        case .pixelBuffer(let pixelBuffer):
            if let ioSurface = CVPixelBufferGetIOSurface(pixelBuffer)?.takeUnretainedValue() {
                videoLayer.contents = ioSurface
            }
        case .cgImage(let cgImage):
            videoLayer.contents = cgImage
        }
        CATransaction.commit()
    }

    override func layout() {
        super.layout()
        updateVideoLayerFrame()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.activeInKeyWindow, .mouseMoved, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    private func updateVideoLayerFrame() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        videoLayer.frame = imageRect
        CATransaction.commit()
    }

    private var imageRect: CGRect {
        guard remoteSize.width > 0, remoteSize.height > 0 else { return .zero }
        let scale = fit ? min(bounds.width / remoteSize.width, bounds.height / remoteSize.height) : 1
        let size = CGSize(width: remoteSize.width * scale, height: remoteSize.height * scale)
        return CGRect(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2, width: size.width, height: size.height)
    }

    override func mouseMoved(with event: NSEvent) {
        guard allowsHoverMove?() == true else { return }
        let now = ContinuousClock.now
        guard lastHoverSent.duration(to: now) >= .milliseconds(33) else { return }
        lastHoverSent = now
        pointer(event, kind: "pointerMove")
    }
    override func mouseDown(with event: NSEvent) { window?.makeFirstResponder(self); pointer(event, kind: "pointerButton", button: "left", pressed: true) }
    override func mouseUp(with event: NSEvent) { pointer(event, kind: "pointerButton", button: "left", pressed: false) }
    override func rightMouseDown(with event: NSEvent) { pointer(event, kind: "pointerButton", button: "right", pressed: true) }
    override func rightMouseUp(with event: NSEvent) { pointer(event, kind: "pointerButton", button: "right", pressed: false) }
    override func mouseDragged(with event: NSEvent) { pointer(event, kind: "pointerMove") }
    override func scrollWheel(with event: NSEvent) {
        pointer(event, kind: "scroll", delta: Int(max(-12000, min(12000, event.scrollingDeltaY * 30))))
    }
    private func pointer(_ event: NSEvent, kind: String, button: String? = nil, pressed: Bool? = nil, delta: Int? = nil) {
        let point = convert(event.locationInWindow, from: nil), rect = imageRect
        guard rect.width > 0, rect.height > 0, rect.contains(point) || pressed == false else { return }
        var value: [String: DesktopJSONValue] = ["kind": .string(kind),
            "x": .integer(Int64(max(0, min(remoteSize.width - 1, (point.x-rect.minX)*remoteSize.width/rect.width)))),
            "y": .integer(Int64(max(0, min(remoteSize.height - 1, (point.y-rect.minY)*remoteSize.height/rect.height))))]
        if let button { value["button"] = .string(button) }; if let pressed { value["pressed"] = .bool(pressed) }
        if let delta, delta != 0 { value["delta"] = .integer(Int64(delta)) }
        input?(value)
    }
    override func keyDown(with event: NSEvent) {
        if hasMarkedText() { interpretKeyEvents([event]); return }
        let functional: [UInt16: Int] = [36: 13, 48: 9, 51: 8, 53: 27, 117: 46, 123: 37, 124: 39, 125: 40, 126: 38, 115: 36, 119: 35]
        let modified = event.modifierFlags.intersection([.control, .option, .command])
        if let key = functional[event.keyCode] ?? (!modified.isEmpty ? event.charactersIgnoringModifiers.flatMap(CompanionDesktopKeyMap.virtualKey) : nil) {
            var keys: [Int] = []
            if event.modifierFlags.contains(.control) { keys.append(0x11) }
            if event.modifierFlags.contains(.shift) { keys.append(0x10) }
            if event.modifierFlags.contains(.option) { keys.append(0x12) }
            if event.modifierFlags.contains(.command) { keys.append(0x5B) }
            keys.append(key)
            input?(["kind": .string("keyChord"), "virtualKeys": .array(keys.map { .integer(Int64($0)) })])
        } else { interpretKeyEvents([event]) }
    }
    func insertText(_ string: Any, replacementRange: NSRange) {
        let text = (string as? NSAttributedString)?.string ?? (string as? String) ?? ""
        unmarkText()
        guard !text.isEmpty, text.utf16.count <= 4096 else { return }
        input?(["kind": .string("text"), "text": .string(text)])
    }
    func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        let text = (string as? NSAttributedString) ?? NSAttributedString(string: (string as? String) ?? "")
        guard text.length <= 4096 else { unmarkText(); return }
        marked = text; selection = selectedRange
    }
    func unmarkText() { marked = NSAttributedString(string: ""); selection = NSRange(location: 0, length: 0) }
    func hasMarkedText() -> Bool { marked.length > 0 }
    func markedRange() -> NSRange { hasMarkedText() ? NSRange(location: 0, length: marked.length) : NSRange(location: NSNotFound, length: 0) }
    func selectedRange() -> NSRange { selection }
    func validAttributesForMarkedText() -> [NSAttributedString.Key] { [] }
    func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? {
        guard range.location != NSNotFound, range.location <= marked.length, range.length <= marked.length - range.location else { return nil }
        actualRange?.pointee = range; return marked.attributedSubstring(from: range)
    }
    func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        actualRange?.pointee = markedRange()
        return window?.convertToScreen(convert(NSRect(x: imageRect.minX, y: imageRect.maxY - 24, width: 1, height: 24), to: nil)) ?? .zero
    }
    func characterIndex(for point: NSPoint) -> Int { NSNotFound }
    override func doCommand(by selector: Selector) {
        let keys = ["insertNewline:": 13, "insertTab:": 9, "deleteBackward:": 8, "deleteForward:": 46,
            "moveLeft:": 37, "moveRight:": 39, "moveUp:": 38, "moveDown:": 40, "cancelOperation:": 27]
        if let key = keys[NSStringFromSelector(selector)] {
            input?(["kind": .string("keyChord"), "virtualKeys": .array([.integer(Int64(key))])])
        }
    }
}
#endif
