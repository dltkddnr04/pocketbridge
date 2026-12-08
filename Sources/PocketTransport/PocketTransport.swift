import Foundation

public enum TransportConnectionState: Sendable, Equatable {
    case idle
    case connecting
    case connected
    case disconnecting
    case disconnected
    case failed(reason: String)
}

public enum PocketTransportError: Error, Sendable, Equatable {
    case invalidConfiguration(reason: String)
    case invalidState(reason: String)
    case unavailable(reason: String)
    case unsupported(reason: String)
    case connectionFailed(reason: String)
    case timedOut(stage: String)
    case gattSetupFailed(reason: String)
    case sendFailed(reason: String)
    case receiveFailed(reason: String)
    case disconnected
}

extension PocketTransportError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case let .invalidConfiguration(reason):
            return "Invalid transport configuration: \(reason)"
        case let .invalidState(reason):
            return "Invalid transport state: \(reason)"
        case let .unavailable(reason):
            return "Transport unavailable: \(reason)"
        case let .unsupported(reason):
            return "Transport unsupported: \(reason)"
        case let .connectionFailed(reason):
            return "Transport connection failed: \(reason)"
        case let .timedOut(stage):
            return "Transport timed out during \(stage)."
        case let .gattSetupFailed(reason):
            return "Bluetooth GATT setup failed: \(reason)"
        case let .sendFailed(reason):
            return "Transport send failed: \(reason)"
        case let .receiveFailed(reason):
            return "Transport receive failed: \(reason)"
        case .disconnected:
            return "Transport is disconnected."
        }
    }
}

public enum BLEDiagnosticDirection: String, Sendable, Equatable {
    case peripheral
    case advertisement
    case services
    case characteristics
    case connection
    case tx
    case rx
}

public struct BLEMessageMetadata: Sendable, Equatable {
    public let target: UInt16?
    public let messageID: UInt16?
    public let flags: UInt8?
    public let cmdSet: UInt8?
    public let cmdID: UInt8?

    public init(
        target: UInt16? = nil,
        messageID: UInt16? = nil,
        flags: UInt8? = nil,
        cmdSet: UInt8? = nil,
        cmdID: UInt8? = nil
    ) {
        self.target = target
        self.messageID = messageID
        self.flags = flags
        self.cmdSet = cmdSet
        self.cmdID = cmdID
    }
}

public struct BLEDiagnosticEvent: Sendable, Equatable {
    public let timestamp: Date
    public let deviceIdentifier: UUID?
    public let direction: BLEDiagnosticDirection
    public let length: Int
    public let messageMetadata: BLEMessageMetadata?
    public let detail: String?
    public let rawBytes: Data?

    public init(
        timestamp: Date = .now,
        deviceIdentifier: UUID? = nil,
        direction: BLEDiagnosticDirection,
        length: Int,
        messageMetadata: BLEMessageMetadata? = nil,
        detail: String? = nil,
        rawBytes: Data? = nil
    ) {
        self.timestamp = timestamp
        self.deviceIdentifier = deviceIdentifier
        self.direction = direction
        self.length = length
        self.messageMetadata = messageMetadata
        self.detail = detail
        self.rawBytes = rawBytes
    }

    public var metadata: BLEMessageMetadata? { messageMetadata }
}

/// Sinks are deliberately synchronous: BLE callbacks arrive on the transport
/// executor and a host can forward events to its own logger or queue.
public protocol BLEDiagnosticSink: Sendable {
    func record(_ event: BLEDiagnosticEvent)
}

public struct ClosureBLEDiagnosticSink: BLEDiagnosticSink, Sendable {
    private let handler: @Sendable (BLEDiagnosticEvent) -> Void

    public init(handler: @escaping @Sendable (BLEDiagnosticEvent) -> Void) {
        self.handler = handler
    }

    public func record(_ event: BLEDiagnosticEvent) {
        handler(event)
    }
}

/// Thread-safe in-memory sink useful for diagnostics and hardware-independent
/// integration tests. It stores only events explicitly sent by a host.
public final class BLEDiagnosticEventStore: @unchecked Sendable, BLEDiagnosticSink {
    private let lock = NSLock()
    private var storage: [BLEDiagnosticEvent] = []

    public init() {}

    public func record(_ event: BLEDiagnosticEvent) {
        lock.lock()
        storage.append(event)
        lock.unlock()
    }

    public var events: [BLEDiagnosticEvent] {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }
}

public struct BLEDiagnosticOptions: Sendable, Equatable {
    /// Raw bytes are disabled by default so pairingToken and any future
    /// credential-bearing payload do not appear in production diagnostics.
    public let includeRawBytes: Bool

    public init(includeRawBytes: Bool = false) {
        self.includeRawBytes = includeRawBytes
    }
}

/// A finite retry policy description. It does not perform automatic retries.
public struct ReconnectPolicy: Sendable, Equatable {
    public let maximumAttempts: Int
    public let initialDelay: Duration
    public let maximumDelay: Duration

    public init(
        maximumAttempts: Int = 0,
        initialDelay: Duration = .zero,
        maximumDelay: Duration = .zero
    ) {
        self.maximumAttempts = max(0, maximumAttempts)
        self.initialDelay = initialDelay
        self.maximumDelay = maximumDelay
    }

    public func decision(afterFailureCount failureCount: Int) -> ReconnectDecision {
        guard maximumAttempts > 0, failureCount >= 0, failureCount < maximumAttempts else {
            return .doNotRetry
        }

        let exponent = min(failureCount, 30)
        let multiplier = Int64(1) << Int64(exponent)
        let proposed = initialDelay * multiplier
        return .retry(after: min(proposed, maximumDelay))
    }
}

public enum ReconnectDecision: Sendable, Equatable {
    case doNotRetry
    case retry(after: Duration)
}

/// The transport boundary is intentionally byte-oriented. Protocol framing
/// and command encoding belong to PocketProtocol, not to this layer.
public protocol PocketTransport: AnyObject, Sendable {
    var connectionState: TransportConnectionState { get async }

    func connect() async throws
    func disconnect() async
    func send(_ data: Data) async throws
    func receive() async throws -> Data
}

/// Optional transport capability. PocketDevice depends on this protocol
/// rather than importing CoreBluetooth or assuming that every transport is
/// BLE-backed.
public protocol PocketPairingTransport: PocketTransport {
    func armPairing() async throws
}

/// Explicit placeholder transport for hosts that have no configured transport.
public actor UnconfiguredTransport: PocketTransport {
    private var state: TransportConnectionState = .idle

    public init() {}

    public var connectionState: TransportConnectionState {
        state
    }

    public func connect() async throws {
        state = .failed(reason: "No transport endpoint has been configured.")
        throw PocketTransportError.unavailable(
            reason: "No transport endpoint has been configured."
        )
    }

    public func disconnect() async {
        state = .disconnected
    }

    public func send(_ data: Data) async throws {
        throw PocketTransportError.unavailable(
            reason: "No transport endpoint has been configured."
        )
    }

    public func receive() async throws -> Data {
        throw PocketTransportError.unavailable(
            reason: "No transport endpoint has been configured."
        )
    }
}
