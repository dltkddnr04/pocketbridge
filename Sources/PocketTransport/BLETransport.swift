import Foundation
import OSLog

import PocketProtocol

#if canImport(CoreBluetooth)
@preconcurrency import CoreBluetooth

public struct BLETransportConfiguration: Sendable, Equatable {
    /// Caller-supplied service UUID strings. Nil means no scan filter; the
    /// verified Pocket 3 factory below supplies FFF0 explicitly.
    public let serviceUUIDStrings: [String]?
    public let writeCharacteristicUUIDString: String?
    public let notifyCharacteristicUUIDString: String?
    public let connectionTimeout: Duration

    public init(
        serviceUUIDStrings: [String]? = nil,
        writeCharacteristicUUIDString: String? = nil,
        notifyCharacteristicUUIDString: String? = nil,
        connectionTimeout: Duration = .seconds(10)
    ) {
        self.serviceUUIDStrings = serviceUUIDStrings
        self.writeCharacteristicUUIDString = writeCharacteristicUUIDString
        self.notifyCharacteristicUUIDString = notifyCharacteristicUUIDString
        self.connectionTimeout = connectionTimeout
    }

    /// Verified Pocket 3 GATT profile. No pairingToken or credential is
    /// embedded in transport configuration.
    public static let pocket3Default = BLETransportConfiguration(
        serviceUUIDStrings: [Pocket3BLEProfile.serviceUUIDString],
        writeCharacteristicUUIDString: Pocket3BLEProfile.duMLWriteCharacteristicUUIDString,
        notifyCharacteristicUUIDString: Pocket3BLEProfile.pairingNotificationCharacteristicUUIDString
    )

    public static let pocket3 = pocket3Default

    public static func pocket3Configuration(
        connectionTimeout: Duration = .seconds(10)
    ) -> BLETransportConfiguration {
        BLETransportConfiguration(
            serviceUUIDStrings: [Pocket3BLEProfile.serviceUUIDString],
            writeCharacteristicUUIDString: Pocket3BLEProfile.duMLWriteCharacteristicUUIDString,
            notifyCharacteristicUUIDString: Pocket3BLEProfile.pairingNotificationCharacteristicUUIDString,
            connectionTimeout: connectionTimeout
        )
    }
}

public struct BLEDiscoveredPeripheral: Sendable, Equatable, Identifiable {
    public let id: UUID
    public let name: String?
    public let advertisedServiceIdentifiers: [String]

    public init(
        id: UUID,
        name: String?,
        advertisedServiceIdentifiers: [String]
    ) {
        self.id = id
        self.name = name
        self.advertisedServiceIdentifiers = advertisedServiceIdentifiers
    }
}

/// CoreBluetooth transport for the verified Pocket 3 GATT session. The host
/// should call `attach(peripheral:)` with the exact handle returned by
/// BluetoothDeviceDiscovery; the transport does not perform a second lookup.
@MainActor
public final class BLETransport: NSObject, @unchecked Sendable, PocketPairingTransport, @preconcurrency CBCentralManagerDelegate, @preconcurrency CBPeripheralDelegate {
    private let logger = Logger(subsystem: "PocketBridge", category: "bluetooth-transport")
    private let configuration: BLETransportConfiguration
    private var targetIdentifier: UUID?
    private var centralManager: CBCentralManager!
    private var state: TransportConnectionState = .idle
    private var discoveryState: BLEDiscoveryState = .idle
    private var discoveredPeripherals: [UUID: CBPeripheral] = [:]
    private var discoveredMetadata: [UUID: BLEDiscoveredPeripheral] = [:]
    private var attachedPeripheral: CBPeripheral?
    private var connectedPeripheral: CBPeripheral?
    private var gattService: CBService?
    private var writeCharacteristic: CBCharacteristic?
    private var notifyCharacteristic: CBCharacteristic?
    private var connectContinuation: CheckedContinuation<Void, Error>?
    private var peripheralLookupContinuation: CheckedContinuation<CBPeripheral, Error>?
    private var peripheralLookupIdentifier: UUID?
    private var peripheralLookupTimeoutTask: Task<Void, Never>?
    private var centralReadyContinuation: CheckedContinuation<Void, Error>?
    private var centralReadyTimeoutTask: Task<Void, Never>?
    private var receiveContinuation: CheckedContinuation<Data, Error>?
    private var receiveBuffer: [Data] = []
    private var receiveBufferByteCount = 0
    private var receiveBufferOverflowed = false
    private let receiveBufferByteLimit = 1_048_576
    private var pairingWriteContinuation: CheckedContinuation<Void, Error>?
    private var pairingWriteIdentifier: UUID?
    private var pairingWriteCharacteristic: CBCharacteristic?
    private var pairingWriteAwaitingCallback = false
    private var pairingWriteTimeoutTask: Task<Void, Never>?
    private var connectionTimeoutTask: Task<Void, Never>?
    private var connectionStage = "idle"
    private let diagnosticSink: (any BLEDiagnosticSink)?
    private let diagnosticOptions: BLEDiagnosticOptions

