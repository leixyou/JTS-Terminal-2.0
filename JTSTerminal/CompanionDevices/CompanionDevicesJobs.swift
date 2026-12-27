#if ENABLE_RDP_2
import Foundation
import JTSCompanionClient
import JTSCompanionDevices
import JTSCompanionIPC

nonisolated struct CompanionInteractiveCommandOutput: Equatable, Sendable {
    let jobID: UUID
    let state: CompanionJobState
    let resultCode: String?
    let output: String
    let completed: Bool
}

extension CompanionDevicesModel {
    var canSubmitJob: Bool {
        guard let route = selectedRoute else { return false }
        return route.hasRoute && !route.busy && route.verifiedGrant != nil && route.capabilities.contains("job.submit")
    }

    /// A fresh ID is never retried automatically after uncertain delivery.
    @discardableResult
    func submitJob(script: String, directory: String, timeoutSeconds: Int, allowDisconnected: Bool, deviceID: UUID? = nil) async -> UUID? {
        guard let target = deviceID ?? selectedID, let route = routes[target], route.hasRoute,
              route.capabilities.contains("job.submit"), let client = route.connection,
              let grant = route.verifiedGrant, let token = route.begin() else { return nil }
        defer { route.finish(token) }
        var submitted: CompanionDeviceJob?
        do {
            guard (1...86_400).contains(timeoutSeconds) else { throw CompanionJobError.invalidRequest }
            let payload = try CompanionPowerShellRequest.payload(script: script, directory: directory)
            guard payload.count <= route.maximumPayloadBytes else { throw CompanionJobError.invalidRequest }
            let now = Date()
            let metadata = CompanionJobMetadata(id: UUID(), deviceID: route.deviceID, grantID: grant,
                createdAt: now, deadline: now.addingTimeInterval(TimeInterval(timeoutSeconds)), allowDisconnected: allowDisconnected)
            try metadata.validate()
            let request = CompanionIPCSubmit(grantID: grant, jobID: metadata.id, kind: "powershell.v1",
                deadlineUnixMilliseconds: metadata.deadlineMilliseconds, allowDisconnected: allowDisconnected, payload: payload)
            try request.validate()
            _ = try await trustedConfiguration(route, token: token)
            guard let journal else { throw CompanionJobError.journalUnavailable }
            try await journal.append(metadata)
            // Journal persistence can suspend; a disconnect or revoke must still prevent submission.
            _ = try await trustedConfiguration(route, token: token)
            let job = CompanionDeviceJob(metadata: metadata); submitted = job; route.jobs.insert(job, at: 0)
            let receipt = try await client.submit(request)
            _ = try await trustedConfiguration(route, token: token)
            try job.accept(receipt)
            return job.id
        } catch {
            if route.generation == token {
                submitted?.errorCode = "JOB_SUBMISSION_NOT_CONFIRMED"
                jobFailure(error, route: route, token: token)
            }
            return submitted?.id
        }
    }

    func refreshJob(_ id: UUID, deviceID: UUID? = nil) async { await performJob(id, deviceID: deviceID, action: .refresh) }
    func cancelJob(_ id: UUID, deviceID: UUID? = nil) async { await performJob(id, deviceID: deviceID, action: .cancel) }
    func readJobOutput(_ id: UUID, deviceID: UUID? = nil) async { await performJob(id, deviceID: deviceID, action: .output) }
    func clearJobOutput(_ id: UUID) { selectedRoute?.jobs.first { $0.id == id }?.output = Data() }

    func forgetFinishedJob(_ id: UUID, deviceID: UUID) async {
        guard let route = routes[deviceID], let job = route.jobs.first(where: { $0.id == id }),
              job.canRemoveLocalRecord, let journal, let token = route.begin() else { return }
        defer { route.finish(token) }
        do {
            try await journal.remove(id)
            // Only local metadata is removed. This never requests remote deletion or cancellation.
            route.jobs.removeAll { $0.id == id }
        } catch { if route.generation == token { route.errorCode = "JOB_JOURNAL_UNAVAILABLE" } }
    }

    private static let nonGrantJobRemoteCodes: Set<String> = [
        "JOB_NOT_FOUND",
        "JOB_DATA_EXPIRED",
        "JOB_OWNER_OFFLINE",
        "JOB_QUEUE_FULL",
        "JOB_RECEIPT_CAPACITY",
        "JOB_REQUEST_INVALID",
        "JOB_PAYLOAD_INVALID",
        "JOB_IDEMPOTENCY_CONFLICT",
    ]

