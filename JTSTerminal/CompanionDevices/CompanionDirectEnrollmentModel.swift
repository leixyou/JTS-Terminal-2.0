#if ENABLE_RDP_2
import Foundation
import JTSCompanionClient
import JTSCompanionDevices
import JTSCompanionIPC
import JTSRelayEnrollment
import Observation
import RemoteDesktopCore

/// Unified parser for LAN direct pairing codes (`jtswin://pair/...`, `jtsmac://pair/...`)
/// and Relay enrollment access codes (`jts-pair://enroll?...`).
nonisolated enum UnifiedCompanionInvitation: Equatable, Sendable {
    case windowsDirect(DirectPairingInvitation)
    case macDirect(DesktopPairingInvitation)
    case relayAccessCode(relayOrigin: String, invitationID: String)

    static func parse(_ raw: String, now: Date = Date()) -> UnifiedCompanionInvitation? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix(DirectPairingInvitation.prefix) {
            return (try? DirectPairingInvitation(code: trimmed, now: now)).map(Self.windowsDirect)
        }
        if trimmed.hasPrefix("jtsmac://pair/") {
            guard let invite = try? DesktopPairingInvitation(code: trimmed),
                  (try? invite.validate(now: now)) != nil else { return nil }
            return .macDirect(invite)
        }
        if trimmed.hasPrefix("jts-pair://enroll?") {
            guard let code = try? EnrollmentCode(trimmed) else { return nil }
            return .relayAccessCode(relayOrigin: code.relayOrigin, invitationID: code.invitationId)
        }
        return nil
    }
}

///Localized diagnostic descriptor surfaced when direct LAN pairing fails (e.g. macOS Local Network privacy or Clash/Surge TUN).
nonisolated struct DirectLanFailureDiagnostic: Equatable, Sendable {
    let title: String
    let detail: String
    let code: String
    let suggestLocalNetworkSettings: Bool
}

nonisolated protocol CompanionDirectEnrollmentClient: Sendable {
    func enrollDirect(_ request: CompanionIPCDirectEnroll) async throws -> CompanionIPCDirectEnrollReply
}

extension CompanionTransportClient: CompanionDirectEnrollmentClient {}

/// Manages direct LAN pairing against Windows Companion (both Zero-Paste mDNS discovery and manual `jtswin://pair/...`)
/// via the sandboxed XPC transport helper. Exposes the deterministic 6-digit SAS verification code (`jts-direct-sas-v1`)
/// immediately while polling for local Windows desktop approval.
@Observable @MainActor
final class CompanionDirectEnrollmentModel {
    typealias BoundTargetResolver = @MainActor (UUID, DirectPairingInvitation, CompanionDeviceGrantBundle) async throws -> (targetID: UUID, targetBinding: String)?

    static let shared = CompanionDirectEnrollmentModel()

    enum Phase: Equatable {
        case idle
        case requesting
        case awaitingApproval
        case verifyingControl
        case complete(deviceID: UUID)
        case rejected
        case expired
        case failed(String)
    }

    private(set) var phase: Phase = .idle
    private(set) var activeInvitation: DirectPairingInvitation?
    private(set) var sasCode: String?
    private(set) var isDiscoveryInitiated = false
    private(set) var statusDetail: String?
    private(set) var lastBoundGrantBundle: CompanionDeviceGrantBundle?
    private(set) var lastBoundTargetID: UUID?
    private var pollingTask: Task<Void, Never>?
    private let devices: CompanionDevicesModel
    private let bindings: CompanionTargetRouteStore
    private let makeEnrollmentClient: @Sendable () -> any CompanionDirectEnrollmentClient
    private let pollInterval: Duration

    init(devices: CompanionDevicesModel = .shared,
         bindings: CompanionTargetRouteStore = .shared,
         pollInterval: Duration = .seconds(2),
         makeEnrollmentClient: @escaping @Sendable () -> any CompanionDirectEnrollmentClient = { CompanionTransportClient() }) {
        self.devices = devices
        self.bindings = bindings
        self.pollInterval = pollInterval
        self.makeEnrollmentClient = makeEnrollmentClient
    }

    var isBusy: Bool {
        switch phase {
        case .requesting, .awaitingApproval, .verifyingControl: return true
        default: return false
        }
    }

    func reset() {
        pollingTask?.cancel()
        pollingTask = nil
        activeInvitation = nil
        sasCode = nil
        isDiscoveryInitiated = false
        lastBoundGrantBundle = nil
        lastBoundTargetID = nil
        phase = .idle
        statusDetail = nil
    }

    func cancel() {
        pollingTask?.cancel()
        pollingTask = nil
        if isBusy {
            sasCode = nil
            phase = .idle
            statusDetail = nil
        }
    }

