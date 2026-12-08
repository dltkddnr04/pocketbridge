import Foundation

import PocketProtocol
import PocketTransport

public enum PocketModel: Sendable, Equatable, Hashable {
    case pocket3
    case unknown
    case identified(String)
}

public enum PocketCapabilityStatus: Sendable, Equatable {
    case unknown
    case supported
    case unsupported
}

public enum PocketCapability: Sendable, Equatable, CaseIterable {
    case liveView
    case cameraControl
    case virtualCamera
    case recording
    case gimbal
    case activeTrack
}

public struct PocketCapabilities: Sendable, Equatable {
    public let liveView: PocketCapabilityStatus
    public let cameraControl: PocketCapabilityStatus
    public let virtualCamera: PocketCapabilityStatus
    public let recording: PocketCapabilityStatus
    public let gimbal: PocketCapabilityStatus
    public let activeTrack: PocketCapabilityStatus

    public init(
        liveView: PocketCapabilityStatus = .unknown,
        cameraControl: PocketCapabilityStatus = .unknown,
        virtualCamera: PocketCapabilityStatus = .unknown,
        recording: PocketCapabilityStatus = .unknown,
        gimbal: PocketCapabilityStatus = .unknown,
        activeTrack: PocketCapabilityStatus = .unknown
    ) {
        self.liveView = liveView
        self.cameraControl = cameraControl
        self.virtualCamera = virtualCamera
        self.recording = recording
        self.gimbal = gimbal
        self.activeTrack = activeTrack
    }

    public static let unknown = PocketCapabilities()

    public func status(for capability: PocketCapability) -> PocketCapabilityStatus {
        switch capability {
        case .liveView:
            return liveView
        case .cameraControl:
            return cameraControl
        case .virtualCamera:
            return virtualCamera
        case .recording:
            return recording
        case .gimbal:
            return gimbal
        case .activeTrack:
            return activeTrack
        }
    }
}

public enum PocketDeviceConnectionState: Sendable, Equatable {
    case idle
    case discovering
    case found
    case connecting
    case connected
    case error(reason: String)
}

public enum DeviceStateTransitionError: Error, Sendable, Equatable {
    case invalidTransition(
        from: PocketDeviceConnectionState,
        to: PocketDeviceConnectionState
    )
}

extension DeviceStateTransitionError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case let .invalidTransition(from, to):
            return "Invalid device state transition from \(from.displayName) to \(to.displayName)."
        }
    }
}

/// Pure state transition logic kept separate from transport and UI concerns.
public struct DeviceStateMachine: Sendable, Equatable {
    public private(set) var state: PocketDeviceConnectionState

    public init(initialState: PocketDeviceConnectionState = .idle) {
        self.state = initialState
    }

    public mutating func transition(
        to newState: PocketDeviceConnectionState
    ) throws {
        guard Self.isValidTransition(from: state, to: newState) else {
            throw DeviceStateTransitionError.invalidTransition(from: state, to: newState)
        }
        state = newState
    }

    public static func isValidTransition(
        from: PocketDeviceConnectionState,
        to: PocketDeviceConnectionState
    ) -> Bool {
        switch (from, to) {
        case (.idle, .discovering),
             (.idle, .connecting),
             (.idle, .error):
            return true
        case (.discovering, .found),
             (.discovering, .idle),
             (.discovering, .error):
            return true
        case (.found, .connecting),
             (.found, .discovering),
             (.found, .idle),
             (.found, .error):
            return true
        case (.connecting, .connected),
             (.connecting, .idle),
             (.connecting, .error):
            return true
        case (.connected, .idle),
             (.connected, .connecting),
             (.connected, .error):
            return true
        case (.error, .idle),
             (.error, .discovering),
             (.error, .connecting):
            return true
        case let (lhs, rhs) where lhs == rhs:
            return true
        default:
            return false
        }
    }
}

public struct PocketDeviceSnapshot: Sendable, Equatable {
    public let identifier: UUID
    public let model: PocketModel
    public let capabilities: PocketCapabilities
    public let connectionState: PocketDeviceConnectionState

    public init(
        identifier: UUID,
        model: PocketModel,
        capabilities: PocketCapabilities,
        connectionState: PocketDeviceConnectionState
    ) {
        self.identifier = identifier
        self.model = model
        self.capabilities = capabilities
        self.connectionState = connectionState
    }
}

