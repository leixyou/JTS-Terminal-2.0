#if ENABLE_RDP_2
import AppKit
import CoreVideo
import CryptoKit
import Foundation
import JTSCompanionClient
import JTSCompanionDevices
import JTSCompanionIPC
import JTSRelayEnrollment
import RemoteDesktopCore
import SwiftData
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

    @Test func unassignedZeroPastePairingPersistsGrantBundleAndAutoPopulatesLaterTargetBind() async throws {
        let deviceStore = DirectMemoryPersistence()
        let routePersistence = DirectMemoryPersistence()
        let journalStore = DirectMemoryPersistence()
        let registry = CompanionDeviceRegistry(persistence: deviceStore)
        let probe = DirectExecutionProbe()
        let devices = CompanionDevicesModel(
            registry: registry,
            journal: CompanionJobJournal(persistence: journalStore),
            makeConnection: { probe }
        )
        let routes = CompanionTargetRouteStore(persistence: routePersistence)
        let enrollProbe = DirectEnrollmentPollProbe(responses: [
            CompanionIPCDirectEnrollReply(status: "pending"),
            CompanionIPCDirectEnrollReply(status: "bound", boundAtUnixSeconds: 1_800_000_000, expiresAtUnixSeconds: 1_830_000_000)
        ])
        let enrollment = CompanionDirectEnrollmentModel(
            devices: devices,
            bindings: routes,
            pollInterval: .milliseconds(10),
            makeEnrollmentClient: { enrollProbe }
        )

        let peerSPKI = P256.Signing.PrivateKey().publicKey.derRepresentation
        let peerID = try CompanionDeviceRegistry.peerDeviceID(forSPKI: peerSPKI)
        let discovered = try DiscoveredWindowsCompanion(
            name: "WORKSTATION-WIN",
            host: "192.168.10.20",
            port: 49872,
            companionDeviceId: peerID,
            companionSpkiBase64: peerSPKI.base64EncodedString(),
            allowWindows10TLS12: false
        )

        // Start Zero-Paste pairing with NO targetID selected (unassigned mode).
        enrollment.startDiscoveryPairing(target: discovered)

        for _ in 0..<200 {
            if case .complete = enrollment.phase { break }
            try await Task.sleep(for: .milliseconds(10))
        }

        guard case .complete(let pairedDeviceID) = enrollment.phase else {
            Issue.record("Expected unassigned Zero-Paste pairing to complete, got \(enrollment.phase)")
            return
        }
        #expect(enrollment.sasCode?.count == 7)
        let bundle = try #require(enrollment.lastBoundGrantBundle)
        #expect(bundle.deviceID == pairedDeviceID)

        // Reload route store from persistence to prove durability across app restarts.
        let reloadedRoutes = CompanionTargetRouteStore(persistence: routePersistence)
        let persistedBundle = try #require(await reloadedRoutes.deviceGrantBundle(deviceID: pairedDeviceID))
        #expect(persistedBundle == bundle)
        #expect(try await reloadedRoutes.preferredControlGrantID(deviceID: pairedDeviceID) == bundle.grantID)

        // Binding a target later with only (deviceID, grantID) auto-populates pairingID, fileGrantID, rdpGrantID, and .companion route!
        let laterTargetID = UUID()
        let laterFingerprint = String(repeating: "a", count: 64)
        try await reloadedRoutes.bind(
            targetID: laterTargetID,
            targetBinding: laterFingerprint,
            deviceID: pairedDeviceID,
            grantID: bundle.grantID
        )
        let boundRoute = try #require(await reloadedRoutes.binding(targetID: laterTargetID, targetBinding: laterFingerprint))
        #expect(boundRoute.grantID == bundle.grantID)
        #expect(boundRoute.fileGrantID == bundle.fileGrantID)
        #expect(boundRoute.rdpGrantID == bundle.rdpGrantID)
        #expect(boundRoute.pairingID == bundle.pairingID)
        #expect(boundRoute.effectiveDesktopRoute == .companion)
    }

    @Test func zeroPastePairingAutoCreatesNonRDPSessionAndExecutesDirectPowerShellCommands() async throws {
        let container = try ModelContainerFactory.makeContainer(isStoredInMemoryOnly: true)
        let context = ModelContext(container)
        let deviceStore = DirectMemoryPersistence()
        let routePersistence = DirectMemoryPersistence()
        let journalStore = DirectMemoryPersistence()
        let registry = CompanionDeviceRegistry(persistence: deviceStore)
        let probe = DirectExecutionProbe(commandOutput: "LIVE-WORKER-OK:WORKSTATION-WIN\r\n")
        let devices = CompanionDevicesModel(
            registry: registry,
            journal: CompanionJobJournal(persistence: journalStore),
            makeConnection: { probe }
        )
        let routes = CompanionTargetRouteStore(persistence: routePersistence)
        let desktopRuntime = CompanionDesktopRuntime.shared
        let enrollProbe = DirectEnrollmentPollProbe(responses: [
            CompanionIPCDirectEnrollReply(status: "bound", boundAtUnixSeconds: 1_800_000_000, expiresAtUnixSeconds: 1_830_000_000)
        ])
        let enrollment = CompanionDirectEnrollmentModel(
            devices: devices,
            bindings: routes,
            pollInterval: .milliseconds(10),
            makeEnrollmentClient: { enrollProbe }
        )

        let peerSPKI = P256.Signing.PrivateKey().publicKey.derRepresentation
        let peerID = try CompanionDeviceRegistry.peerDeviceID(forSPKI: peerSPKI)
        let discovered = try DiscoveredWindowsCompanion(
            name: "WORKSTATION-WIN",
            host: "192.168.10.20",
            port: 49872,
            companionDeviceId: peerID,
            companionSpkiBase64: peerSPKI.base64EncodedString(),
            allowWindows10TLS12: false
        )

        enrollment.startDiscoveryPairing(
            target: discovered,
            resolveTargetOnBound: { deviceID, invitation, grantBundle in
                let currentSessions = (try? context.fetch(FetchDescriptor<RemoteSession>())) ?? []
                guard let savedDevice = devices.snapshot?.devices.first(where: { $0.id == deviceID }) else {
                    return nil
                }
                let session = try await CompanionWorkspaceLauncher.ensureCompanionSession(
                    for: savedDevice,
                    fallbackHost: invitation.host,
                    bundle: grantBundle,
                    in: context,
                    sessions: currentSessions,
                    bindings: routes,
                    desktopRuntime: desktopRuntime
                )
                return (session.targetID, session.mcpGrantTargetBinding)
            }
        )

        for _ in 0..<200 {
            if case .complete = enrollment.phase { break }
            try await Task.sleep(for: .milliseconds(10))
        }

        guard case .complete(let deviceID) = enrollment.phase else {
            Issue.record("Expected pairing completion")
            return
        }

        let createdSessions = try context.fetch(FetchDescriptor<RemoteSession>())
        #expect(createdSessions.count == 1)
        let createdSession = try #require(createdSessions.first)
        #expect(createdSession.name == "WORKSTATION-WIN")
        #expect(createdSession.host == "192.168.10.20")
        #expect(createdSession.port == 49872)
        #expect(createdSession.isConnectable)
        #expect(createdSession.mcpEnabled)
        #expect(desktopRuntime.routes[createdSession.targetID] == .companion)

        let activeBinding = try #require(await routes.binding(
            targetID: createdSession.targetID,
            targetBinding: createdSession.mcpGrantTargetBinding
        ))
        #expect(activeBinding.effectiveDesktopRoute == .companion)
        #expect(activeBinding.pairingID != nil)
        #expect(activeBinding.fileGrantID != nil)
        #expect(activeBinding.rdpGrantID != nil)

        // Simulate app restart / disconnect: 1-call command execution over direct://192.168.10.20:49872
        // auto-connects, auto-verifies saved grantID, submits powershell.v1, polls completion, and drains output!
        devices.disconnectAll()
        #expect(!devices.hasRoute)

        let output = try await devices.executeInteractivePowerShell(
            script: "Write-Output \"LIVE-WORKER-OK:$env:COMPUTERNAME\"",
            directory: "C:\\",
            timeoutSeconds: 60,
            deviceID: deviceID,
            routeStore: routes
        )
        #expect(output.completed)
        #expect(output.state == .succeeded)
        #expect(output.output == "LIVE-WORKER-OK:WORKSTATION-WIN\r\n")
        #expect(await probe.openedConfigurations.allSatisfy { $0.relayURL == "direct://192.168.10.20:49872" })
        #expect(await probe.submitCount == 1)

        // Simulate user deleting the session and clicking "Open Windows Workspace" in CompanionDevicesView:
        context.delete(createdSession)
        try context.save()
        let savedDevice = try #require(devices.snapshot?.devices.first { $0.id == deviceID })
        let recreated = try await CompanionWorkspaceLauncher.ensureCompanionSession(
            for: savedDevice,
            in: context,
            sessions: try context.fetch(FetchDescriptor<RemoteSession>()),
            bindings: routes,
            desktopRuntime: desktopRuntime
        )
        let rebound = try #require(await routes.binding(
            targetID: recreated.targetID,
            targetBinding: recreated.mcpGrantTargetBinding
        ))
        #expect(rebound.grantID == activeBinding.grantID)
        #expect(rebound.pairingID == activeBinding.pairingID)
        #expect(rebound.effectiveDesktopRoute == .companion)
    }

    @Test func relayStationsCatalogLoadsCleanlyWhenDirectOnlyDeviceHasEmptyRelayOrigin() async throws {
        let deviceStore = DirectMemoryPersistence()
        let catalogStore = DirectMemoryPersistence()
        let registry = CompanionDeviceRegistry(persistence: deviceStore)
        _ = try await registry.initialize()
        let peerSPKI = P256.Signing.PrivateKey().publicKey.derRepresentation
        let peerID = try CompanionDeviceRegistry.peerDeviceID(forSPKI: peerSPKI)
        _ = try await registry.addDirectDevice(
            name: "WORKSTATION-WIN",
            directHost: "192.168.10.20",
            directPort: 49872,
            peerSPKI: peerSPKI,
            verifiedPeerDeviceID: peerID
        )
        let devices = CompanionDevicesModel(registry: registry, makeConnection: { DirectRouteProbe() })
        await devices.refresh()
        let stations = RelayStationsModel(
            registry: RelayStationRegistry(persistence: catalogStore),
            devices: devices
        )
        await stations.refresh()
        #expect(stations.loaded)
        #expect(stations.errorCode == nil)
        #expect(stations.stations.isEmpty)
    }

    @Test func userCommandDirectoryAdapterPreservesSharedRootAndEscapesAbsolutePaths() {
        #expect(CompanionPowerShellSessionModel.adaptedUserCommandScript(script: "whoami", directory: ".") == "whoami")
        #expect(CompanionPowerShellSessionModel.adaptedUserCommandScript(script: "Get-ChildItem", directory: "C:\\")
                == "Set-Location -LiteralPath 'C:\\'; Get-ChildItem")
        #expect(CompanionPowerShellSessionModel.adaptedUserCommandScript(script: "pwd", directory: "D:\\Team's Lab")
                == "Set-Location -LiteralPath 'D:\\Team''s Lab'; pwd")
    }

    @Test func preBundlePairedDeviceRecoversGrantFromJobJournalOpensWorkspaceAndRunsPowerShell() async throws {
        let container = try ModelContainerFactory.makeContainer(isStoredInMemoryOnly: true)
        let context = ModelContext(container)
        let deviceStore = DirectMemoryPersistence()
        let routePersistence = DirectMemoryPersistence()
        let journalStore = DirectMemoryPersistence()
        let registry = CompanionDeviceRegistry(persistence: deviceStore)
        _ = try await registry.initialize()

        let peerSPKI = P256.Signing.PrivateKey().publicKey.derRepresentation
        let peerID = try CompanionDeviceRegistry.peerDeviceID(forSPKI: peerSPKI)
        let savedDevice = try await registry.addDirectDevice(
            name: "WORKSTATION-WIN",
            directHost: "192.168.10.20",
            directPort: 49872,
            peerSPKI: peerSPKI,
            verifiedPeerDeviceID: peerID
        )

        let routes = CompanionTargetRouteStore(persistence: routePersistence)
        let desktopRuntime = CompanionDesktopRuntime.shared

        // 1. If a pre-v2 device has NO grant bundle, NO route, and NO historical job grant at all,
        // `openCompanionWorkspace` throws cleanly without inserting an orphan RemoteSession (triggering Re-pair UI).
        let emptyDevices = CompanionDevicesModel(
            registry: registry,
            journal: CompanionJobJournal(persistence: DirectMemoryPersistence()),
            makeConnection: { DirectExecutionProbe() }
        )
        await #expect(throws: CompanionTargetRouteError.invalid) {
            _ = try await CompanionWorkspaceLauncher.openCompanionWorkspace(
                for: savedDevice,
                in: context,
                sessions: try context.fetch(FetchDescriptor<RemoteSession>()),
                devices: emptyDevices,
                bindings: routes,
                desktopRuntime: desktopRuntime,
                openDesktopWindow: false,
                connectDesktopImmediately: false
            )
        }
        #expect(try context.fetch(FetchDescriptor<RemoteSession>()).isEmpty)

        // 2. Simulate a pre-deviceGrants device (`WORKSTATION-WIN`) after app restart:
        // `CompanionTargetRouteStore` is empty, while `CompanionJobJournal` holds a historical job
        // with a previously verified control `grantID`.
        let historicalGrantID = try #require(UUID(uuidString: "22222222-3333-4444-8555-666666666666"))
        let historicalJobID = try #require(UUID(uuidString: "33333333-4444-4555-8666-777777777777"))
        let journal = CompanionJobJournal(persistence: journalStore)
        let createdAt = Date(timeIntervalSince1970: 1_800_000_000)
        try await journal.append(
            CompanionJobMetadata(
                id: historicalJobID,
                deviceID: savedDevice.id,
                grantID: historicalGrantID,
                createdAt: createdAt,
                deadline: createdAt.addingTimeInterval(300),
                allowDisconnected: false
            )
        )

        let probe = DirectExecutionProbe(commandOutput: "workstation-win\\devuser\r\n")
        let restartedDevices = CompanionDevicesModel(
            registry: registry,
            journal: journal,
            makeConnection: { probe }
        )

        let session = try await CompanionWorkspaceLauncher.openCompanionWorkspace(
            for: savedDevice,
            in: context,
            sessions: try context.fetch(FetchDescriptor<RemoteSession>()),
            devices: restartedDevices,
            bindings: routes,
            desktopRuntime: desktopRuntime,
            openDesktopWindow: false,
            connectDesktopImmediately: false
        )
        #expect(session.name == "WORKSTATION-WIN")
        #expect(session.host == "192.168.10.20")
        #expect(session.port == 49872)

        let recoveredBinding = try #require(await routes.binding(
            targetID: session.targetID,
            targetBinding: session.mcpGrantTargetBinding
        ))
        #expect(recoveredBinding.grantID == historicalGrantID)
        #expect(recoveredBinding.pairingID == nil)
        #expect(recoveredBinding.effectiveDesktopRoute == .companion)

        // Reloading `CompanionTargetRouteStore` from persistence preserves the recovered control grant
        // even across subsequent restarts or journal pruning.
        let reloadedRoutes = CompanionTargetRouteStore(persistence: routePersistence)
        #expect(try await reloadedRoutes.preferredControlGrantID(deviceID: savedDevice.id) == historicalGrantID)

        let commandOutput = try await restartedDevices.executeInteractivePowerShell(
            script: "whoami",
            directory: ".",
            timeoutSeconds: 60,
            deviceID: savedDevice.id,
            routeStore: reloadedRoutes
        )
        #expect(commandOutput.completed)
        #expect(commandOutput.state == .succeeded)
        #expect(commandOutput.output == "workstation-win\\devuser\r\n")
        #expect(restartedDevices.routes[savedDevice.id]?.verifiedGrant == historicalGrantID)
    }

    @Test func jobNotFoundPreservesVerifiedGrantAndAllowsLocalRemovalWhileGrantRejectionClearsGrant() async throws {
        let persistence = DirectMemoryPersistence()
        let journalPersistence = DirectMemoryPersistence()
        let registry = CompanionDeviceRegistry(persistence: persistence)
        _ = try await registry.initialize()
        let peerSPKI = P256.Signing.PrivateKey().publicKey.derRepresentation
        let peerID = try CompanionDeviceRegistry.peerDeviceID(forSPKI: peerSPKI)
        let device = try await registry.addDirectDevice(
            name: "LAN Windows",
            directHost: "192.168.10.20",
            directPort: 49872,
            peerSPKI: peerSPKI,
            verifiedPeerDeviceID: peerID
        )
        let grantID = UUID()
        let expiredJob = CompanionJobMetadata(
            id: UUID(),
            deviceID: device.id,
            grantID: grantID,
            createdAt: Date().addingTimeInterval(-3600),
            deadline: Date().addingTimeInterval(-3000),
            allowDisconnected: false
        )
        let journal = CompanionJobJournal(persistence: journalPersistence)
        try await journal.append(expiredJob)

        let probe = DirectRouteProbe()
        let model = CompanionDevicesModel(registry: registry, journal: journal, makeConnection: { probe })
        await model.refresh()
        model.select(device.id)
        await model.connect()
        await model.checkGrant(grantID.uuidString)
        #expect(model.verifiedGrant == grantID)

        // Job-scoped JOB_NOT_FOUND must NOT wipe the verified control grant, and must allow removing local record.
        await probe.setNextJobError("JOB_NOT_FOUND")
        await model.refreshJob(expiredJob.id, deviceID: device.id)
        let job = try #require(model.selectedRoute?.jobs.first { $0.id == expiredJob.id })
        #expect(job.errorCode == "JOB_NOT_FOUND")
        #expect(model.verifiedGrant == grantID)
        #expect(job.isPastDeadline)
        #expect(job.canRemoveLocalRecord)

        // Grant rejection MUST still fail closed and clear verifiedGrant.
        await probe.setNextJobError("JOB_GRANT_REJECTED")
        await model.cancelJob(expiredJob.id, deviceID: device.id)
        #expect(model.verifiedGrant == nil)

        // Past-deadline / JOB_NOT_FOUND local record can still be removed without inventing remote cancellation.
        await model.forgetFinishedJob(expiredJob.id, deviceID: device.id)
        #expect(model.selectedRoute?.jobs.isEmpty == true)
    }

    @Test func duplicateProfileMatchingPrefersBoundAndMCPEnabledWindowsProfiles() throws {
        let olderDisabled = RemoteSession(name: "192.168.10.20", host: "192.168.10.20", username: "operator", port: 3389, connectionType: .rdp)
        olderDisabled.mcpEnabled = false
        olderDisabled.createdAt = Date(timeIntervalSince1970: 1_700_000_000)
        olderDisabled.updatedAt = Date(timeIntervalSince1970: 1_700_000_000)

        let newerEnabled = RemoteSession(name: "192.168.10.20", host: "192.168.10.20", username: "operator", port: 3389, connectionType: .rdp)
        newerEnabled.mcpEnabled = true
        newerEnabled.createdAt = Date(timeIntervalSince1970: 1_700_100_000)
        newerEnabled.updatedAt = Date(timeIntervalSince1970: 1_700_100_000)

        // When unbound, prefer the MCP-enabled duplicate over an older disabled duplicate.
        let pickedForPair = CompanionUnifiedPairSheet.preferredWindowsTarget(
            in: [olderDisabled, newerEnabled],
            selectedTargetID: nil,
            boundTargetIDs: [],
            name: "WORKSTATION-WIN",
            host: "192.168.10.20"
        )
        #expect(pickedForPair?.targetID == newerEnabled.targetID)

        // When one profile is already explicitly bound, preserve that bound profile.
        let pickedBound = CompanionUnifiedPairSheet.preferredWindowsTarget(
            in: [olderDisabled, newerEnabled],
            selectedTargetID: nil,
            boundTargetIDs: [olderDisabled.targetID],
            name: "WORKSTATION-WIN",
            host: "192.168.10.20"
        )
        #expect(pickedBound?.targetID == olderDisabled.targetID)

        let peerSPKI = P256.Signing.PrivateKey().publicKey.derRepresentation
        let peerID = try CompanionDeviceRegistry.peerDeviceID(forSPKI: peerSPKI)
        let saved = CompanionSavedDevice(
            id: UUID(),
            name: "WORKSTATION-WIN",
            relayURL: "",
            peerDeviceID: peerID,
            peerSPKI: peerSPKI,
            allowWindows10TLS12: false,
            confirmedAt: Date(),
            revokedAt: nil,
            directEndpoint: "direct://192.168.10.20:49872",
            transportPreference: .direct
        )
        // CompanionDevicesView prefers exact bound targetID first, else MCP-enabled host match.
        let exactLinked = CompanionDevicesView.preferredLinkedSession(
            for: saved,
            in: [olderDisabled, newerEnabled],
            boundTargetID: olderDisabled.targetID
        )
        #expect(exactLinked?.targetID == olderDisabled.targetID)
        let fallbackLinked = CompanionDevicesView.preferredLinkedSession(
            for: saved,
            in: [olderDisabled, newerEnabled],
            boundTargetID: nil
        )
        #expect(fallbackLinked?.targetID == newerEnabled.targetID)
    }

    @Test func backgroundStreamDecoderProducesIOSurfaceBackedPixelBufferForH264() async throws {
        let accessUnits = [
            "AAAAAQkQAAAAAWdCwAraEJsBEAAAAwAQAAADAEjxImoAAAABaM4PyAAAAWWIhDoRigACGPHAAED2OAAIeUnJyddddddddddddeA=",
            "AAAAAQkwAAABQZogF6CM"
        ]
        let decoder = CompanionDesktopStreamDecoder()
        let generation = UUID()
        for bytes in accessUnits {
            let observation = try CompanionDesktopObservation(CompanionDesktopEnvelope(
                kind: "frame", id: nil, operation: nil, generation: generation, sessionId: 1,
                body: [
                    "frameID": .string(UUID().uuidString),
                    "observationID": .string(UUID().uuidString),
                    "width": .integer(64),
                    "height": .integer(64),
                    "codec": .string("h264"),
                    "capturedAt": .string(ISO8601DateFormatter().string(from: Date())),
                ],
                payloadBase64: bytes
            ))
            let surface = try await decoder.decode(observation)
            guard case .pixelBuffer(let pixelBuffer) = surface else {
                Issue.record("Expected IOSurface-backed CVPixelBuffer for H.264 stream frame")
                return
            }
            #expect(CVPixelBufferGetWidth(pixelBuffer) == 64)
            #expect(CVPixelBufferGetHeight(pixelBuffer) == 64)
            #expect(CVPixelBufferGetIOSurface(pixelBuffer) != nil)
        }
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
    private var nextJobError: String?

    func setFailDirect(_ fail: Bool) {
        failDirect = fail
    }

    func setNextJobError(_ code: String?) {
        nextJobError = code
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
            Data(#"{"capabilities":["device.status","job.submit","job.get","job.cancel","job.output"],"maximumPayloadBytes":65536,"maximumOutputChunkBytes":32768}"#.utf8),
            as: CompanionControlStatus.self
        )
    }

    func submit(_ request: CompanionIPCSubmit) async throws -> CompanionJobReceipt {
        throw CompanionClientError.invalidReply
    }

    func job(grantID: UUID, jobID: UUID) throws -> CompanionJobReceipt {
        if let code = nextJobError { throw CompanionClientError.remote(code) }
        throw CompanionClientError.invalidReply
    }

    func cancel(grantID: UUID, jobID: UUID) throws -> CompanionJobReceipt {
        if let code = nextJobError { throw CompanionClientError.remote(code) }
        throw CompanionClientError.invalidReply
    }

    func output(_ request: CompanionIPCOutput) throws -> CompanionJobOutput {
        throw CompanionClientError.invalidReply
    }

    func invalidate() {}
}

