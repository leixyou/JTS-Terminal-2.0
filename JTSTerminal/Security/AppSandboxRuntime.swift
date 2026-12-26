//
//  AppSandboxRuntime.swift
//  JTSTerminal
//

import AppKit
import Foundation
import Security

/// Detects whether the current process is executing inside macOS App Sandbox.
///
/// The Mac App Store build is signed with `com.apple.security.app-sandbox`.
/// The GitHub Releases direct-distribution build runs outside App Sandbox with
/// Hardened Runtime so Local Shell (`sudo`/full folders) and custom ssh-agents
/// work directly without sandbox restrictions.
nonisolated enum AppSandboxRuntime {
    static var isSandboxed: Bool {
        isSandboxed(
            environment: ProcessInfo.processInfo.environment,
            entitlementValue: currentProcessSandboxEntitlementValue()
        )
    }

    static func isSandboxed(
        environment: [String: String],
        entitlementValue: Bool? = nil
    ) -> Bool {
        if let containerID = environment["APP_SANDBOX_CONTAINER_ID"]?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !containerID.isEmpty {
            return true
        }
        if let entitlementValue {
            return entitlementValue
        }
        return false
    }

    @MainActor
    static func distributionChannelLabel(
        language: AppLanguage,
        isSandboxed: Bool = AppSandboxRuntime.isSandboxed
    ) -> String {
        if isSandboxed {
            return language.localized("App Store (Sandboxed)", "App Store（沙盒版）")
        }
        return language.localized("Direct (Full Local Access)", "直装版（非沙盒完整权限）")
    }

    private static func currentProcessSandboxEntitlementValue() -> Bool? {
        guard let task = SecTaskCreateFromSelf(nil) else { return nil }
        guard let value = SecTaskCopyValueForEntitlement(
            task,
            "com.apple.security.app-sandbox" as CFString,
            nil
        ) else {
            return false
        }
        if let boolValue = value as? Bool {
            return boolValue
        }
        if let numberValue = value as? NSNumber {
            return numberValue.boolValue
        }
        return false
    }
}

/// Helps users in the sandboxed Mac App Store build switch from the sandboxed
/// Local Shell to an unrestricted local SSH session (`127.0.0.1`).
enum LocalMacSSHGuide {
    nonisolated static let loopbackHosts: Set<String> = ["127.0.0.1", "localhost", "::1"]

    nonisolated static func isLoopbackHost(_ host: String) -> Bool {
        let normalized = host
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        return loopbackHosts.contains(normalized)
    }

    static func isLoopbackSSH(_ session: RemoteSession) -> Bool {
        session.connectionType == .ssh && isLoopbackHost(session.host)
    }

    static func existingLocalSSHSession(
        in sessions: [RemoteSession],
        username: String = NSUserName()
    ) -> RemoteSession? {
        let candidates = sessions.filter(isLoopbackSSH)
        let normalizedUser = username.trimmingCharacters(in: .whitespacesAndNewlines)
        if !normalizedUser.isEmpty,
           let exactUser = candidates.first(where: {
               $0.username.trimmingCharacters(in: .whitespacesAndNewlines) == normalizedUser
           }) {
            return exactUser
        }
        return candidates.first
    }

    static func defaultSessionName(language: AppLanguage) -> String {
        language.localized("This Mac (SSH)", "本机 Mac (SSH)")
    }

    static func makeLocalSSHSession(
        language: AppLanguage,
        username: String = NSUserName()
    ) -> RemoteSession {
        let resolvedUsername = username.trimmingCharacters(in: .whitespacesAndNewlines)
        return RemoteSession(
            name: defaultSessionName(language: language),
            host: "127.0.0.1",
            username: resolvedUsername.isEmpty ? NSUserName() : resolvedUsername,
            port: RemoteConnectionType.ssh.defaultPort,
            connectionType: .ssh
        )
    }
}

@MainActor
enum RemoteLoginSystemSettings {
    /// Opens macOS System Settings -> General -> Sharing (Remote Login).
    static func open() {
        let candidateURLs = [
            "x-apple.systempreferences:com.apple.Sharing-Settings.extension",
            "x-apple.systempreferences:com.apple.preferences.sharing?Services_RemoteLogin",
            "x-apple.systempreferences:com.apple.preference.sharing"
        ].compactMap(URL.init(string:))

        for url in candidateURLs {
            if NSWorkspace.shared.open(url) {
                return
            }
        }
        let systemSettingsURL = URL(fileURLWithPath: "/System/Applications/System Settings.app")
        NSWorkspace.shared.open(systemSettingsURL)
    }
}
