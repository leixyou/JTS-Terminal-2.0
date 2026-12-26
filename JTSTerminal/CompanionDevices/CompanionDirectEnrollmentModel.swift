#if ENABLE_RDP_2
import Foundation
import Observation
import RemoteDesktopCore
import JTSCompanionClient
import JTSCompanionDevices
import JTSCompanionIPC

/// Unified parser for LAN direct pairing codes (`jtswin://pair/...` and `jtsmac://pair/...`).
nonisolated enum UnifiedCompanionInvitation: Equatable, Sendable {
    case windowsDirect(DirectPairingInvitation)
    case macDirect(DesktopPairingInvitation)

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
        return nil
    }
}

/// Manages direct LAN pairing against Windows Companion (`jtswin://pair/...`) via the sandboxed XPC transport helper.
/// Zero relay required; polls idempotently until the Windows operator approves or rejects.
@Observable @MainActor
final class CompanionDirectEnrollmentModel {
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
    private(set) var statusDetail: String?
    private var pollingTask: Task<Void, Never>?
    private let devices: CompanionDevicesModel
    private let bindings: CompanionTargetRouteStore

    init(devices: CompanionDevicesModel = .shared, bindings: CompanionTargetRouteStore = .shared) {
        self.devices = devices
        self.bindings = bindings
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
        phase = .idle
        statusDetail = nil
    }

    func cancel() {
        pollingTask?.cancel()
        pollingTask = nil
        if isBusy {
            phase = .idle
            statusDetail = nil
        }
    }

    func startPairing(invitation: DirectPairingInvitation,
                      targetID: UUID? = nil,
                      targetBinding: String? = nil,
                      authorize: @escaping CompanionDevicesModel.MCPAuthorityCheck = {}) {
        pollingTask?.cancel()
        activeInvitation = invitation
        phase = .requesting
        statusDetail = nil

        let pairingID = UUID()
        let grantID = UUID()
        let fileGrantID = UUID()
        let rdpGrantID = UUID()
        let controllerName = Host.current().localizedName ?? "Mac"

        pollingTask = Task { [weak self] in
            guard let self else { return }
            do {
                try authorize()
                let request = try await devices.directEnrollRequest(
                    invitation: invitation, controllerName: controllerName,
                    pairingID: pairingID, grantID: grantID, fileGrantID: fileGrantID, rdpGrantID: rdpGrantID
                )
                while !Task.isCancelled {
                    try authorize()
                    let client = CompanionTransportClient()
                    let reply = try await client.enrollDirect(request)
                    try Task.checkCancellation()
                    switch reply.status {
                    case "pending":
                        self.phase = .awaitingApproval
                        try await Task.sleep(for: .seconds(2))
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
                        if let targetID, let targetBinding {
                            try await bindings.requireAssignment(targetID: targetID, targetBinding: targetBinding, deviceID: deviceID)
                        }
                        _ = try await devices.mcpConnect(deviceID: deviceID, grantID: grantID, authorize: authorize)
                        try authorize()
                        if let targetID, let targetBinding {
                            try await bindings.bind(
                                targetID: targetID, targetBinding: targetBinding, deviceID: deviceID,
                                grantID: grantID, fileGrantID: fileGrantID, rdpGrantID: rdpGrantID,
                                pairingID: pairingID, desktopRoute: .companion
                            )
                        }
                        self.phase = .complete(deviceID: deviceID)
                        return
                    default:
                        self.phase = .failed("DIRECT_ENROLL_INVALID_REPLY")
                        return
                    }
                }
            } catch is CancellationError {
                if self.isBusy { self.phase = .idle }
            } catch {
                self.phase = .failed(Self.safeErrorCode(error))
            }
        }
    }

    private static func safeErrorCode(_ error: Error) -> String {
        if case CompanionClientError.remote(let code) = error { return code }
        if let deviceError = error as? CompanionDeviceError { return deviceError.rawValue.uppercased() }
        if let routeError = error as? CompanionTargetRouteError { return "ROUTE_\(routeError)".uppercased() }
        return "DIRECT_PAIRING_FAILED"
    }
}
#endif
