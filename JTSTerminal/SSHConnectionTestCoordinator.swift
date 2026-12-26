//
//  SSHConnectionTestCoordinator.swift
//  JTSTerminal
//
//  Created by Codex on 2026/7/17.
//

import Combine
import Foundation

/// Owns the ordinary (non-App-Review) SSH connection-test lifecycle.
///
/// The coordinator freezes all launch data before its first suspension point,
/// keeps password text out of observable state, and never invokes SSH until a
/// vault read or explicit user credential decision has completed successfully.
@MainActor
final class SSHConnectionTestCoordinator: ObservableObject {
    @Published private(set) var isRunning = false
    @Published private(set) var isSubmittingCredential = false
    @Published private(set) var status: CommandResult?
    @Published private(set) var errorMessage: String?
    @Published private(set) var pendingCredentialPrompt: SSHCredentialPromptDescriptor?

    private struct PendingTest {
        let id: UUID
        let snapshot: SSHConnectionTestLaunchSnapshot
        let displayLabel: String
        /// True only for the automatic key-first attempt. A failure on that
        /// attempt keeps the request alive so the sheet can offer password
        /// authentication as a fallback, instead of ending the test with an
        /// opaque `Permission denied (publickey)`. An explicit user retry
        /// clears it so the sheet cannot loop.
        var offersPasswordFallbackAfterKeyFailure: Bool
    }

    private let credentialReader: RemoteCredentialReader
    private let credentialWriter: @Sendable (_ secret: String, _ account: String) async throws -> Void
    private let askpassContextFactory: @Sendable (
        _ account: String,
        _ secret: String
    ) throws -> SSHCredentialAskpass.LaunchContext
    private let commandExecutor: RemoteCommandExecutor
    private let timeoutSeconds: TimeInterval

    private var requestID: UUID?
    private var pendingTest: PendingTest?
    private var task: Task<Void, Never>?

    init(
        timeoutSeconds: TimeInterval = 20,
        credentialReader: @escaping RemoteCredentialReader = { account in
            return try await Task.detached(priority: .userInitiated) {
                try SSHCredentialVaultAccess.read(account: account)
            }.value
        },
        credentialWriter: @escaping @Sendable (
            _ secret: String,
            _ account: String
        ) async throws -> Void = { secret, account in
            try await Task.detached(priority: .userInitiated) {
                try SSHCredentialVaultAccess.save(secret: secret, account: account)
            }.value
        },
        askpassContextFactory: @escaping @Sendable (
            _ account: String,
            _ secret: String
        ) throws -> SSHCredentialAskpass.LaunchContext = { account, secret in
            try SSHCredentialAskpass.launchContext(account: account, secret: secret)
        },
        commandExecutor: @escaping RemoteCommandExecutor = { invocation in
            try await ProcessExecutor().run(
                executable: invocation.executable,
                arguments: invocation.arguments,
                environment: invocation.environment,
                standardInput: invocation.standardInput,
                timeoutSeconds: invocation.timeoutSeconds
            )
        }
    ) {
        self.timeoutSeconds = timeoutSeconds
        self.credentialReader = credentialReader
        self.credentialWriter = credentialWriter
        self.askpassContextFactory = askpassContextFactory
        self.commandExecutor = commandExecutor
    }

    deinit {
        task?.cancel()
    }

