import Foundation
import Network

/// Unauthenticated TCP byte stream carrier over Network.framework for inner pinned TLS.
/// Safe inside macOS App Sandbox (`com.apple.security.network.client`).
public actor DirectTCPByteCarrier: RelayByteCarrier {
    private let connection: NWConnection
    private let queue: DispatchQueue
    private var closed = false
    private var reading = false
    private var writing = false

    public init(acceptedConnection: NWConnection, queue: DispatchQueue = DispatchQueue(label: "JTS.DirectTCP.Carrier")) {
        self.connection = acceptedConnection
        self.queue = queue
    }

    public static func connect(endpoint: DirectEndpoint,
                               timeoutNanoseconds: UInt64 = DirectCompanionLimits.connectTimeoutNanoseconds) async throws -> DirectTCPByteCarrier {
        try Task.checkCancellation()
        guard let port = NWEndpoint.Port(rawValue: endpoint.port) else {
            throw CompanionTransportError.invalidEndpoint
        }
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 20
        tcp.keepaliveInterval = 10
        tcp.keepaliveCount = 3
        tcp.connectionTimeout = max(1, Int(timeoutNanoseconds / 1_000_000_000))
        let parameters = NWParameters(tls: nil, tcp: tcp)
        parameters.includePeerToPeer = false
        let queue = DispatchQueue(label: "JTS.DirectTCP.Client.\(UUID().uuidString.prefix(8))")
        let connection = NWConnection(host: NWEndpoint.Host(endpoint.host), port: port, using: parameters)
        try await startAndWaitReady(connection: connection, queue: queue, timeoutNanoseconds: timeoutNanoseconds)
        return DirectTCPByteCarrier(acceptedConnection: connection, queue: queue)
    }

    public func startAccepted(timeoutNanoseconds: UInt64 = DirectCompanionLimits.connectTimeoutNanoseconds) async throws {
        try await Self.startAndWaitReady(connection: connection, queue: queue, timeoutNanoseconds: timeoutNanoseconds)
    }

    private static func startAndWaitReady(connection: NWConnection, queue: DispatchQueue,
                                          timeoutNanoseconds: UInt64) async throws {
        try await withTaskCancellationHandler {
            try await withThrowingTaskGroup(of: Void.self) { group in
                group.addTask {
                    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                        let gate = OnceGate()
                        connection.stateUpdateHandler = { state in
                            switch state {
                            case .ready:
                                if gate.finish() {
                                    connection.stateUpdateHandler = nil
                                    continuation.resume()
                                }
                            case .failed:
                                if gate.finish() {
                                    connection.stateUpdateHandler = nil
                                    continuation.resume(throwing: CompanionTransportError.connectionClosed)
                                }
                            case .cancelled:
                                if gate.finish() {
                                    connection.stateUpdateHandler = nil
                                    continuation.resume(throwing: CompanionTransportError.connectionClosed)
                                }
                            case .waiting(let error):
                                if Self.isTerminalWaitingError(error), gate.finish() {
                                    connection.stateUpdateHandler = nil
                                    connection.cancel()
                                    continuation.resume(throwing: CompanionTransportError.connectionClosed)
                                }
                            default:
                                break
                            }
                        }
                        connection.start(queue: queue)
                    }
                }
                group.addTask {
                    try await Task.sleep(nanoseconds: timeoutNanoseconds)
                    connection.cancel()
                    throw CompanionTransportError.connectionClosed
                }
                defer { group.cancelAll() }
                _ = try await group.next()
            }
        } onCancel: {
            connection.cancel()
        }
    }

    private static func isTerminalWaitingError(_ error: NWError) -> Bool {
        if case .posix(let code) = error {
            return code == .ECONNREFUSED || code == .EHOSTUNREACH || code == .ENETUNREACH || code == .EPERM || code == .EACCES
        }
        return false
    }

    public func read(maximumBytes: Int) async throws -> Data {
        guard !closed else { throw CompanionTransportError.connectionClosed }
        guard maximumBytes > 0, maximumBytes <= RelayLimits.webSocketMessageBytes else {
            throw CompanionTransportError.frameTooLarge
        }
        guard !reading else { throw CompanionTransportError.operationInProgress }
        reading = true
        defer { reading = false }
        return try await withTaskCancellationHandler {
            do {
                return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data, Error>) in
                    let gate = OnceGate()
                    connection.receive(minimumIncompleteLength: 1, maximumLength: maximumBytes) { data, _, isComplete, error in
                        guard gate.finish() else { return }
                        if error != nil {
                            continuation.resume(throwing: CompanionTransportError.connectionClosed)
                        } else if let data, !data.isEmpty {
                            continuation.resume(returning: data)
                        } else if isComplete {
                            continuation.resume(throwing: CompanionTransportError.connectionClosed)
                        } else {
                            continuation.resume(throwing: CompanionTransportError.connectionClosed)
                        }
                    }
                }
            } catch {
                await close()
                throw error
            }
        } onCancel: {
            Task { await self.close() }
        }
    }

    public func write(_ bytes: Data) async throws {
        guard !closed else { throw CompanionTransportError.connectionClosed }
        guard !bytes.isEmpty, bytes.count <= RelayLimits.webSocketMessageBytes else {
            throw CompanionTransportError.frameTooLarge
        }
        guard !writing else { throw CompanionTransportError.operationInProgress }
        writing = true
        defer { writing = false }
        try await withTaskCancellationHandler {
            do {
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                    let gate = OnceGate()
                    connection.send(content: bytes, completion: .contentProcessed { error in
                        guard gate.finish() else { return }
                        if error != nil {
                            continuation.resume(throwing: CompanionTransportError.connectionClosed)
                        } else {
                            continuation.resume()
                        }
                    })
                }
            } catch {
                await close()
                throw error
            }
        } onCancel: {
            Task { await self.close() }
        }
    }

    public func close() async {
        guard !closed else { return }
        closed = true
        connection.stateUpdateHandler = nil
        connection.cancel()
    }
}

