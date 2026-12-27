#if ENABLE_RDP_2
import Foundation
import JTSCompanionDevices

nonisolated enum CompanionDesktopRoutePreference: String, Codable, Sendable {
    case rdp, companion

    /// Access-code enrollment opens a new target over RDP; the Companion desktop
    /// is an explicit, experimental choice. Re-enrolling keeps the route already chosen.
    static func afterEnrollment(replacing existing: CompanionTargetRouteBinding?) -> Self {
        existing?.effectiveDesktopRoute ?? .rdp
    }
}

nonisolated struct CompanionPendingDesktopAuthorization: Codable, Equatable, Sendable {
    let grantID: UUID
    let issuedAt: Date
    let expiresAt: Date
}

/// Durable grant epoch issued during Direct LAN or Relay enrollment, keyed by local `deviceID`
/// so unassigned pairings (`targetID == nil`), app restarts, and later session bindings never lose
/// `(pairingID, grantID, fileGrantID, rdpGrantID)`.
nonisolated struct CompanionDeviceGrantBundle: Codable, Equatable, Sendable {
    let deviceID: UUID
    let pairingID: UUID
    let grantID: UUID
    var fileGrantID: UUID? = nil
    var rdpGrantID: UUID? = nil
}

/// Durable control-only grant fallback recorded when an already-paired device verifies a control
/// `grantID` (or recovers one from `CompanionJobJournal`), ensuring control auto-verification and
/// workspace command execution survive app restarts even for devices paired before `deviceGrants` existed.
nonisolated struct CompanionVerifiedControlGrant: Codable, Equatable, Sendable {
    let deviceID: UUID
    let grantID: UUID
}

nonisolated struct CompanionTargetRouteBinding: Codable, Equatable, Sendable {
    let targetID: UUID
    let targetBinding: String
    let deviceID: UUID
    let grantID: UUID
    var fileGrantID: UUID? = nil
    var rdpGrantID: UUID? = nil
    var pairingID: UUID? = nil
    var desktopRoute: CompanionDesktopRoutePreference? = nil
    var desktopGrantID: UUID? = nil
    var desktopGrantExpiresAt: Date? = nil
    var pendingDesktopAuthorization: CompanionPendingDesktopAuthorization? = nil
    var effectiveDesktopRoute: CompanionDesktopRoutePreference { desktopRoute ?? .rdp }
}

nonisolated enum CompanionTargetRouteError: Error, Equatable { case invalid, changed, busy, deviceAssigned, targetAssigned }

