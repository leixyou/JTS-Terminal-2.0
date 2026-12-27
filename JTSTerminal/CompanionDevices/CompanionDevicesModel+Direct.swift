#if ENABLE_RDP_2
import Foundation
import JTSCompanionClient
import JTSCompanionDevices
import JTSCompanionIPC

extension CompanionDevicesModel {
    func applyRelaySnapshot(_ value: CompanionDeviceSnapshot, changedIDs: [UUID]) {
        applyDirectSnapshot(value, changedIDs: changedIDs)
    }

    /// Saves a pure LAN Direct Windows Companion identity (no relay station required),
    /// or attaches the direct LAN endpoint if the exact same peer SPKI already exists.
    func importDirectDevice(name: String, directHost: String, directPort: UInt16 = CompanionIPCOpen.defaultDirectPort,
                            peerSPKI: Data, peerDeviceID: String,
                            compatibility: Bool = false) async throws -> UUID {
        guard let snapshot = try await mcpSnapshot(createIdentity: true) else {
            throw CompanionDeviceError.notInitialized
        }
        if let saved = snapshot.devices.first(where: { $0.peerDeviceID == peerDeviceID }) {
            guard saved.revokedAt == nil else { throw CompanionDeviceError.deviceRevoked }
            guard saved.peerSPKI == peerSPKI, saved.allowWindows10TLS12 == compatibility else {
                throw CompanionDeviceError.identityChanged
            }
            let updated = try await withRegistry {
                try await registry.updateDirectEndpoint(deviceID: saved.id, directHost: directHost,
                                                        directPort: directPort, preference: .direct)
            }
            applyDirectSnapshot(updated, changedIDs: [saved.id], selectID: saved.id)
            return saved.id
        }
        guard !storeBusy else { throw CompanionDeviceError.operationInProgress }
        storeBusy = true
        defer { storeBusy = false }
        let added = try await withRegistry {
            try await registry.addDirectDevice(name: name, directHost: directHost, directPort: directPort,
                                               peerSPKI: peerSPKI, allowWindows10TLS12: compatibility,
                                               verifiedPeerDeviceID: peerDeviceID)
        }
        guard let refreshed = try await withRegistry({ try await registry.snapshot() }) else {
            throw CompanionDeviceError.storageUnavailable
        }
        applyDirectSnapshot(refreshed, changedIDs: [], selectID: added.id)
        return added.id
    }

    /// Verifies pinned mutual TLS on a candidate LAN direct endpoint before saving it to the encrypted vault.
    func verifyAndSaveDirectEndpoint(deviceID: UUID, host: String, port: UInt16,
                                     preference: CompanionTransportPreference? = nil) async -> Bool {
        guard !storeBusy else { return false }
        storeBusy = true
        defer { storeBusy = false }
        do {
            let directURL = try CompanionIPCOpen.directURL(host: host, port: port)
            let existing = try await withRegistry { try await registry.openConfiguration(deviceID: deviceID) }
            let candidate = CompanionIPCOpen(privateKey: existing.privateKey, peerSPKI: existing.peerSPKI,
                                             relayURL: directURL, allowWindows10TLS12: existing.allowWindows10TLS12)
            let client = makeConnection()
            do {
                let state = try await client.open(candidate)
                try state.validate()
                guard state.phase == "connected" else { throw CompanionDeviceError.invalidInput }
                await client.invalidate()
            } catch {
                await client.invalidate()
                throw error
            }
            let updated = try await withRegistry {
                try await registry.updateDirectEndpoint(deviceID: deviceID, directHost: host,
                                                        directPort: port, preference: preference)
            }
            applyDirectSnapshot(updated, changedIDs: [deviceID])
            return true
        } catch {
            storeFailed(error)
            return false
        }
    }

    func saveDirectEndpointUnverified(deviceID: UUID, host: String, port: UInt16,
                                      preference: CompanionTransportPreference? = nil) async -> Bool {
        guard !storeBusy else { return false }
        storeBusy = true
        defer { storeBusy = false }
        do {
            let updated = try await withRegistry {
                try await registry.updateDirectEndpoint(deviceID: deviceID, directHost: host,
                                                        directPort: port, preference: preference)
            }
            applyDirectSnapshot(updated, changedIDs: [deviceID])
            return true
        } catch {
            storeFailed(error)
            return false
        }
    }