    func begin(snapshot: SSHConnectionTestLaunchSnapshot, displayLabel: String) {
        cancel()

        let id = UUID()
        let pending = PendingTest(
            id: id,
            snapshot: snapshot,
            displayLabel: displayLabel,
            offersPasswordFallbackAfterKeyFailure: snapshot.hasExplicitIdentityFile
        )
        requestID = id
        pendingTest = pending
        isRunning = true
        status = nil
        errorMessage = nil

        guard snapshot.allowsSavedPasswordAutofill else {
            pendingCredentialPrompt = descriptor(for: pending, mode: .jumpHostManualOnly)
            return
        }

        let credentialReader = self.credentialReader
        task = Task { [weak self] in
            let storedSecret: String?
            do {
                storedSecret = try await credentialReader(snapshot.credentialAccount)
            } catch {
                guard let self else { return }
                guard isCurrent(id), !Task.isCancelled else { return }
                finish(id: id, error: error.localizedDescription)
                return
            }

            guard let self else { return }
            guard isCurrent(id), !Task.isCancelled else { return }
            task = nil
            guard let storedSecret, !storedSecret.isEmpty else {
                beginKeyFirstTestIfConfigured(pending: pending)
                return
            }
            runPasswordTest(secret: storedSecret, pending: pending)
        }
    }

    /// A profile with an `-i` value and no saved password is a key-authenticated
    /// profile. Test the configured key immediately instead of stopping at a
    /// password sheet the profile was never going to satisfy.
    ///
    /// The key is skipped only when local inspection proves OpenSSH would
    /// discard it anyway (wrong mode, wrong owner, `.ppk`, unreadable). That is
    /// reported as a specific prompt reason instead of a 12-second handshake
    /// that ends in `Permission denied (publickey)`.
    private func beginKeyFirstTestIfConfigured(pending: PendingTest) {
        guard pending.snapshot.hasExplicitIdentityFile else {
            pendingCredentialPrompt = descriptor(for: pending, mode: .passwordOrKeyAgent)
            return
        }
        guard !pending.snapshot.identityFileInspection.blocksKeyAuthentication else {
            pendingCredentialPrompt = descriptor(
                for: pending,
                mode: .passwordOrKeyAgent,
                reason: .identityFileUnusable
            )
            return
        }
        runKeyTest(pending: pending)
    }

    func connectOnce(secret: String, requestID: UUID) {
        guard let pending = currentPendingTest(requestID),
              pending.snapshot.allowsSavedPasswordAutofill,
              !isSubmittingCredential else { return }
        guard let validationError = SSHCredentialPromptPolicy.validationError(for: secret) else {
            errorMessage = nil
            pendingCredentialPrompt = nil
            runPasswordTest(secret: secret, pending: pending)
            return
        }
        errorMessage = validationError.localizedDescription
    }

    func saveAndTest(secret: String, requestID: UUID) {
        guard let pending = currentPendingTest(requestID),
              pending.snapshot.allowsSavedPasswordAutofill,
              !isSubmittingCredential else { return }
        guard let validationError = SSHCredentialPromptPolicy.validationError(for: secret) else {
            isSubmittingCredential = true
            errorMessage = nil
            let credentialWriter = self.credentialWriter
            task = Task { [weak self] in
                do {
                    try await credentialWriter(secret, pending.snapshot.credentialAccount)
                } catch {
                    guard let self else { return }
                    guard isCurrent(requestID), !Task.isCancelled else { return }
                    task = nil
                    isSubmittingCredential = false
                    errorMessage = error.localizedDescription
                    return
                }
                guard let self else { return }
                guard isCurrent(requestID), !Task.isCancelled else { return }
                isSubmittingCredential = false
                pendingCredentialPrompt = nil
                runPasswordTest(secret: secret, pending: pending)
            }
            return
        }
        errorMessage = validationError.localizedDescription
    }

    func useKeyOrAgent(requestID: UUID) {
        guard let pending = currentPendingTest(requestID),
              !isSubmittingCredential else { return }
        // An explicit retry is the user's final decision for this attempt.
        // Do not bounce them back into the same sheet if it fails again.
        pendingTest?.offersPasswordFallbackAfterKeyFailure = false
        pendingCredentialPrompt = nil
        errorMessage = nil
        runKeyTest(pending: pending)
    }

