#if ENABLE_RDP_2
import Darwin
import dnssd
import Foundation
import JTSCompanionIPC
@preconcurrency import Network
import Observation

/// Live Bonjour/mDNS auto-discovery browser for Windows Companions advertising `_jts-direct._tcp.local.`.
///
/// Browses PTR + TXT records via `NWBrowser(.bonjourWithTXTRecord(...))` and resolves each service's
/// `SRV` hostname/port and `A` IPv4 literal via `dnssd` (`DNSServiceResolve` + `DNSServiceGetAddrInfo`)
/// on a dedicated serial queue without opening spurious TCP sockets. Every candidate is cryptographically
/// pre-filtered so `SHA256(DER(spki)) == id` and `DirectEndpoint` host rules pass before surfacing in UI.
@Observable @MainActor
final class DirectLanDiscoveryBrowser {
    private(set) var discoveredDevices: [DiscoveredWindowsCompanion] = []
    private(set) var isScanning = false
    private(set) var isLocalNetworkBlocked = false
    private(set) var scanErrorCode: String?

    @ObservationIgnored private let engineSlot = BonjourEngineSlot()
    @ObservationIgnored private var generation = UUID()
    @ObservationIgnored private var excludedDeviceID: String?

    deinit {
        engineSlot.replace(with: nil)?.stop()
    }

    func start(excludingDeviceID: String? = nil) {
        let normalizedExclude = excludingDeviceID?.lowercased()
        if isScanning, engineSlot.hasActiveEngine, excludedDeviceID == normalizedExclude {
            return
        }
        stop()
        excludedDeviceID = normalizedExclude
        isScanning = true
        isLocalNetworkBlocked = false
        scanErrorCode = nil

        let activeGeneration = UUID()
        generation = activeGeneration
        let nextEngine = BonjourDiscoveryEngine(
            excludingDeviceID: normalizedExclude,
            onSnapshot: { [weak self] snapshot in
                Task { @MainActor [weak self] in
                    guard let self, self.generation == activeGeneration else { return }
                    self.discoveredDevices = snapshot.devices
                    self.isScanning = snapshot.isScanning
                    self.isLocalNetworkBlocked = snapshot.isLocalNetworkBlocked
                    self.scanErrorCode = snapshot.errorCode
                }
            }
        )
        engineSlot.replace(with: nextEngine)?.stop()
        nextEngine.start()
    }

    func restart(excludingDeviceID: String? = nil) {
        let targetExclude = excludingDeviceID ?? excludedDeviceID
        stop()
        start(excludingDeviceID: targetExclude)
    }

    func stop() {
        generation = UUID()
        engineSlot.replace(with: nil)?.stop()
        isScanning = false
    }
}

private nonisolated final class BonjourEngineSlot: @unchecked Sendable {
    private let lock = NSLock()
    private var current: BonjourDiscoveryEngine?

    var hasActiveEngine: Bool {
        lock.lock()
        defer { lock.unlock() }
        return current != nil
    }

    func replace(with next: BonjourDiscoveryEngine?) -> BonjourDiscoveryEngine? {
        lock.lock()
        defer { lock.unlock() }
        let previous = current
        current = next
        return previous
    }
}

private nonisolated struct BonjourDiscoverySnapshot: Equatable, Sendable {
    let devices: [DiscoveredWindowsCompanion]
    let isScanning: Bool
    let isLocalNetworkBlocked: Bool
    let errorCode: String?
}

private nonisolated struct BonjourServiceKey: Hashable, Sendable {
    let name: String
    let type: String
    let domain: String
}

