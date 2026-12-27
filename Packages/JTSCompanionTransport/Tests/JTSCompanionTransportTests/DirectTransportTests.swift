import CryptoKit
import Foundation
import XCTest
import JTSCompanionIPC
import JTSCompanionTransport

final class DirectTransportTests: XCTestCase {
    func testDirectEndpointAndPreambleRoundTripAndBounds() throws {
        let endpoint = try DirectEndpoint(host: "192.168.10.20", port: 49_872)
        XCTAssertEqual(endpoint.canonicalURL, "direct://192.168.10.20:49872")
        let bonjourHost = try DirectEndpoint(host: "desktop-st4dk9q.local", port: 49_872)
        XCTAssertEqual(bonjourHost.canonicalURL, "direct://desktop-st4dk9q.local:49872")
        let ipv6 = try DirectEndpoint(host: "::1", port: 49_872)
        XCTAssertEqual(ipv6.canonicalURL, "direct://[::1]:49872")
        XCTAssertThrowsError(try DirectEndpoint(urlString: "direct://192.168.10.20"))
        XCTAssertThrowsError(try DirectEndpoint(urlString: "https://192.168.10.20:49872"))

        let controller = RelayIdentity(privateKey: P256.Signing.PrivateKey())
        let companion = RelayIdentity(privateKey: P256.Signing.PrivateKey())
        let lane = try DirectLanePreamble(sessionID: UUID().uuidString.lowercased(), lane: .desktop,
                                          controllerDeviceID: controller.deviceID, companionDeviceID: companion.deviceID)
        let bytes = try DirectPreamble.lane(lane).encode()
        XCTAssertEqual(bytes.prefix(4), DirectCompanionLimits.preambleMagic)
        XCTAssertEqual(bytes[4], 1)
        XCTAssertEqual(bytes[5], DirectPreambleKind.lane.rawValue)
    }

    func testLoopbackDirectTCPPinnedMutualTLSControlAndDataLane() async throws {
        let controller = RelayIdentity(privateKey: P256.Signing.PrivateKey())
        let companion = RelayIdentity(privateKey: P256.Signing.PrivateKey())
        let peerForClient = try PairedCompanionDevice(publicKeySPKI: companion.publicKeySPKI, allowedLanes: [.control, .file, .desktop])
        let peerForServer = try PairedCompanionDevice(publicKeySPKI: controller.publicKeySPKI, allowedLanes: [.control, .file, .desktop])

        let serverReceived = expectation(description: "server received decrypted message")
        let listener = try DirectTCPListener { accepted in
            Task {
                defer { Task { await accepted.close() } }
                do {
                    try await accepted.startAccepted()
                    let preamble = try await DirectPreamble.read(from: accepted)
                    guard case .lane(let laneInfo) = preamble else { return }
                    let connector = DirectCompanionConnector(endpoint: try DirectEndpoint(host: "127.0.0.1", port: 49_872))
                    let channel = try await connector.accept(carrier: accepted, identity: companion,
                                                             peer: peerForServer, preamble: laneInfo)
                    defer { Task { await channel.close() } }
                    let incoming = try await channel.receive(maximumBytes: 1024)
                    XCTAssertEqual(incoming, Data("hello-direct-lan".utf8))
                    try await channel.send(Data("ack-direct-lan".utf8))
                    serverReceived.fulfill()
                } catch {
                    XCTFail("Server failed: \(error)")
                }
            }
        }
        let port = try await listener.start()
        defer { listener.stop() }

        let clientConnector = DirectCompanionConnector(endpoint: try DirectEndpoint(host: "127.0.0.1", port: port))
        let (_, channel) = try await clientConnector.connect(identity: controller, peer: peerForClient, lane: .file)
        defer { Task { await channel.close() } }
        try await channel.send(Data("hello-direct-lan".utf8))
        let reply = try await channel.receive(maximumBytes: 1024)
        XCTAssertEqual(reply, Data("ack-direct-lan".utf8))
        await fulfillment(of: [serverReceived], timeout: 5)
    }