private actor DirectEnrollmentPollProbe: CompanionDirectEnrollmentClient {
    private var responses: [CompanionIPCDirectEnrollReply]
    private(set) var requests: [CompanionIPCDirectEnroll] = []

    init(responses: [CompanionIPCDirectEnrollReply]) {
        self.responses = responses
    }

    func enrollDirect(_ request: CompanionIPCDirectEnroll) async throws -> CompanionIPCDirectEnrollReply {
        try request.validate()
        requests.append(request)
        if responses.count > 1 {
            return responses.removeFirst()
        }
        return responses.first ?? CompanionIPCDirectEnrollReply(status: "expired")
    }
}

private actor DirectExecutionProbe: CompanionDeviceConnection {
    private(set) var openedConfigurations: [CompanionIPCOpen] = []
    private(set) var submitCount = 0
    private var lastSubmit: CompanionIPCSubmit?
    private var pollCount = 0
    private let commandOutput: Data

    init(commandOutput: String = "OK\r\n") {
        self.commandOutput = Data(commandOutput.utf8)
    }

    func open(_ configuration: CompanionIPCOpen) async throws -> CompanionIPCState {
        try configuration.validate()
        #expect(configuration.isDirect)
        openedConfigurations.append(configuration)
        return CompanionIPCState(phase: "connected", sessionID: UUID().uuidString)
    }

    func status(grantID: UUID) throws -> CompanionControlStatus {
        try CompanionIPCCodec.decodePayload(
            Data(#"{"capabilities":["desktop.authorize","device.status","job.submit","job.get","job.cancel","job.output"],"maximumPayloadBytes":65536,"maximumOutputChunkBytes":32768}"#.utf8),
            as: CompanionControlStatus.self
        )
    }

    func submit(_ request: CompanionIPCSubmit) async throws -> CompanionJobReceipt {
        try request.validate()
        submitCount += 1
        lastSubmit = request
        pollCount = 0
        return try makeReceipt(request: request, state: "queued", outputBytes: 0)
    }

    func job(grantID: UUID, jobID: UUID) async throws -> CompanionJobReceipt {
        guard let request = lastSubmit, request.jobID == jobID, request.grantID == grantID else {
            throw CompanionClientError.invalidReply
        }
        pollCount += 1
        let done = pollCount >= 1
        return try makeReceipt(
            request: request,
            state: done ? "succeeded" : "running",
            outputBytes: done ? commandOutput.count : 0
        )
    }

    func cancel(grantID: UUID, jobID: UUID) async throws -> CompanionJobReceipt {
        guard let request = lastSubmit else { throw CompanionClientError.invalidReply }
        return try makeReceipt(request: request, state: "cancelled", outputBytes: 0)
    }

    func output(_ request: CompanionIPCOutput) async throws -> CompanionJobOutput {
        let end = min(commandOutput.count, request.offset + request.maximumBytes)
        let slice = request.offset < end ? commandOutput.subdata(in: request.offset..<end) : Data()
        let json = try JSONSerialization.data(withJSONObject: [
            "jobId": request.jobID.uuidString.lowercased(),
            "offset": request.offset,
            "nextOffset": request.offset + slice.count,
            "outputBytes": commandOutput.count,
            "dataBase64": slice.base64EncodedString()
        ])
        return try CompanionIPCCodec.decodePayload(json, as: CompanionJobOutput.self)
    }

    func invalidate() {}

    private func makeReceipt(request: CompanionIPCSubmit, state: String, outputBytes: Int) throws -> CompanionJobReceipt {
        let completedAt: Any = state == "succeeded" ? request.deadlineUnixMilliseconds - 500 : NSNull()
        let json = try JSONSerialization.data(withJSONObject: [
            "jobId": request.jobID.uuidString.lowercased(),
            "grantId": request.grantID.uuidString.lowercased(),
            "kind": request.kind,
            "deadlineUnixMilliseconds": request.deadlineUnixMilliseconds,
            "allowDisconnected": request.allowDisconnected,
            "state": state,
            "submittedAtUnixMilliseconds": request.deadlineUnixMilliseconds - 1_000,
            "startedAtUnixMilliseconds": request.deadlineUnixMilliseconds - 900,
            "completedAtUnixMilliseconds": completedAt,
            "resultCode": state == "succeeded" ? "EXIT_0" : NSNull(),
            "outputBytes": outputBytes,
            "dataExpired": false
        ])
        return try CompanionIPCCodec.decodePayload(json, as: CompanionJobReceipt.self)
    }
}
#endif