    /// Runs the frozen `-i`/agent argv. Never carries a password.
    private func runKeyTest(pending: PendingTest) {
        guard isCurrent(pending.id) else { return }
        runInvocation(
            RemoteCommandInvocation(
                executable: "/usr/bin/ssh",
                arguments: pending.snapshot.keyArguments,
                environment: nil,
                standardInput: nil,
                timeoutSeconds: timeoutSeconds
            ),
            pending: pending,
            askpassContext: nil
        )
    }

    func cancel(requestID: UUID? = nil) {
        if let requestID, self.requestID != requestID { return }
        task?.cancel()
        task = nil
        self.requestID = nil
        pendingTest = nil
        pendingCredentialPrompt = nil
        isRunning = false
        isSubmittingCredential = false
        errorMessage = nil
    }

    private func descriptor(
        for pending: PendingTest,
        mode: SSHCredentialPromptDescriptor.Mode,
        reason: SSHCredentialPromptDescriptor.Reason = .missingSavedPassword
    ) -> SSHCredentialPromptDescriptor {
        SSHCredentialPromptDescriptor(
            id: pending.id,
            credentialAccount: pending.snapshot.credentialAccount,
            displayLabel: pending.displayLabel,
            mode: mode,
            reason: reason
        )
    }

    private func runPasswordTest(secret: String, pending: PendingTest) {
        guard isCurrent(pending.id) else { return }
        let context: SSHCredentialAskpass.LaunchContext
        do {
            context = try askpassContextFactory(pending.snapshot.credentialAccount, secret)
        } catch {
            finish(id: pending.id, error: error.localizedDescription)
            return
        }
        runInvocation(
            RemoteCommandInvocation(
                executable: "/usr/bin/ssh",
                arguments: pending.snapshot.savedPasswordArguments,
                environment: context.environment,
                standardInput: nil,
                timeoutSeconds: timeoutSeconds
            ),
            pending: pending,
            askpassContext: context
        )
    }

    private func runInvocation(
        _ invocation: RemoteCommandInvocation,
        pending: PendingTest,
        askpassContext: SSHCredentialAskpass.LaunchContext?
    ) {
        guard isCurrent(pending.id) else {
            askpassContext?.cleanup()
            return
        }
        let commandExecutor = self.commandExecutor
        task = Task { [weak self] in
            defer { askpassContext?.cleanup() }
            do {
                let result = try await commandExecutor(invocation)
                guard let self else { return }
                guard isCurrent(pending.id), !Task.isCancelled else { return }
                finish(id: pending.id, result: result)
            } catch {
                guard let self else { return }
                guard isCurrent(pending.id), !Task.isCancelled else { return }
                finish(id: pending.id, error: error.localizedDescription)
            }
        }
    }

    private func currentPendingTest(_ id: UUID) -> PendingTest? {
        guard requestID == id, pendingTest?.id == id else { return nil }
        return pendingTest
    }

    private func isCurrent(_ id: UUID) -> Bool {
        currentPendingTest(id) != nil
    }

    private func finish(id: UUID, result: CommandResult? = nil, error: String? = nil) {
        guard let pending = currentPendingTest(id) else { return }
        task = nil

        let failed = result.map { !$0.succeeded } ?? true
        let offerPasswordFallback = failed
            && pending.offersPasswordFallbackAfterKeyFailure
            && pending.snapshot.allowsSavedPasswordAutofill

        status = result
        errorMessage = error
        isSubmittingCredential = false

        guard offerPasswordFallback else {
            requestID = nil
            pendingTest = nil
            pendingCredentialPrompt = nil
            isRunning = false
            return
        }

        // The key-first attempt is over, but the user still owns one decision:
        // supply a password, or cancel. Keep the request alive so the sheet can
        // show what OpenSSH actually said.
        pendingTest?.offersPasswordFallbackAfterKeyFailure = false
        pendingCredentialPrompt = descriptor(
            for: pending,
            mode: .passwordOrKeyAgent,
            reason: .keyFileAuthenticationFailed
        )
        isRunning = true
    }
}