    public init(
        configuration: BLETransportConfiguration = .pocket3Default,
        targetIdentifier: UUID? = nil,
        diagnosticSink: (any BLEDiagnosticSink)? = nil,
        diagnosticOptions: BLEDiagnosticOptions = .init()
    ) {
        self.configuration = configuration
        self.targetIdentifier = targetIdentifier
        self.diagnosticSink = diagnosticSink
        self.diagnosticOptions = diagnosticOptions
        super.init()
        self.centralManager = CBCentralManager(delegate: self, queue: nil)
    }

    public var connectionState: TransportConnectionState { state }

    public var currentDiscoveryState: BLEDiscoveryState { discoveryState }

    public var discoveredDevices: [BLEDiscoveredPeripheral] {
        discoveredMetadata.values.sorted { $0.id.uuidString < $1.id.uuidString }
    }

    /// Attaches the exact CoreBluetooth peripheral selected by the host. A
    /// false result leaves the existing attachment untouched and moves the
    /// transport to an explicit failed state when identifiers conflict.
    @discardableResult
    public func attach(peripheral: CBPeripheral) -> Bool {
        if let targetIdentifier, targetIdentifier != peripheral.identifier {
            let reason = "Attached peripheral identifier does not match the configured target."
            state = .failed(reason: reason)
            emit(
                direction: .peripheral,
                deviceIdentifier: peripheral.identifier,
                length: 0,
                detail: "attach rejected: identifier mismatch"
            )
            return false
        }
        targetIdentifier = peripheral.identifier
        attachedPeripheral = peripheral
        discoveredPeripherals[peripheral.identifier] = peripheral
        emit(
            direction: .peripheral,
            deviceIdentifier: peripheral.identifier,
            length: 0,
            detail: "peripheral attached"
        )
        return true
    }

    public func startScanning() {
        guard centralManager.state == .poweredOn else {
            discoveryState = .unavailable(
                reason: "CoreBluetooth is not powered on (state: \(centralManager.state.rawValue))."
            )
            return
        }

        discoveryState = .discovering
        centralManager.scanForPeripherals(
            withServices: configuredServiceUUIDs,
            options: nil
        )
    }

    public func stopScanning() {
        centralManager.stopScan()
        discoveryState = .idle
    }