public enum PocketDeviceError: Error, Sendable, Equatable {
    case invalidTransition(DeviceStateTransitionError)
    case transport(PocketTransportError)
    case protocolUnavailable(reason: String)
    case notConnected
}

extension PocketDeviceError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case let .invalidTransition(error):
            return error.localizedDescription
        case let .transport(error):
            return error.localizedDescription
        case let .protocolUnavailable(reason):
            return "Device protocol unavailable: \(reason)"
        case .notConnected:
            return "Pocket device is not connected."
        }
    }
}

/// High-level device lifecycle actor. Protocol bytes and command encoding stay
/// behind PocketProtocol's codec boundary.
public actor PocketDevice {
    public let identifier: UUID

    private let transport: any PocketTransport
    private let codec: any ProtocolCodec
    private var model: PocketModel
    private var capabilities: PocketCapabilities
    private var stateMachine: DeviceStateMachine
    private var duMLStreamDecoder = DUMLBLEStreamDecoder()
    private var pendingDUMLPackets: [DUMLBLEPacket] = []

    public init(
        identifier: UUID,
        model: PocketModel = .unknown,
        capabilities: PocketCapabilities = .unknown,
        transport: any PocketTransport,
        codec: any ProtocolCodec = UnconfiguredProtocolCodec()
    ) {
        self.identifier = identifier
        self.model = model
        self.capabilities = capabilities
        self.transport = transport
        self.codec = codec
        self.stateMachine = DeviceStateMachine()
    }

    public func snapshot() -> PocketDeviceSnapshot {
        PocketDeviceSnapshot(
            identifier: identifier,
            model: model,
            capabilities: capabilities,
            connectionState: stateMachine.state
        )
    }

    public func update(
        model: PocketModel,
        capabilities: PocketCapabilities
    ) {
        self.model = model
        self.capabilities = capabilities
    }

    public func beginDiscovery() throws {
        try transition(to: .discovering)
    }

    public func markFound() throws {
        try transition(to: .found)
    }

    public func connect() async throws {
        do {
            try transition(to: .connecting)
            try await transport.connect()
            try transition(to: .connected)
        } catch let error as PocketDeviceError {
            setErrorState(error.localizedDescription)
            throw error
        } catch let error as PocketTransportError {
            let deviceError = PocketDeviceError.transport(error)
            setErrorState(deviceError.localizedDescription)
            throw deviceError
        } catch {
            let deviceError = PocketDeviceError.transport(.connectionFailed(
                reason: error.localizedDescription
            ))
            setErrorState(deviceError.localizedDescription)
            throw deviceError
        }
    }

    public func disconnect() async {
        pendingDUMLPackets.removeAll(keepingCapacity: false)
        duMLStreamDecoder.reset()
        await transport.disconnect()
        try? stateMachine.transition(to: .idle)
    }

    public func send(packet: ProtocolPacket) async throws {
        guard stateMachine.state == .connected else {
            throw PocketDeviceError.notConnected
        }
        do {
            let bytes = try codec.encode(packet: packet)
            try await transport.send(bytes)
        } catch let error as ProtocolCodecError {
            throw PocketDeviceError.protocolUnavailable(reason: error.localizedDescription)
        } catch let error as PocketTransportError {
            throw PocketDeviceError.transport(error)
        }
    }

    public func receivePacket() async throws -> ProtocolPacket {
        guard stateMachine.state == .connected else {
            throw PocketDeviceError.notConnected
        }
        do {
            return try codec.decode(rawBytes: await transport.receive())
        } catch let error as ProtocolCodecError {
            throw PocketDeviceError.protocolUnavailable(reason: error.localizedDescription)
        } catch let error as PocketTransportError {
            throw PocketDeviceError.transport(error)
        }
    }

    /// Sends a verified typed DUML packet without coupling PocketDevice to a
    /// concrete transport or to CoreBluetooth.
    public func send(packet: DUMLBLEPacket) async throws {
        guard stateMachine.state == .connected else {
            throw PocketDeviceError.notConnected
        }
        guard let codec = codec as? DUMLBLECodec else {
            throw PocketDeviceError.protocolUnavailable(
                reason: "A DUML BLE codec is required for typed DUML packets."
            )
        }
        do {
            try await transport.send(codec.encode(packet: packet))
        } catch let error as ProtocolCodecError {
            throw PocketDeviceError.protocolUnavailable(reason: error.localizedDescription)
        } catch let error as PocketTransportError {
            throw PocketDeviceError.transport(error)
        } catch {
            throw PocketDeviceError.transport(.sendFailed(reason: error.localizedDescription))
        }
    }

    /// Representation-only pairing entry point. Pairing remains caller-driven:
    /// this method does not invent a pairingToken or arm the BLE channel.
    public func send(pairingCommand: Pocket3PairingCommand) async throws {
        try await send(packet: pairingCommand.packet)
    }

    /// Exposes the optional transport capability without assuming that the
    /// device is always connected over BLE.
    public func armPairing() async throws {
        guard stateMachine.state == .connected else {
            throw PocketDeviceError.notConnected
        }
        guard let pairingTransport = transport as? any PocketPairingTransport else {
            throw PocketDeviceError.protocolUnavailable(
                reason: "The current transport does not expose BLE pairing-arm capability."
            )
        }
        do {
            try await pairingTransport.armPairing()
        } catch let error as PocketTransportError {
            throw PocketDeviceError.transport(error)
        } catch {
            throw PocketDeviceError.transport(.sendFailed(reason: error.localizedDescription))
        }
    }

    /// Receives ordered BLE chunks until one or more complete DUML frames are
    /// available. Notification boundaries are intentionally not treated as
    /// frame boundaries.
    public func receiveDUMLBLEPacket() async throws -> DUMLBLEPacket {
        guard stateMachine.state == .connected else {
            throw PocketDeviceError.notConnected
        }
        guard codec is DUMLBLECodec else {
            throw PocketDeviceError.protocolUnavailable(
                reason: "A DUML BLE codec is required for typed DUML packets."
            )
        }
        if !pendingDUMLPackets.isEmpty {
            return pendingDUMLPackets.removeFirst()
        }

        while true {
            do {
                let packets = try duMLStreamDecoder.append(await transport.receive())
                if !packets.isEmpty {
                    pendingDUMLPackets.append(contentsOf: packets.dropFirst())
                    return packets[0]
                }
            } catch let error as ProtocolCodecError {
                throw PocketDeviceError.protocolUnavailable(reason: error.localizedDescription)
            } catch let error as PocketTransportError {
                throw PocketDeviceError.transport(error)
            } catch {
                throw PocketDeviceError.protocolUnavailable(reason: error.localizedDescription)
            }
        }
    }

    /// Command identifiers and command packet layout are intentionally not
    /// synthesized here.
    public func send(command: ProtocolCommand) async throws {
        switch command {
        case .unspecified, .externallyDefined:
            throw PocketDeviceError.protocolUnavailable(
                reason: "No verified command encoder is configured."
            )
        }
    }

    private func transition(to newState: PocketDeviceConnectionState) throws {
        do {
            try stateMachine.transition(to: newState)
        } catch let error as DeviceStateTransitionError {
            throw PocketDeviceError.invalidTransition(error)
        }
    }

    private func setErrorState(_ reason: String) {
        try? stateMachine.transition(to: .error(reason: reason))
    }
}