/// The route is bound to the existing profile identity as well as its UUID.
/// Changing a saved endpoint cannot silently inherit another machine's route.
actor CompanionTargetRouteStore {
    static let shared = CompanionTargetRouteStore(persistence: CompanionVaultPersistence(
        account: "jts.companion.target-routes.v1"))
    private let persistence: any CompanionDevicePersistence
    private var mutating = false
    private struct Owner: Codable, Equatable {
        let targetID: UUID
        let targetBinding: String
        let deviceID: UUID
    }
    private struct Document: Codable {
        var version: Int
        var routes: [CompanionTargetRouteBinding]
        var owners: [Owner]?
        var deviceGrants: [CompanionDeviceGrantBundle]? = nil
        var verifiedControlGrants: [CompanionVerifiedControlGrant]? = nil
    }

    init(persistence: any CompanionDevicePersistence) { self.persistence = persistence }

    func binding(targetID: UUID, targetBinding: String) async throws -> CompanionTargetRouteBinding? {
        let (_, document) = try await read()
        guard let route = document.routes.first(where: { $0.targetID == targetID }) else { return nil }
        guard route.targetBinding == targetBinding else { throw CompanionTargetRouteError.changed }
        return route
    }

    func saveDeviceGrantBundle(_ bundle: CompanionDeviceGrantBundle) async throws {
        guard !mutating else { throw CompanionTargetRouteError.busy }
        guard Self.validGrantBundle(bundle) else { throw CompanionTargetRouteError.invalid }
        mutating = true; defer { mutating = false }
        let (before, original) = try await read()
        var document = original
        var grants = document.deviceGrants ?? []
        grants.removeAll { $0.deviceID == bundle.deviceID }
        grants.append(bundle)
        guard grants.count <= 256 else { throw CompanionTargetRouteError.invalid }
        document.deviceGrants = grants
        try await save(document, replacing: before)
        NotificationCenter.default.post(name: .jtsCompanionDeviceTrustChanged, object: bundle.deviceID)
    }

    func deviceGrantBundle(deviceID: UUID) async throws -> CompanionDeviceGrantBundle? {
        let (_, document) = try await read()
        return Self.resolvedGrantBundle(for: deviceID, in: document)
    }

    func preferredControlGrantID(deviceID: UUID) async throws -> UUID? {
        let (_, document) = try await read()
        if let saved = document.deviceGrants?.first(where: { $0.deviceID == deviceID }) {
            return saved.grantID
        }
        if let routeGrant = document.routes.first(where: { $0.deviceID == deviceID })?.grantID {
            return routeGrant
        }
        return document.verifiedControlGrants?.first(where: { $0.deviceID == deviceID })?.grantID
    }

    func saveVerifiedControlGrant(deviceID: UUID, grantID: UUID) async throws {
        guard !mutating else { throw CompanionTargetRouteError.busy }
        let entry = CompanionVerifiedControlGrant(deviceID: deviceID, grantID: grantID)
        guard Self.validVerifiedControlGrant(entry) else { throw CompanionTargetRouteError.invalid }
        mutating = true; defer { mutating = false }
        let (before, original) = try await read()
        if original.verifiedControlGrants?.first(where: { $0.deviceID == deviceID })?.grantID == grantID {
            return
        }
        var document = original
        var controlGrants = document.verifiedControlGrants ?? []
        controlGrants.removeAll { $0.deviceID == deviceID }
        controlGrants.append(entry)
        guard controlGrants.count <= 256 else { throw CompanionTargetRouteError.invalid }
        document.verifiedControlGrants = controlGrants
        try await save(document, replacing: before)
        NotificationCenter.default.post(name: .jtsCompanionDeviceTrustChanged, object: deviceID)
    }

    func routesForDevice(deviceID: UUID) async throws -> [CompanionTargetRouteBinding] {
        let (_, document) = try await read()
        return document.routes.filter { $0.deviceID == deviceID }
    }

    /// Best-effort read-only lookup of the saved control grant ID bound to a paired Companion device.
    func boundGrantID(forDeviceID deviceID: UUID) async -> UUID? {
        guard let (_, document) = try? await read() else { return nil }
        return document.routes.first(where: { $0.deviceID == deviceID })?.grantID
    }

    /// Best-effort read-only lookup of the saved target UUID bound to a paired Companion device.
    func boundTargetID(forDeviceID deviceID: UUID) async -> UUID? {
        guard let (_, document) = try? await read() else { return nil }
        return document.routes.first(where: { $0.deviceID == deviceID })?.targetID
    }

    /// Best-effort read-only map of paired Companion device IDs to their bound sidebar target IDs.
    func boundTargetMap() async -> [UUID: UUID] {
        guard let (_, document) = try? await read() else { return [:] }
        var map: [UUID: UUID] = [:]
        for route in document.routes {
            map[route.deviceID] = route.targetID
        }
        return map
    }

    /// Best-effort read-only set of sidebar target IDs currently bound to a Companion device.
    func boundTargetIDs() async -> Set<UUID> {
        guard let (_, document) = try? await read() else { return [] }
        return Set(document.routes.map(\.targetID))
    }

    func bind(targetID: UUID, targetBinding: String, deviceID: UUID, grantID: UUID,
              fileGrantID: UUID? = nil, rdpGrantID: UUID? = nil, pairingID: UUID? = nil,
              desktopRoute: CompanionDesktopRoutePreference? = nil) async throws {
        guard !mutating else { throw CompanionTargetRouteError.busy }
        var route = CompanionTargetRouteBinding(targetID: targetID, targetBinding: targetBinding,
                                               deviceID: deviceID, grantID: grantID,
                                               fileGrantID: fileGrantID, rdpGrantID: rdpGrantID, pairingID: pairingID)
        route.desktopRoute = desktopRoute
        guard Self.valid(route) else { throw CompanionTargetRouteError.invalid }
        mutating = true; defer { mutating = false }
        let (before, original) = try await read()
        var document = original
        try Self.checkOwner(targetID: targetID, targetBinding: targetBinding, deviceID: deviceID, document: document)
        if let storedBundle = document.deviceGrants?.first(where: { $0.deviceID == deviceID && $0.grantID == grantID }) {
            for (saved, incoming) in [(Optional(storedBundle.pairingID), pairingID),
                                      (storedBundle.fileGrantID, fileGrantID),
                                      (storedBundle.rdpGrantID, rdpGrantID)] {
                if let saved, let incoming, saved != incoming { throw CompanionTargetRouteError.changed }
            }
            route.pairingID = pairingID ?? storedBundle.pairingID
            route.fileGrantID = fileGrantID ?? storedBundle.fileGrantID
            route.rdpGrantID = rdpGrantID ?? storedBundle.rdpGrantID
            route.desktopRoute = desktopRoute ?? .companion
            guard Self.valid(route) else { throw CompanionTargetRouteError.invalid }
        }
        if let previous = document.routes.first(where: { $0.targetID == targetID && $0.deviceID == deviceID && $0.grantID == grantID }) {
            // A normal bind can omit epoch metadata; it must not erase or rewrite
            // the verified epoch needed to revoke this same control grant.
            for (old, new) in [(previous.pairingID, route.pairingID), (previous.fileGrantID, route.fileGrantID), (previous.rdpGrantID, route.rdpGrantID)] {
                if let old, let new, old != new { throw CompanionTargetRouteError.changed }
            }
            route.pairingID = route.pairingID ?? previous.pairingID
            route.fileGrantID = route.fileGrantID ?? previous.fileGrantID
            route.rdpGrantID = route.rdpGrantID ?? previous.rdpGrantID
            route.desktopRoute = desktopRoute ?? previous.desktopRoute ?? route.desktopRoute
            route.desktopGrantID = previous.desktopGrantID
            route.desktopGrantExpiresAt = previous.desktopGrantExpiresAt
            route.pendingDesktopAuthorization = previous.pendingDesktopAuthorization
            guard Self.valid(route) else { throw CompanionTargetRouteError.invalid }
        }
        if !(document.owners ?? []).contains(where: { $0.deviceID == deviceID }) {
            document.owners = (document.owners ?? []) + [Owner(targetID: targetID, targetBinding: targetBinding, deviceID: deviceID)]
        }
        document.routes.removeAll { $0.targetID == targetID }
        document.routes.append(route)
        guard document.routes.count <= 256, (document.owners?.count ?? 0) <= 256 else { throw CompanionTargetRouteError.invalid }
        try await save(document, replacing: before)
        NotificationCenter.default.post(name: .jtsCompanionTargetRouteChanged, object: targetID)
    }

    /// Binds a paired Windows Companion device to a local `RemoteSession` using its stored
    /// `CompanionDeviceGrantBundle` (auto-populating `grantID`, `fileGrantID`, `rdpGrantID`,
    /// `pairingID`, and `desktopRoute`). `allowOwnerUpdate` is reserved exclusively for explicit
    /// local Human GUI pairing / workspace-open actions so deleted or edited profiles can be re-linked.
    @discardableResult
    func bindSavedDeviceToTarget(targetID: UUID,
                                 targetBinding: String,
                                 deviceID: UUID,
                                 bundle explicitBundle: CompanionDeviceGrantBundle? = nil,
                                 fallbackGrantID: UUID? = nil,
                                 desktopRoute: CompanionDesktopRoutePreference = .companion,
                                 allowOwnerUpdate: Bool = false) async throws -> CompanionTargetRouteBinding {
        guard !mutating else { throw CompanionTargetRouteError.busy }
        let zero = UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0))
        if let explicitBundle {
            guard explicitBundle.deviceID == deviceID, Self.validGrantBundle(explicitBundle) else {
                throw CompanionTargetRouteError.invalid
            }
        }
        if let fallbackGrantID {
            guard deviceID != zero, fallbackGrantID != zero else {
                throw CompanionTargetRouteError.invalid
            }
        }
        mutating = true; defer { mutating = false }
        let (before, original) = try await read()
        var document = original
        if let explicitBundle {
            var grants = document.deviceGrants ?? []
            grants.removeAll { $0.deviceID == deviceID }
            grants.append(explicitBundle)
            guard grants.count <= 256 else { throw CompanionTargetRouteError.invalid }
            document.deviceGrants = grants
        }
        let resolvedBundle = explicitBundle ?? Self.resolvedGrantBundle(for: deviceID, in: document)
        let existingDeviceRoute = document.routes.first { $0.deviceID == deviceID }
        let savedControlGrantID = document.verifiedControlGrants?.first { $0.deviceID == deviceID }?.grantID
        guard let grantID = resolvedBundle?.grantID ?? existingDeviceRoute?.grantID ?? savedControlGrantID ?? fallbackGrantID else {
            throw CompanionTargetRouteError.invalid
        }
        if resolvedBundle == nil {
            var controlGrants = document.verifiedControlGrants ?? []
            controlGrants.removeAll { $0.deviceID == deviceID }
            controlGrants.append(CompanionVerifiedControlGrant(deviceID: deviceID, grantID: grantID))
            guard controlGrants.count <= 256 else { throw CompanionTargetRouteError.invalid }
            document.verifiedControlGrants = controlGrants
        }
        var route = CompanionTargetRouteBinding(
            targetID: targetID,
            targetBinding: targetBinding,
            deviceID: deviceID,
            grantID: grantID,
            fileGrantID: resolvedBundle?.fileGrantID ?? existingDeviceRoute?.fileGrantID,
            rdpGrantID: resolvedBundle?.rdpGrantID ?? existingDeviceRoute?.rdpGrantID,
            pairingID: resolvedBundle?.pairingID ?? existingDeviceRoute?.pairingID,
            desktopRoute: desktopRoute
        )
        if let previous = document.routes.first(where: {
            $0.targetID == targetID &&
            $0.targetBinding == targetBinding &&
            $0.deviceID == deviceID &&
            $0.grantID == route.grantID &&
            $0.pairingID == route.pairingID
        }) {
            route.desktopGrantID = previous.desktopGrantID
            route.desktopGrantExpiresAt = previous.desktopGrantExpiresAt
            route.pendingDesktopAuthorization = previous.pendingDesktopAuthorization
        }
        guard Self.valid(route) else { throw CompanionTargetRouteError.invalid }

        var displacedTargetIDs: [UUID] = []
        if allowOwnerUpdate {
            displacedTargetIDs = document.routes
                .filter { $0.deviceID == deviceID && $0.targetID != targetID }
                .map(\.targetID)
            document.routes.removeAll { $0.targetID == targetID || $0.deviceID == deviceID }
            var owners = document.owners ?? []
            owners.removeAll { $0.targetID == targetID || $0.deviceID == deviceID }
            owners.append(Owner(targetID: targetID, targetBinding: targetBinding, deviceID: deviceID))
            document.owners = owners
        } else {
            try Self.checkOwner(targetID: targetID, targetBinding: targetBinding, deviceID: deviceID, document: document)
            if !(document.owners ?? []).contains(where: { $0.deviceID == deviceID }) {
                document.owners = (document.owners ?? []) + [Owner(targetID: targetID, targetBinding: targetBinding, deviceID: deviceID)]
            }
            document.routes.removeAll { $0.targetID == targetID }
        }
        document.routes.append(route)
        guard document.routes.count <= 256, (document.owners?.count ?? 0) <= 256 else {
            throw CompanionTargetRouteError.invalid
        }
        try await save(document, replacing: before)
        for displaced in displacedTargetIDs {
            NotificationCenter.default.post(name: .jtsCompanionTargetRouteChanged, object: displaced)
        }
        NotificationCenter.default.post(name: .jtsCompanionTargetRouteChanged, object: targetID)
        return route
    }

    /// Called only after a pinned Windows signature confirms durable desktop
    /// authorization. Persisted legacy RDP routes never acquire it implicitly.
    func saveDesktopAuthorization(expected: CompanionTargetRouteBinding, grantID: UUID, expiresAt: Date) async throws {
        guard !mutating else { throw CompanionTargetRouteError.busy }
        mutating = true; defer { mutating = false }
        let (before, original) = try await read()
        guard let index = original.routes.firstIndex(of: expected), expected.effectiveDesktopRoute == .companion,
              expected.pairingID != nil, expiresAt > Date() else { throw CompanionTargetRouteError.changed }
        var document = original
        document.routes[index].desktopGrantID = grantID
        if let pending = expected.pendingDesktopAuthorization {
            guard pending.grantID == grantID, abs(pending.expiresAt.timeIntervalSince(expiresAt)) < 1 else {
                throw CompanionTargetRouteError.changed
            }
        }
        document.routes[index].desktopGrantExpiresAt = expiresAt
        document.routes[index].pendingDesktopAuthorization = nil
        guard Self.valid(document.routes[index]) else { throw CompanionTargetRouteError.invalid }
        try await save(document, replacing: before)
        NotificationCenter.default.post(name: .jtsCompanionTargetRouteChanged, object: expected.targetID)
    }

    /// Preserve the exact unsigned transcript before crossing the network. A
    /// lost Windows acknowledgement retries the same delegation, not a new ID.
    func prepareDesktopAuthorization(expected: CompanionTargetRouteBinding, now: Date = Date()) async throws -> CompanionTargetRouteBinding {
        guard !mutating else { throw CompanionTargetRouteError.busy }
        mutating = true; defer { mutating = false }
        let (before, original) = try await read()
        guard let index = original.routes.firstIndex(of: expected), expected.effectiveDesktopRoute == .companion,
              expected.pairingID != nil else { throw CompanionTargetRouteError.changed }
        if let pending = expected.pendingDesktopAuthorization, pending.expiresAt > now { return expected }
        var document = original
        document.routes[index].pendingDesktopAuthorization = CompanionPendingDesktopAuthorization(grantID: UUID(),
            issuedAt: Date(timeIntervalSince1970: floor(now.timeIntervalSince1970)),
            expiresAt: Date(timeIntervalSince1970: floor(now.timeIntervalSince1970) + 30 * 86400))
        guard Self.valid(document.routes[index]) else { throw CompanionTargetRouteError.invalid }
        try await save(document, replacing: before)
        return document.routes[index]
    }

    /// Only an authenticated, explicit stale-uncommitted rejection permits a
    /// new proof. A timeout or lost acknowledgement keeps the original proof.
    func discardRejectedDesktopAuthorization(expected: CompanionTargetRouteBinding) async throws -> CompanionTargetRouteBinding {
        guard !mutating else { throw CompanionTargetRouteError.busy }
        mutating = true; defer { mutating = false }
        let (before, original) = try await read()
        guard let index = original.routes.firstIndex(of: expected), expected.pendingDesktopAuthorization != nil else {
            throw CompanionTargetRouteError.changed
        }
        var document = original; document.routes[index].pendingDesktopAuthorization = nil
        try await save(document, replacing: before)
        return document.routes[index]
    }

    func chooseDesktopRoute(expected: CompanionTargetRouteBinding, preference: CompanionDesktopRoutePreference) async throws {
        guard !mutating else { throw CompanionTargetRouteError.busy }
        mutating = true; defer { mutating = false }
        let (before, original) = try await read()
        guard let index = original.routes.firstIndex(of: expected) else { throw CompanionTargetRouteError.changed }
        var document = original; document.routes[index].desktopRoute = preference
        try await save(document, replacing: before)
        NotificationCenter.default.post(name: .jtsCompanionTargetRouteChanged, object: expected.targetID)
    }

    /// Check before contacting a saved peer. Public device/grant IDs are not
    /// authority to borrow another profile's machine or replace its identity.
    func requireAssignment(targetID: UUID, targetBinding: String, deviceID: UUID) async throws {
        let (_, document) = try await read()
        try Self.checkOwner(targetID: targetID, targetBinding: targetBinding, deviceID: deviceID, document: document)
    }

    private static func checkOwner(targetID: UUID, targetBinding: String, deviceID: UUID, document: Document) throws {
        for owner in document.owners ?? [] {
            if owner.deviceID == deviceID && (owner.targetID != targetID || owner.targetBinding != targetBinding) {
                throw CompanionTargetRouteError.deviceAssigned
            }
            if owner.targetID == targetID && (owner.deviceID != deviceID || owner.targetBinding != targetBinding) {
                throw CompanionTargetRouteError.targetAssigned
            }
        }
    }

    func remove(targetID: UUID) async throws {
        guard !mutating else { throw CompanionTargetRouteError.busy }
        mutating = true; defer { mutating = false }
        let (before, original) = try await read()
        guard original.routes.contains(where: { $0.targetID == targetID }) else { return }
        var document = original
        document.routes.removeAll { $0.targetID == targetID }
        try await save(document, replacing: before)
        NotificationCenter.default.post(name: .jtsCompanionTargetRouteChanged, object: targetID)
    }

    private func read() async throws -> (String?, Document) {
        guard let text = try await persistence.load() else { return (nil, Document(version: 2, routes: [], owners: [])) }
        guard text.utf8.count <= 256 * 1024,
              let data = text.data(using: .utf8),
              var document = try? JSONDecoder().decode(Document.self, from: data),
              [1, 2].contains(document.version), document.routes.count <= 256,
              document.routes.allSatisfy(Self.valid),
              Set(document.routes.map(\.targetID)).count == document.routes.count else {
            throw CompanionTargetRouteError.invalid
        }
        if document.version == 1 {
            guard document.owners == nil else { throw CompanionTargetRouteError.invalid }
            document.owners = document.routes.map { Owner(targetID: $0.targetID, targetBinding: $0.targetBinding, deviceID: $0.deviceID) }
            document.version = 2
        }
        let deviceGrants = document.deviceGrants ?? []
        let verifiedControlGrants = document.verifiedControlGrants ?? []
        guard let owners = document.owners, owners.count <= 256,
              deviceGrants.count <= 256,
              Set(deviceGrants.map(\.deviceID)).count == deviceGrants.count,
              deviceGrants.allSatisfy(Self.validGrantBundle),
              verifiedControlGrants.count <= 256,
              Set(verifiedControlGrants.map(\.deviceID)).count == verifiedControlGrants.count,
              verifiedControlGrants.allSatisfy(Self.validVerifiedControlGrant),
              Set(owners.map(\.deviceID)).count == owners.count,
              Set(owners.map(\.targetID)).count == owners.count,
              owners.allSatisfy({ $0.targetID != UUID(uuid: (0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0)) &&
                  $0.deviceID != UUID(uuid: (0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0)) && Self.validBinding($0.targetBinding) }),
              document.routes.allSatisfy({ route in owners.contains(Owner(targetID: route.targetID,
                  targetBinding: route.targetBinding, deviceID: route.deviceID)) }) else { throw CompanionTargetRouteError.invalid }
        return (text, document)
    }

    private static func resolvedGrantBundle(for deviceID: UUID, in document: Document) -> CompanionDeviceGrantBundle? {
        if let saved = document.deviceGrants?.first(where: { $0.deviceID == deviceID }) {
            return saved
        }
        if let route = document.routes.first(where: { $0.deviceID == deviceID }),
           let pairingID = route.pairingID {
            return CompanionDeviceGrantBundle(
                deviceID: deviceID,
                pairingID: pairingID,
                grantID: route.grantID,
                fileGrantID: route.fileGrantID,
                rdpGrantID: route.rdpGrantID
            )
        }
        return nil
    }

    private static func validGrantBundle(_ value: CompanionDeviceGrantBundle) -> Bool {
        let zero = UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0))
        let grants = [value.grantID, value.fileGrantID, value.rdpGrantID, value.pairingID].compactMap { $0 }
        return value.deviceID != zero && value.pairingID != zero && value.grantID != zero &&
            value.fileGrantID != zero && value.rdpGrantID != zero &&
            Set(grants).count == grants.count
    }

    private static func validVerifiedControlGrant(_ value: CompanionVerifiedControlGrant) -> Bool {
        let zero = UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0))
        return value.deviceID != zero && value.grantID != zero && value.deviceID != value.grantID
    }

    private func save(_ document: Document, replacing previous: String?) async throws {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        let value = String(decoding: try encoder.encode(document), as: UTF8.self)
        if let previous { try await persistence.replace(expected: previous, with: value) }
        else { try await persistence.create(value) }
    }

    private static func valid(_ value: CompanionTargetRouteBinding) -> Bool {
        let zero = UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0))
        let grants = [value.grantID, value.fileGrantID, value.rdpGrantID, value.pairingID, value.desktopGrantID, value.pendingDesktopAuthorization?.grantID].compactMap { $0 }
        return value.targetID != zero && value.deviceID != zero && value.grantID != zero &&
            value.fileGrantID != zero && value.rdpGrantID != zero && value.pairingID != zero &&
            value.desktopGrantID != zero &&
            (value.pendingDesktopAuthorization.map({ $0.grantID != zero && $0.expiresAt > $0.issuedAt &&
                $0.expiresAt.timeIntervalSince($0.issuedAt) <= 366 * 86400 && value.pairingID != nil }) ?? true) &&
            ((value.desktopGrantID == nil && value.desktopGrantExpiresAt == nil) ||
             (value.desktopGrantID != nil && value.desktopGrantExpiresAt != nil && value.pairingID != nil)) &&
            Set(grants).count == grants.count &&
            validBinding(value.targetBinding)
    }

    private static func validBinding(_ value: String) -> Bool {
        value.utf8.count == 64 && value.utf8.allSatisfy {
                (48...57).contains($0) || (97...102).contains($0)
            }
    }
}

extension Notification.Name {
    static let jtsCompanionTargetRouteChanged = Notification.Name("jts.companion.target-route-changed")
    static let jtsCompanionDeviceTrustChanged = Notification.Name("jts.companion.device-trust-changed")
    static let jtsSelectCompanionSession = Notification.Name("jts.companion.select-session")
}
#endif
