import Foundation

#if canImport(Network)
@preconcurrency import Network
import PocketProtocol

public struct DatalinkSequenceSeed: Sendable, Equatable {
    public let telemetryCursor: UInt16
    public let firstClientSequence: UInt16

    public init(telemetryCursor: UInt16, firstClientSequence: UInt16) {
        self.telemetryCursor = telemetryCursor
        self.firstClientSequence = firstClientSequence
    }
}

/// A single Pocket-family LAN session: TCP 7001 pairing poke plus UDP 9004
/// datalink on one connected 5-tuple. This type transports verified DUML frames
/// but does not select commands or interpret video.
public actor DUMLDatalinkSession {
    private let host: String
    private var tcpConnection: NWConnection?
    private var udpConnection: NWConnection?
    private var sessionID: UInt16 = 0
    private var nextSequence: UInt16 = 0
    private var commandCounter: UInt8 = 0
    private var clientSequenceSeeded = false
    private var isOpen = false

    public init(host: String) {
        self.host = host
    }

    /// The first client datalink sequence follows the cursor advertised in the
    /// initial telemetry window. UInt16 addition intentionally wraps.
    public nonisolated static func firstClientSequence(afterTelemetryCursor cursor: UInt16) -> UInt16 {
        cursor &+ 8
    }

    /// Sends the verified app-level pairing frame over the documented TCP
    /// poke socket, leaves that socket open, waits 400 ms, then opens UDP 9004
    /// and sends a fresh datalink handshake.
    public func open(tcpPairingPoke: Data, baseSequence: UInt16) async throws {
        guard !isOpen else {
            throw PocketTransportError.invalidState(reason: "The DUML datalink session is already open.")
        }
        guard baseSequence & 0x0007 == 0 else {
            throw PocketTransportError.invalidConfiguration(reason: "Datalink base sequence must be eight-aligned.")
        }
        guard let tcpPort = NWEndpoint.Port(rawValue: 7001),
              let udpPort = NWEndpoint.Port(rawValue: 9004) else {
            throw PocketTransportError.invalidConfiguration(reason: "Pocket datalink ports are invalid.")
        }

        let tcp = NWConnection(host: NWEndpoint.Host(host), port: tcpPort, using: .tcp)
        tcpConnection = tcp
        try await startAndWaitUntilReady(tcp)
        try await send(tcpPairingPoke, over: tcp)

        try await Task.sleep(for: .milliseconds(400))

        let udp = NWConnection(host: NWEndpoint.Host(host), port: udpPort, using: .udp)
        udpConnection = udp
        try await startAndWaitUntilReady(udp)

        sessionID = UInt16.random(in: .min ... .max)
        nextSequence = baseSequence
        clientSequenceSeeded = false
        commandCounter = 0
        let handshake = try DUMLDatalinkCodec.handshakeDatagram(
            sessionID: sessionID,
            sequence: nextSequence,
            baseSequence: baseSequence
        )
        try await send(handshake, over: udp)
        nextSequence &+= 8
        isOpen = true
    }

    public func receiveDatagram() async throws -> Data {
        guard isOpen, let udpConnection else { throw PocketTransportError.disconnected }
        return try await withCheckedThrowingContinuation { continuation in
            let gate = DatalinkContinuationGate<Data>()
            gate.install(continuation)
            udpConnection.receiveMessage { data, _, _, error in
                if let error {
                    gate.finish(.failure(PocketTransportError.receiveFailed(reason: error.localizedDescription)))
                } else if let data {
                    gate.finish(.success(data))
                } else {
                    gate.finish(.failure(PocketTransportError.receiveFailed(reason: "UDP message had no payload.")))
                }
            }
        }
    }

    /// Seeds the pktType-0x05 command sequence from the initial telemetry
    /// cursor. pktType-0x04 window ACKs use their own fixed header sequence.
    public func seedClientSequence(fromTelemetryDatagram datagram: Data) throws -> DatalinkSequenceSeed {
        guard isOpen else { throw PocketTransportError.disconnected }
        let header = try DUMLDatalinkCodec.decodeHeader(from: datagram)
        guard header.packetType == DUMLDatalinkCodec.PacketType.telemetry.rawValue,
              datagram.count >= 34 else {
            throw PocketTransportError.invalidConfiguration(
                reason: "Client sequence requires a valid 34-byte initial telemetry window."
            )
        }
        let firstClientSequence = Self.firstClientSequence(afterTelemetryCursor: header.sequence)
        nextSequence = firstClientSequence
        clientSequenceSeeded = true
        return DatalinkSequenceSeed(
            telemetryCursor: header.sequence,
            firstClientSequence: firstClientSequence
        )
    }

    public func sendCommand(dumlFrame: Data) async throws -> UInt16 {
        guard isOpen, let udpConnection else { throw PocketTransportError.disconnected }
        guard clientSequenceSeeded else {
            throw PocketTransportError.invalidState(
                reason: "Cannot send datalink commands before the initial telemetry window seeds client sequence."
            )
        }
        let sentSequence = nextSequence
        let datagram = try DUMLDatalinkCodec.commandDatagram(
            dumlFrame: dumlFrame,
            sessionID: sessionID,
            sequence: sentSequence,
            commandCounter: commandCounter
        )
        nextSequence &+= 8
        commandCounter &+= 1
        try await send(datagram, over: udpConnection)
        return sentSequence
    }

    public func sendWindowAck(
        videoSequence: UInt16,
        ackedDataSequence: UInt16,
        extraSequence: UInt16
    ) async throws {
        guard isOpen, let udpConnection else { throw PocketTransportError.disconnected }
        // pktType 0x04 has a fixed zero header sequence and independent cursor
        // fields; do not advance the pktType 0x05 command sequence lane here.
        let datagram = try DUMLDatalinkCodec.windowAckDatagram(
            sessionID: sessionID,
            videoSequence: videoSequence,
            ackedDataSequence: ackedDataSequence,
            extraSequence: extraSequence
        )
        try await send(datagram, over: udpConnection)
    }

    public func close() {
        isOpen = false
        tcpConnection?.cancel()
        udpConnection?.cancel()
        tcpConnection = nil
        udpConnection = nil
    }

    private func startAndWaitUntilReady(_ connection: NWConnection) async throws {
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask {
                try await withCheckedThrowingContinuation { continuation in
                    let gate = DatalinkContinuationGate<Void>()
                    gate.install(continuation)
                    connection.stateUpdateHandler = { state in
                        switch state {
                        case .ready:
                            gate.finish(.success(()))
                        case let .failed(error):
                            gate.finish(.failure(PocketTransportError.connectionFailed(reason: error.localizedDescription)))
                        case .cancelled:
                            gate.finish(.failure(PocketTransportError.disconnected))
                        case .setup, .waiting, .preparing:
                            break
                        @unknown default:
                            gate.finish(.failure(PocketTransportError.connectionFailed(reason: "Unknown Network.framework state.")))
                        }
                    }
                    connection.start(queue: DispatchQueue(label: "PocketBridge.DUMLDatalink"))
                }
            }
            group.addTask {
                try await Task.sleep(for: .seconds(8))
                throw PocketTransportError.connectionFailed(reason: "Timed out opening Pocket datalink socket.")
            }
            _ = try await group.next()
            group.cancelAll()
        }
    }

    private func send(_ data: Data, over connection: NWConnection) async throws {
        try await withCheckedThrowingContinuation { continuation in
            let gate = DatalinkContinuationGate<Void>()
            gate.install(continuation)
            connection.send(content: data, completion: .contentProcessed { error in
                if let error {
                    gate.finish(.failure(PocketTransportError.sendFailed(reason: error.localizedDescription)))
                } else {
                    gate.finish(.success(()))
                }
            })
        }
    }
}

private final class DatalinkContinuationGate<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Value, Error>?
    private var pendingResult: Result<Value, Error>?

    func install(_ continuation: CheckedContinuation<Value, Error>) {
        lock.lock()
        let result = pendingResult
        if result == nil { self.continuation = continuation }
        lock.unlock()
        if let result { continuation.resume(with: result) }
    }

    func finish(_ result: sending Result<Value, Error>) {
        lock.lock()
        guard pendingResult == nil else {
            lock.unlock()
            return
        }
        pendingResult = result
        let continuation = self.continuation
        self.continuation = nil
        lock.unlock()
        continuation?.resume(with: result)
    }
}
#endif