    private enum JobAction: String { case refresh = "job.get", cancel = "job.cancel", output = "job.output" }
    private func performJob(_ id: UUID, deviceID: UUID?, action: JobAction) async {
        guard let target = deviceID ?? selectedID, let route = routes[target], route.hasRoute,
              let client = route.connection, let job = route.jobs.first(where: { $0.id == id }),
              route.verifiedGrant == job.metadata.grantID, route.capabilities.contains(action.rawValue),
              let token = route.begin() else { return }
        defer { route.finish(token) }
        do {
            _ = try await trustedConfiguration(route, token: token)
            if action == .output {
                let offset = job.output.count
                guard offset < 1_048_576, route.maximumOutputChunkBytes > 0 else { return }
                let maximumBytes = min(32768, route.maximumOutputChunkBytes)
                let output = try await client.output(CompanionIPCOutput(grantID: job.metadata.grantID,
                    jobID: id, offset: offset, maximumBytes: maximumBytes))
                _ = try await trustedConfiguration(route, token: token)
                try output.validate()
                guard output.jobId == id.uuidString.lowercased(), output.offset == offset,
                      output.data.count <= maximumBytes else { throw CompanionJobError.invalidReply }
                job.output.append(output.data); job.errorCode = nil
            } else {
                let receipt = try await (action == .cancel
                    ? client.cancel(grantID: job.metadata.grantID, jobID: id)
                    : client.job(grantID: job.metadata.grantID, jobID: id))
                _ = try await trustedConfiguration(route, token: token)
                try job.accept(receipt)
            }
        } catch {
            guard route.generation == token else { return }
            if let clientError = error as? CompanionClientError,
               case .remote(let code) = clientError,
               Self.nonGrantJobRemoteCodes.contains(code) {
                // Job-scoped remote errors (e.g. JOB_NOT_FOUND, JOB_DATA_EXPIRED) do not
                // invalidate the control grant for other tasks on this verified session.
                job.errorCode = code
                return
            }
            job.errorCode = action == .cancel ? "JOB_CANCELLATION_NOT_CONFIRMED" : "JOB_OBSERVATION_NOT_CONFIRMED"
            jobFailure(error, route: route, token: token)
        }
    }

    private func jobFailure(_ error: Error, route: CompanionDeviceRoute, token: UUID) {
        if let error = error as? CompanionJobError {
            switch error {
            case .invalidRequest: route.errorCode = "JOB_REQUEST_INVALID"
            case .journalUnavailable: route.errorCode = "JOB_JOURNAL_UNAVAILABLE"
            case .journalFull: route.errorCode = "JOB_JOURNAL_FULL"
            case .invalidReply: failed(error, route: route, token: token)
            }
        } else { failed(error, route: route, token: token) }
    }

    /// Reconnects and re-verifies a job's control grant if the control stream dropped, then refreshes
    /// its receipt and drains any unread output bytes. Never re-submits `job.submit`.
    func reconnectAndRefreshJob(_ id: UUID,
                                deviceID: UUID? = nil,
                                routeStore: CompanionTargetRouteStore = .shared) async {
        guard let target = deviceID ?? selectedID,
              let route = routes[target],
              let job = route.jobs.first(where: { $0.id == id }),
              snapshot?.devices.first(where: { $0.id == target })?.revokedAt == nil else {
            return
        }
        if !route.hasRoute || route.verifiedGrant != job.metadata.grantID {
            await connectAndVerifySavedGrant(
                deviceID: target,
                explicitGrantID: job.metadata.grantID,
                routeStore: routeStore
            )
        }
        guard route.hasRoute, route.verifiedGrant == job.metadata.grantID else { return }
        await refreshJob(id, deviceID: target)
        await drainJobOutput(id, deviceID: target)
    }

    func drainJobOutput(_ id: UUID, deviceID: UUID? = nil) async {
        guard let target = deviceID ?? selectedID,
              let route = routes[target],
              let job = route.jobs.first(where: { $0.id == id }) else {
            return
        }
        while route.hasRoute,
              route.verifiedGrant == job.metadata.grantID,
              job.receipt?.dataExpired != true,
              job.output.count < (job.receipt?.outputBytes ?? 0),
              job.output.count < 1_048_576 {
            let before = job.output.count
            await readJobOutput(id, deviceID: target)
            if job.output.count <= before { break }
        }
    }