    public func connect() async throws {
        guard let writeUUID = configuration.writeCharacteristicUUIDString,
              configuration.notifyCharacteristicUUIDString != nil else {
            throw PocketTransportError.invalidConfiguration(
                reason: "Pocket 3 write and notification characteristic UUIDs are required."
            )
        }
        guard normalizedUUID(writeUUID)
                != normalizedUUID(Pocket3BLEProfile.forbiddenDUMLWriteCharacteristicUUIDString) else {
            throw PocketTransportError.invalidConfiguration(
                reason: "FFF3 is not a valid DUML write characteristic."
            )
        }
        guard configuration.connectionTimeout > .zero else {
            throw PocketTransportError.invalidConfiguration(
                reason: "Connection timeout must be greater than zero."
            )
        }
        guard state != .connecting, state != .connected else {
            throw PocketTransportError.invalidState(
                reason: "Bluetooth connection is already active or in progress."
            )
        }

        guard let identifier = attachedPeripheral?.identifier ?? targetIdentifier else {
            throw PocketTransportError.unavailable(
                reason: "No exact discovered peripheral has been attached."
            )
        }
        guard targetIdentifier == nil || targetIdentifier == identifier else {
            throw PocketTransportError.invalidState(
                reason: "Attached peripheral identifier does not match the configured target."
            )
        }

        state = .connecting
        connectionStage = "central readiness"
        do {
            try await waitForCentralPoweredOn()
        } catch {
            state = .failed(reason: error.localizedDescription)
            throw error
        }

        connectionStage = "transport central peripheral lookup"
        let peripheral: CBPeripheral
        do {
            peripheral = try await peripheralForCurrentCentral(identifier: identifier)
        } catch {
            state = .failed(reason: error.localizedDescription)
            throw error
        }

        clearReceiveBuffer()
        connectedPeripheral = peripheral
        peripheral.delegate = self
        connectionStage = "BLE link"
        logger.info("connect requested id=\(peripheral.identifier.uuidString, privacy: .public) centralState=\(self.centralManager.state.rawValue, privacy: .public) peripheralState=\(peripheral.state.rawValue, privacy: .public)")
        emit(
            direction: .connection,
            deviceIdentifier: peripheral.identifier,
            length: 0,
            detail: "connect requested"
        )

        try await withTaskCancellationHandler(operation: {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                connectContinuation = continuation
                connectionTimeoutTask = Task { @MainActor [weak self] in
                    guard let self else { return }
                    do {
                        try await Task.sleep(for: self.configuration.connectionTimeout)
                    } catch {
                        return
                    }
                    self.connectionTimedOut()
                }
                logger.info("central connect invoked id=\(peripheral.identifier.uuidString, privacy: .public)")
                centralManager.connect(peripheral, options: nil)
            }
        }, onCancel: { [weak self] in
            Task { @MainActor [weak self] in
                self?.failConnection(
                    with: .connectionFailed(reason: "Bluetooth connection task was cancelled.")
                )
            }
        })
    }

    public func disconnect() async {
        state = .disconnecting
        cancelConnectionTimeout()
        resumePeripheralLookup(with: PocketTransportError.disconnected)
        resumeConnect(with: PocketTransportError.disconnected)
        resumeReceive(with: PocketTransportError.disconnected)
        resumePairingWrite(with: PocketTransportError.disconnected)
        clearReceiveBuffer()
        if let connectedPeripheral {
            centralManager.cancelPeripheralConnection(connectedPeripheral)
        }
        attachedPeripheral = nil
        connectedPeripheral = nil
        gattService = nil
        writeCharacteristic = nil
        notifyCharacteristic = nil
        state = .disconnected
        emit(
            direction: .connection,
            deviceIdentifier: targetIdentifier,
            length: 0,
            detail: "disconnect requested"
        )
    }

    public func send(_ data: Data) async throws {
        guard state == .connected,
              let peripheral = connectedPeripheral else {
            throw PocketTransportError.disconnected
        }
        guard let writeCharacteristic else {
            throw PocketTransportError.gattSetupFailed(
                reason: "FFF5 write characteristic is not available."
            )
        }
        guard writeCharacteristic.properties.contains(.writeWithoutResponse) else {
            throw PocketTransportError.gattSetupFailed(
                reason: "FFF5 does not support write-without-response."
            )
        }
        guard peripheral.state == .connected else {
            throw PocketTransportError.disconnected
        }
        guard peripheral.canSendWriteWithoutResponse else {
            throw PocketTransportError.sendFailed(
                reason: "CoreBluetooth is not ready for another write-without-response."
            )
        }

        peripheral.writeValue(data, for: writeCharacteristic, type: .withoutResponse)
        emit(
            direction: .tx,
            deviceIdentifier: peripheral.identifier,
            length: data.count,
            messageMetadata: messageMetadata(for: data),
            rawBytes: data,
            detail: "FFF5 write-without-response"
        )
        let metadata = messageMetadata(for: data)
        logger.info("FFF5 writeWithoutResponse invoked id=\(peripheral.identifier.uuidString, privacy: .public) length=\(data.count, privacy: .public) cmdSet=\(metadata?.cmdSet.map { String(format: "%02X", $0) } ?? "unknown", privacy: .public) cmdID=\(metadata?.cmdID.map { String(format: "%02X", $0) } ?? "unknown", privacy: .public)")
    }

    /// Arms the FFF4 notification/approval path with the verified two-byte
    /// value. This is explicit and never sends the pairing command itself.
    public func armPairing() async throws {
        guard state == .connected,
              let peripheral = connectedPeripheral else {
            throw PocketTransportError.disconnected
        }
        guard let notifyCharacteristic else {
            throw PocketTransportError.gattSetupFailed(
                reason: "FFF4 notification characteristic is not available."
            )
        }

        guard !pairingWriteAwaitingCallback else {
            throw PocketTransportError.invalidState(
                reason: "A previous FFF4 pairing-arm write has not completed."
            )
        }

        let writeType: CBCharacteristicWriteType
        if notifyCharacteristic.properties.contains(.write) {
            writeType = .withResponse
        } else if notifyCharacteristic.properties.contains(.writeWithoutResponse) {
            writeType = .withoutResponse
        } else {
            throw PocketTransportError.unsupported(
                reason: "FFF4 does not expose a writable property for pairing arm."
            )
        }
        let armBytes = Data([0x01, 0x00])

        if writeType == .withoutResponse {
            guard peripheral.canSendWriteWithoutResponse else {
                throw PocketTransportError.sendFailed(
                    reason: "CoreBluetooth is not ready for the FFF4 pairing-arm write."
                )
            }
            peripheral.writeValue(armBytes, for: notifyCharacteristic, type: writeType)
            emit(
                direction: .tx,
                deviceIdentifier: peripheral.identifier,
                length: armBytes.count,
                rawBytes: armBytes,
                detail: "FFF4 pairing arm"
            )
        } else {
            guard !Task.isCancelled else { throw CancellationError() }
            let operationIdentifier = UUID()
            try await withTaskCancellationHandler(operation: {
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                    guard !Task.isCancelled else {
                        continuation.resume(throwing: CancellationError())
                        return
                    }
                    pairingWriteIdentifier = operationIdentifier
                    pairingWriteContinuation = continuation
                    pairingWriteCharacteristic = notifyCharacteristic
                    pairingWriteAwaitingCallback = true
                    pairingWriteTimeoutTask = Task { @MainActor [weak self] in
                        guard let self else { return }
                        do {
                            try await Task.sleep(for: self.configuration.connectionTimeout)
                        } catch {
                            return
                        }
                        self.pairingWriteTimedOut(operationIdentifier)
                    }
                    peripheral.writeValue(armBytes, for: notifyCharacteristic, type: writeType)
                    emit(
                        direction: .tx,
                        deviceIdentifier: peripheral.identifier,
                        length: armBytes.count,
                        rawBytes: armBytes,
                        detail: "FFF4 pairing arm"
                    )
                }
            }, onCancel: { [weak self] in
                Task { @MainActor [weak self] in
                    self?.cancelPairingWrite(operationIdentifier)
                }
            })
        }
    }

    public func receive() async throws -> Data {
        guard state == .connected else {
            throw PocketTransportError.disconnected
        }
        guard notifyCharacteristic != nil else {
            throw PocketTransportError.gattSetupFailed(
                reason: "FFF4 notification characteristic is not available."
            )
        }
        guard receiveContinuation == nil else {
            throw PocketTransportError.invalidState(
                reason: "Only one pending Bluetooth receive operation is supported."
            )
        }
        if !receiveBuffer.isEmpty {
            let data = receiveBuffer.removeFirst()
            receiveBufferByteCount -= data.count
            return data
        }
        if receiveBufferOverflowed {
            receiveBufferOverflowed = false
            logger.error("BLE receive queue exceeded byte limit queuedBytes=\(self.receiveBufferByteCount, privacy: .public) limit=\(self.receiveBufferByteLimit, privacy: .public)")
            throw PocketTransportError.receiveFailed(
                reason: "BLE receive queue exceeded its bounded byte limit; one or more notification chunks were not retained."
            )
        }

        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data, Error>) in
            receiveContinuation = continuation
        }
    }

    public func centralManagerDidUpdateState(_ central: CBCentralManager) {
        logger.info("central state callback state=\(central.state.rawValue, privacy: .public) transportState=\(String(describing: self.state), privacy: .public)")
        if centralReadyContinuation != nil {
            switch central.state {
            case .poweredOn:
                resumeCentralReady()
            case .poweredOff, .unauthorized, .unsupported:
                resumeCentralReady(with: PocketTransportError.unavailable(
                    reason: "CoreBluetooth central unavailable (state: \(central.state.rawValue))."
                ))
            case .unknown, .resetting:
                break
            @unknown default:
                resumeCentralReady(with: PocketTransportError.unavailable(
                    reason: "CoreBluetooth central reported an unknown state."
                ))
            }
            return
        }
        guard central.state == .poweredOn else {
            let error = PocketTransportError.unavailable(
                reason: "CoreBluetooth became unavailable during the BLE session (state: \(central.state.rawValue))."
            )
            if state == .connecting || state == .connected {
                failConnection(with: error)
            } else {
                state = .failed(reason: error.localizedDescription)
                resumeReceive(with: error)
                resumePairingWrite(with: error)
                clearReceiveBuffer()
            }
            return
        }
    }

    public func centralManager(
        _ central: CBCentralManager,
        didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any],
        rssi RSSI: NSNumber
    ) {
        discoveredPeripherals[peripheral.identifier] = peripheral
        let advertisedServices = (advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID] ?? [])
            .map(\.uuidString)
            .sorted()
        discoveredMetadata[peripheral.identifier] = BLEDiscoveredPeripheral(
            id: peripheral.identifier,
            name: peripheral.name ?? advertisementData[CBAdvertisementDataLocalNameKey] as? String,
            advertisedServiceIdentifiers: advertisedServices
        )
        discoveryState = .found
        if peripheral.identifier == peripheralLookupIdentifier {
            logger.info("transport central acquired target peripheral id=\(peripheral.identifier.uuidString, privacy: .public)")
            central.stopScan()
            resumePeripheralLookup(returning: peripheral)
        }
        emit(
            direction: .advertisement,
            deviceIdentifier: peripheral.identifier,
            length: (advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data)?.count ?? 0,
            detail: "advertisement received; RSSI \(RSSI.intValue); services \(advertisedServices.joined(separator: ","))"
        )
    }

    public func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        logger.info("didConnect id=\(peripheral.identifier.uuidString, privacy: .public) targetMatch=\(peripheral.identifier == self.targetIdentifier, privacy: .public)")
        guard peripheral.identifier == targetIdentifier else {
            central.cancelPeripheralConnection(peripheral)
            return
        }
        connectedPeripheral = peripheral
        peripheral.delegate = self
        connectionStage = "GATT service discovery"
        emit(
            direction: .connection,
            deviceIdentifier: peripheral.identifier,
            length: 0,
            detail: "link connected; discovering services"
        )
        peripheral.discoverServices(configuredServiceUUIDs)
    }

    public func centralManager(
        _ central: CBCentralManager,
        didFailToConnect peripheral: CBPeripheral,
        error: Error?
    ) {
        logger.info("didFailToConnect id=\(peripheral.identifier.uuidString, privacy: .public) error=\(error?.localizedDescription ?? "none", privacy: .public)")
        guard peripheral.identifier == targetIdentifier else { return }
        let reason = error?.localizedDescription ?? "CoreBluetooth did not provide a failure reason."
        failConnection(with: .connectionFailed(reason: reason))
    }

    public func centralManager(
        _ central: CBCentralManager,
        didDisconnectPeripheral peripheral: CBPeripheral,
        error: Error?
    ) {
        logger.info("didDisconnect id=\(peripheral.identifier.uuidString, privacy: .public) error=\(error?.localizedDescription ?? "none", privacy: .public)")
        guard peripheral.identifier == connectedPeripheral?.identifier
            || peripheral.identifier == targetIdentifier else {
            return
        }
        cancelConnectionTimeout()
        connectedPeripheral = nil
        gattService = nil
        writeCharacteristic = nil
        notifyCharacteristic = nil
        resumeConnect(with: PocketTransportError.disconnected)
        resumeReceive(with: PocketTransportError.disconnected)
        resumePairingWrite(with: PocketTransportError.disconnected)
        clearReceiveBuffer()
        if state == .disconnecting || state == .disconnected {
            state = .disconnected
        } else if case let .failed(reason) = state {
            // Preserve the GATT/Bluetooth error that already resumed the
            // pending continuation; the link teardown is only cleanup.
            state = .failed(reason: reason)
        } else if let error {
            state = .failed(reason: error.localizedDescription)
        } else {
            state = .disconnected
        }
        emit(
            direction: .connection,
            deviceIdentifier: peripheral.identifier,
            length: 0,
            detail: error.map { "disconnected: \($0.localizedDescription)" } ?? "disconnected"
        )
    }

    public func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        logger.info("didDiscoverServices id=\(peripheral.identifier.uuidString, privacy: .public) error=\(error?.localizedDescription ?? "none", privacy: .public) services=\(peripheral.services?.map { $0.uuid.uuidString }.joined(separator: ",") ?? "none", privacy: .public)")
        guard error == nil else {
            failConnection(with: .gattSetupFailed(
                reason: error?.localizedDescription ?? "Service discovery failed."
            ))
            return
        }
        guard let services = peripheral.services, !services.isEmpty else {
            failConnection(with: .gattSetupFailed(reason: "No GATT services were discovered."))
            return
        }

        let service: CBService?
        if let configured = configuredServiceUUIDs {
            service = services.first { candidate in
                configured.contains(where: { $0 == candidate.uuid })
            }
        } else {
            service = services.first {
                normalizedUUID($0.uuid.uuidString) == normalizedUUID(Pocket3BLEProfile.serviceUUIDString)
            }
        }
        guard let service else {
            failConnection(with: .gattSetupFailed(
                reason: "Verified FFF0 GATT service was not discovered."
            ))
            return
        }
        gattService = service
        connectionStage = "GATT characteristic discovery"
        emit(
            direction: .services,
            deviceIdentifier: peripheral.identifier,
            length: services.count,
            detail: "required service \(service.uuid.uuidString) discovered"
        )
        peripheral.discoverCharacteristics(configuredCharacteristicUUIDs, for: service)
    }

    public func peripheral(
        _ peripheral: CBPeripheral,
        didDiscoverCharacteristicsFor service: CBService,
        error: Error?
    ) {
        logger.info("didDiscoverCharacteristics id=\(peripheral.identifier.uuidString, privacy: .public) service=\(service.uuid.uuidString, privacy: .public) error=\(error?.localizedDescription ?? "none", privacy: .public) characteristics=\(service.characteristics?.map { $0.uuid.uuidString }.joined(separator: ",") ?? "none", privacy: .public)")
        guard error == nil else {
            failConnection(with: .gattSetupFailed(
                reason: error?.localizedDescription ?? "Characteristic discovery failed."
            ))
            return
        }
        guard service.uuid == gattService?.uuid else { return }
        guard let characteristics = service.characteristics else {
            failConnection(with: .gattSetupFailed(reason: "Required service has no characteristics."))
            return
        }

        for characteristic in characteristics {
            if matches(characteristic, configuredWriteCharacteristicUUID) {
                writeCharacteristic = characteristic
            }
            if matches(characteristic, configuredNotifyCharacteristicUUID) {
                notifyCharacteristic = characteristic
            }
        }

        emit(
            direction: .characteristics,
            deviceIdentifier: peripheral.identifier,
            length: characteristics.count,
            detail: characteristics.map { $0.uuid.uuidString }.sorted().joined(separator: ",")
        )

        guard let writeCharacteristic,
              writeCharacteristic.properties.contains(.writeWithoutResponse) else {
            failConnection(with: .gattSetupFailed(
                reason: "Required FFF5 characteristic is missing write-without-response."
            ))
            return
        }
        guard let notifyCharacteristic,
              notifyCharacteristic.properties.contains(.notify)
                || notifyCharacteristic.properties.contains(.indicate) else {
            failConnection(with: .gattSetupFailed(
                reason: "Required FFF4 characteristic is not notifiable."
            ))
            return
        }

        // FFF5 notification is not required for the verified session, but a
        // device that exposes it is allowed to provide best-effort telemetry.
        if writeCharacteristic.properties.contains(.notify)
            || writeCharacteristic.properties.contains(.indicate) {
            peripheral.setNotifyValue(true, for: writeCharacteristic)
        }
        if notifyCharacteristic.isNotifying {
            connectionStage = "FFF4 notification active"
            completeConnection()
        } else {
            connectionStage = "FFF4 notification enable"
            logger.info("requesting FFF4 notification enable")
            peripheral.setNotifyValue(true, for: notifyCharacteristic)
        }
    }

    public func peripheral(
        _ peripheral: CBPeripheral,
        didUpdateNotificationStateFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        logger.info("didUpdateNotification characteristic=\(characteristic.uuid.uuidString, privacy: .public) notifying=\(characteristic.isNotifying, privacy: .public) error=\(error?.localizedDescription ?? "none", privacy: .public)")
        let isRequiredNotify = characteristic.uuid == notifyCharacteristic?.uuid
        if isRequiredNotify {
            guard error == nil else {
                failConnection(with: .gattSetupFailed(
                    reason: error?.localizedDescription ?? "FFF4 notification subscription failed."
                ))
                return
            }
            guard characteristic.isNotifying else {
                failConnection(with: .gattSetupFailed(
                    reason: "FFF4 notification subscription was not enabled."
                ))
                return
            }
            completeConnection()
        } else if error != nil {
            emit(
                direction: .characteristics,
                deviceIdentifier: peripheral.identifier,
                length: 0,
                detail: "best-effort FFF5 notification subscription failed"
            )
        }
    }

    public func peripheral(
        _ peripheral: CBPeripheral,
        didUpdateValueFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        // Pairing replies are received on FFF4. Do not merge optional FFF5
        // notifications into the ordered FFF4 DUML byte stream.
        guard characteristic.uuid == notifyCharacteristic?.uuid else {
            return
        }
        if let error {
            resumeReceive(with: PocketTransportError.receiveFailed(
                reason: error.localizedDescription
            ))
            return
        }
        guard let value = characteristic.value else {
            resumeReceive(with: PocketTransportError.receiveFailed(
                reason: "Bluetooth characteristic delivered no value."
            ))
            return
        }
        emit(
            direction: .rx,
            deviceIdentifier: peripheral.identifier,
            length: value.count,
            messageMetadata: messageMetadata(for: value),
            rawBytes: value,
            detail: characteristic.uuid.uuidString
        )
        deliverReceivedChunk(value)
    }

    public func peripheral(
        _ peripheral: CBPeripheral,
        didWriteValueFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        if let error {
            emit(
                direction: .tx,
                deviceIdentifier: peripheral.identifier,
                length: 0,
                detail: "write acknowledgement failed for \(characteristic.uuid.uuidString): \(error.localizedDescription)"
            )
        }

        guard peripheral.identifier == connectedPeripheral?.identifier,
              pairingWriteAwaitingCallback,
              let expectedCharacteristic = pairingWriteCharacteristic,
              characteristic === expectedCharacteristic else {
            return
        }

        pairingWriteAwaitingCallback = false
        pairingWriteCharacteristic = nil
        cancelPairingWriteTimeout()
        guard let continuation = pairingWriteContinuation else {
            pairingWriteIdentifier = nil
            return
        }
        pairingWriteContinuation = nil
        pairingWriteIdentifier = nil
        if let error {
            continuation.resume(throwing: PocketTransportError.sendFailed(
                reason: error.localizedDescription
            ))
        } else {
            continuation.resume()
        }
    }

    private var configuredServiceUUIDs: [CBUUID]? {
        guard let values = configuration.serviceUUIDStrings,
              !values.isEmpty else {
            return nil
        }
        return values.map(CBUUID.init(string:))
    }

    private var configuredCharacteristicUUIDs: [CBUUID]? {
        let values = [
            configuration.writeCharacteristicUUIDString,
            configuration.notifyCharacteristicUUIDString
        ].compactMap { $0 }
        return values.isEmpty ? nil : values.map(CBUUID.init(string:))
    }

    private var configuredWriteCharacteristicUUID: String? {
        configuration.writeCharacteristicUUIDString
    }

    private var configuredNotifyCharacteristicUUID: String? {
        configuration.notifyCharacteristicUUIDString
    }

    private func matches(_ characteristic: CBCharacteristic, _ uuidString: String?) -> Bool {
        guard let uuidString else { return false }
        return normalizedUUID(characteristic.uuid.uuidString)
            == normalizedUUID(uuidString)
    }

    private func completeConnection() {
        guard state == .connecting, connectContinuation != nil else { return }
        cancelConnectionTimeout()
        state = .connected
        connectionStage = "connected"
        logger.info("GATT session connected id=\(self.connectedPeripheral?.identifier.uuidString ?? "none", privacy: .public)")
        emit(
            direction: .connection,
            deviceIdentifier: connectedPeripheral?.identifier,
            length: 0,
            detail: "GATT setup complete; FFF4 subscribed and FFF5 write-ready"
        )
        resumeConnect()
    }

    private func connectionTimedOut() {
        guard state == .connecting else { return }
        logger.error("connection timed out stage=\(self.connectionStage, privacy: .public) id=\(self.connectedPeripheral?.identifier.uuidString ?? "none", privacy: .public)")
        failConnection(with: .timedOut(stage: "BLE link and GATT setup"))
    }

    private func waitForCentralPoweredOn() async throws {
        switch centralManager.state {
        case .poweredOn:
            return
        case .poweredOff, .unauthorized, .unsupported:
            throw PocketTransportError.unavailable(
                reason: "CoreBluetooth central unavailable (state: \(centralManager.state.rawValue))."
            )
        case .unknown, .resetting:
            break
        @unknown default:
            throw PocketTransportError.unavailable(reason: "CoreBluetooth central reported an unknown state.")
        }

        try await withTaskCancellationHandler(operation: {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                centralReadyContinuation = continuation
                centralReadyTimeoutTask = Task { @MainActor [weak self] in
                    guard let self else { return }
                    do {
                        try await Task.sleep(for: self.configuration.connectionTimeout)
                    } catch {
                        return
                    }
                    self.resumeCentralReady(with: PocketTransportError.timedOut(stage: "CoreBluetooth central readiness"))
                }

                // Close the race between the initial state check and storing the continuation.
                if centralManager.state == .poweredOn {
                    resumeCentralReady()
                } else if centralManager.state == .poweredOff
                            || centralManager.state == .unauthorized
                            || centralManager.state == .unsupported {
                    resumeCentralReady(with: PocketTransportError.unavailable(
                        reason: "CoreBluetooth central unavailable (state: \(centralManager.state.rawValue))."
                    ))
                }
            }
        }, onCancel: { [weak self] in
            Task { @MainActor [weak self] in
                self?.resumeCentralReady(with: CancellationError())
            }
        })
    }

    private func resumeCentralReady(with error: Error? = nil) {
        guard let continuation = centralReadyContinuation else { return }
        centralReadyContinuation = nil
        centralReadyTimeoutTask?.cancel()
        centralReadyTimeoutTask = nil
        if let error {
            continuation.resume(throwing: error)
        } else {
            continuation.resume()
        }
    }

    private func failConnection(with error: PocketTransportError) {
        cancelConnectionTimeout()
        resumePeripheralLookup(with: error)
        state = .failed(reason: error.localizedDescription)
        resumeConnect(with: error)
        resumeReceive(with: error)
        resumePairingWrite(with: error)
        clearReceiveBuffer()
        if let connectedPeripheral {
            centralManager.cancelPeripheralConnection(connectedPeripheral)
        }
        emit(
            direction: .connection,
            deviceIdentifier: connectedPeripheral?.identifier ?? targetIdentifier,
            length: 0,
            detail: error.localizedDescription
        )
    }

    private func cancelConnectionTimeout() {
        connectionTimeoutTask?.cancel()
        connectionTimeoutTask = nil
    }

    private func peripheralForCurrentCentral(identifier: UUID) async throws -> CBPeripheral {
        if let peripheral = centralManager.retrievePeripherals(withIdentifiers: [identifier]).first {
            logger.info("transport central retrieved target peripheral id=\(identifier.uuidString, privacy: .public)")
            return peripheral
        }

        logger.info("transport central has no cached target handle; scanning for exact identifier id=\(identifier.uuidString, privacy: .public)")
        return try await withTaskCancellationHandler(operation: {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<CBPeripheral, Error>) in
                peripheralLookupIdentifier = identifier
                peripheralLookupContinuation = continuation
                peripheralLookupTimeoutTask = Task { @MainActor [weak self] in
                    guard let self else { return }
                    do {
                        try await Task.sleep(for: self.configuration.connectionTimeout)
                    } catch {
                        return
                    }
                    self.resumePeripheralLookup(with: PocketTransportError.timedOut(
                        stage: "target peripheral lookup on transport central"
                    ))
                }
                centralManager.scanForPeripherals(
                    withServices: nil,
                    options: [CBCentralManagerScanOptionAllowDuplicatesKey: true]
                )
            }
        }, onCancel: { [weak self] in
            Task { @MainActor [weak self] in
                self?.resumePeripheralLookup(with: CancellationError())
            }
        })
    }

    private func resumePeripheralLookup(returning peripheral: CBPeripheral) {
        guard let continuation = peripheralLookupContinuation else { return }
        peripheralLookupContinuation = nil
        peripheralLookupIdentifier = nil
        peripheralLookupTimeoutTask?.cancel()
        peripheralLookupTimeoutTask = nil
        continuation.resume(returning: peripheral)
    }

    private func resumePeripheralLookup(with error: Error) {
        guard let continuation = peripheralLookupContinuation else { return }
        peripheralLookupContinuation = nil
        peripheralLookupIdentifier = nil
        peripheralLookupTimeoutTask?.cancel()
        peripheralLookupTimeoutTask = nil
        centralManager.stopScan()
        continuation.resume(throwing: error)
    }

    private func resumeConnect(with error: Error? = nil) {
        guard let continuation = connectContinuation else { return }
        connectContinuation = nil
        if let error {
            continuation.resume(throwing: error)
        } else {
            continuation.resume()
        }
    }

    private func resumeReceive(with error: Error) {
        guard let continuation = receiveContinuation else { return }
        receiveContinuation = nil
        continuation.resume(throwing: error)
    }

    private func resumeReceive(returning data: Data) {
        guard let continuation = receiveContinuation else { return }
        receiveContinuation = nil
        continuation.resume(returning: data)
    }

    private func deliverReceivedChunk(_ data: Data) {
        if receiveContinuation != nil {
            resumeReceive(returning: data)
        } else if !receiveBufferOverflowed {
            if receiveBufferByteCount + data.count <= receiveBufferByteLimit {
                receiveBuffer.append(data)
                receiveBufferByteCount += data.count
            } else {
                receiveBufferOverflowed = true
            }
        }
    }

    private func clearReceiveBuffer() {
        receiveBuffer.removeAll(keepingCapacity: false)
        receiveBufferByteCount = 0
        receiveBufferOverflowed = false
    }

    private func pairingWriteTimedOut(_ identifier: UUID) {
        guard pairingWriteIdentifier == identifier,
              let continuation = pairingWriteContinuation else {
            return
        }
        pairingWriteContinuation = nil
        pairingWriteIdentifier = nil
        pairingWriteTimeoutTask = nil
        continuation.resume(throwing: PocketTransportError.timedOut(
            stage: "FFF4 pairing-arm write"
        ))
        // Keep the characteristic marked until its eventual callback or link
        // teardown so a late callback cannot satisfy a later arm request.
    }

    private func cancelPairingWrite(_ identifier: UUID) {
        guard pairingWriteIdentifier == identifier,
              let continuation = pairingWriteContinuation else {
            return
        }
        pairingWriteContinuation = nil
        pairingWriteIdentifier = nil
        cancelPairingWriteTimeout()
        continuation.resume(throwing: CancellationError())
        // As with timeout, CoreBluetooth may still deliver this write's
        // callback, so do not permit another with-response arm in the meantime.
    }

    private func resumePairingWrite(with error: Error) {
        cancelPairingWriteTimeout()
        pairingWriteAwaitingCallback = false
        pairingWriteCharacteristic = nil
        pairingWriteIdentifier = nil
        guard let continuation = pairingWriteContinuation else { return }
        pairingWriteContinuation = nil
        continuation.resume(throwing: error)
    }

    private func cancelPairingWriteTimeout() {
        pairingWriteTimeoutTask?.cancel()
        pairingWriteTimeoutTask = nil
    }

    private func normalizedUUID(_ value: String) -> String {
        let compact = value.replacingOccurrences(of: "-", with: "").lowercased()
        if compact.count >= 8, compact.hasPrefix("0000") {
            return String(compact.dropFirst(4).prefix(4))
        }
        return compact
    }

    private func messageMetadata(for data: Data) -> BLEMessageMetadata? {
        guard let packet = try? DUMLBLECodec().decodePacket(rawBytes: data) else {
            return nil
        }
        return BLEMessageMetadata(
            target: packet.target,
            messageID: packet.messageID,
            flags: packet.flags,
            cmdSet: packet.cmdSet,
            cmdID: packet.cmdID
        )
    }

    private func emit(
        direction: BLEDiagnosticDirection,
        deviceIdentifier: UUID?,
        length: Int,
        messageMetadata: BLEMessageMetadata? = nil,
        rawBytes: Data? = nil,
        detail: String? = nil
    ) {
        guard let diagnosticSink else { return }
        let event = BLEDiagnosticEvent(
            deviceIdentifier: deviceIdentifier,
            direction: direction,
            length: length,
            messageMetadata: messageMetadata,
            detail: detail,
            rawBytes: diagnosticOptions.includeRawBytes ? rawBytes : nil
        )
        diagnosticSink.record(event)
    }
}