/// Registry actor supports multiple devices without a global singleton.
public actor PocketDeviceRegistry {
    private var devices: [UUID: PocketDevice] = [:]

    public init() {}

    public func add(_ device: PocketDevice) async {
        devices[device.identifier] = device
    }

    @discardableResult
    public func remove(identifier: UUID) -> PocketDevice? {
        devices.removeValue(forKey: identifier)
    }

    public func device(identifier: UUID) -> PocketDevice? {
        devices[identifier]
    }

    public func snapshots() async -> [PocketDeviceSnapshot] {
        await withTaskGroup(of: PocketDeviceSnapshot?.self, returning: [PocketDeviceSnapshot].self) { group in
            for device in devices.values {
                group.addTask {
                    await device.snapshot()
                }
            }

            var result: [PocketDeviceSnapshot] = []
            for await snapshot in group {
                if let snapshot {
                    result.append(snapshot)
                }
            }
            return result.sorted { $0.identifier.uuidString < $1.identifier.uuidString }
        }
    }
}

private extension PocketDeviceConnectionState {
    var displayName: String {
        switch self {
        case .idle:
            return "idle"
        case .discovering:
            return "discovering"
        case .found:
            return "found"
        case .connecting:
            return "connecting"
        case .connected:
            return "connected"
        case .error:
            return "error"
        }
    }
}
