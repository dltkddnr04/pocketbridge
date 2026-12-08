import Foundation
import OSLog

public struct BluetoothDiscoveryConfiguration: Sendable, Equatable {
    /// Retained for source compatibility. Diagnostic discovery always scans
    /// without a service filter, regardless of this value.
    public let serviceUUIDStrings: [String]?

    public init(serviceUUIDStrings: [String]? = nil) {
        self.serviceUUIDStrings = serviceUUIDStrings
    }
}

public enum BluetoothDiscoveryState: Sendable, Equatable {
    case idle
    case discovering
    case found
    case unavailable(reason: String)
    case failed(reason: String)
}

public enum BluetoothAuthorizationStatus: String, Sendable, Equatable {
    case unknown
    case notDetermined
    case restricted
    case denied
    case allowed

    /// Maps CoreBluetooth's stable raw values without exposing its enum to
    /// clients or hardware-independent tests.
    public init(coreBluetoothRawValue: Int) {
        switch coreBluetoothRawValue {
        case 0: self = .notDetermined
        case 1: self = .restricted
        case 2: self = .denied
        case 3: self = .allowed
        default: self = .unknown
        }
    }
}

public enum BluetoothCentralState: String, Sendable, Equatable {
    case unknown
    case resetting
    case unsupported
    case unauthorized
    case poweredOff
    case poweredOn

    /// Maps CoreBluetooth's stable raw values to a project-owned value.
    public init(coreBluetoothRawValue: Int) {
        switch coreBluetoothRawValue {
        case 0: self = .unknown
        case 1: self = .resetting
        case 2: self = .unsupported
        case 3: self = .unauthorized
        case 4: self = .poweredOff
        case 5: self = .poweredOn
        default: self = .unknown
        }
    }
}

public struct BluetoothDiscoveryDiagnostics: Sendable, Equatable {
    public let authorizationStatus: BluetoothAuthorizationStatus
    public let centralState: BluetoothCentralState
    public let isScanning: Bool
    public let callbackCount: Int
    public let lastCallbackAt: Date?
    public let scanRequested: Bool

    public init(
        authorizationStatus: BluetoothAuthorizationStatus = .unknown,
        centralState: BluetoothCentralState = .unknown,
        isScanning: Bool = false,
        callbackCount: Int = 0,
        lastCallbackAt: Date? = nil,
        scanRequested: Bool = false
    ) {
        self.authorizationStatus = authorizationStatus
        self.centralState = centralState
        self.isScanning = isScanning
        self.callbackCount = callbackCount
        self.lastCallbackAt = lastCallbackAt
        self.scanRequested = scanRequested
    }
}

public enum BluetoothSupportStatus: Sendable, Equatable {
    case unknown
    case matchedConfiguredService
    case pocket3Confirmed
    case pocket3Candidate
    case pocketCandidate
}

public enum BluetoothDeviceClassification: Sendable, Equatable {
    case confirmed
    case pocket3Candidate
    case pocketCandidate
    case unknown
}

/// Sanitized manufacturer metadata. Raw manufacturer payloads are never
/// retained or emitted by the diagnostic observation API.
public struct BluetoothManufacturerSummary: Sendable, Equatable {
    public let companyIdentifier: UInt16?
    public let modelBytes: Data?
    public let dataLength: Int

    public init(
        companyIdentifier: UInt16? = nil,
        modelBytes: Data? = nil,
        dataLength: Int = 0
    ) {
        self.companyIdentifier = companyIdentifier
        self.modelBytes = modelBytes
        self.dataLength = dataLength
    }

    public var isPresent: Bool { dataLength > 0 }
}

public struct DiscoveredBluetoothDevice: Sendable, Equatable, Identifiable {
    public let id: UUID
    public let name: String?
    public let rssi: Int
    public let advertisedServiceIdentifiers: [String]
    public let manufacturerSummary: BluetoothManufacturerSummary
    public let classification: BluetoothDeviceClassification
    public let classificationEvidence: [String]
    public let supportStatus: BluetoothSupportStatus
    public let advertisementCount: Int