public enum BLEDiscoveryState: Sendable, Equatable {
    case idle
    case discovering
    case found
    case unavailable(reason: String)
}
#else

public struct BLETransportConfiguration: Sendable, Equatable {
    public let serviceUUIDStrings: [String]?
    public let writeCharacteristicUUIDString: String?
    public let notifyCharacteristicUUIDString: String?
    public let connectionTimeout: Duration

    public init(
        serviceUUIDStrings: [String]? = nil,
        writeCharacteristicUUIDString: String? = nil,
        notifyCharacteristicUUIDString: String? = nil,
        connectionTimeout: Duration = .seconds(10)
    ) {
        self.serviceUUIDStrings = serviceUUIDStrings
        self.writeCharacteristicUUIDString = writeCharacteristicUUIDString
        self.notifyCharacteristicUUIDString = notifyCharacteristicUUIDString
        self.connectionTimeout = connectionTimeout
    }

    public static let pocket3Default = BLETransportConfiguration(
        serviceUUIDStrings: [Pocket3BLEProfile.serviceUUIDString],
        writeCharacteristicUUIDString: Pocket3BLEProfile.duMLWriteCharacteristicUUIDString,
        notifyCharacteristicUUIDString: Pocket3BLEProfile.pairingNotificationCharacteristicUUIDString
    )