    /// Initiates Zero-Paste pairing for a Bonjour/mDNS-discovered Windows Companion using `jts-direct-discovery-v1`.
    func startDiscoveryPairing(target: DiscoveredWindowsCompanion,
                               targetID: UUID? = nil,
                               targetBinding: String? = nil,
                               resolveTargetOnBound: BoundTargetResolver? = nil,
                               authorize: @escaping CompanionDevicesModel.MCPAuthorityCheck = {}) {
        do {
            let invitation = try DirectPairingInvitation.forDiscovery(target: target)
            startPairing(
                invitation: invitation,
                isDiscovery: true,
                targetID: targetID,
                targetBinding: targetBinding,
                resolveTargetOnBound: resolveTargetOnBound,
                authorize: authorize
            )
        } catch {
            activeInvitation = nil
            sasCode = nil
            isDiscoveryInitiated = true
            phase = .failed(Self.safeErrorCode(error, targetHost: target.host))
        }
    }

    func startPairing(invitation: DirectPairingInvitation,
                      isDiscovery: Bool = false,
                      targetID: UUID? = nil,
                      targetBinding: String? = nil,
                      resolveTargetOnBound: BoundTargetResolver? = nil,
                      authorize: @escaping CompanionDevicesModel.MCPAuthorityCheck = {}) {
        pollingTask?.cancel()
        activeInvitation = invitation
        sasCode = nil
        isDiscoveryInitiated = isDiscovery
        lastBoundGrantBundle = nil
        lastBoundTargetID = nil
        phase = .requesting
        statusDetail = nil

        let pairingID = UUID()
        let grantID = UUID()
        let fileGrantID = UUID()
        let rdpGrantID = UUID()
        let controllerName = Self.sanitizedControllerName(Host.current().localizedName)

        pollingTask = Task { [weak self] in
            guard let self else { return }
            do {
                try authorize()
                let request = try await devices.directEnrollRequest(
                    invitation: invitation, controllerName: controllerName,
                    pairingID: pairingID, grantID: grantID, fileGrantID: fileGrantID, rdpGrantID: rdpGrantID
                )
                let computedSAS = try request.sasCode()
                self.sasCode = computedSAS

                while !Task.isCancelled {
                    try authorize()
                    let client = makeEnrollmentClient()
                    let reply = try await client.enrollDirect(request)
                    try Task.checkCancellation()
                    switch reply.status {
                    case "pending":
                        self.sasCode = computedSAS
                        self.phase = .awaitingApproval
                        try await Task.sleep(for: pollInterval)
                    case "rejected":
                        self.phase = .rejected
                        return
                    case "expired":
                        self.phase = .expired
                        return
                    case "bound":
                        self.phase = .verifyingControl
                        try authorize()
                        let deviceID = try await devices.importDirectDevice(
                            name: invitation.name,
                            directHost: invitation.host,
                            directPort: invitation.port,
                            peerSPKI: invitation.companionSPKI,
                            peerDeviceID: invitation.companionDeviceId,
                            compatibility: invitation.allowWindows10TLS12
                        )
                        // Always persist the Windows-approved grant epoch per deviceID immediately
                        // upon `bound`, regardless of whether a sidebar target was pre-selected.
                        let grantBundle = CompanionDeviceGrantBundle(
                            deviceID: deviceID,
                            pairingID: pairingID,
                            grantID: grantID,
                            fileGrantID: fileGrantID,
                            rdpGrantID: rdpGrantID
                        )
                        try await bindings.saveDeviceGrantBundle(grantBundle)
                        self.lastBoundGrantBundle = grantBundle

                        let resolvedTarget: (targetID: UUID, targetBinding: String)?
                        if let targetID, let targetBinding {
                            resolvedTarget = (targetID, targetBinding)
                        } else if let resolveTargetOnBound {
                            resolvedTarget = try await resolveTargetOnBound(deviceID, invitation, grantBundle)
                        } else {
                            resolvedTarget = nil
                        }

                        if let resolvedTarget {
                            _ = try await bindings.bindSavedDeviceToTarget(
                                targetID: resolvedTarget.targetID,
                                targetBinding: resolvedTarget.targetBinding,
                                deviceID: deviceID,
                                bundle: grantBundle,
                                desktopRoute: .companion,
                                allowOwnerUpdate: true
                            )
                            self.lastBoundTargetID = resolvedTarget.targetID
                        }

                        _ = try await devices.mcpConnect(deviceID: deviceID, grantID: grantID, authorize: authorize)
                        try authorize()
                        self.phase = .complete(deviceID: deviceID)
                        return
                    default:
                        self.phase = .failed("DIRECT_ENROLL_INVALID_REPLY")
                        return
                    }
                }
            } catch is CancellationError {
                if self.isBusy {
                    self.sasCode = nil
                    self.phase = .idle
                }
            } catch {
                self.phase = .failed(Self.safeErrorCode(error, targetHost: invitation.host))
            }
        }
    }

    func failureDiagnostic(language: AppLanguage) -> DirectLanFailureDiagnostic? {
        guard case .failed(let code) = phase else { return nil }
        return Self.failureDiagnostic(
            forCode: code,
            host: activeInvitation?.host,
            port: activeInvitation?.port,
            language: language
        )
    }