    public init(
        id: UUID,
        name: String?,
        advertisedServiceIdentifiers: [String],
        supportStatus: BluetoothSupportStatus,
        rssi: Int = 0,
        manufacturerSummary: BluetoothManufacturerSummary = .init(),
        classification: BluetoothDeviceClassification = .unknown,
        classificationEvidence: [String] = [],
        advertisementCount: Int = 1
    ) {
        self.id = id
        self.name = name
        self.rssi = rssi
        self.advertisedServiceIdentifiers = advertisedServiceIdentifiers
        self.manufacturerSummary = manufacturerSummary
        self.classification = classification
        self.classificationEvidence = classificationEvidence
        self.supportStatus = supportStatus
        self.advertisementCount = advertisementCount
    }
}

/// One value-only record per CoreBluetooth `didDiscover` callback.
public struct BluetoothAdvertisementObservation: Sendable, Equatable, Identifiable {
    public let callbackIndex: Int
    public let timestamp: Date
    public let peripheralIdentifier: UUID
    public let peripheralName: String?
    public let localName: String?
    public let rssi: Int
    public let advertisedServiceUUIDs: [String]
    public let manufacturerDataPresent: Bool
    public let manufacturerDataLength: Int
    public let classification: BluetoothDeviceClassification

    public var id: Int { callbackIndex }
    public var name: String? { peripheralName ?? localName }

    public init(
        callbackIndex: Int,
        timestamp: Date,
        peripheralIdentifier: UUID,
        peripheralName: String?,
        localName: String?,
        rssi: Int,
        advertisedServiceUUIDs: [String],
        manufacturerDataPresent: Bool,
        manufacturerDataLength: Int,
        classification: BluetoothDeviceClassification
    ) {
        self.callbackIndex = callbackIndex
        self.timestamp = timestamp
        self.peripheralIdentifier = peripheralIdentifier
        self.peripheralName = peripheralName
        self.localName = localName
        self.rssi = rssi
        self.advertisedServiceUUIDs = advertisedServiceUUIDs
        self.manufacturerDataPresent = manufacturerDataPresent
        self.manufacturerDataLength = manufacturerDataLength
        self.classification = classification
    }
}

/// Pure snapshot merge logic shared by CoreBluetooth and hardware-independent
/// tests. Missing metadata enriches rather than erases an earlier observation.
public enum BluetoothDeviceMerger {
    public static func mergingAdvertisement(
        id: UUID,
        current: DiscoveredBluetoothDevice?,
        name: String?,
        advertisedServiceIdentifiers: [String],
        rssi: Int,
        manufacturerSummary: BluetoothManufacturerSummary?
    ) -> DiscoveredBluetoothDevice {
        let mergedName = name ?? current?.name
        let mergedServices = Array(Set(
            (current?.advertisedServiceIdentifiers ?? []) + advertisedServiceIdentifiers
        )).sorted()
        let previousManufacturer = current?.manufacturerSummary
        let mergedManufacturer = BluetoothManufacturerSummary(
            companyIdentifier: manufacturerSummary?.companyIdentifier
                ?? previousManufacturer?.companyIdentifier,
            modelBytes: manufacturerSummary?.modelBytes
                ?? previousManufacturer?.modelBytes,
            dataLength: max(
                manufacturerSummary?.dataLength ?? 0,
                previousManufacturer?.dataLength ?? 0
            )
        )
        let classification = BluetoothAdvertisementClassifier.classify(
            name: mergedName,
            serviceIdentifiers: mergedServices,
            manufacturerSummary: mergedManufacturer
        )
        let classificationEvidence = BluetoothAdvertisementClassifier.evidence(
            serviceIdentifiers: mergedServices,
            manufacturerSummary: mergedManufacturer
        )

        return DiscoveredBluetoothDevice(
            id: id,
            name: mergedName,
            advertisedServiceIdentifiers: mergedServices,
            supportStatus: BluetoothAdvertisementClassifier.supportStatus(
                classification: classification,
                serviceIdentifiers: mergedServices
            ),
            rssi: rssi,
            manufacturerSummary: mergedManufacturer,
            classification: classification,
            classificationEvidence: classificationEvidence,
            advertisementCount: (current?.advertisementCount ?? 0) + 1
        )
    }
}