    public static let pocket3 = pocket3Default
}

public struct BLEDiscoveredPeripheral: Sendable, Equatable, Identifiable {
    public let id: UUID
    public let name: String?
    public let advertisedServiceIdentifiers: [String]

    public init(
        id: UUID,
        name: String?,
        advertisedServiceIdentifiers: [String]
    ) {
        self.id = id
        self.name = name
        self.advertisedServiceIdentifiers = advertisedServiceIdentifiers
    }
}

public enum BLEDiscoveryState: Sendable, Equatable {
    case idle
    case discovering
    case found
    case unavailable(reason: String)
}

public actor BLETransport: PocketPairingTransport {
    public init(
        configuration: BLETransportConfiguration = .pocket3Default,
        targetIdentifier: UUID? = nil,
        diagnosticSink: (any BLEDiagnosticSink)? = nil,
        diagnosticOptions: BLEDiagnosticOptions = .init()
    ) {}

    public var connectionState: TransportConnectionState {
        .failed(reason: "CoreBluetooth is unavailable on this platform.")
    }

    public func connect() async throws {
        throw PocketTransportError.unavailable(
            reason: "CoreBluetooth is unavailable on this platform."
        )
    }

    public func disconnect() async {}

    public func send(_ data: Data) async throws {
        throw PocketTransportError.unavailable(
            reason: "CoreBluetooth is unavailable on this platform."
        )
    }

    public func armPairing() async throws {
        throw PocketTransportError.unavailable(
            reason: "CoreBluetooth is unavailable on this platform."
        )
    }

    public func receive() async throws -> Data {
        throw PocketTransportError.unavailable(
            reason: "CoreBluetooth is unavailable on this platform."
        )
    }
}
#endif
