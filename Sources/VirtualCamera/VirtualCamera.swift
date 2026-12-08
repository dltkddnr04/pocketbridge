import Foundation

import CoreVideo

#if canImport(CoreMediaIO)
@preconcurrency import CoreMediaIO
#endif

import VideoPipeline

public struct VirtualCameraFrame: @unchecked Sendable {
    public let deviceIdentifier: UUID
    public let frame: DecodedFrame
    public let sequenceNumber: UInt64

    public init(
        deviceIdentifier: UUID,
        frame: DecodedFrame,
        sequenceNumber: UInt64
    ) {
        self.deviceIdentifier = deviceIdentifier
        self.frame = frame
        self.sequenceNumber = sequenceNumber
    }
}

public enum VirtualCameraBridgeState: Sendable, Equatable {
    case notConfigured
    case ready
    case running
    case stopped
    case failed(reason: String)
}

public enum VirtualCameraBridgeError: Error, Sendable, Equatable {
    case notConfigured(reason: String)
    case unsupported(reason: String)
    case invalidState(reason: String)
}

extension VirtualCameraBridgeError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case let .notConfigured(reason):
            return "Virtual camera not configured: \(reason)"
        case let .unsupported(reason):
            return "Virtual camera unsupported: \(reason)"
        case let .invalidState(reason):
            return "Invalid virtual camera state: \(reason)"
        }
    }
}

/// Host-side boundary for a future CoreMediaIO Camera Extension process.
public protocol VirtualCameraFrameSink: Sendable {
    var state: VirtualCameraBridgeState { get async }
    func start() async throws
    func stop() async
    func submit(_ frame: VirtualCameraFrame) async throws
}

public protocol VirtualCameraBridge: VirtualCameraFrameSink {
    func attach(provider: any FrameProvider) async throws
}

/// Explicit placeholder until a separate CoreMediaIO camera extension target
/// and its inter-process transport are added.
public actor CoreMediaIOCameraExtensionBridge: VirtualCameraBridge {
    private var currentState: VirtualCameraBridgeState = .notConfigured

    public init() {}

    public var state: VirtualCameraBridgeState {
        currentState
    }

    public func start() async throws {
        currentState = .failed(
            reason: "The CoreMediaIO Camera Extension process boundary is not configured."
        )
        throw VirtualCameraBridgeError.notConfigured(
            reason: "The future camera extension target and IPC channel are not configured."
        )
    }

    public func stop() async {
        currentState = .stopped
    }

    public func submit(_ frame: VirtualCameraFrame) async throws {
        guard currentState == .running else {
            throw VirtualCameraBridgeError.invalidState(
                reason: "Start a configured CoreMediaIO bridge before submitting frames."
            )
        }
    }

    public func attach(provider: any FrameProvider) async throws {
        throw VirtualCameraBridgeError.notConfigured(
            reason: "Frame-provider forwarding waits for the future CoreMediaIO process boundary."
        )
    }
}