    static func failureDiagnostic(forCode code: String,
                                  host: String?,
                                  port: UInt16?,
                                  language: AppLanguage) -> DirectLanFailureDiagnostic {
        let isPrivateLan = host.map(DirectDiscoveryWire.isPrivateLanOrLocalHost) ?? true
        let endpointText: String = {
            if let host, let port { return " (\(host):\(port))" }
            if let host { return " (\(host))" }
            return ""
        }()

        switch code {
        case "DIRECT_LOCAL_NETWORK_DENIED",
             "DIRECT_LAN_CONNECT_TIMED_OUT",
             "DIRECT_LAN_HOST_UNREACHABLE":
            return DirectLanFailureDiagnostic(
                title: language.localized(
                    "Timed out connecting to LAN device\(endpointText)",
                    "连接局域网设备超时\(endpointText)"
                ),
                detail: language.localized(
                    "Make sure JTS Terminal is allowed in macOS “System Settings → Privacy & Security → Local Network”, and verify that no Clash / Surge global TUN proxy is hijacking private LAN subnets.",
                    "连接局域网设备超时：请确认 macOS「系统设置 → 隐私与安全性 → 本地网络」已允许 JTS Terminal，且未开启 Clash/Surge 全局 TUN 劫持局域网网段。"
                ),
                code: code,
                suggestLocalNetworkSettings: true
            )
        case "CONNECTION_TIMED_OUT", "CONNECTION_CLOSED" where isPrivateLan:
            return DirectLanFailureDiagnostic(
                title: language.localized(
                    "Could not reach LAN device\(endpointText)",
                    "连接局域网设备超时或中断\(endpointText)"
                ),
                detail: language.localized(
                    "Make sure JTS Terminal is allowed in macOS “System Settings → Privacy & Security → Local Network”, Windows Companion LAN Direct is running, and no Clash / Surge global TUN proxy is hijacking private LAN subnets.",
                    "连接局域网设备超时：请确认 macOS「系统设置 → 隐私与安全性 → 本地网络」已允许 JTS Terminal，Windows 端已开启局域网直连，且未开启 Clash/Surge 全局 TUN 劫持局域网网段。"
                ),
                code: code,
                suggestLocalNetworkSettings: true
            )
        case "DIRECT_CONNECTION_REFUSED":
            return DirectLanFailureDiagnostic(
                title: language.localized(
                    "Windows host refused TCP connection\(endpointText)",
                    "Windows 主机拒绝了连接\(endpointText)"
                ),
                detail: language.localized(
                    "The LAN IP is reachable, but the port is closed. Confirm LAN Direct is enabled in Windows Companion and Windows Firewall allows inbound TCP.",
                    "局域网 IP 可达，但目标端口未监听。请确认 Windows Companion 已启用「局域网直连」并放行对应 TCP 端口。"
                ),
                code: code,
                suggestLocalNetworkSettings: false
            )
        case "PEER_IDENTITY_REJECTED", "TLS_HANDSHAKE_FAILED":
            return DirectLanFailureDiagnostic(
                title: language.localized(
                    "Pinned TLS identity check failed",
                    "固定指纹 TLS 校验未通过"
                ),
                detail: language.localized(
                    "The endpoint certificate did not match the expected Windows Companion SPKI or TLS policy.",
                    "对端证书指纹与预期的 Windows Companion SPKI 不一致，或 TLS 版本策略不匹配。"
                ),
                code: code,
                suggestLocalNetworkSettings: false
            )
        default:
            return DirectLanFailureDiagnostic(
                title: language.localized(
                    "Direct LAN pairing failed",
                    "局域网直连配对失败"
                ),
                detail: language.localized(
                    "Check that Windows Companion is running on the same LAN and retry (\(code)).",
                    "请确认 Windows Companion 正在同一局域网运行后重试（\(code)）。"
                ),
                code: code,
                suggestLocalNetworkSettings: isPrivateLan
            )
        }
    }

    nonisolated static func sanitizedControllerName(_ raw: String?) -> String {
        guard let raw else { return "Mac" }
        let filteredScalars = raw.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }
        let trimmed = String(String.UnicodeScalarView(filteredScalars))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "Mac" }
        if trimmed.utf8.count <= 128 { return trimmed }
        var truncated = ""
        for ch in trimmed {
            if truncated.utf8.count + String(ch).utf8.count > 128 { break }
            truncated.append(ch)
        }
        let finalName = truncated.trimmingCharacters(in: .whitespacesAndNewlines)
        return finalName.isEmpty ? "Mac" : finalName
    }

    private static func safeErrorCode(_ error: Error, targetHost: String?) -> String {
        if let clientError = error as? CompanionClientError {
            switch clientError {
            case .remote(let code):
                return code
            case .timedOut:
                let isPrivateLan = targetHost.map(DirectDiscoveryWire.isPrivateLanOrLocalHost) ?? false
                return isPrivateLan ? "DIRECT_LAN_CONNECT_TIMED_OUT" : "CONNECTION_TIMED_OUT"
            case .cancelled:
                return "REQUEST_CANCELLED"
            default:
                break
            }
        }
        if let deviceError = error as? CompanionDeviceError { return deviceError.rawValue.uppercased() }
        if let routeError = error as? CompanionTargetRouteError { return "ROUTE_\(routeError)".uppercased() }
        return "DIRECT_PAIRING_FAILED"
    }
}
#endif
