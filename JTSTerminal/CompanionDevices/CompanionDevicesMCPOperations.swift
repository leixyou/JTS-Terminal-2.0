#if ENABLE_RDP_2
import Foundation
import JTSCompanionClient
import JTSCompanionIPC

extension CompanionDevicesModel {
    typealias MCPAuthorityCheck = @MainActor () throws -> Void

    func mcpConnect(deviceID: UUID, grantID: UUID, authorize: @escaping MCPAuthorityCheck) async throws -> CompanionDeviceRoute {
        try authorize()
        _ = try await mcpSnapshot()
        try authorize()
        guard let route = routes[deviceID], !route.busy else { throw deviceFailure("DEVICE_BUSY", "The device is unavailable or another operation is in progress.") }
        _ = try await relayConfiguration(deviceID: deviceID, grantID: grantID)
        try authorize()
        let reusedExistingRoute = route.hasRoute
        if !route.hasRoute { await connect(deviceID: deviceID, authorize: authorize) }
        try authorize()
        guard route.hasRoute else { throw deviceFailure(route.errorCode ?? "DEVICE_CONNECTION_FAILED", "The independent Companion route did not connect.") }
        // Revalidate the Windows grant on each MCP request rather than treating cached UI state as authority.
        await checkGrant(grantID.uuidString, deviceID: deviceID, authorize: authorize)
        try authorize()
        // A peer may close an idle TCP control socket before the next MCP request arrives.
        // Reconnect once if a previously cached route lost transport during read-only grant check
        // (never retry on a remote denial or local revocation).
        if reusedExistingRoute, !route.hasRoute,
           route.errorCode == "CONTROL_CONNECTION_FAILED" || route.errorCode == "CONNECTION_CLOSED" {
            await connect(deviceID: deviceID, authorize: authorize)
            try authorize()
            if route.hasRoute {
                await checkGrant(grantID.uuidString, deviceID: deviceID, authorize: authorize)
                try authorize()
            }
        }
        guard route.hasRoute, route.verifiedGrant == grantID, route.errorCode == nil else {
            throw deviceFailure(route.errorCode ?? "DEVICE_GRANT_NOT_VERIFIED", "Windows did not validate the bound control grant.")
        }
        return route
    }

    func mcpSubmit(route: CompanionDeviceRoute, script: String, directory: String,
                   timeoutSeconds: Int, allowDisconnected: Bool, authorize: MCPAuthorityCheck) async throws -> CompanionDeviceJob {
        guard route.hasRoute, route.capabilities.contains("job.submit"), let grant = route.verifiedGrant,
              let client = route.connection, let token = route.begin() else { throw deviceFailure("DEVICE_BUSY", "The device cannot submit a job now.") }
        defer { route.finish(token) }
        let payload = try CompanionPowerShellRequest.payload(script: script, directory: directory)
        guard (1...86400).contains(timeoutSeconds), payload.count <= route.maximumPayloadBytes,
              let journal else { throw CompanionJobError.invalidRequest }
        let now = Date()
        let metadata = CompanionJobMetadata(id: UUID(), deviceID: route.deviceID, grantID: grant, createdAt: now,
            deadline: now.addingTimeInterval(TimeInterval(timeoutSeconds)), allowDisconnected: allowDisconnected)
        try metadata.validate()
        let request = CompanionIPCSubmit(grantID: grant, jobID: metadata.id, kind: "powershell.v1",
            deadlineUnixMilliseconds: metadata.deadlineMilliseconds, allowDisconnected: allowDisconnected, payload: payload)
        try request.validate()
        _ = try await trustedConfiguration(route, token: token); try authorize()
        try await journal.append(metadata)
        _ = try await trustedConfiguration(route, token: token); try authorize()
        let job = CompanionDeviceJob(metadata: metadata); route.jobs.insert(job, at: 0)
        do {
            let receipt = try await client.submit(request)
            _ = try await trustedConfiguration(route, token: token); try authorize()
            try job.accept(receipt)
            return job
        } catch {
            if route.generation == token { job.errorCode = "JOB_SUBMISSION_NOT_CONFIRMED" }
            // The caller must retain this ID and query it. A failed reply must never generate a second job.
            throw WindowsMCPToolError(code: .runtimeFailure, message: "Job submission was not confirmed. Inspect this jobId before submitting again.",
                details: ["jobId": job.id.uuidString.lowercased(), "deviceId": route.deviceID.uuidString.lowercased(), "submissionConfirmed": false])
        }
    }

