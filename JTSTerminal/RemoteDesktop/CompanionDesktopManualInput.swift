#if ENABLE_RDP_2
import Foundation
import JTSCompanionClient

@MainActor
extension CompanionDesktopRuntime {
    func enqueueManualInput(_ body: [String: DesktopJSONValue], session: CompanionDesktopSession) {
        guard sessions[session.target.targetID] === session else { return }
        let kind = body["kind"]?.stringValue
        if kind == "pointerMove", session.manualInputs.last?.body["kind"]?.stringValue == "pointerMove" {
            session.manualInputs.removeLast()
        } else if kind == "scroll",
                  let last = session.manualInputs.last,
                  last.body["kind"]?.stringValue == "scroll",
                  let previousDelta = last.body["delta"]?.integerValue,
                  let nextDelta = body["delta"]?.integerValue {
            var merged = body
            merged["delta"] = .integer(max(-12000, min(12000, previousDelta + nextDelta)))
            session.manualInputs[session.manualInputs.count - 1] = (session.generation, merged, Date())
            return
        }
        guard session.manualInputs.count < 64 else {
            // Closing releases the broker's held-key journal. Never silently
            // lose a button-up in an overflowing input queue.
            Task { await close(targetID: session.target.targetID) }; return
        }
        session.manualInputs.append((session.generation, body, Date()))
        guard session.manualTask == nil else { return }
        session.manualTask = Task { @MainActor [weak self, weak session] in
            guard let self, let session else { return }
            defer { session.manualTask = nil; session.endPollingPause() }
            session.beginPollingPause()
            while !Task.isCancelled, self.sessions[session.target.targetID] === session, !session.manualInputs.isEmpty {
                let pending = session.manualInputs.removeFirst()
                guard pending.generation == session.generation else {
                    await self.close(targetID: session.target.targetID); return
                }
                let pendingKind = pending.body["kind"]?.stringValue
                if Date().timeIntervalSince(pending.queuedAt) >= 2 {
                    // Drop stale ephemeral pointer moves/scrolls rather than tearing down the session;
                    // held-state transitions (buttons/keys) still fail closed to release held input.
                    if pendingKind == "pointerMove" || pendingKind == "scroll" { continue }
                    await self.close(targetID: session.target.targetID); return
                }
                do {
                    while session.busy { try await Task.sleep(for: .milliseconds(5)) }
                    try Task.checkCancellation()
                    // Only invoke manualInput when the connected Windows Companion explicitly advertises it;
                    // older DesktopBroker versions reply with Guid.Empty on unknown operations.
                    if session.supportsDirectManualInput {
                        var directBody = pending.body
                        if let observed = session.latest {
                            directBody["frameWidth"] = .integer(Int64(observed.width))
                            directBody["frameHeight"] = .integer(Int64(observed.height))
                        }
                        _ = try await self.request("manualInput", session: session, body: directBody)
                        continue
                    }
                    let observation = try await self.observe(session, retainObservation: true, decodeForViewport: !session.streaming)
                    guard observation.generation == pending.generation else { throw CompanionDesktopError.sessionChanged }
                    var payload = pending.body
                    payload["observationID"] = .string(observation.observationID.uuidString.lowercased())
                    _ = try await self.request("action", session: session, body: payload)
                } catch {
                    session.errorCode = self.safeCode(error)
                    await self.close(targetID: session.target.targetID); return
                }
            }
        }
    }
}
#endif