    func updateTransportPreference(deviceID: UUID, preference: CompanionTransportPreference) async -> Bool {
        guard !storeBusy else { return false }
        storeBusy = true
        defer { storeBusy = false }
        do {
            let updated = try await withRegistry {
                try await registry.updateTransportPreference(deviceID: deviceID, preference: preference)
            }
            applyDirectSnapshot(updated, changedIDs: [deviceID])
            return true
        } catch {
            storeFailed(error)
            return false
        }
    }

    func clearDirectEndpoint(deviceID: UUID) async -> Bool {
        guard !storeBusy else { return false }
        storeBusy = true
        defer { storeBusy = false }
        do {
            let updated = try await withRegistry { try await registry.clearDirectEndpoint(deviceID: deviceID) }
            applyDirectSnapshot(updated, changedIDs: [deviceID])
            return true
        } catch {
            storeFailed(error)
            return false
        }
    }

    func attachRelay(deviceID: UUID, relayURL: String) async -> Bool {
        guard !storeBusy else { return false }
        storeBusy = true
        defer { storeBusy = false }
        do {
            let updated = try await withRegistry { try await registry.attachRelay(deviceID: deviceID, relayURL: relayURL) }
            applyDirectSnapshot(updated, changedIDs: [deviceID])
            return true
        } catch {
            storeFailed(error)
            return false
        }
    }

    func directEnrollRequest(invitation: DirectPairingInvitation, controllerName: String,
                             pairingID: UUID, grantID: UUID, fileGrantID: UUID,
                             rdpGrantID: UUID) async throws -> CompanionIPCDirectEnroll {
        _ = try await mcpSnapshot(createIdentity: true)
        return try await withRegistry {
            try await registry.directEnrollRequest(
                invitation: invitation, controllerName: controllerName,
                pairingID: pairingID, grantID: grantID, fileGrantID: fileGrantID, rdpGrantID: rdpGrantID
            )
        }
    }

    /// Resolves the best known control `grantID` for `deviceID` across live route state,
    /// durable `CompanionTargetRouteStore` (grant bundles, target routes, verified control grants),
    /// and durable `CompanionJobJournal` entries (`route.jobs`) so devices paired before `deviceGrants`
    /// existed recover automatically across app restarts.
    func recoverableControlGrantID(deviceID: UUID,
                                   explicitGrantID: UUID? = nil,
                                   routeStore: CompanionTargetRouteStore = .shared) async -> UUID? {
        let zero = UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0))
        if let explicitGrantID, explicitGrantID != zero {
            return explicitGrantID
        }
        if !loaded {
            await refresh()
        }
        if let current = routes[deviceID]?.verifiedGrant, current != zero {
            return current
        }
        if let stored = try? await routeStore.preferredControlGrantID(deviceID: deviceID), stored != zero {
            return stored
        }
        if let jobGrant = routes[deviceID]?.jobs
            .max(by: { $0.metadata.createdAt < $1.metadata.createdAt })?
            .metadata.grantID,
           jobGrant != zero {
            return jobGrant
        }
        return nil
    }

    /// Connects the pinned control transport (if not already connected) and automatically verifies
    /// the saved Windows control grant so interactive PowerShell tasks and desktop authorization work in 1 click.
    func connectAndVerifySavedGrant(deviceID: UUID? = nil,
                                    explicitGrantID: UUID? = nil,
                                    routeStore: CompanionTargetRouteStore = .shared,
                                    authorize: (() throws -> Void)? = nil) async {
        if !loaded {
            await refresh()
        }
        guard let id = deviceID ?? selectedID else { return }
        if routes[id]?.hasRoute != true {
            await connect(deviceID: id, authorize: authorize)
        }
        guard let route = routes[id], route.hasRoute else { return }
        let savedGrant = await recoverableControlGrantID(
            deviceID: id,
            explicitGrantID: explicitGrantID,
            routeStore: routeStore
        )
        if let savedGrant {
            if route.verifiedGrant != savedGrant {
                await checkGrant(savedGrant.uuidString, deviceID: id, authorize: authorize)
            }
            if route.verifiedGrant == savedGrant {
                try? await routeStore.saveVerifiedControlGrant(deviceID: id, grantID: savedGrant)
            }
        }
    }
}
#endif