    func mcpJob(route: CompanionDeviceRoute, jobID: UUID, cancel: Bool = false,
                authorize: MCPAuthorityCheck) async throws -> CompanionDeviceJob {
        let capability = cancel ? "job.cancel" : "job.get"
        guard route.hasRoute, route.capabilities.contains(capability), let client = route.connection,
              let job = route.jobs.first(where: { $0.id == jobID }), job.metadata.grantID == route.verifiedGrant,
              let token = route.begin() else { throw deviceFailure("JOB_NOT_AVAILABLE", "The job does not belong to this bound device/grant, or the device is busy.") }
        defer { route.finish(token) }
        _ = try await trustedConfiguration(route, token: token); try authorize()
        let receipt = try await (cancel ? client.cancel(grantID: job.metadata.grantID, jobID: jobID)
            : client.job(grantID: job.metadata.grantID, jobID: jobID))
        _ = try await trustedConfiguration(route, token: token); try authorize()
        try job.accept(receipt)
        return job
    }

    func mcpOutput(route: CompanionDeviceRoute, jobID: UUID, offset: Int, maximumBytes: Int,
                   authorize: MCPAuthorityCheck) async throws -> CompanionJobOutput {
        guard route.hasRoute, route.capabilities.contains("job.output"), let client = route.connection,
              let job = route.jobs.first(where: { $0.id == jobID }), job.metadata.grantID == route.verifiedGrant,
              let token = route.begin() else { throw deviceFailure("JOB_NOT_AVAILABLE", "The job output is unavailable for this device/grant.") }
        defer { route.finish(token) }
        let count = min(maximumBytes, route.maximumOutputChunkBytes)
        let request = CompanionIPCOutput(grantID: job.metadata.grantID, jobID: jobID, offset: offset, maximumBytes: count)
        try request.validate()
        _ = try await trustedConfiguration(route, token: token); try authorize()
        let output = try await client.output(request)
        _ = try await trustedConfiguration(route, token: token); try authorize()
        try output.validate()
        guard output.jobId == jobID.uuidString.lowercased(), output.offset == offset, output.data.count <= count else { throw CompanionJobError.invalidReply }
        return output
    }

    func mcpCheckUpdate(route: CompanionDeviceRoute, authorize: MCPAuthorityCheck) async throws -> CompanionUpdateStatus {
        guard route.hasRoute, route.capabilities.contains("update.check"), let grant = route.verifiedGrant,
              let client = route.connection, let token = route.begin() else {
            throw deviceFailure("UPDATE_UNAVAILABLE", "The device is busy or does not support signed self-updates.")
        }
        route.updateChecking = true
        route.updateErrorCode = nil
        defer {
            route.updateChecking = false
            route.finish(token)
        }
        _ = try await trustedConfiguration(route, token: token); try authorize()
        do {
            let status = try await client.checkUpdate(grantID: grant)
            _ = try await trustedConfiguration(route, token: token); try authorize()
            try status.validate()
            route.updateStatus = status
            route.updateErrorCode = status.lastErrorCode
            return status
        } catch let error as CompanionClientError {
            if case .remote(let code) = error {
                route.updateErrorCode = code
                throw deviceFailure(code, "Windows Companion update check returned \(code).")
            }
            failed(error, route: route, token: token)
            throw deviceFailure("UPDATE_CHECK_FAILED", "Failed to query Windows Companion update status.")
        }
    }

    func mcpApplyUpdate(route: CompanionDeviceRoute, authorize: MCPAuthorityCheck) async throws -> CompanionUpdateStatus {
        guard route.hasRoute, route.capabilities.contains("update.apply"), let grant = route.verifiedGrant,
              let client = route.connection, let token = route.begin() else {
            throw deviceFailure("UPDATE_UNAVAILABLE", "The device is busy or does not support zero-UAC signed updates.")
        }
        route.updateApplying = true
        route.updateErrorCode = nil
        defer {
            route.updateApplying = false
            route.finish(token)
        }
        _ = try await trustedConfiguration(route, token: token); try authorize()
        do {
            let status = try await client.applyUpdate(grantID: grant)
            _ = try await trustedConfiguration(route, token: token); try authorize()
            try status.validate()
            route.updateStatus = status
            route.updateErrorCode = status.lastErrorCode
            return status
        } catch let error as CompanionClientError {
            if case .remote(let code) = error {
                route.updateErrorCode = code
                throw deviceFailure(code, "Windows Companion update apply returned \(code).")
            }
            failed(error, route: route, token: token)
            throw deviceFailure("UPDATE_APPLY_FAILED", "Failed to start Windows Companion self-update.")
        }
    }