/// Serial-queue-isolated Bonjour browser and DNS-SD resolver (`NWBrowser` + `dnssd`).
/// All `NWBrowser` handlers and `DNSServiceRef` lifetimes execute exclusively on `queue`.
private nonisolated final class BonjourDiscoveryEngine: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.lljts.JTSTerminal.direct-bonjour-discovery")
    private let excludingDeviceID: String?
    private let onSnapshot: @Sendable (BonjourDiscoverySnapshot) -> Void

    private var browser: NWBrowser?
    private var entries: [BonjourServiceKey: ServiceResolutionEntry] = [:]
    private var stopped = false
    private var isScanning = false
    private var isLocalNetworkBlocked = false
    private var errorCode: String?

    init(excludingDeviceID: String?,
         onSnapshot: @escaping @Sendable (BonjourDiscoverySnapshot) -> Void) {
        self.excludingDeviceID = excludingDeviceID
        self.onSnapshot = onSnapshot
    }

    func start() {
        queue.async { [weak self] in
            self?.startOnQueue()
        }
    }

    func stop() {
        queue.async { [weak self] in
            self?.stopOnQueue()
        }
    }

    private func startOnQueue() {
        guard !stopped, browser == nil else { return }

        let parameters = NWParameters()
        parameters.includePeerToPeer = false
        parameters.prohibitExpensivePaths = false
        parameters.prohibitConstrainedPaths = false

        let descriptor = NWBrowser.Descriptor.bonjourWithTXTRecord(
            type: DirectDiscoveryWire.bonjourServiceType,
            domain: DirectDiscoveryWire.bonjourDomain
        )
        let nwBrowser = NWBrowser(for: descriptor, using: parameters)

        nwBrowser.stateUpdateHandler = { [weak self] state in
            guard let self, !self.stopped else { return }
            switch state {
            case .ready:
                self.isScanning = true
                self.isLocalNetworkBlocked = false
                self.errorCode = nil
                self.publishOnQueue()
            case .waiting(let error):
                self.isScanning = true
                if Self.isLocalNetworkPolicyError(error) {
                    self.isLocalNetworkBlocked = true
                    self.errorCode = "DIRECT_LOCAL_NETWORK_DENIED"
                }
                self.publishOnQueue()
            case .failed(let error):
                self.isScanning = false
                if Self.isLocalNetworkPolicyError(error) {
                    self.isLocalNetworkBlocked = true
                    self.errorCode = "DIRECT_LOCAL_NETWORK_DENIED"
                } else {
                    self.errorCode = "BONJOUR_BROWSE_FAILED"
                }
                self.publishOnQueue()
            case .cancelled:
                self.isScanning = false
                self.publishOnQueue()
            default:
                break
            }
        }

        nwBrowser.browseResultsChangedHandler = { [weak self] results, _ in
            guard let self, !self.stopped else { return }
            self.reconcileBrowseResultsOnQueue(results)
        }

        browser = nwBrowser
        isScanning = true
        nwBrowser.start(queue: queue)
        publishOnQueue()
    }

    private func stopOnQueue() {
        guard !stopped else { return }
        stopped = true
        isScanning = false

        if let activeBrowser = browser {
            browser = nil
            activeBrowser.stateUpdateHandler = nil
            activeBrowser.browseResultsChangedHandler = nil
            activeBrowser.cancel()
        }

        let currentEntries = Array(entries.values)
        entries.removeAll()
        for entry in currentEntries {
            entry.cancelOnQueue()
        }
    }

    private func reconcileBrowseResultsOnQueue(_ results: Set<NWBrowser.Result>) {
        var activeServices: [BonjourServiceKey: [String: String]] = [:]

        for result in results {
            guard case let .service(name, type, domain, _) = result.endpoint else {
                continue
            }
            let key = BonjourServiceKey(name: name, type: type, domain: domain)
            var browseTXT: [String: String] = [:]
            if case let .bonjour(txtRecord) = result.metadata {
                browseTXT = txtRecord.dictionary
            }
            if let existing = activeServices[key], !existing.isEmpty, browseTXT.isEmpty {
                continue
            }
            activeServices[key] = browseTXT
        }

        let vanishedKeys = Set(entries.keys).subtracting(activeServices.keys)
        for key in vanishedKeys {
            if let removed = entries.removeValue(forKey: key) {
                removed.cancelOnQueue()
            }
        }

        for (key, txt) in activeServices {
            if let existing = entries[key] {
                if !txt.isEmpty {
                    existing.updateBrowseTXTOnQueue(txt)
                }
            } else {
                let entry = ServiceResolutionEntry(
                    key: key,
                    initialTXT: txt,
                    queue: queue,
                    onUpdated: { [weak self] in
                        guard let self, !self.stopped else { return }
                        self.publishOnQueue()
                    }
                )
                entries[key] = entry
                entry.startResolveOnQueue()
            }
        }

        publishOnQueue()
    }

    private func publishOnQueue() {
        guard !stopped else { return }

        var byDeviceID: [String: (companion: DiscoveredWindowsCompanion, hasIPv4Literal: Bool)] = [:]
        for entry in entries.values {
            guard let candidate = entry.buildCandidateOnQueue(excludingDeviceID: excludingDeviceID) else {
                continue
            }
            let hasIPv4 = DirectDiscoveryWire.parseIPv4Octets(candidate.host) != nil
            if let previous = byDeviceID[candidate.companionDeviceId] {
                if hasIPv4 && !previous.hasIPv4Literal {
                    byDeviceID[candidate.companionDeviceId] = (candidate, true)
                }
            } else {
                byDeviceID[candidate.companionDeviceId] = (candidate, hasIPv4)
            }
        }

        let sortedDevices = byDeviceID.values
            .map(\.companion)
            .sorted { lhs, rhs in
                let nameOrder = lhs.name.localizedStandardCompare(rhs.name)
                if nameOrder != .orderedSame { return nameOrder == .orderedAscending }
                if lhs.host != rhs.host { return lhs.host < rhs.host }
                return lhs.companionDeviceId < rhs.companionDeviceId
            }

        if !sortedDevices.isEmpty && isLocalNetworkBlocked {
            isLocalNetworkBlocked = false
            errorCode = nil
        }

        onSnapshot(BonjourDiscoverySnapshot(
            devices: sortedDevices,
            isScanning: isScanning,
            isLocalNetworkBlocked: isLocalNetworkBlocked,
            errorCode: errorCode
        ))
    }

    private static func isLocalNetworkPolicyError(_ error: NWError) -> Bool {
        switch error {
        case .dns(let code):
            return code == -65570 // kDNSServiceErr_PolicyDenied
        case .posix(let code):
            return code == .EPERM || code == .EACCES || code == .ECANCELED
        default:
            return false
        }
    }
}

