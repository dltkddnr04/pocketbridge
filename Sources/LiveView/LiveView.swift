import Foundation

import PocketTransport

public struct EncodedVideoFrame: Sendable, Equatable {
    public let data: Data
    public let presentationTime: Duration?
    public let isKeyFrame: Bool?

    public init(
        data: Data,
        presentationTime: Duration? = nil,
        isKeyFrame: Bool? = nil
    ) {
        self.data = data
        self.presentationTime = presentationTime
        self.isKeyFrame = isKeyFrame
    }
}

public struct LiveViewFragment: Sendable, Equatable {
    public let rawBytes: Data

    public init(rawBytes: Data) {
        self.rawBytes = rawBytes
    }
}

public enum LiveViewAssemblyResult: Sendable, Equatable {
    case needMoreData
    case frame(EncodedVideoFrame)
    case unsupported(reason: String)
}

public enum LiveViewReceiverError: Error, Sendable, Equatable {
    case framingUnavailable(reason: String)
    case receiverUnavailable(reason: String)
}

extension LiveViewReceiverError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case let .framingUnavailable(reason):
            return "Live view framing unavailable: \(reason)"
        case let .receiverUnavailable(reason):
            return "Live view receiver unavailable: \(reason)"
        }
    }
}

/// Reassembly is separate from transport and codec decoding. An implementation
/// must be supplied once verified stream framing is available.
public protocol FragmentReassembler: Sendable {
    mutating func append(_ fragment: LiveViewFragment) throws -> LiveViewAssemblyResult
    mutating func reset()
}

public struct UnconfiguredFragmentReassembler: FragmentReassembler {
    public init() {}

    public mutating func append(_ fragment: LiveViewFragment) throws -> LiveViewAssemblyResult {
        .unsupported(
            reason: "Live view fragment boundaries and access-unit framing are not configured."
        )
    }

    public mutating func reset() {}
}

/// Reassembles Pocket live-view datagrams into Annex-B access units.
///
/// This type handles only the observed pktType-0x02 UDP media framing. It does
/// not parse or validate the surrounding DUML routing header.
public struct PocketLiveViewFragmentReassembler: FragmentReassembler {
    private static let transportHeaderLength = 8
    private static let fragmentHeaderLength = 12
    private static let payloadOffset = transportHeaderLength + fragmentHeaderLength
    private static let packetTypeOffset = 6
    private static let sequenceOffset = 4
    private static let accessUnitHeaderLength = 16
    private static let maximumAccessUnitLength = 16 * 1024 * 1024
    private static let maximumDatagramLength = 65_507

    private var expectedSequence: UInt16?
    private var streamBytes = Data()
    private var declaredAccessUnitLength: Int?
    private var completedFrames: [EncodedVideoFrame] = []
    private var completedFrameBytes = 0

    public init() {}

    public mutating func append(_ fragment: LiveViewFragment) throws -> LiveViewAssemblyResult {
        let datagram = fragment.rawBytes
        guard datagram.count >= Self.payloadOffset + 1 else {
            reset()
            return .unsupported(reason: "Pocket live-view datagram is shorter than its headers and payload.")
        }
        let bytes = [UInt8](datagram)
        guard bytes[Self.packetTypeOffset] == 0x02 else {
            reset()
            return .unsupported(reason: "Expected Pocket live-view datalink packet type 0x02.")
        }

        let sequence = UInt16(bytes[Self.sequenceOffset])
            | (UInt16(bytes[Self.sequenceOffset + 1]) << 8)
        if let expectedSequence, sequence != expectedSequence {
            clearPendingAccessUnit()
            let forwardDistance = sequence &- expectedSequence
            if forwardDistance < 0x8000 {
                self.expectedSequence = sequence &+ 8
            }
            return .needMoreData
        }
        expectedSequence = sequence &+ 8

        let payload = bytes.dropFirst(Self.payloadOffset)
        let maximumBufferedLength = Self.maximumAccessUnitLength
            + Self.accessUnitHeaderLength
            + Self.maximumDatagramLength
        guard streamBytes.count <= maximumBufferedLength - payload.count else {
            clearPendingAccessUnit()
            clearCompletedFrames()
            return .unsupported(reason: "Pocket live-view access unit exceeds the bounded reassembly buffer.")
        }
        streamBytes.append(contentsOf: payload)

        if let framingError = extractCompletedFrames() {
            clearPendingAccessUnit()
            clearCompletedFrames()
            return .unsupported(reason: framingError)
        }

        guard !completedFrames.isEmpty else { return .needMoreData }
        let frame = completedFrames.removeFirst()
        completedFrameBytes -= frame.data.count
        return .frame(frame)
    }

