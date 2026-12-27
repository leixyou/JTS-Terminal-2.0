#if ENABLE_RDP_2
import AppKit
import Foundation
import JTSCompanionDevices
import JTSCompanionIPC
import SwiftData

/// Coordinates resolving, auto-creating, and auto-binding Non-RDP Windows Companion
/// `RemoteSession` profiles (`desktopRoute = .companion`), ensuring opening a paired
/// Windows device goes straight into Non-RDP Companion Desktop + PowerShell Commands
/// without ever prompting for RDP 3389 credentials or attempting FreeRDP TCP 3389.
@MainActor
enum CompanionWorkspaceLauncher {
    @discardableResult
    static func ensureCompanionSession(
        for device: CompanionSavedDevice,
        explicitTargetID: UUID? = nil,
        fallbackHost: String? = nil,
        bundle: CompanionDeviceGrantBundle? = nil,
        fallbackGrantID: UUID? = nil,
        in modelContext: ModelContext,
        sessions: [RemoteSession],
        devices: CompanionDevicesModel = .shared,
        bindings: CompanionTargetRouteStore = .shared,
        desktopRuntime: CompanionDesktopRuntime = .shared
    ) async throws -> RemoteSession {
        if !devices.loaded {
            await devices.refresh()
        }
        let resolvedFallbackGrant = await devices.recoverableControlGrantID(
            deviceID: device.id,
            explicitGrantID: fallbackGrantID,
            routeStore: bindings
        )

        let windowsSessions = sessions.filter { $0.connectionType == .rdp }
        let effectiveHost = (device.directHost ?? fallbackHost ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let boundRoutes = (try? await bindings.routesForDevice(deviceID: device.id)) ?? []
        let boundTargetIDs = Set(boundRoutes.map(\.targetID))

        // Fail before mutating SwiftData if no grant bundle, route, or historical control grant exists at all.
        let hasUsableGrant: Bool
        if bundle != nil || !boundRoutes.isEmpty || resolvedFallbackGrant != nil {
            hasUsableGrant = true
        } else {
            hasUsableGrant = (try? await bindings.preferredControlGrantID(deviceID: device.id)) != nil
        }
        guard hasUsableGrant else {
            throw CompanionTargetRouteError.invalid
        }

        let resolvedSession: RemoteSession
        if let explicitTargetID,
           let selected = windowsSessions.first(where: { $0.targetID == explicitTargetID }) {
            resolvedSession = selected
        } else if let alreadyBound = windowsSessions.first(where: { boundTargetIDs.contains($0.targetID) }) {
            resolvedSession = alreadyBound
        } else if let matched = windowsSessions.first(where: { session in
            (!effectiveHost.isEmpty && session.host.caseInsensitiveCompare(effectiveHost) == .orderedSame)
                || session.name.caseInsensitiveCompare(device.name) == .orderedSame
        }) {
            resolvedSession = matched
        } else {
            let hostToUse = effectiveHost.isEmpty ? device.name : effectiveHost
            let portToUse = Int(device.directPort ?? CompanionIPCOpen.defaultDirectPort)
            let created = RemoteSession(
                name: device.name,
                host: hostToUse,
                username: "Companion",
                port: portToUse,
                connectionType: .rdp
            )
            created.mcpEnabled = true
            created.mcpUpdatedAt = Date()
            modelContext.insert(created)
            try? modelContext.save()
            resolvedSession = created
        }

        var didMutateSession = false
        if resolvedSession.host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            resolvedSession.host = effectiveHost.isEmpty ? device.name : effectiveHost
            didMutateSession = true
        }
        if resolvedSession.username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            resolvedSession.username = "Companion"
            didMutateSession = true
        }
        if !(1...65_535).contains(resolvedSession.port) {
            resolvedSession.port = Int(device.directPort ?? CompanionIPCOpen.defaultDirectPort)
            didMutateSession = true
        }
        if didMutateSession {
            resolvedSession.updatedAt = Date()
            try? modelContext.save()
        }

        _ = try await bindings.bindSavedDeviceToTarget(
            targetID: resolvedSession.targetID,
            targetBinding: resolvedSession.mcpGrantTargetBinding,
            deviceID: device.id,
            bundle: bundle,
            fallbackGrantID: resolvedFallbackGrant,
            desktopRoute: .companion,
            allowOwnerUpdate: true
        )
        desktopRuntime.cacheRoutePreference(.companion, for: resolvedSession.targetID)
        return resolvedSession
    }

    @discardableResult
    static func openCompanionWorkspace(
        for device: CompanionSavedDevice,
        explicitTargetID: UUID? = nil,
        fallbackHost: String? = nil,
        bundle: CompanionDeviceGrantBundle? = nil,
        fallbackGrantID: UUID? = nil,
        in modelContext: ModelContext,
        sessions: [RemoteSession],
        devices: CompanionDevicesModel = .shared,
        bindings: CompanionTargetRouteStore = .shared,
        desktopRuntime: CompanionDesktopRuntime = .shared,
        openDesktopWindow: Bool = true,
        connectDesktopImmediately: Bool = true
    ) async throws -> RemoteSession {
        let session = try await ensureCompanionSession(
            for: device,
            explicitTargetID: explicitTargetID,
            fallbackHost: fallbackHost,
            bundle: bundle,
            fallbackGrantID: fallbackGrantID,
            in: modelContext,
            sessions: sessions,
            devices: devices,
            bindings: bindings,
            desktopRuntime: desktopRuntime
        )

        NotificationCenter.default.post(
            name: .jtsSelectCompanionSession,
            object: session.targetID,
            userInfo: ["targetId": session.targetID.uuidString.lowercased()]
        )

        if openDesktopWindow {
            RDPDesktopWindowCoordinator.shared.open(session, activate: true)
            if connectDesktopImmediately {
                Task { @MainActor in
                    _ = try? await CompanionDesktopRuntime.shared.open(target: session)
                }
            }
        } else {
            _ = MainWindowLifecycle.bringExistingMainWindowToFront()
        }
        return session
    }
}
#endif
