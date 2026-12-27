#if ENABLE_RDP_2
import AppKit
import CryptoKit
import Foundation
import JTSCompanionClient
import JTSCompanionDevices
import JTSCompanionIPC
import JTSRelayEnrollment
import RemoteDesktopCore
import SwiftUI
import Testing
@testable import JTSTerminal

@MainActor @Suite(.serialized)
struct CompanionDirectLANTests {
    @Test func unifiedInvitationParserDetectsWindowsAndMacAndRejectsInvalidCodes() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)

        let peerSPKI = P256.Signing.PrivateKey().publicKey.derRepresentation
        let peerDeviceID = try CompanionDeviceRegistry.peerDeviceID(forSPKI: peerSPKI)
        let winInvite = try DirectPairingInvitation(
            name: "Dev Windows Box",
            host: "192.168.10.20",
            port: 49872,
            companionDeviceId: peerDeviceID,
            companionSpkiBase64: peerSPKI.base64EncodedString(),
            invitationId: UUID().uuidString.lowercased(),
            secretBase64: Data(repeating: 0x5A, count: 32).base64EncodedString(),
            expiresAtUnixSeconds: Int64(now.timeIntervalSince1970) + 300
        )
        let winCode = try winInvite.encodedCode()
        #expect(UnifiedCompanionInvitation.parse("  \(winCode)\n", now: now) == .windowsDirect(winInvite))
        #expect(UnifiedCompanionInvitation.parse(winCode, now: now.addingTimeInterval(301)) == nil)

        let macInvite = DesktopPairingInvitation(
            serverID: UUID(),
            host: "192.168.10.30",
            port: 49871,
            psk: Data(repeating: 0x33, count: 32),
            invitationToken: try DesktopSecret.randomToken(),
            expiresAt: now.addingTimeInterval(300)
        )
        let macCode = try macInvite.encodedCode()
        #expect(UnifiedCompanionInvitation.parse(macCode, now: now) == .macDirect(macInvite))
        #expect(UnifiedCompanionInvitation.parse(macCode, now: now.addingTimeInterval(301)) == nil)

        #expect(UnifiedCompanionInvitation.parse("") == nil)
        #expect(UnifiedCompanionInvitation.parse("https://relay.example.com") == nil)
        #expect(UnifiedCompanionInvitation.parse("jtswin://pair/not-valid") == nil)
        #expect(UnifiedCompanionInvitation.parse("jtsmac://pair/not-valid") == nil)

        let relayCode = try EnrollmentCode(
            relayOrigin: "https://relay.example.com",
            invitationId: "11111111-2222-4333-8444-555555555555"
        )
        #expect(UnifiedCompanionInvitation.parse(relayCode.presentation, now: now)
                == .relayAccessCode(relayOrigin: "https://relay.example.com", invitationID: "11111111-2222-4333-8444-555555555555"))
    }

    @Test func discoveryTargetInvitationAndLanDiagnosticsPreserveZeroPasteContract() throws {
        let peerSPKI = P256.Signing.PrivateKey().publicKey.derRepresentation
        let peerDeviceID = try CompanionDeviceRegistry.peerDeviceID(forSPKI: peerSPKI)
        let target = try DiscoveredWindowsCompanion(
            name: "WORKSTATION-WIN",
            host: "192.168.10.20",
            port: 49872,
            companionDeviceId: peerDeviceID,
            companionSpkiBase64: peerSPKI.base64EncodedString(),
            allowWindows10TLS12: false
        )
        let inviteID = UUID()
        let invite = try DirectPairingInvitation.forDiscovery(target: target, invitationID: inviteID)
        #expect(invite.directURL == "direct://192.168.10.20:49872")
        #expect(invite.secret == (try DirectDiscoveryWire.discoverySecret(companionDeviceID: peerDeviceID, invitationID: inviteID)))

        let zhDiag = CompanionDirectEnrollmentModel.failureDiagnostic(
            forCode: "DIRECT_LAN_CONNECT_TIMED_OUT",
            host: "192.168.10.20",
            port: 49872,
            language: .simplifiedChinese
        )
        #expect(zhDiag.suggestLocalNetworkSettings)
        #expect(zhDiag.detail.contains("本地网络"))
        #expect(zhDiag.detail.contains("TUN"))
    }

    @Test func directOnlyDeviceConnectsOverDirectSchemeAndSetsActiveRoute() async throws {
        let persistence = DirectMemoryPersistence()
        let registry = CompanionDeviceRegistry(persistence: persistence)
        _ = try await registry.initialize()
        let peerSPKI = P256.Signing.PrivateKey().publicKey.derRepresentation
        let peerID = try CompanionDeviceRegistry.peerDeviceID(forSPKI: peerSPKI)
        let device = try await registry.addDirectDevice(
            name: "LAN Windows",
            directHost: "192.168.1.44",
            directPort: 49872,
            peerSPKI: peerSPKI,
            verifiedPeerDeviceID: peerID
        )

        let probe = DirectRouteProbe()
        let model = CompanionDevicesModel(registry: registry, makeConnection: { probe })
        await model.refresh()
        model.select(device.id)
        await model.connect()

        let opened = await probe.openedConfigurations
        #expect(opened.count == 1)
        #expect(opened.first?.isDirect == true)
        #expect(opened.first?.relayURL == "direct://192.168.1.44:49872")
        #expect(model.hasRoute)
        #expect(model.selectedRoute?.activeResolvedRoute == .direct)
    }

    @Test func fixedDirectPreferenceFailsClosedWithoutSilentRelayFallback() async throws {
        let (model, _, probe, deviceID) = try await dualRouteFixture(preference: .direct)
        await probe.setFailDirect(true)

        model.select(deviceID)
        await model.connect()

        let opened = await probe.openedConfigurations
        #expect(opened.count == 1)
        #expect(opened.first?.isDirect == true)
        #expect(!model.hasRoute)
        #expect(model.selectedRoute?.activeResolvedRoute == nil)
        #expect(model.errorCode != nil)
    }

    @Test func fixedRelayPreferenceUsesRelayDirectlyWithoutProbingDirect() async throws {
        let (model, _, probe, deviceID) = try await dualRouteFixture(preference: .relay)

        model.select(deviceID)
        await model.connect()

        let opened = await probe.openedConfigurations
        #expect(opened.count == 1)
        #expect(opened.first?.isDirect == false)
        #expect(opened.first?.relayURL == "https://relay.example.com")
        #expect(model.hasRoute)
        #expect(model.selectedRoute?.activeResolvedRoute == .relay)
    }

    @Test func autoDirectFirstPrefersDirectAndFallsBackOnlyToPinnedRelayOnDirectFailure() async throws {
        // Case 1: LAN direct succeeds -> single direct open, never touches relay.
        do {
            let (model, _, probe, deviceID) = try await dualRouteFixture(preference: .autoDirectFirst)
            model.select(deviceID)
            await model.connect()

            let opened = await probe.openedConfigurations
            #expect(opened.count == 1)
            #expect(opened.first?.isDirect == true)
            #expect(model.hasRoute)
            #expect(model.selectedRoute?.activeResolvedRoute == .direct)
        }

        // Case 2: LAN direct fails -> falls back to the same verified device's pinned relay.
        do {
            let (model, _, probe, deviceID) = try await dualRouteFixture(preference: .autoDirectFirst)
            await probe.setFailDirect(true)
            model.select(deviceID)
            await model.connect()

            let opened = await probe.openedConfigurations
            #expect(opened.count == 2)
            #expect(opened[0].isDirect == true)
            #expect(opened[0].relayURL == "direct://10.0.0.50:49872")
            #expect(opened[1].isDirect == false)
            #expect(opened[1].relayURL == "https://relay.example.com")
            #expect(opened[0].peerSPKI == opened[1].peerSPKI)
            #expect(model.hasRoute)
            #expect(model.selectedRoute?.activeResolvedRoute == .relay)
        }
    }

    @Test func revokedDualRouteDeviceNeverOpensEitherDirectOrRelay() async throws {
        let (model, registry, probe, deviceID) = try await dualRouteFixture(preference: .autoDirectFirst)
        _ = try await registry.revokeDevice(id: deviceID)
        await model.refresh()
        model.select(deviceID)
        await model.connect()

        let opened = await probe.openedConfigurations
        #expect(opened.isEmpty)
        #expect(!model.hasRoute)
    }

    @Test func updateDirectEndpointAndPreferencePersistThroughModel() async throws {
        let (model, _, probe, deviceID) = try await dualRouteFixture(preference: .relay)
        #expect(await model.verifyAndSaveDirectEndpoint(deviceID: deviceID, host: "192.168.50.88", port: 50001))
        #expect(await probe.openedConfigurations.last?.relayURL == "direct://192.168.50.88:50001")
        #expect(await model.updateTransportPreference(deviceID: deviceID, preference: .autoDirectFirst))

        let saved = try #require(model.snapshot?.devices.first { $0.id == deviceID })
        #expect(saved.directHost == "192.168.50.88")
        #expect(saved.directPort == 50001)
        #expect(saved.directEndpoint == "direct://192.168.50.88:50001")
        #expect(saved.transportPreference == .autoDirectFirst)
    }

    @Test func renderPopulatedObsidianCompanionDevicesViewInDarkMode() async throws {
        let (model, _, _, deviceID) = try await dualRouteFixture(preference: .autoDirectFirst)
        model.select(deviceID)
        await model.connect()
        let root = CompanionDevicesView(model: model)
            .preferredColorScheme(.dark)
            .environment(\.colorScheme, .dark)
        let host = NSHostingView(rootView: root)
        host.appearance = NSAppearance(named: .darkAqua)
        host.frame = NSRect(x: 0, y: 0, width: 960, height: 660)
        host.layoutSubtreeIfNeeded()
        #expect(host.fittingSize.width >= 820)
        #expect(host.fittingSize.height >= 560)
        let image = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: image)
        let bytes = try #require(image.representation(using: .png, properties: [:]))
        let destination = FileManager.default.temporaryDirectory
            .appendingPathComponent("jts-companion-populated-dark.png")
        try bytes.write(to: destination)
        print("JTS_COMPANION_DARK_EVIDENCE: \(destination.path)")
    }

    private func dualRouteFixture(preference: CompanionTransportPreference) async throws
        -> (CompanionDevicesModel, CompanionDeviceRegistry, DirectRouteProbe, UUID) {
        let persistence = DirectMemoryPersistence()
        let registry = CompanionDeviceRegistry(persistence: persistence)
        _ = try await registry.initialize()
        let peerSPKI = P256.Signing.PrivateKey().publicKey.derRepresentation
        let peerID = try CompanionDeviceRegistry.peerDeviceID(forSPKI: peerSPKI)
        let device = try await registry.addDirectDevice(
            name: "Dual-Route Windows",
            directHost: "10.0.0.50",
            directPort: 49872,
            peerSPKI: peerSPKI,
            verifiedPeerDeviceID: peerID
        )
        _ = try await registry.attachRelay(deviceID: device.id, relayURL: "https://relay.example.com")
        _ = try await registry.updateTransportPreference(deviceID: device.id, preference: preference)
        let probe = DirectRouteProbe()
        let model = CompanionDevicesModel(registry: registry, makeConnection: { probe })
        await model.refresh()
        return (model, registry, probe, device.id)
    }
}

