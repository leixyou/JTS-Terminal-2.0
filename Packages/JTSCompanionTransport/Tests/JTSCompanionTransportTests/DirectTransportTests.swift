import CryptoKit
import Foundation
import XCTest
import JTSCompanionIPC
import JTSCompanionTransport

final class DirectTransportTests: XCTestCase {
    func testDirectEndpointAndPreambleRoundTripAndBounds() throws {
        let endpoint = try DirectEndpoint(host: "192.168.10.20", port: 49_872)
        XCTAssertEqual(endpoint.canonicalURL, "direct://192.168.10.20:49872")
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
}