    func testLoopbackDirectRejectsCrossProtocolRelayALPN() async throws {
        let controller = RelayIdentity(privateKey: P256.Signing.PrivateKey())
        let companion = RelayIdentity(privateKey: P256.Signing.PrivateKey())
        let peerForClient = try PairedCompanionDevice(publicKeySPKI: companion.publicKeySPKI, allowedLanes: [.control])
        let peerForServer = try PairedCompanionDevice(publicKeySPKI: controller.publicKeySPKI, allowedLanes: [.control])

        let listener = try DirectTCPListener { accepted in
            Task {
                defer { Task { await accepted.close() } }
                do {
                    try await accepted.startAccepted()
                    guard case .lane(let laneInfo) = try await DirectPreamble.read(from: accepted) else { return }
                    let binding = try CompanionLaneBinding(sessionID: laneInfo.sessionId, lane: laneInfo.lane,
                        controllerDeviceID: peerForServer.deviceID, companionDeviceID: companion.deviceID)
                    // Server mistakenly uses relay ALPN; direct client must reject.
                    _ = try await PinnedTLSChannelFactory(alpn: "jts-relay-v1")
                        .accept(carrier: accepted, identity: companion, peer: peerForServer, binding: binding)
                } catch {}
            }
        }
        let port = try await listener.start()
        defer { listener.stop() }

        let clientConnector = DirectCompanionConnector(endpoint: try DirectEndpoint(host: "127.0.0.1", port: port))
        do {
            _ = try await clientConnector.connect(identity: controller, peer: peerForClient, lane: .control)
            XCTFail("Expected ALPN mismatch rejection")
        } catch {
            // Expected fail-closed rejection
        }
    }

    func testLoopbackDirectEnrollmentPendingThenBoundWithSignatureVerification() async throws {
        let controllerKey = P256.Signing.PrivateKey()
        let companionKey = P256.Signing.PrivateKey()
        let companion = RelayIdentity(privateKey: companionKey)
        let invitationID = UUID()
        let secret = Data((0..<32).map { UInt8($0) })
        let pairingID = UUID(), grantID = UUID(), fileGrantID = UUID(), rdpGrantID = UUID()

        actor ApprovalState {
            var approved = false
            func approve() { approved = true }
            func isApproved() -> Bool { approved }
        }
        let state = ApprovalState()

        let listener = try DirectTCPListener { accepted in
            Task {
                defer { Task { await accepted.close() } }
                do {
                    try await accepted.startAccepted()
                    guard case .enroll(let info) = try await DirectPreamble.read(from: accepted),
                          info.invitationId == invitationID.uuidString.lowercased(),
                          info.companionDeviceId == companion.deviceID else { return }
                    let tls = try DirectEnrollmentTLS(carrier: accepted, identity: companion, peerSPKI: nil,
                                                      allowTLS12: false, server: true)
                    try await tls.establish()
                    let frame = try await tls.readFrame()
                    let req = try JSONDecoder().decode(DirectEnrollmentWire.Request.self, from: frame)
                    let transcript = DirectEnrollmentWire.requestTranscript(
                        invitationID: req.invitationId, companionDeviceID: companion.deviceID,
                        controllerDeviceID: req.controllerDeviceId, controllerName: req.controllerName,
                        pairingID: req.pairingId, grantID: req.grantId, fileGrantID: req.fileGrantId,
                        rdpGrantID: req.rdpGrantId, allowWindows10TLS12: req.allowWindows10TLS12
                    )
                    XCTAssertEqual(req.proofHmacBase64, DirectEnrollmentWire.hmacBase64(secret: secret, transcript: transcript))
                    let response: DirectEnrollmentWire.Response
                    if await state.isApproved() {
                        let boundAt = Int64(Date().timeIntervalSince1970)
                        let expiresAt = boundAt + 365 * 86_400
                        let ack = DirectEnrollmentWire.ackTranscript(
                            invitationID: req.invitationId, companionDeviceID: companion.deviceID,
                            controllerDeviceID: req.controllerDeviceId, pairingID: req.pairingId,
                            grantID: req.grantId, fileGrantID: req.fileGrantId, rdpGrantID: req.rdpGrantId,
                            boundAtUnixSeconds: boundAt, expiresAtUnixSeconds: expiresAt
                        )
                        let sig = try companion.signRaw(ack).base64EncodedString()
                        response = DirectEnrollmentWire.Response(status: "bound", boundAtUnixSeconds: boundAt,
                                                                 expiresAtUnixSeconds: expiresAt, companionSignatureBase64: sig)
                    } else {
                        response = DirectEnrollmentWire.Response(status: "pending")
                    }
                    let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
                    try await tls.send(try DirectEnrollmentWire.frame(encoder.encode(response)))
                } catch {
                    XCTFail("Enrollment server error: \(error)")
                }
            }
        }
        let port = try await listener.start()
        defer { listener.stop() }

        let invitation = try DirectPairingInvitation(
            name: "Studio Windows", host: "127.0.0.1", port: port,
            companionDeviceId: companion.deviceID,
            companionSpkiBase64: companion.publicKeySPKI.base64EncodedString(),
            invitationId: invitationID.uuidString.lowercased(),
            secretBase64: secret.base64EncodedString(),
            expiresAtUnixSeconds: Int64(Date().timeIntervalSince1970) + 300
        )
        let encoded = try invitation.encodedCode()
        XCTAssertTrue(encoded.hasPrefix("jtswin://pair/"))
        let decoded = try DirectPairingInvitation(code: encoded)
        XCTAssertEqual(decoded, invitation)

        let enrollInput = CompanionIPCDirectEnroll(
            privateKey: controllerKey.rawRepresentation, controllerName: "My MacBook",
            directURL: decoded.directURL, companionSPKI: decoded.companionSPKI,
            invitationID: invitationID, secret: secret,
            pairingID: pairingID, grantID: grantID, fileGrantID: fileGrantID, rdpGrantID: rdpGrantID
        )
        let first = try await DirectEnrollmentClient.poll(enrollInput)
        XCTAssertEqual(first.status, "pending")
        XCTAssertNil(first.boundAtUnixSeconds)

        await state.approve()
        let second = try await DirectEnrollmentClient.poll(enrollInput)
        XCTAssertEqual(second.status, "bound")
        XCTAssertNotNil(second.boundAtUnixSeconds)
        XCTAssertNotNil(second.expiresAtUnixSeconds)
    }

