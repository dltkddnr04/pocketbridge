import Foundation

public struct PanTiltIntent: Sendable, Equatable {
    public let pan: Double
    public let tilt: Double

    /// Values are intentionally unit/limit agnostic until verified device
    /// semantics are available.
    public init(pan: Double, tilt: Double) {
        self.pan = pan
        self.tilt = tilt
    }
}

public enum GimbalMode: Sendable, Equatable {
    case unspecified
    case externallyNamed(String)
}

public enum RecordingIntent: Sendable, Equatable {
    case start
    case stop
    case toggle
    case unspecified
}

public enum ActiveTrackIntent: Sendable, Equatable {
    case unspecified
}

public enum CameraControlIntent: Sendable, Equatable {
    case panTilt(PanTiltIntent)
    case recenter
    case gimbalMode(GimbalMode)
    case recording(RecordingIntent)
    case activeTrack(ActiveTrackIntent)
}

public enum CameraControlError: Error, Sendable, Equatable {
    case unsupported(reason: String)
    case protocolUnavailable(reason: String)
    case notConnected
}

extension CameraControlError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case let .unsupported(reason):
            return "Camera control unsupported: \(reason)"
        case let .protocolUnavailable(reason):
            return "Camera control protocol unavailable: \(reason)"
        case .notConnected:
            return "Camera control device is not connected."
        }
    }
}

/// Camera-control boundary. Implementations decide how a verified protocol
/// command is produced; this module never assigns DUML identifiers.
public protocol CameraControlClient: Sendable {
    func send(_ intent: CameraControlIntent) async throws
}

public actor UnconfiguredCameraControlClient: CameraControlClient {
    public init() {}

    public func send(_ intent: CameraControlIntent) async throws {
        throw CameraControlError.protocolUnavailable(
            reason: "No verified camera-control command encoder is configured."
        )
    }
}