    func checkForCompanionUpdate(deviceID: UUID) async {
        guard let route = routes[deviceID], route.hasRoute, route.capabilities.contains("update.check"),
              let grant = route.verifiedGrant, let client = route.connection,
              let token = route.begin() else { return }
        route.updateChecking = true
        route.updateErrorCode = nil
        defer {
            route.updateChecking = false
            route.finish(token)
        }
        do {
            _ = try await trustedConfiguration(route, token: token)
            let status = try await client.checkUpdate(grantID: grant)
            _ = try await trustedConfiguration(route, token: token)
            try status.validate()
            route.updateStatus = status
            route.updateErrorCode = status.lastErrorCode
        } catch let error as CompanionClientError {
            if case .remote(let code) = error {
                route.updateErrorCode = code
            } else {
                failed(error, route: route, token: token)
            }
        } catch {
            route.updateErrorCode = "UPDATE_CHECK_FAILED"
        }
    }

    func applyCompanionUpdateAndMonitor(deviceID: UUID) async {
        guard let route = routes[deviceID], route.hasRoute, route.capabilities.contains("update.apply"),
              let grant = route.verifiedGrant else { return }
        route.updateApplying = true
        route.updateReconnecting = false
        route.updateErrorCode = nil
        defer {
            route.updateApplying = false
            route.updateReconnecting = false
        }

        // 1. Trigger signed download + verify + apply on Windows.
        do {
            guard let client = route.connection, let token = route.begin() else { return }
            defer { route.finish(token) }
            _ = try await trustedConfiguration(route, token: token)
            let initial = try await client.applyUpdate(grantID: grant)
            try initial.validate()
            route.updateStatus = initial
            route.updateErrorCode = initial.lastErrorCode
        } catch let error as CompanionClientError {
            if case .remote(let code) = error {
                route.updateErrorCode = code
            } else {
                route.updateErrorCode = "UPDATE_APPLY_FAILED"
            }
            return
        } catch {
            route.updateErrorCode = "UPDATE_APPLY_FAILED"
            return
        }

        // 2. Poll progress until Windows either finishes downloading/restarts services or reports failure.
        var sawApplyingOrDisconnect = false
        for _ in 0..<180 {
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard !Task.isCancelled else { return }

            if !route.hasRoute {
                sawApplyingOrDisconnect = true
                route.updateReconnecting = true
                await connect(deviceID: deviceID)
                if route.hasRoute {
                    await checkGrant(grant.uuidString, deviceID: deviceID)
                }
                if !route.hasRoute || route.verifiedGrant != grant {
                    continue
                }
                route.updateReconnecting = false
            }

            guard let client = route.connection, let token = route.begin() else { continue }
            var polled: CompanionUpdateStatus?
            var lostConnection = false
            do {
                _ = try await trustedConfiguration(route, token: token)
                let status = try await client.checkUpdate(grantID: grant)
                try status.validate()
                polled = status
                route.updateStatus = status
                route.updateErrorCode = status.lastErrorCode
            } catch let error as CompanionClientError {
                if case .remote(let code) = error {
                    route.updateErrorCode = code
                    route.finish(token)
                    return
                }
                route.disconnect()
                lostConnection = true
            } catch {
                route.disconnect()
                lostConnection = true
            }
            route.finish(token)

            if lostConnection {
                sawApplyingOrDisconnect = true
                route.updateReconnecting = true
                continue
            }

            if let status = polled {
                if status.state == "applying" {
                    sawApplyingOrDisconnect = true
                } else if status.state == "succeeded" || status.state == "rolledBack" || status.state == "failed" {
                    return
                } else if sawApplyingOrDisconnect && status.state == "idle" {
                    return
                }
            }
        }
    }

    func deviceFailure(_ code: String, _ message: String) -> WindowsMCPToolError {
        WindowsMCPToolError(code: .runtimeFailure, message: message, details: ["deviceCode": code])
    }
}
#endif