    /// Automatically tracks a newly submitted job until terminal completion and streams its UTF-8 output.
    /// If the control TCP stream transiently closes during execution, reconnects once for read-only `job.get`
    /// without ever replaying `job.submit`.
    func followSubmittedJob(_ id: UUID,
                            deviceID: UUID,
                            routeStore: CompanionTargetRouteStore = .shared,
                            pollLimitSeconds: Int = 300) async {
        let deadline = ContinuousClock.now.advanced(by: .seconds(max(5, pollLimitSeconds)))
        var didAttemptReconnect = false

        while !Task.isCancelled && ContinuousClock.now < deadline {
            guard let route = routes[deviceID],
                  let job = route.jobs.first(where: { $0.id == id }),
                  snapshot?.devices.first(where: { $0.id == deviceID })?.revokedAt == nil else {
                return
            }

            if !route.hasRoute || route.verifiedGrant != job.metadata.grantID {
                guard !didAttemptReconnect else { break }
                didAttemptReconnect = true
                try? await Task.sleep(for: .milliseconds(350))
                if Task.isCancelled { return }
                await connectAndVerifySavedGrant(
                    deviceID: deviceID,
                    explicitGrantID: job.metadata.grantID,
                    routeStore: routeStore
                )
                guard route.hasRoute, route.verifiedGrant == job.metadata.grantID else { break }
            }

            if !job.isTerminal {
                try? await Task.sleep(for: .milliseconds(200))
                if Task.isCancelled { return }
                await refreshJob(id, deviceID: deviceID)
            }

            await drainJobOutput(id, deviceID: deviceID)

            if job.isTerminal {
                return
            }
        }
    }

    /// Runs a PowerShell command end-to-end over the `control` lane (`powershell.v1`), auto-connecting
    /// and auto-verifying the saved grant first, then awaiting completion and draining output.
    func executeInteractivePowerShell(script: String,
                                      directory: String = ".",
                                      timeoutSeconds: Int = 120,
                                      allowDisconnected: Bool = false,
                                      deviceID: UUID,
                                      routeStore: CompanionTargetRouteStore = .shared) async throws -> CompanionInteractiveCommandOutput {
        await connectAndVerifySavedGrant(deviceID: deviceID, routeStore: routeStore)
        guard let route = routes[deviceID], route.hasRoute else {
            throw deviceFailure(routes[deviceID]?.errorCode ?? "DEVICE_CONNECTION_FAILED",
                                "Could not connect to Windows Companion over LAN Direct or Relay.")
        }
        guard route.verifiedGrant != nil, route.capabilities.contains("job.submit") else {
            throw deviceFailure(route.errorCode ?? "DEVICE_GRANT_NOT_VERIFIED",
                                "Windows Companion did not verify the saved control grant.")
        }
        guard let jobID = await submitJob(
            script: script,
            directory: directory,
            timeoutSeconds: timeoutSeconds,
            allowDisconnected: allowDisconnected,
            deviceID: deviceID
        ) else {
            throw deviceFailure(route.errorCode ?? "JOB_SUBMISSION_NOT_CONFIRMED",
                                "PowerShell job could not be submitted.")
        }
        guard let job = route.jobs.first(where: { $0.id == jobID }), job.receipt != nil else {
            throw deviceFailure(jobFailureCode(for: jobID, in: route),
                                "PowerShell job submission was not confirmed by Windows.")
        }
        await followSubmittedJob(
            jobID,
            deviceID: deviceID,
            routeStore: routeStore,
            pollLimitSeconds: min(max(10, timeoutSeconds + 5), 900)
        )
        await drainJobOutput(jobID, deviceID: deviceID)
        let state = job.receipt?.state ?? .running
        return CompanionInteractiveCommandOutput(
            jobID: jobID,
            state: state,
            resultCode: job.receipt?.resultCode,
            output: String(decoding: job.output, as: UTF8.self),
            completed: job.isTerminal
        )
    }

    private func jobFailureCode(for jobID: UUID, in route: CompanionDeviceRoute) -> String {
        route.jobs.first(where: { $0.id == jobID })?.errorCode
            ?? route.errorCode
            ?? "JOB_SUBMISSION_NOT_CONFIRMED"
    }
}
#endif
