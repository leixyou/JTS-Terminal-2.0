//
//  RemoteSecurityStoreWatcher.swift
//  JTSTerminal
//

import AppKit
import Darwin
import Foundation

/// Event-driven kqueue directory watcher that reloads `RemoteClientGrantStore`
/// and `RemoteCapabilityAuditStore` immediately when an external MCP process
/// or in-process write updates their backing files, avoiding idle 1-second
/// main-thread polling timers (App Nap & power efficiency).
@MainActor
final class RemoteSecurityStoreWatcher {
    static let shared = RemoteSecurityStoreWatcher()

    private struct DirectoryWatch {
        let directoryURL: URL
        let descriptor: Int32
        let source: DispatchSourceFileSystemObject
    }

    private var watches: [String: DirectoryWatch] = [:]
    private var activeObserver: NSObjectProtocol?
    private var referenceCount = 0
    private var pendingReloadWorkItem: DispatchWorkItem?
    private let watchQueue = DispatchQueue(label: "com.lljts.JTSTerminal.security-store-watcher")

    private init() {}

    func acquire() {
        referenceCount += 1
        guard referenceCount == 1 else {
            refreshNow()
            return
        }
        startWatching()
        refreshNow()
    }

    func release() {
        guard referenceCount > 0 else { return }
        referenceCount -= 1
        if referenceCount == 0 {
            stopWatching()
        }
    }

    func refreshNow() {
        RemoteClientGrantStore.shared.reloadFromDiskIfChanged()
        RemoteCapabilityAuditStore.shared.reloadFromDiskIfChanged()
        ensureDirectoryWatches()
    }

    private func startWatching() {
        ensureDirectoryWatches()
        activeObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshNow()
            }
        }
    }

    private func stopWatching() {
        pendingReloadWorkItem?.cancel()
        pendingReloadWorkItem = nil
        if let activeObserver {
            NotificationCenter.default.removeObserver(activeObserver)
            self.activeObserver = nil
        }
        for watch in watches.values {
            watch.source.cancel()
        }
        watches.removeAll()
    }

    private func ensureDirectoryWatches() {
        let candidateDirectories = Set([
            RemoteClientGrantStore.shared.watchedDirectoryURL.standardizedFileURL,
            RemoteCapabilityAuditStore.shared.watchedDirectoryURL.standardizedFileURL,
        ])
        for directory in candidateDirectories {
            let key = directory.path
            guard watches[key] == nil else { continue }
            if let watch = makeWatch(for: directory) {
                watches[key] = watch
            }
        }
    }

    private func makeWatch(for directoryURL: URL) -> DirectoryWatch? {
        try? FileManager.default.createDirectory(
            at: directoryURL,
            withIntermediateDirectories: true
        )
        let fd = Darwin.open(directoryURL.path, O_EVTONLY)
        guard fd >= 0 else { return nil }

        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .rename, .delete, .attrib, .extend],
            queue: watchQueue
        )
        let pathKey = directoryURL.path
        source.setEventHandler { [weak self] in
            let flags = source.data
            Task { @MainActor [weak self] in
                guard let self else { return }
                if flags.contains(.delete) || flags.contains(.rename) {
                    self.watches.removeValue(forKey: pathKey)?.source.cancel()
                }
                self.scheduleReload()
            }
        }
        source.setCancelHandler {
            Darwin.close(fd)
        }
        source.resume()
        return DirectoryWatch(directoryURL: directoryURL, descriptor: fd, source: source)
    }

    private func scheduleReload() {
        pendingReloadWorkItem?.cancel()
        let workItem = DispatchWorkItem { [weak self] in
            Task { @MainActor [weak self] in
                self?.refreshNow()
            }
        }
        pendingReloadWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05, execute: workItem)
    }
}
