import Foundation

#if canImport(Network)
@preconcurrency import Network

public struct LANTransportConfiguration: Sendable, Equatable {
    public let host: String
    public let port: UInt16

    /// The endpoint and port are caller supplied. No device-specific endpoint
    /// or application protocol is assumed here.
    public init(host: String, port: UInt16) {
        self.host = host
        self.port = port
    }
}

public actor LANTransport: PocketTransport {
    private let configuration: LANTransportConfiguration
    private var state: TransportConnectionState = .idle
    private var connection: NWConnection?
    private var connectContinuation: CheckedContinuation<Void, Error>?

    public init(configuration: LANTransportConfiguration) {
        self.configuration = configuration
    }

    public var connectionState: TransportConnectionState {
        state
    }

    public func connect() async throws {
        guard connection == nil else {
            throw PocketTransportError.invalidState(
                reason: "A LAN connection is already configured."
            )
        }
        guard let port = NWEndpoint.Port(rawValue: configuration.port) else {
            throw PocketTransportError.invalidConfiguration(
                reason: "The caller supplied an invalid UDP port."
            )
        }

        let connection = NWConnection(
            host: NWEndpoint.Host(configuration.host),
            port: port,
            using: .udp
        )
        self.connection = connection
        state = .connecting

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connectContinuation = continuation
            connection.stateUpdateHandler = { [weak self] newState in
                Task { await self?.handleConnectionState(newState) }
            }
            connection.start(queue: DispatchQueue(label: "PocketBridge.LANTransport"))
        }
    }

    public func disconnect() async {
        state = .disconnecting
        if let continuation = connectContinuation {
            connectContinuation = nil
            continuation.resume(throwing: PocketTransportError.disconnected)
        }
        connection?.cancel()
        connection = nil
        state = .disconnected
    }

    public func send(_ data: Data) async throws {
        guard state == .connected, let connection else {
            throw PocketTransportError.disconnected
        }

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.send(content: data, completion: .contentProcessed { error in
                if let error {
                    continuation.resume(throwing: PocketTransportError.sendFailed(
                        reason: error.localizedDescription
                    ))
                } else {
                    continuation.resume()
                }
            })
        }
    }

    public func receive() async throws -> Data {
        guard state == .connected, let connection else {
            throw PocketTransportError.disconnected
        }

        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data, Error>) in
            connection.receiveMessage { data, _, _, error in
                if let error {
                    continuation.resume(throwing: PocketTransportError.receiveFailed(
                        reason: error.localizedDescription
                    ))
                } else if let data {
                    continuation.resume(returning: data)
                } else {
                    continuation.resume(throwing: PocketTransportError.receiveFailed(
                        reason: "The UDP message contained no data."
                    ))
                }
            }
        }
    }

    private func handleConnectionState(_ newState: NWConnection.State) {
        switch newState {
        case .ready:
            state = .connected
            if let continuation = connectContinuation {
                connectContinuation = nil
                continuation.resume()
            }
        case let .failed(error):
            state = .failed(reason: error.localizedDescription)
            if let continuation = connectContinuation {
                connectContinuation = nil
                continuation.resume(throwing: PocketTransportError.connectionFailed(
                    reason: error.localizedDescription
                ))
            }
            connection = nil
        case .cancelled:
            state = .disconnected
            if let continuation = connectContinuation {
                connectContinuation = nil
                continuation.resume(throwing: PocketTransportError.disconnected)
            }
            connection = nil
        case .setup, .waiting, .preparing:
            break
        @unknown default:
            state = .failed(reason: "Network framework reported an unknown connection state.")
        }
    }
}

/// Finds hosts accepting a TCP connection on a caller-selected LAN port.
/// This is only a read-only reachability hint, not camera identification; the
/// UI must require the operator to select a candidate before sending DUML.
public enum LANHostScanner {
    public static func scanTCPPort(
        hosts: [String],
        port rawPort: UInt16 = 7001,
        maximumConcurrent: Int = 24,
        timeout: Duration = .milliseconds(500)
    ) async -> [String] {
        guard let port = NWEndpoint.Port(rawValue: rawPort), maximumConcurrent > 0 else {
            return []
        }
        var matches: [String] = []
        var index = 0
        while index < hosts.count {
            let end = min(index + maximumConcurrent, hosts.count)
            let batch = Array(hosts[index..<end])
            let results = await withTaskGroup(of: String?.self, returning: [String].self) { group in
                for host in batch {
                    group.addTask {
                        await Self.probe(host: host, port: port, timeout: timeout) ? host : nil
                    }
                }
                var found: [String] = []
                for await result in group {
                    if let result { found.append(result) }
                }
                return found
            }
            matches.append(contentsOf: results)
            index = end
        }
        return matches.sorted()
    }

    private static func probe(
        host: String,
        port: NWEndpoint.Port,
        timeout: Duration
    ) async -> Bool {
        let connection = NWConnection(host: NWEndpoint.Host(host), port: port, using: .tcp)
        return await withCheckedContinuation { continuation in
            let completion = LANProbeCompletion(continuation)
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    completion.resolve(true)
                    connection.cancel()
                case .failed, .cancelled:
                    completion.resolve(false)
                case .setup, .waiting, .preparing:
                    break
                @unknown default:
                    completion.resolve(false)
                    connection.cancel()
                }
            }
            connection.start(queue: DispatchQueue.global(qos: .utility))
            Task {
                try? await Task.sleep(for: timeout)
                completion.resolve(false)
                connection.cancel()
            }
        }
    }
}

private final class LANProbeCompletion: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Bool, Never>?

    init(_ continuation: CheckedContinuation<Bool, Never>) {
        self.continuation = continuation
    }

    func resolve(_ result: Bool) {
        lock.lock()
        let continuation = self.continuation
        self.continuation = nil
        lock.unlock()
        continuation?.resume(returning: result)
    }
}
#else
public struct LANTransportConfiguration: Sendable, Equatable {
    public let host: String
    public let port: UInt16

    public init(host: String, port: UInt16) {
        self.host = host
        self.port = port
    }
}

public actor LANTransport: PocketTransport {
    public init(configuration: LANTransportConfiguration) {}
    public var connectionState: TransportConnectionState { .failed(reason: "Network.framework is unavailable on this platform.") }
    public func connect() async throws { throw PocketTransportError.unavailable(reason: "Network.framework is unavailable on this platform.") }
    public func disconnect() async {}
    public func send(_ data: Data) async throws { throw PocketTransportError.unavailable(reason: "Network.framework is unavailable on this platform.") }
    public func receive() async throws -> Data { throw PocketTransportError.unavailable(reason: "Network.framework is unavailable on this platform.") }
}

public enum LANHostScanner {
    public static func scanTCPPort(
        hosts: [String],
        port: UInt16 = 7001,
        maximumConcurrent: Int = 24,
        timeout: Duration = .milliseconds(500)
    ) async -> [String] { [] }
}
#endif