/// Conservative classification based only on sanitized advertisement facts.
public enum BluetoothAdvertisementClassifier {
    public static func classify(
        name _: String?,
        serviceIdentifiers: [String],
        manufacturerSummary: BluetoothManufacturerSummary
    ) -> BluetoothDeviceClassification {
        let hasPocketService = serviceIdentifiers.contains {
            normalizedBluetoothUUID($0) == "fff0"
        }
        guard let companyIdentifier = manufacturerSummary.companyIdentifier,
              let modelBytes = manufacturerSummary.modelBytes,
              manufacturerSummary.dataLength >= 4 else { return .unknown }

        let isDJICompany = companyIdentifier == 0x08AA || companyIdentifier == 0xF7AA
        if isDJICompany && modelBytes == Data([0x20, 0x00]) {
            return .confirmed
        }
        if hasPocketService && companyIdentifier == 0x08AA {
            return .pocketCandidate
        }
        return .unknown
    }

    public static func evidence(
        serviceIdentifiers: [String],
        manufacturerSummary: BluetoothManufacturerSummary
    ) -> [String] {
        var evidence: [String] = []
        if serviceIdentifiers.contains(where: { normalizedBluetoothUUID($0) == "fff0" }) {
            evidence.append("service FFF0")
        }
        if let companyIdentifier = manufacturerSummary.companyIdentifier {
            evidence.append(String(format: "manufacturer 0x%04X", companyIdentifier))
            if companyIdentifier == 0x08AA,
               manufacturerSummary.modelBytes?.first == 0x21 {
                evidence.append("observed model marker 0x21")
            }
        }
        return evidence
    }

    public static func supportStatus(
        classification: BluetoothDeviceClassification,
        serviceIdentifiers: [String]
    ) -> BluetoothSupportStatus {
        switch classification {
        case .confirmed:
            return .pocket3Confirmed
        case .pocket3Candidate:
            return .pocket3Candidate
        case .pocketCandidate:
            return .pocketCandidate
        case .unknown:
            return serviceIdentifiers.contains {
                normalizedBluetoothUUID($0) == "fff0"
            } ? .matchedConfiguredService : .unknown
        }
    }
}

#if canImport(CoreBluetooth)
@preconcurrency import CoreBluetooth

/// A CoreBluetooth-backed, UI-independent discovery coordinator. The exact
/// `CBPeripheral` handle is retained for an explicitly requested connection.
@MainActor
public final class BluetoothDeviceDiscovery: NSObject, @preconcurrency CBCentralManagerDelegate {
    private let logger = Logger(subsystem: "PocketBridge", category: "bluetooth-discovery")
    public let configuration: BluetoothDiscoveryConfiguration
    public private(set) var state: BluetoothDiscoveryState = .idle
    public private(set) var devices: [DiscoveredBluetoothDevice] = []
    public private(set) var diagnostics = BluetoothDiscoveryDiagnostics()

    public var onUpdate: ((BluetoothDiscoveryState, [DiscoveredBluetoothDevice]) -> Void)?
    public var onDiagnosticsUpdate: ((BluetoothDiscoveryDiagnostics) -> Void)?
    public var onObservation: ((BluetoothAdvertisementObservation) -> Void)?

    private var centralManager: CBCentralManager!
    private var peripherals: [UUID: CBPeripheral] = [:]
    private var scanRequested = false

    public init(configuration: BluetoothDiscoveryConfiguration = .init()) {
        self.configuration = configuration
        super.init()
        self.centralManager = CBCentralManager(delegate: self, queue: nil)
        refreshDiagnostics()
    }

    public func start() {
        scanRequested = true
        devices = []
        peripherals = [:]
        diagnostics = BluetoothDiscoveryDiagnostics(
            authorizationStatus: diagnostics.authorizationStatus,
            centralState: diagnostics.centralState,
            isScanning: diagnostics.isScanning,
            callbackCount: 0,
            lastCallbackAt: nil,
            scanRequested: true
        )
        logger.info("scan requested auth=\(self.centralManager.authorization.rawValue, privacy: .public) state=\(self.centralManager.state.rawValue, privacy: .public) scanningBefore=\(self.centralManager.isScanning, privacy: .public)")
        startRequestedScan(force: true)
    }

    public func stop() {
        scanRequested = false
        centralManager.stopScan()
        logger.info("scan stopped state=\(self.centralManager.state.rawValue, privacy: .public)")
        update(.idle)
    }

    /// Returns the exact handle received from CoreBluetooth discovery.
    public func peripheral(for identifier: UUID) -> CBPeripheral? {
        peripherals[identifier]
    }