/// Resolves one Bonjour service instance (`SRV` + `TXT` -> `A` IPv4 literal) strictly on `queue`.
private nonisolated final class ServiceResolutionEntry {
    private let key: BonjourServiceKey
    private let queue: DispatchQueue
    private let onUpdated: () -> Void

    private var latestTXT: [String: String]
    private var resolvedHostTarget: String?
    private var resolvedPort: UInt16?
    private var activeAddrHostname: String?
    private var ipv4Addresses = Set<String>()

    private var resolveRef: DNSServiceRef?
    private var resolveRetainedContext: UnsafeMutableRawPointer?
    private var addrInfoRef: DNSServiceRef?
    private var addrInfoRetainedContext: UnsafeMutableRawPointer?
    private var cancelled = false

    init(key: BonjourServiceKey,
         initialTXT: [String: String],
         queue: DispatchQueue,
         onUpdated: @escaping () -> Void) {
        self.key = key
        self.latestTXT = initialTXT
        self.queue = queue
        self.onUpdated = onUpdated
    }

    func updateBrowseTXTOnQueue(_ txt: [String: String]) {
        guard !cancelled, !txt.isEmpty else { return }
        latestTXT = txt
    }

    func startResolveOnQueue() {
        guard !cancelled, resolveRef == nil else { return }

        let contextPtr = Unmanaged.passRetained(self).toOpaque()
        var ref: DNSServiceRef?
        let err = DNSServiceResolve(
            &ref,
            DNSServiceFlags(0),
            UInt32(0),
            key.name,
            key.type,
            key.domain,
            { _, _, interfaceIndex, errorCode, _, hosttarget, port, txtLen, txtRecord, context in
                guard errorCode == DNSServiceErrorType(kDNSServiceErr_NoError),
                      let context else {
                    return
                }
                let entry = Unmanaged<ServiceResolutionEntry>.fromOpaque(context).takeUnretainedValue()
                guard !entry.cancelled else { return }

                let hostString = hosttarget.map { String(cString: $0) }
                let hostOrderPort = UInt16(bigEndian: port)
                var parsedTXT: [String: String] = [:]
                if let txtRecord, txtLen > 0 {
                    let raw = Data(bytes: txtRecord, count: Int(txtLen))
                    parsedTXT = DirectDiscoveryWire.parseTXTRecordBytes(raw)
                }
                entry.handleResolvedServiceOnQueue(
                    interfaceIndex: interfaceIndex,
                    hostTarget: hostString,
                    srvPort: hostOrderPort,
                    txtFromResolve: parsedTXT
                )
            },
            contextPtr
        )

        guard err == DNSServiceErrorType(kDNSServiceErr_NoError), let validRef = ref else {
            Unmanaged<ServiceResolutionEntry>.fromOpaque(contextPtr).release()
            return
        }

        let dispatchErr = DNSServiceSetDispatchQueue(validRef, queue)
        guard dispatchErr == DNSServiceErrorType(kDNSServiceErr_NoError) else {
            DNSServiceRefDeallocate(validRef)
            Unmanaged<ServiceResolutionEntry>.fromOpaque(contextPtr).release()
            return
        }

        resolveRef = validRef
        resolveRetainedContext = contextPtr
    }

    private func handleResolvedServiceOnQueue(interfaceIndex: UInt32,
                                              hostTarget: String?,
                                              srvPort: UInt16,
                                              txtFromResolve: [String: String]) {
        guard !cancelled else { return }
        if !txtFromResolve.isEmpty {
            latestTXT = txtFromResolve
        }
        if srvPort > 0 {
            resolvedPort = srvPort
        }
        if let hostTarget, !hostTarget.isEmpty {
            resolvedHostTarget = hostTarget
            startAddrInfoLookupIfNeededOnQueue(hostTarget: hostTarget, interfaceIndex: interfaceIndex)
        }
        onUpdated()
    }

    private func startAddrInfoLookupIfNeededOnQueue(hostTarget: String, interfaceIndex: UInt32) {
        guard !cancelled else { return }
        if activeAddrHostname == hostTarget, addrInfoRef != nil {
            return
        }
        stopAddrInfoLookupOnQueue()
        ipv4Addresses.removeAll()
        activeAddrHostname = hostTarget

        let contextPtr = Unmanaged.passRetained(self).toOpaque()
        var ref: DNSServiceRef?
        let err = DNSServiceGetAddrInfo(
            &ref,
            DNSServiceFlags(0),
            interfaceIndex,
            DNSServiceProtocol(kDNSServiceProtocol_IPv4),
            hostTarget,
            { _, flags, _, errorCode, _, address, _, context in
                guard errorCode == DNSServiceErrorType(kDNSServiceErr_NoError),
                      let context else {
                    return
                }
                let entry = Unmanaged<ServiceResolutionEntry>.fromOpaque(context).takeUnretainedValue()
                guard !entry.cancelled,
                      let address,
                      Int32(address.pointee.sa_family) == AF_INET else {
                    return
                }
                let sinAddr = address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
                    $0.pointee.sin_addr
                }
                let octets = withUnsafeBytes(of: sinAddr) { Array($0) }
                guard octets.count == 4 else { return }
                let ipString = "\(octets[0]).\(octets[1]).\(octets[2]).\(octets[3])"
                let isAdded = (flags & DNSServiceFlags(kDNSServiceFlagsAdd)) != 0
                entry.handleResolvedIPv4OnQueue(ipString, isAdded: isAdded)
            },
            contextPtr
        )

        guard err == DNSServiceErrorType(kDNSServiceErr_NoError), let validRef = ref else {
            activeAddrHostname = nil
            Unmanaged<ServiceResolutionEntry>.fromOpaque(contextPtr).release()
            return
        }

        let dispatchErr = DNSServiceSetDispatchQueue(validRef, queue)
        guard dispatchErr == DNSServiceErrorType(kDNSServiceErr_NoError) else {
            activeAddrHostname = nil
            DNSServiceRefDeallocate(validRef)
            Unmanaged<ServiceResolutionEntry>.fromOpaque(contextPtr).release()
            return
        }

        addrInfoRef = validRef
        addrInfoRetainedContext = contextPtr
    }

    private func handleResolvedIPv4OnQueue(_ ipString: String, isAdded: Bool) {
        guard !cancelled else { return }
        let changed: Bool
        if isAdded {
            changed = ipv4Addresses.insert(ipString).inserted
        } else {
            changed = ipv4Addresses.remove(ipString) != nil
        }
        if changed {
            onUpdated()
        }
    }

    func buildCandidateOnQueue(excludingDeviceID: String?) -> DiscoveredWindowsCompanion? {
        guard !cancelled, !latestTXT.isEmpty else { return nil }
        return try? DirectDiscoveryWire.buildDiscoveredCompanion(
            txt: latestTXT,
            ipv4Candidates: Array(ipv4Addresses).sorted(),
            hostnameFallback: resolvedHostTarget,
            srvPort: resolvedPort,
            excludingDeviceID: excludingDeviceID
        )
    }

    func cancelOnQueue() {
        guard !cancelled else { return }
        cancelled = true
        stopAddrInfoLookupOnQueue()
        if let ref = resolveRef {
            resolveRef = nil
            DNSServiceRefDeallocate(ref)
        }
        if let ctx = resolveRetainedContext {
            resolveRetainedContext = nil
            Unmanaged<ServiceResolutionEntry>.fromOpaque(ctx).release()
        }
    }

    private func stopAddrInfoLookupOnQueue() {
        activeAddrHostname = nil
        if let ref = addrInfoRef {
            addrInfoRef = nil
            DNSServiceRefDeallocate(ref)
        }
        if let ctx = addrInfoRetainedContext {
            addrInfoRetainedContext = nil
            Unmanaged<ServiceResolutionEntry>.fromOpaque(ctx).release()
        }
    }
}
#endif
