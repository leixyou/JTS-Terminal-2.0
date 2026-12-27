import Foundation
import Testing
@testable import JTSCompanionIPC

struct SelfUpdatePayloadTests {
    @Test func controlStatusAllowsUpdateCapabilitiesAndRejectsUnknown() throws {
        let valid = CompanionControlStatus(
            capabilities: ["desktop.authorize", "device.status", "job.cancel", "job.get", "job.output", "job.submit", "update.apply", "update.check"],
            maximumPayloadBytes: 65536,
            maximumOutputChunkBytes: 32768
        )
        try valid.validate()

        let invalid = CompanionControlStatus(
            capabilities: ["device.status", "shell.elevate"],
            maximumPayloadBytes: 65536,
            maximumOutputChunkBytes: 32768
        )
        #expect(throws: Error.self) { try invalid.validate() }
    }

    @Test func updateStatusRoundTripsExplicitNullsAndRejectsInvalidStates() throws {
        let sample = CompanionUpdateStatus(
            repository: "leixyou/JTS-Windows-Companion",
            currentVersion: "2.5.1",
            currentReleaseId: "2.5.1",
            currentSequence: 2026122801,
            updateAvailable: true,
            latestVersion: "2.5.2",
            latestReleaseId: "2.5.2",
            latestSequence: 2026122901,
            state: "downloading",
            progressPercent: 42,
            lastErrorCode: nil,
            lastCheckedAtUtc: "2026-12-28T00:00:00Z",
            lastUpdatedAtUtc: nil
        )
        let encoded = try CompanionIPCCodec.encodePayload(sample)
        let decoded = try CompanionIPCCodec.decodePayload(encoded, as: CompanionUpdateStatus.self)
        #expect(decoded == sample)

        let badState = CompanionUpdateStatus(
            repository: "leixyou/JTS-Windows-Companion",
            currentVersion: "2.5.1",
            currentReleaseId: "2.5.1",
            currentSequence: 100,
            updateAvailable: false,
            latestVersion: nil,
            latestReleaseId: nil,
            latestSequence: nil,
            state: "elevated",
            progressPercent: 0,
            lastErrorCode: nil,
            lastCheckedAtUtc: nil,
            lastUpdatedAtUtc: nil
        )
        #expect(throws: Error.self) { try badState.validate() }

        let badError = CompanionUpdateStatus(
            repository: "leixyou/JTS-Windows-Companion",
            currentVersion: "2.5.1",
            currentReleaseId: "2.5.1",
            currentSequence: 100,
            updateAvailable: false,
            latestVersion: nil,
            latestReleaseId: nil,
            latestSequence: nil,
            state: "failed",
            progressPercent: 0,
            lastErrorCode: "bad code with spaces",
            lastCheckedAtUtc: nil,
            lastUpdatedAtUtc: nil
        )
        #expect(throws: Error.self) { try badError.validate() }
    }
}