    public func centralManagerDidUpdateState(_ central: CBCentralManager) {
        logger.info("central state changed auth=\(central.authorization.rawValue, privacy: .public) state=\(central.state.rawValue, privacy: .public) scanning=\(central.isScanning, privacy: .public) requested=\(self.scanRequested, privacy: .public)")
        refreshDiagnostics(central: central)

        guard scanRequested else {
            if central.state == .poweredOn, case .unavailable = state {
                update(.idle)
            }
            return
        }
        startRequestedScan(force: false, central: central)
    }

    public func centralManager(
        _ central: CBCentralManager,
        didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any],
        rssi RSSI: NSNumber
    ) {
        peripherals[peripheral.identifier] = peripheral

        let peripheralName = peripheral.name
        let localName = advertisementData[CBAdvertisementDataLocalNameKey] as? String
        let serviceIdentifiers = (advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID] ?? [])
            .map(\.uuidString)
            .sorted()
        let manufacturerData = advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data
        let manufacturerSummary = manufacturerData.map(makeManufacturerSummary)
        let merged = BluetoothDeviceMerger.mergingAdvertisement(
            id: peripheral.identifier,
            current: devices.first(where: { $0.id == peripheral.identifier }),
            name: peripheralName ?? localName,
            advertisedServiceIdentifiers: serviceIdentifiers,
            rssi: RSSI.intValue,
            manufacturerSummary: manufacturerSummary
        )
        if let index = devices.firstIndex(where: { $0.id == peripheral.identifier }) {
            devices[index] = merged
        } else {
            devices.append(merged)
        }

        let callbackIndex = diagnostics.callbackCount + 1
        let timestamp = Date()
        let manufacturerCompany = manufacturerSummary?.companyIdentifier.map {
            String(format: "%04X", $0)
        } ?? "none"
        let modelMarker = manufacturerSummary?.modelBytes?.map {
            String(format: "%02X", $0)
        }.joined() ?? "none"
        logger.info("didDiscover index=\(callbackIndex, privacy: .public) id=\(peripheral.identifier.uuidString, privacy: .public) name=\(peripheralName ?? "", privacy: .public) localName=\(localName ?? "", privacy: .public) services=\(serviceIdentifiers.joined(separator: ","), privacy: .public) company=\(manufacturerCompany, privacy: .public) modelBytes=\(modelMarker, privacy: .public) manufacturerLength=\(manufacturerData?.count ?? 0, privacy: .public) rssi=\(RSSI.intValue, privacy: .public) classification=\(String(describing: merged.classification), privacy: .public)")
        refreshDiagnostics(
            central: central,
            callbackCount: callbackIndex,
            lastCallbackAt: timestamp
        )
        onObservation?(BluetoothAdvertisementObservation(
            callbackIndex: callbackIndex,
            timestamp: timestamp,
            peripheralIdentifier: peripheral.identifier,
            peripheralName: peripheralName,
            localName: localName,
            rssi: RSSI.intValue,
            advertisedServiceUUIDs: serviceIdentifiers,
            manufacturerDataPresent: manufacturerData != nil,
            manufacturerDataLength: manufacturerData?.count ?? 0,
            classification: merged.classification
        ))
        update(.found)
    }

    private func startRequestedScan(force: Bool, central: CBCentralManager? = nil) {
        guard scanRequested else { return }
        let manager = central ?? centralManager!
        let authorization = BluetoothAuthorizationStatus(
            coreBluetoothRawValue: manager.authorization.rawValue
        )
        let managerState = BluetoothCentralState(coreBluetoothRawValue: manager.state.rawValue)

        if managerState == .unsupported {
            update(.unavailable(reason: "Bluetooth is unsupported on this device."))
            return
        }
        if managerState == .unauthorized || authorization == .denied || authorization == .restricted {
            update(.unavailable(reason: "Bluetooth access is denied or restricted."))
            return
        }
        guard authorization == .allowed else {
            update(.discovering)
            return
        }
        guard managerState == .poweredOn else {
            if managerState == .poweredOff {
                update(.unavailable(reason: "Bluetooth is powered off."))
            } else {
                update(.discovering)
            }
            return
        }

        if force || !manager.isScanning {
            manager.scanForPeripherals(
                withServices: nil,
                options: [CBCentralManagerScanOptionAllowDuplicatesKey: true]
            )
            logger.info("scanForPeripherals called services=nil duplicates=true state=\(manager.state.rawValue, privacy: .public) scanningAfterCall=\(manager.isScanning, privacy: .public)")
        } else {
            logger.info("scan already active state=\(manager.state.rawValue, privacy: .public)")
        }
        update(.discovering)
    }

    private func refreshDiagnostics(
        central: CBCentralManager? = nil,
        callbackCount: Int? = nil,
        lastCallbackAt: Date? = nil
    ) {
        let manager = central ?? centralManager
        let authorization = manager.map {
            BluetoothAuthorizationStatus(coreBluetoothRawValue: $0.authorization.rawValue)
        } ?? diagnostics.authorizationStatus
        let centralState = manager.map {
            BluetoothCentralState(coreBluetoothRawValue: $0.state.rawValue)
        } ?? diagnostics.centralState
        diagnostics = BluetoothDiscoveryDiagnostics(
            authorizationStatus: authorization,
            centralState: centralState,
            isScanning: manager?.isScanning ?? diagnostics.isScanning,
            callbackCount: callbackCount ?? diagnostics.callbackCount,
            lastCallbackAt: callbackCount == nil ? diagnostics.lastCallbackAt : lastCallbackAt,
            scanRequested: scanRequested
        )
        onDiagnosticsUpdate?(diagnostics)
    }

    private func update(_ newState: BluetoothDiscoveryState) {
        state = newState
        refreshDiagnostics()
        onUpdate?(state, devices)
    }
}
#else