    public mutating func reset() {
        expectedSequence = nil
        clearPendingAccessUnit()
        clearCompletedFrames()
    }

    /// Returns a framing error, if the stream begins a declared AU that cannot
    /// fit in the fixed cap. Incomplete data remains buffered for the next UDP
    /// datagram.
    private mutating func extractCompletedFrames() -> String? {
        let marker: [UInt8] = [0x00, 0x00, 0x01, 0xFF]

        while true {
            if declaredAccessUnitLength == nil {
                guard let markerRange = streamBytes.range(of: Data(marker)) else {
                    // A marker can straddle two UDP datagrams; retain only the
                    // suffix that could still be its prefix.
                    if streamBytes.count > marker.count - 1 {
                        streamBytes = Data(streamBytes.suffix(marker.count - 1))
                    }
                    return nil
                }
                if markerRange.lowerBound > streamBytes.startIndex {
                    streamBytes.removeSubrange(streamBytes.startIndex..<markerRange.lowerBound)
                }
                guard streamBytes.count >= Self.accessUnitHeaderLength else { return nil }

                let lengthStart = streamBytes.startIndex + 4
                let declaredLength = UInt32(streamBytes[lengthStart])
                    | (UInt32(streamBytes[lengthStart + 1]) << 8)
                    | (UInt32(streamBytes[lengthStart + 2]) << 16)
                    | (UInt32(streamBytes[lengthStart + 3]) << 24)
                guard declaredLength > 0,
                      declaredLength <= UInt32(Self.maximumAccessUnitLength) else {
                    return "Pocket live-view AU declares an empty or oversized encoded body."
                }

                streamBytes.removeFirst(Self.accessUnitHeaderLength)
                declaredAccessUnitLength = Int(declaredLength)
            }

            guard let declaredAccessUnitLength else { continue }
            guard streamBytes.count >= declaredAccessUnitLength else { return nil }

            let frameData = Data(streamBytes.prefix(declaredAccessUnitLength))
            streamBytes.removeFirst(declaredAccessUnitLength)
            self.declaredAccessUnitLength = nil

            guard completedFrameBytes <= Self.maximumAccessUnitLength - frameData.count else {
                return "Pocket live-view completed-frame queue exceeds its bounded size."
            }
            completedFrames.append(EncodedVideoFrame(data: frameData))
            completedFrameBytes += frameData.count
        }
    }

    private mutating func clearPendingAccessUnit() {
        streamBytes.removeAll(keepingCapacity: false)
        declaredAccessUnitLength = nil
    }

    private mutating func clearCompletedFrames() {
        completedFrames.removeAll(keepingCapacity: false)
        completedFrameBytes = 0
    }
}

public protocol LiveViewReceiver: Sendable {
    func ingest(_ bytes: Data) async -> LiveViewAssemblyResult
    func receiveNext() async throws -> LiveViewAssemblyResult
}

public actor UnconfiguredLiveViewReceiver: LiveViewReceiver {
    public init() {}

    public func ingest(_ bytes: Data) async -> LiveViewAssemblyResult {
        .unsupported(reason: "Live view transport and stream framing are not configured.")
    }

    public func receiveNext() async throws -> LiveViewAssemblyResult {
        .unsupported(reason: "Live view transport and stream framing are not configured.")
    }
}

/// A receiver that reads raw bytes from a configured transport and delegates
/// all packet/fragment interpretation to a caller-supplied reassembler.
public actor TransportLiveViewReceiver<Reassembler: FragmentReassembler>: LiveViewReceiver {
    private let transport: any PocketTransport
    private var reassembler: Reassembler

    public init(
        transport: any PocketTransport,
        reassembler: Reassembler
    ) {
        self.transport = transport
        self.reassembler = reassembler
    }

    public func ingest(_ bytes: Data) async -> LiveViewAssemblyResult {
        do {
            return try reassembler.append(LiveViewFragment(rawBytes: bytes))
        } catch {
            return .unsupported(reason: error.localizedDescription)
        }
    }

    public func receiveNext() async throws -> LiveViewAssemblyResult {
        try reassembler.append(LiveViewFragment(rawBytes: await transport.receive()))
    }

    public func reset() {
        reassembler.reset()
    }
}