private actor DirectMemoryPersistence: CompanionDevicePersistence {
    private var value: String?
    func load() async -> String? { value }
    func create(_ value: String) throws {
        guard self.value == nil else { throw CompanionDevicePersistenceError.alreadyExists }
        self.value = value
    }
    func replace(expected: String, with value: String) throws {
        guard self.value == expected else { throw CompanionDevicePersistenceError.conflict }
        self.value = value
    }
    func remove() { value = nil }
}

private actor DirectRouteProbe: CompanionDeviceConnection {
    private(set) var openedConfigurations: [CompanionIPCOpen] = []
    private var failDirect = false

    func setFailDirect(_ fail: Bool) {
        failDirect = fail
    }

    func open(_ configuration: CompanionIPCOpen) async throws -> CompanionIPCState {
        try configuration.validate()
        openedConfigurations.append(configuration)
        if failDirect && configuration.isDirect {
            throw CompanionClientError.remote("DIRECT_UNREACHABLE")
        }
        return CompanionIPCState(phase: "connected", sessionID: UUID().uuidString)
    }

    func status(grantID: UUID) throws -> CompanionControlStatus {
        try CompanionIPCCodec.decodePayload(
            Data(#"{"capabilities":["device.status","job.get"],"maximumPayloadBytes":65536,"maximumOutputChunkBytes":32768}"#.utf8),
            as: CompanionControlStatus.self
        )
    }

    func submit(_ request: CompanionIPCSubmit) async throws -> CompanionJobReceipt {
        throw CompanionClientError.invalidReply
    }

    func job(grantID: UUID, jobID: UUID) throws -> CompanionJobReceipt {
        throw CompanionClientError.invalidReply
    }

    func cancel(grantID: UUID, jobID: UUID) throws -> CompanionJobReceipt {
        throw CompanionClientError.invalidReply
    }

    func output(_ request: CompanionIPCOutput) throws -> CompanionJobOutput {
        throw CompanionClientError.invalidReply
    }

    func invalidate() {}
}
#endif