    func testSwiftToDotNetDirectEnrollmentAndControlInterop() async throws {
        guard let dotnet = ProcessInfo.processInfo.environment["JTS_DIRECT_INTEROP_DOTNET"],
              let dll = ProcessInfo.processInfo.environment["JTS_DIRECT_INTEROP_DLL"],
              FileManager.default.fileExists(atPath: dll) else {
            throw XCTSkip("Direct Swift<->C# interop host not configured in env")
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: dotnet)
        process.arguments = [dll]
        let stdinPipe = Pipe(), stdoutPipe = Pipe(), stderrPipe = Pipe()
        process.standardInput = stdinPipe
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe
        try process.run()
        defer { if process.isRunning { process.terminate() } }

        func readLineJSON() throws -> [String: Any] {
            var buf = Data()
            let fd = stdoutPipe.fileHandleForReading.fileDescriptor
            while buf.count < 8192 {
                var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
                guard Darwin.poll(&pfd, 1, 15_000) > 0 else { throw CompanionTransportError.connectionClosed }
                var byte: UInt8 = 0
                guard Darwin.read(fd, &byte, 1) == 1 else { throw CompanionTransportError.connectionClosed }
                if byte == 10 { break }
                buf.append(byte)
            }
            return try XCTUnwrap(JSONSerialization.jsonObject(with: buf) as? [String: Any])
        }

        let startInfo = try readLineJSON()
        let code = try XCTUnwrap(startInfo["invitationCode"] as? String)
        let invitation = try DirectPairingInvitation(code: code)
        XCTAssertEqual(invitation.name, "InteropWinPC")

        let controllerKey = P256.Signing.PrivateKey()
        let identity = RelayIdentity(privateKey: controllerKey)
        let pairingID = UUID(), grantID = UUID(), fileGrantID = UUID(), rdpGrantID = UUID()
        let enrollReq = CompanionIPCDirectEnroll(
            privateKey: controllerKey.rawRepresentation, controllerName: "Swift Mac Client",
            directURL: invitation.directURL, companionSPKI: invitation.companionSPKI,
            invitationID: try XCTUnwrap(invitation.invitationUUID), secret: invitation.secret,
            pairingID: pairingID, grantID: grantID, fileGrantID: fileGrantID, rdpGrantID: rdpGrantID,
            allowWindows10TLS12: invitation.allowWindows10TLS12
        )

        // 1. Poll before Windows approval -> pending
        let pending = try await DirectEnrollmentClient.poll(enrollReq)
        XCTAssertEqual(pending.status, "pending")

        // 2. Operator approves on Windows side
        try stdinPipe.fileHandleForWriting.write(contentsOf: Data("approve\n".utf8))
        let approvedInfo = try readLineJSON()
        XCTAssertEqual(approvedInfo["state"] as? String, "bound")

        // 3. Poll after Windows approval -> bound with verified C# ECDSA signature!
        let bound = try await DirectEnrollmentClient.poll(enrollReq)
        XCTAssertEqual(bound.status, "bound")

        // 4. Open direct LAN Control channel over jts-direct-v1 pinned mTLS and run RPC!
        let endpoint = try DirectEndpoint(urlString: invitation.directURL)
        let peer = try PairedCompanionDevice(publicKeySPKI: invitation.companionSPKI,
            allowedLanes: [.control], allowWindows10TLS12: invitation.allowWindows10TLS12)
        let connector = DirectCompanionConnector(endpoint: endpoint)
        let (_, channel, control) = try await connector.connectControl(identity: identity, peer: peer) {}
        defer { Task { await channel.close() } }

        let status = try await control.status(grantID: grantID)
        XCTAssertTrue(status.capabilities.contains("job.submit"))

        let jobID = UUID()
        _ = try await control.submit(jobID: jobID, grantID: grantID, kind: "powershell.v1",
            deadline: Date().addingTimeInterval(60), payload: Data("ping-from-mac".utf8))
        var finalState: CompanionJobState = .queued
        for _ in 0..<30 {
            let receipt = try await control.job(jobID: jobID, grantID: grantID)
            finalState = receipt.state
            if finalState == .succeeded { break }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        XCTAssertEqual(finalState, .succeeded)
        let output = try await control.output(jobID: jobID, grantID: grantID, offset: 0)
        XCTAssertEqual(String(decoding: output.data, as: UTF8.self), "ECHO-WIN-DIRECT:ping-from-mac")

        try stdinPipe.fileHandleForWriting.write(contentsOf: Data("quit\n".utf8))
        try stdinPipe.fileHandleForWriting.close()
    }

    func testDeterministicDiscoveryHmacAndSixDigitSasVectors() throws {
        // Public deterministic cross-platform vector (fixed P-256 scalars 1*G and 2*G).
        let companionSpkiBase64 = "MFkwEwYHKoZIzj0CAQYIKoZIzj0DAQcDQgAEaxfR8uEsQkf4vOblY6RA8ncDfYEt6zOg9KE5RdiYwpZP40Li/hp/m47n60p8D54WK84zV2sxXs7LtkBoN79R9Q=="
        let companionDeviceID = "5cd252fb0ce8932436faf8ccd1040981b89ee4ad6b9fe9e2a2b7e71aacb27cd3"
        let controllerSpkiBase64 = "MFkwEwYHKoZIzj0CAQYIKoZIzj0DAQcDQgAEfPJ7GI0DT36KUjgDBLUaw8CJaeJ38hs1pgtI/EdmmXgHd1UQ247QQCk9msafdDDbun2t5jzpgimeBLedInhz0Q=="
        let controllerDeviceID = "dc0ce633dbcc913dafafa4b89ac44d8ce683fdfc3f60c8bdf21213b9f2b534ba"

        let invitationUUID = try XCTUnwrap(UUID(uuidString: "11111111-2222-4333-8444-555555555555"))
        let pairingUUID = try XCTUnwrap(UUID(uuidString: "aaaaaaaa-1111-4111-8111-111111111111"))
        let grantUUID = try XCTUnwrap(UUID(uuidString: "bbbbbbbb-2222-4222-8222-222222222222"))
        let fileGrantUUID = try XCTUnwrap(UUID(uuidString: "cccccccc-3333-4333-8333-333333333333"))
        let rdpGrantUUID = try XCTUnwrap(UUID(uuidString: "dddddddd-4444-4444-8444-444444444444"))
        let controllerName = "Studio MacBook Pro"

        let discoveryKey = try DirectDiscoveryWire.discoverySecret(
            companionDeviceID: companionDeviceID,
            invitationID: invitationUUID
        )
        XCTAssertEqual(
            discoveryKey.map { String(format: "%02x", $0) }.joined(),
            "3bebe396869bfe5d6eeeeebf471a595c2caeb425bd11a0e753c1c2f821047cce"
        )
        XCTAssertEqual(discoveryKey.base64EncodedString(), "O+vjloab/l1u7u6/RxpZXCyutCW9EaDnU8HC+CEEfM4=")

        let transcript = DirectEnrollmentWire.requestTranscript(
            invitationID: invitationUUID.uuidString.lowercased(),
            companionDeviceID: companionDeviceID,
            controllerDeviceID: controllerDeviceID,
            controllerName: controllerName,
            pairingID: pairingUUID.uuidString.lowercased(),
            grantID: grantUUID.uuidString.lowercased(),
            fileGrantID: fileGrantUUID.uuidString.lowercased(),
            rdpGrantID: rdpGrantUUID.uuidString.lowercased(),
            allowWindows10TLS12: false
        )
        let proofHmac = DirectEnrollmentWire.hmacBase64(secret: discoveryKey, transcript: transcript)
        XCTAssertEqual(proofHmac, "+Wt2TEFnP85ys27URHWLvAl303qnZycpZBovfNyuR3A=")

        let sas = DirectEnrollmentWire.sasCode(
            companionSpkiBase64: companionSpkiBase64,
            controllerSpkiBase64: controllerSpkiBase64,
            requestTranscript: transcript
        )
        XCTAssertEqual(sas, "861 065")

        // Verify CompanionIPCDirectEnroll.sasCode() derives the exact same 6-digit SAS from raw scalar 2.
        let controllerRawScalar2 = Data(repeating: 0, count: 31) + Data([2])
        let companionSPKIData = try XCTUnwrap(Data(base64Encoded: companionSpkiBase64))
        let ipcRequest = CompanionIPCDirectEnroll(
            privateKey: controllerRawScalar2,
            controllerName: "  Studio MacBook Pro \n",
            directURL: "direct://192.168.8.198:49872",
            companionSPKI: companionSPKIData,
            invitationID: invitationUUID,
            secret: discoveryKey,
            pairingID: pairingUUID,
            grantID: grantUUID,
            fileGrantID: fileGrantUUID,
            rdpGrantID: rdpGrantUUID,
            allowWindows10TLS12: false
        )
        XCTAssertEqual(try ipcRequest.sasCode(), "861 065")

        // Verify zero-padded SAS formatting ("054 030") when both 3-digit groups are < 100.
        let leadingZeroTranscript = DirectEnrollmentWire.requestTranscript(
            invitationID: "00000040-2222-4333-8444-555555555555",
            companionDeviceID: companionDeviceID,
            controllerDeviceID: controllerDeviceID,
            controllerName: "Mac",
            pairingID: pairingUUID.uuidString.lowercased(),
            grantID: grantUUID.uuidString.lowercased(),
            fileGrantID: fileGrantUUID.uuidString.lowercased(),
            rdpGrantID: rdpGrantUUID.uuidString.lowercased(),
            allowWindows10TLS12: true
        )
        XCTAssertEqual(
            DirectEnrollmentWire.sasCode(
                companionSpkiBase64: companionSpkiBase64,
                controllerSpkiBase64: controllerSpkiBase64,
                requestTranscript: leadingZeroTranscript
            ),
            "054 030"
        )
    }

    func testMdnsTxtParsingValidationAndEndpointHostResolution() throws {
        let companion = RelayIdentity(privateKey: P256.Signing.PrivateKey())
        let spkiBase64 = companion.publicKeySPKI.base64EncodedString()
        let entries = [
            "v=1",
            "id=\(companion.deviceID)",
            "spki=\(spkiBase64)",
            "name=DESKTOP-ST4DK9Q",
            "port=49872",
            "tls12=0"
        ]
        var rdata = Data()
        for entry in entries {
            let utf8 = Data(entry.utf8)
            rdata.append(UInt8(utf8.count))
            rdata.append(utf8)
        }

        let parsedTXT = DirectDiscoveryWire.parseTXTRecordBytes(rdata)
        XCTAssertEqual(parsedTXT.count, 6)

        // Prefers RFC1918 IPv4 literal over link-local APIPA and .local hostname, and rejects loopback/multicast.
        let discovered = try DirectDiscoveryWire.buildDiscoveredCompanion(
            txt: parsedTXT,
            ipv4Candidates: ["127.0.0.1", "224.0.0.251", "169.254.10.5", "192.168.8.198"],
            hostnameFallback: "DESKTOP-ST4DK9Q.local.",
            srvPort: 49_872
        )
        XCTAssertEqual(discovered.host, "192.168.8.198")
        XCTAssertEqual(discovered.port, 49_872)
        XCTAssertEqual(discovered.name, "DESKTOP-ST4DK9Q")
        XCTAssertEqual(discovered.companionDeviceId, companion.deviceID)
        XCTAssertFalse(discovered.allowWindows10TLS12)
        XCTAssertEqual(try DirectEndpoint(host: discovered.host, port: discovered.port).canonicalURL, "direct://192.168.8.198:49872")

        // Falls back cleanly to normalized .local hostname if A-record has not arrived yet.
        let fallbackDiscovered = try DirectDiscoveryWire.buildDiscoveredCompanion(
            txt: parsedTXT,
            ipv4Candidates: [],
            hostnameFallback: "DESKTOP-ST4DK9Q.local.",
            srvPort: 49_872
        )
        XCTAssertEqual(fallbackDiscovered.host, "desktop-st4dk9q.local")
        XCTAssertEqual(try DirectEndpoint(host: fallbackDiscovered.host, port: fallbackDiscovered.port).canonicalURL,
                       "direct://desktop-st4dk9q.local:49872")

        // Rejects self-device ID
        XCTAssertThrowsError(try DirectDiscoveryWire.validateTXT(parsedTXT, excludingDeviceID: companion.deviceID))

        // Rejects spoofed TXT where SHA256(spki) != id
        let attacker = RelayIdentity(privateKey: P256.Signing.PrivateKey())
        var spoofedTXT = parsedTXT
        spoofedTXT["spki"] = attacker.publicKeySPKI.base64EncodedString()
        XCTAssertThrowsError(try DirectDiscoveryWire.validateTXT(spoofedTXT))

        // Rejects unsupported version, bad port, bad tls12, oversized/control-char name, and SRV port mismatch
        var badVersion = parsedTXT; badVersion["v"] = "2"
        XCTAssertThrowsError(try DirectDiscoveryWire.validateTXT(badVersion))

        var badPort = parsedTXT; badPort["port"] = "0"
        XCTAssertThrowsError(try DirectDiscoveryWire.validateTXT(badPort))

        var badTLS = parsedTXT; badTLS["tls12"] = "true"
        XCTAssertThrowsError(try DirectDiscoveryWire.validateTXT(badTLS))

        var badName = parsedTXT; badName["name"] = String(repeating: "A", count: 64)
        XCTAssertThrowsError(try DirectDiscoveryWire.validateTXT(badName))

        XCTAssertThrowsError(try DirectDiscoveryWire.buildDiscoveredCompanion(
            txt: parsedTXT,
            ipv4Candidates: ["192.168.8.198"],
            hostnameFallback: nil,
            srvPort: 49_873
        ))
    }

    func testLoopbackZeroPasteDiscoveryEnrollmentWithSasParity() async throws {
        let controllerKey = P256.Signing.PrivateKey()
        let companionKey = P256.Signing.PrivateKey()
        let companion = RelayIdentity(privateKey: companionKey)

        actor DiscoveryServerState {
            var approved = false
            var lockedInvitationID: String?
            var observedSAS: String?
            func recordPending(invitationID: String, sas: String) {
                lockedInvitationID = invitationID
                observedSAS = sas
            }
            func approve() { approved = true }
            func snapshot() -> (approved: Bool, lockedID: String?, sas: String?) {
                (approved, lockedInvitationID, observedSAS)
            }
        }
        let state = DiscoveryServerState()

        let listener = try DirectTCPListener { accepted in
            Task {
                defer { Task { await accepted.close() } }
                do {
                    try await accepted.startAccepted()
                    guard case .enroll(let preamble) = try await DirectPreamble.read(from: accepted),
                          preamble.companionDeviceId == companion.deviceID,
                          let preambleUUID = UUID(uuidString: preamble.invitationId) else { return }

                    let tls = try DirectEnrollmentTLS(carrier: accepted, identity: companion, peerSPKI: nil,
                                                      allowTLS12: false, server: true)
                    try await tls.establish()
                    let frame = try await tls.readFrame()
                    let req = try JSONDecoder().decode(DirectEnrollmentWire.Request.self, from: frame)
                    XCTAssertEqual(req.invitationId, preamble.invitationId)

                    // Server derives discovery key solely from jts-direct-discovery-v1 without pre-shared secret!
                    let expectedSecret = try DirectEnrollmentWire.discoverySecret(
                        companionDeviceID: companion.deviceID,
                        invitationID: preambleUUID
                    )
                    let transcript = DirectEnrollmentWire.requestTranscript(
                        invitationID: req.invitationId,
                        companionDeviceID: companion.deviceID,
                        controllerDeviceID: req.controllerDeviceId,
                        controllerName: req.controllerName,
                        pairingID: req.pairingId,
                        grantID: req.grantId,
                        fileGrantID: req.fileGrantId,
                        rdpGrantID: req.rdpGrantId,
                        allowWindows10TLS12: req.allowWindows10TLS12
                    )
                    XCTAssertEqual(req.proofHmacBase64, DirectEnrollmentWire.hmacBase64(secret: expectedSecret, transcript: transcript))

                    let serverSAS = DirectEnrollmentWire.sasCode(
                        companionSpkiBase64: companion.publicKeySPKI.base64EncodedString(),
                        controllerSpkiBase64: req.controllerSpkiBase64,
                        requestTranscript: transcript
                    )

                    let current = await state.snapshot()
                    let response: DirectEnrollmentWire.Response
                    if current.approved && current.lockedID == req.invitationId {
                        let boundAt = Int64(Date().timeIntervalSince1970)
                        let expiresAt = boundAt + 365 * 86_400
                        let ack = DirectEnrollmentWire.ackTranscript(
                            invitationID: req.invitationId, companionDeviceID: companion.deviceID,
                            controllerDeviceID: req.controllerDeviceId, pairingID: req.pairingId,
                            grantID: req.grantId, fileGrantID: req.fileGrantId, rdpGrantID: req.rdpGrantId,
                            boundAtUnixSeconds: boundAt, expiresAtUnixSeconds: expiresAt
                        )
                        let sig = try companion.signRaw(ack).base64EncodedString()
                        response = DirectEnrollmentWire.Response(
                            status: "bound",
                            boundAtUnixSeconds: boundAt,
                            expiresAtUnixSeconds: expiresAt,
                            companionSignatureBase64: sig
                        )
                    } else {
                        await state.recordPending(invitationID: req.invitationId, sas: serverSAS)
                        response = DirectEnrollmentWire.Response(status: "pending")
                    }
                    let encoder = JSONEncoder()
                    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
                    try await tls.send(try DirectEnrollmentWire.frame(encoder.encode(response)))
                } catch {
                    XCTFail("Zero-paste discovery server error: \(error)")
                }
            }
        }
        let port = try await listener.start()
        defer { listener.stop() }

        let discovered = try DiscoveredWindowsCompanion(
            name: "DESKTOP-ST4DK9Q",
            host: "127.0.0.1",
            port: port,
            companionDeviceId: companion.deviceID,
            companionSpkiBase64: companion.publicKeySPKI.base64EncodedString(),
            allowWindows10TLS12: false,
            allowLoopback: true
        )
        let invitation = try DirectPairingInvitation.forDiscovery(target: discovered)
        let invitationUUID = try XCTUnwrap(invitation.invitationUUID)

        let enrollInput = CompanionIPCDirectEnroll(
            privateKey: controllerKey.rawRepresentation,
            controllerName: "My MacBook Pro",
            directURL: invitation.directURL,
            companionSPKI: invitation.companionSPKI,
            invitationID: invitationUUID,
            secret: invitation.secret,
            pairingID: UUID(),
            grantID: UUID(),
            fileGrantID: UUID(),
            rdpGrantID: UUID(),
            allowWindows10TLS12: invitation.allowWindows10TLS12
        )
        let clientSAS = try enrollInput.sasCode()

        let pendingReply = try await DirectEnrollmentClient.poll(enrollInput)
        XCTAssertEqual(pendingReply.status, "pending")
        let serverSnapshot = await state.snapshot()
        XCTAssertEqual(serverSnapshot.sas, clientSAS)

        await state.approve()
        let boundReply = try await DirectEnrollmentClient.poll(enrollInput)
        XCTAssertEqual(boundReply.status, "bound")
        XCTAssertNotNil(boundReply.boundAtUnixSeconds)
    }
}