/// Fallback keeps the value API usable on hosts without CoreBluetooth.
@MainActor
public final class BluetoothDeviceDiscovery {
    public let configuration: BluetoothDiscoveryConfiguration
    public private(set) var state: BluetoothDiscoveryState = .unavailable(
        reason: "CoreBluetooth is unavailable on this platform."
    )
    public private(set) var devices: [DiscoveredBluetoothDevice] = []
    public private(set) var diagnostics = BluetoothDiscoveryDiagnostics(
        centralState: .unsupported
    )
    public var onUpdate: ((BluetoothDiscoveryState, [DiscoveredBluetoothDevice]) -> Void)?
    public var onDiagnosticsUpdate: ((BluetoothDiscoveryDiagnostics) -> Void)?
    public var onObservation: ((BluetoothAdvertisementObservation) -> Void)?

    public init(configuration: BluetoothDiscoveryConfiguration = .init()) {
        self.configuration = configuration
    }

    public func start() {
        diagnostics = BluetoothDiscoveryDiagnostics(
            authorizationStatus: diagnostics.authorizationStatus,
            centralState: diagnostics.centralState,
            callbackCount: diagnostics.callbackCount,
            lastCallbackAt: diagnostics.lastCallbackAt,
            scanRequested: true
        )
        onDiagnosticsUpdate?(diagnostics)
        onUpdate?(state, devices)
    }

    public func stop() {
        diagnostics = BluetoothDiscoveryDiagnostics(
            authorizationStatus: diagnostics.authorizationStatus,
            centralState: diagnostics.centralState,
            callbackCount: diagnostics.callbackCount,
            lastCallbackAt: diagnostics.lastCallbackAt,
            scanRequested: false
        )
        onDiagnosticsUpdate?(diagnostics)
        onUpdate?(state, devices)
    }
}
#endif

private func normalizedBluetoothUUID(_ value: String) -> String {
    let compact = value.replacingOccurrences(of: "-", with: "").lowercased()
    if compact.count >= 8, compact.hasPrefix("0000") {
        return String(compact.dropFirst(4).prefix(4))
    }
    return compact
}

private func makeManufacturerSummary(_ data: Data) -> BluetoothManufacturerSummary {
    guard data.count >= 2 else {
        return BluetoothManufacturerSummary(dataLength: data.count)
    }
    let companyIdentifier = UInt16(data[data.startIndex])
        | (UInt16(data[data.startIndex + 1]) << 8)
    let modelBytes = data.count >= 4 ? data.subdata(in: 2..<4) : nil
    return BluetoothManufacturerSummary(
        companyIdentifier: companyIdentifier,
        modelBytes: modelBytes,
        dataLength: data.count
    )
}