/// Loopback / local TCP listener used for in-process verification of DirectTCPByteCarrier and direct protocols.
public final class DirectTCPListener: @unchecked Sendable {
    private let listener: NWListener
    private let queue: DispatchQueue
    private let lock = NSLock()
    private var portValue: UInt16 = 0

    public var port: UInt16 {
        lock.lock(); defer { lock.unlock() }
        return portValue
    }

    public init(port: UInt16 = 0, onConnection: @escaping @Sendable (DirectTCPByteCarrier) -> Void) throws {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        let parameters = NWParameters(tls: nil, tcp: tcp)
        parameters.allowLocalEndpointReuse = true
        parameters.includePeerToPeer = false
        let nwPort: NWEndpoint.Port = port == 0 ? .any : (NWEndpoint.Port(rawValue: port) ?? .any)
        listener = try NWListener(using: parameters, on: nwPort)
        queue = DispatchQueue(label: "JTS.DirectTCP.Listener.\(UUID().uuidString.prefix(8))")
        listener.newConnectionHandler = { connection in
            let carrier = DirectTCPByteCarrier(acceptedConnection: connection)
            onConnection(carrier)
        }
    }

    public func start() async throws -> UInt16 {
        try await withCheckedThrowingContinuation { continuation in
            let gate = OnceGate()
            listener.stateUpdateHandler = { [weak self] state in
                guard let self else { return }
                switch state {
                case .ready:
                    if let assigned = self.listener.port?.rawValue, assigned > 0, gate.finish() {
                        self.lock.lock(); self.portValue = assigned; self.lock.unlock()
                        continuation.resume(returning: assigned)
                    }
                case .failed, .cancelled:
                    if gate.finish() {
                        continuation.resume(throwing: CompanionTransportError.connectionClosed)
                    }
                default:
                    break
                }
            }
            listener.start(queue: queue)
        }
    }

    public func stop() {
        listener.stateUpdateHandler = nil
        listener.newConnectionHandler = nil
        listener.cancel()
    }
}

private final class OnceGate: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    func finish() -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard !done else { return false }
        done = true
        return true
    }
}
