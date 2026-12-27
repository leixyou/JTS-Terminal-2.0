#if ENABLE_RDP_2
import Foundation
import Combine
import JTSCompanionClient

@MainActor
extension CompanionDesktopRuntime {
    func installStreamHandler(_ session: CompanionDesktopSession) async {
        let streamDecoder = session.streamDecoder
        await session.client.setEventHandler { [weak self, weak session, streamDecoder] value in
            if value.kind != "frame" {
                await MainActor.run {
                    guard let self, let session, self.sessions[session.target.targetID] === session else { return }
                    let outcome = session.acceptWithChangeFlag(value)
                    if outcome.accepted && outcome.stateChanged {
                        self.objectWillChange.send()
                    }
                }
                return
            }
            // Parse base64 and hardware-decode H.264/JPEG completely off the MainActor.
            do {
                let observed = try CompanionDesktopObservation(value)
                let surface = try await streamDecoder.decode(observed)
                await MainActor.run {
                    guard let self, let session, self.sessions[session.target.targetID] === session else { return }
                    let hadFrame = session.hasFrame
                    let hadError = session.errorCode != nil
                    let outcome = session.acceptWithChangeFlag(value)
                    guard outcome.accepted else { return }
                    if case .cgImage(let cg) = surface { session.image = cg }
                    session.frameSink.deliver(surface, width: observed.width, height: observed.height)
                    session.latest = observed
                    session.errorCode = nil
                    // Never notify SwiftUI on steady-state video frames; the CALayer sink updates directly.
                    if !hadFrame || outcome.stateChanged || hadError {
                        self.objectWillChange.send()
                    }
                }
            } catch {
                await MainActor.run {
                    guard let self, let session, self.sessions[session.target.targetID] === session else { return }
                    session.errorCode = self.safeCode(error)
                    session.image = nil
                    session.latest = nil
                    session.frameSink.clear()
                    session.status = "connecting"
                    session.remoteState["status"] = .string("connecting")
                    session.observations.removeAll()
                    session.uiaObservations.removeAll()
                    session.streaming = false
                    self.objectWillChange.send()
                }
                // Retire the damaged stream; next reconnect recreates encoder and decoder.
                await streamDecoder.reset()
                if let client = await MainActor.run(body: { session?.client }) {
                    await client.close()
                }
            }
        }
    }

    func enableStream(_ session: CompanionDesktopSession) async {
        do {
            _ = try await session.client.request("startStream", expectedGeneration: session.generation,
                expectedSessionId: session.windowsSessionID)
            session.streaming = true
        } catch {
            // Compatible candidates can still expose explicit snapshot/error
            // states. This does not certify their streaming performance.
            session.streaming = false
            session.errorCode = safeCode(error)
        }
    }
}
#endif
