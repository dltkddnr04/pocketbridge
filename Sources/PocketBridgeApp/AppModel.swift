import Foundation
import Combine
import CoreLocation
import CoreWLAN
import CoreVideo
import Darwin
import OSLog

import CameraControl
import DeviceDiscovery
import LiveView
import PocketDevice
import PocketProtocol
import PocketTransport
import VideoPipeline

public enum AppConnectionStatus: String, CaseIterable, Identifiable, Sendable {
    case noCamera = "No Camera"
    case discovering = "Discovering"
    case cameraFound = "Camera Found"
    case connecting = "Connecting"
    case connected = "Connected"
    case error = "Error"

    public var id: String { rawValue }
}

public enum PairingValidationState: String, Sendable {
    case idle = "Not attempted"
    case arming = "Enabling pairing channel"
    case sending = "Sending 07/45"
    case waiting = "Waiting for Pocket response"
    case approvalRequired = "Approve on Pocket 4 screen"
    case paired = "Pairing confirmed"
    case failed = "Pairing not confirmed"
    case timedOut = "Pairing timed out"
}

public enum WiFiStationSetupState: String, Sendable {
    case idle = "Not attempted"
    case lookingUpMacWiFi = "Looking up this Mac’s Wi-Fi"
    case readingCurrentMode = "Reading camera Wi-Fi mode"
    case switching = "Switching camera to STA mode"
    case verifying = "Verifying STA mode"
    case waitingTenSeconds = "Waiting 10 seconds before joining"
    case joining = "Sending Wi-Fi join request"
    case joinedAccepted = "Join request accepted"
    case manualFallbackRequired = "Manual Wi-Fi details required"
    case failed = "Station setup failed"
    case timedOut = "Station setup timed out"
}

public struct LivePreviewDiagnostics: Equatable, Sendable {
    public var handshakePackets = 0
    public var telemetryPackets = 0
    public var videoPackets = 0
    public var ackedDataPackets = 0
    public var otherPackets = 0
    public var videoFragmentsNeedingMoreData = 0
    public var completedVideoAccessUnits = 0
    public var latestVideoSequence: UInt16?
    public var telemetryCursor: UInt16?
    public var firstClientCommandSequence: UInt16?
    public var statusSubscriptionsSent = 0
    public var startupCommandSends: [LivePreviewCommandSendDiagnostic] = []

    public init() {}
}

public struct LivePreviewCommandSendDiagnostic: Equatable, Sendable, Identifiable {
    public var id: Int { (Int(cmdSet) << 8) | Int(cmdID) }
    public let cmdSet: UInt8
    public let cmdID: UInt8
    public let sequence: UInt16?
    public let sendCompleted: Bool

    public init(cmdSet: UInt8, cmdID: UInt8, sequence: UInt16?, sendCompleted: Bool) {
        self.cmdSet = cmdSet
        self.cmdID = cmdID
        self.sequence = sequence
        self.sendCompleted = sendCompleted
    }
}

private struct MacWiFiCredentials: Sendable {
    let ssid: String
    let password: String
}

private struct MacWiFiCredentialLookupFailure: Sendable {
    let ssid: String?
    let detail: String
}

private enum MacWiFiCredentialLookupResult: Sendable {
    case credentials(MacWiFiCredentials)
    case unavailable(MacWiFiCredentialLookupFailure)
}

@MainActor
private final class StationCredentialLease {
    let ssid: String
    private var password: String?

    init(ssid: String, password: String) {
        self.ssid = ssid
        self.password = password
    }

    func makeJoinPacket(messageID: UInt16) throws -> DUMLBLEPacket {
        guard let password else {
            throw ProtocolCodecError.invalidInput(reason: "Wi-Fi password is no longer available.")
        }
        defer { self.password = nil }
        return try Pocket4StationWiFiProfile.joinStation(
            ssid: ssid,
            password: password,
            messageID: messageID
        )
    }

    func clear() {
        password = nil
    }
}

@MainActor
private final class WiFiLocationAuthorizationGate: NSObject, CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    private var authorizationContinuation: CheckedContinuation<Bool, Never>?

    override init() {
        super.init()
        manager.delegate = self
    }

    func authorizeSSIDLookupIfNeeded() async -> Bool {
        let status = manager.authorizationStatus
        if status == .authorized {
            return true
        }
        guard status == .notDetermined else {
            return false
        }

        return await withCheckedContinuation { continuation in
            authorizationContinuation = continuation
            manager.requestWhenInUseAuthorization()
            resolveAuthorization(manager.authorizationStatus)
        }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        let isAuthorized = status == .authorized
        let isDetermined = status != .notDetermined
        Task { @MainActor [weak self] in
            self?.resolveAuthorization(isDetermined: isDetermined, isAuthorized: isAuthorized)
        }
    }

    private func resolveAuthorization(_ status: CLAuthorizationStatus) {
        resolveAuthorization(
            isDetermined: status != .notDetermined,
            isAuthorized: status == .authorized
        )
    }

    private func resolveAuthorization(isDetermined: Bool, isAuthorized: Bool) {
        guard isDetermined, let continuation = authorizationContinuation else {
            return
        }
        authorizationContinuation = nil
        continuation.resume(returning: isAuthorized)
    }
}

@MainActor
private final class MacWiFiCredentialProvider {
    private let locationAuthorization = WiFiLocationAuthorizationGate()

    func lookupCurrentNetwork() async -> MacWiFiCredentialLookupResult {
        let client = CWWiFiClient.shared()
        guard let interface = client.interface() else {
            return .unavailable(.init(
                ssid: nil,
                detail: "No default Wi-Fi interface is available. Enter the camera’s network details manually."
            ))
        }

        var ssid = interface.ssid()
        if ssid == nil || ssid?.isEmpty == true {
            guard await locationAuthorization.authorizeSSIDLookupIfNeeded() else {
                return .unavailable(.init(
                    ssid: nil,
                    detail: "macOS did not allow PocketBridge to read the current Wi-Fi name. Enter it manually or enable Location Services for PocketBridge in System Settings."
                ))
            }
            ssid = CWWiFiClient.shared().interface()?.ssid()
        }

        guard let ssid, !ssid.isEmpty else {
            return .unavailable(.init(
                ssid: nil,
                detail: "The current Wi-Fi name is unavailable. Enter the network details manually."
            ))
        }

        let ssidData = Data(ssid.utf8)
        var password: NSString?
        var status = CWKeychainFindWiFiPassword(
            .user,
            ssidData,
            &password
        )
        if status != 0 || (password?.length ?? 0) == 0 {
            password = nil
            status = CWKeychainFindWiFiPassword(
                .system,
                ssidData,
                &password
            )
        }
        guard status == 0, let password, password.length > 0 else {
            return .unavailable(.init(
                ssid: ssid,
                detail: "The saved password for this Wi-Fi network is unavailable in the user or system Keychain. Enter the password manually."
            ))
        }
        return .credentials(MacWiFiCredentials(ssid: ssid, password: password as String))
    }
}

@MainActor
public final class AppModel: ObservableObject {
    @Published public private(set) var status: AppConnectionStatus = .noCamera
    @Published public private(set) var devices: [DiscoveredBluetoothDevice] = []
    @Published public private(set) var discoveryDiagnostics = BluetoothDiscoveryDiagnostics()
    @Published public private(set) var selectedDeviceIdentifier: UUID?
    @Published public private(set) var errorMessage: String?
    @Published public private(set) var pairingState: PairingValidationState = .idle
    @Published public private(set) var pairingDetail = ""
    @Published public private(set) var pairingInProgress = false
    @Published public var wifiSSID = ""
    @Published public var wifiPassword = ""
    @Published public private(set) var wifiStationSetupState: WiFiStationSetupState = .idle
    @Published public private(set) var wifiStationSetupDetail = ""
    @Published public private(set) var wifiStationSetupInProgress = false
    @Published public private(set) var showsManualWiFiFallback = false
    @Published public private(set) var lanCameraCandidates: [String] = []
    @Published public private(set) var lanCameraScanInProgress = false
    @Published public private(set) var lanCameraScanDetail = ""
    @Published public var selectedLanCameraHost = ""
    @Published public private(set) var livePreviewStatus = "Not started"
    @Published public private(set) var livePreviewFrame: DecodedFrame?
    @Published public private(set) var livePreviewDatagramCount = 0
    @Published public private(set) var livePreviewDiagnostics = LivePreviewDiagnostics()
    @Published public private(set) var cameraControlStatus = "Controls available after live video starts."
    @Published public private(set) var recordingRequestActive = false

    private let discovery: BluetoothDeviceDiscovery
    private let registry: PocketDeviceRegistry
    private let macWiFiCredentialProvider = MacWiFiCredentialProvider()
    private let unconfiguredControlClient = UnconfiguredCameraControlClient()
    private let pairingLogger = Logger(subsystem: "PocketBridge", category: "pairing")
    private var pairingTimeoutTask: Task<Void, Never>?
    private var activePairingMessageID: UInt16?
    private var connectionAttemptInProgress = false
    private var stationSetupTimeoutTask: Task<Void, Never>?
    private var activeStationSetupID: UUID?
    private var activeStationCredentialSource: StationCredentialSource?
    private var activeStationSSID: String?
    private var stationMessageIDCounter = UInt16.random(in: .min ... .max)
    private var livePreviewSession: DUMLDatalinkSession?
    private var livePreviewTask: Task<Void, Never>?
    private var livePreviewAckTask: Task<Void, Never>?
    private var cameraControlSendTask: Task<Void, Never>?
    private var lastPanTiltSentAt: TimeInterval = 0
    private let livePreviewDecoder = VideoToolboxDecoder()
    private let livePreviewLogger = Logger(subsystem: "PocketBridge", category: "live-view")

    private enum StationCredentialSource: Equatable {
        case macWiFi
        case manual
    }

    public init() {
        let discovery = BluetoothDeviceDiscovery(configuration: .init())
        self.discovery = discovery
        self.registry = PocketDeviceRegistry()

        discovery.onUpdate = { [weak self] state, devices in
            self?.applyDiscovery(state: state, devices: devices)
        }
        discovery.onDiagnosticsUpdate = { [weak self] diagnostics in
            self?.discoveryDiagnostics = diagnostics
        }
    }

    public var statusText: String {
        status.rawValue
    }

    public var selectedDeviceText: String {
        guard let selectedDeviceIdentifier,
              let selected = devices.first(where: { $0.id == selectedDeviceIdentifier }) else {
            return "No device selected"
        }
        return selected.name ?? selected.id.uuidString
    }

    public var canConnectSelectedDevice: Bool {
        guard let selectedDeviceIdentifier,
              let selected = devices.first(where: { $0.id == selectedDeviceIdentifier }) else {
            return false
        }
        return selected.classification != .unknown
            && !connectionAttemptInProgress
            && status != .connecting
            && status != .connected
    }

    public var canPairSelectedPocket4: Bool {
        guard status == .connected,
              !pairingInProgress,
              let selectedDeviceIdentifier,
              let selected = devices.first(where: { $0.id == selectedDeviceIdentifier }) else {
            return false
        }
        return selected.manufacturerSummary.companyIdentifier == Pocket3BLEProfile.djiCompanyIdentifier
            && selected.manufacturerSummary.modelBytes?.first == 0x21
            && selected.advertisedServiceIdentifiers.contains {
                $0.replacingOccurrences(of: "-", with: "").uppercased().hasSuffix("FFF0")
            }
    }

    public var canUseMacWiFiForStationSetup: Bool {
        status == .connected
            && pairingState == .paired
            && !pairingInProgress
            && !wifiStationSetupInProgress
            && selectedDeviceIdentifier != nil
    }

    public var canProvisionWiFiStationManually: Bool {
        canUseMacWiFiForStationSetup
            && showsManualWiFiFallback
            && !wifiSSID.isEmpty
            && !wifiPassword.isEmpty
    }

    public var canScanForLanCamera: Bool {
        !lanCameraScanInProgress
    }

    public var canStartLivePreview: Bool {
        !selectedLanCameraHost.isEmpty
            && livePreviewSession == nil
    }

    public var isLivePreviewActive: Bool { livePreviewSession != nil }

    public var canUseLiveCameraControls: Bool {
        livePreviewSession != nil && livePreviewFrame != nil
    }

    public func sendPanTilt(pan: Double, tilt: Double, force: Bool = false) {
        guard canUseLiveCameraControls else { return }
        let now = ProcessInfo.processInfo.systemUptime
        guard force || now - lastPanTiltSentAt >= 0.040 else { return }
        lastPanTiltSentAt = now
        enqueueCameraControl(
            [Pocket4LANControlProfile.panTilt(
                pan: pan,
                tilt: tilt,
                messageID: freshLiveViewMessageID()
            )],
            status: force ? "Pan / tilt released; neutral command sent." : "Pan / tilt control is experimental."
        )
    }

    public func recenterGimbal() {
        guard canUseLiveCameraControls else {
            cameraControlStatus = "Start live video before controlling the camera."
            return
        }
        enqueueCameraControl(
            [Pocket4LANControlProfile.recenter(messageID: freshLiveViewMessageID())],
            status: "Recenter request sent; Pocket 4 response is not verified."
        )
    }

    public func setGimbalMode(_ mode: Pocket4LANControlProfile.GimbalMode) {
        guard canUseLiveCameraControls else {
            cameraControlStatus = "Start live video before controlling the camera."
            return
        }
        let messageID = freshLiveViewMessageID()
        let packets = Pocket4LANControlProfile.gimbalMode(mode, messageID: messageID)
        if packets.count > 1 {
            stationMessageIDCounter &+= UInt16(packets.count - 1)
        }
        enqueueCameraControl(
            packets,
            status: "Gimbal mode request sent; camera state is not confirmed."
        )
    }

    public func setGimbalSpeed(_ speed: Pocket4LANControlProfile.GimbalSpeed) {
        guard canUseLiveCameraControls else {
            cameraControlStatus = "Start live video before controlling the camera."
            return
        }
        enqueueCameraControl(
            [Pocket4LANControlProfile.gimbalSpeed(speed, messageID: freshLiveViewMessageID())],
            status: "Gimbal speed request sent; camera state is not confirmed."
        )
    }

    public func setRecordingRequest(_ start: Bool) {
        guard canUseLiveCameraControls else {
            cameraControlStatus = "Start live video before controlling the camera."
            return
        }
        enqueueCameraControl(
            [Pocket4LANControlProfile.recording(start: start, messageID: freshLiveViewMessageID())],
            status: start ? "Record-start request sent; camera state is not confirmed." : "Record-stop request sent; camera state is not confirmed."
        )
        recordingRequestActive = start
    }

    public func setVideoFormat(
        resolution: Pocket4LANControlProfile.VideoResolution,
        frameRate: Pocket4LANControlProfile.VideoFrameRate
    ) {
        guard canUseLiveCameraControls else {
            cameraControlStatus = "Start live video before controlling the camera."
            return
        }
        enqueueCameraControl(
            [Pocket4LANControlProfile.videoFormat(
                resolution: resolution,
                frameRate: frameRate,
                messageID: freshLiveViewMessageID()
            )],
            status: "Video-format request sent; supported settings and camera readback are unverified."
        )
    }

    private func enqueueCameraControl(_ packets: [DUMLBLEPacket], status: String) {
        guard let session = livePreviewSession else {
            cameraControlStatus = "Start live video before controlling the camera."
            return
        }
        let codec = DUMLBLECodec()
        let previousTask = cameraControlSendTask
        cameraControlStatus = "Sending experimental camera command over LAN…"
        cameraControlSendTask = Task { [weak self] in
            await previousTask?.value
            do {
                for packet in packets {
                    _ = try await session.sendCommand(dumlFrame: codec.encode(packet: packet))
                }
                self?.cameraControlStatus = status
            } catch {
                self?.cameraControlStatus = "Camera command send failed: \(error.localizedDescription)"
            }
        }
    }

    /// Scans only the current Wi-Fi IPv4 subnet for a TCP 7001 listener. This
    /// is a reachability hint, not proof of camera identity; it sends no DUML.
    public func discoverLanCameraCandidates() {
        guard canScanForLanCamera else { return }
        lanCameraScanInProgress = true
        lanCameraCandidates = []
        selectedLanCameraHost = ""
        lanCameraScanDetail = "Scanning the current Wi-Fi subnet for TCP 7001 listeners; no protocol commands are sent."

        Task { [weak self] in
            guard let self else { return }
            guard let interfaceName = CWWiFiClient.shared().interface()?.interfaceName,
                  let hosts = LocalIPv4Subnet.hosts(interfaceName: interfaceName) else {
                lanCameraScanInProgress = false
                lanCameraScanDetail = "Could not determine this Mac’s Wi-Fi subnet. Confirm both devices are on the same LAN."
                return
            }
            let candidates = await LANHostScanner.scanTCPPort(hosts: hosts, port: 7001)
            lanCameraCandidates = candidates
            lanCameraScanInProgress = false
            if candidates.isEmpty {
                lanCameraScanDetail = "No TCP 7001 listener found on this subnet. The accepted join reply does not prove the Pocket joined; check its Wi-Fi screen/router client list and try again."
            } else {
                lanCameraScanDetail = "Found TCP 7001 listener(s). This does not identify them as the Pocket; select the camera’s address before opening a video session."
            }
        }
    }

    /// Opens an explicit operator-selected LAN candidate and requests one
    /// Pocket-family live preview. The TCP-port scan itself never sends DUML.
    public func startLivePreview() {
        livePreviewDiagnostics = LivePreviewDiagnostics()
        guard canStartLivePreview else { return }
        let host = selectedLanCameraHost
        let identifier = loadOrCreatePairingIdentifier()
        let pairing: Pocket3PairingCommand
        do {
            pairing = try Pocket3PairingCommand(
                identifier: identifier,
                pairingToken: Pocket4PairingProfile.pairingToken,
                messageID: UInt16.random(in: .min ... .max)
            )
        } catch {
            livePreviewStatus = "Could not prepare LAN session: \(error.localizedDescription)"
            return
        }

        let session = DUMLDatalinkSession(host: host)
        livePreviewSession = session
        livePreviewFrame = nil
        livePreviewDatagramCount = 0
        livePreviewStatus = "Opening TCP 7001 / UDP 9004 session to \(host)…"

        let baseSequence = UInt16.random(in: 0...8_191) &* 8
        livePreviewTask = Task { [weak self] in
            guard let self else { return }
            var reassembler = PocketLiveViewFragmentReassembler()
            let windows = LivePreviewAckWindows(baseSequence: baseSequence)
            var handshakeAccepted = false
            var started = false
            var keepaliveTask: Task<Void, Never>?
            var ackTask: Task<Void, Never>?

            defer {
                keepaliveTask?.cancel()
                ackTask?.cancel()
                livePreviewTask = nil
                livePreviewAckTask = nil
            }

            do {
                try await session.open(
                    tcpPairingPoke: pairing.encoded(),
                    baseSequence: baseSequence
                )
                livePreviewStatus = "Waiting for UDP session acknowledgement…"

                while !Task.isCancelled {
                    let datagram = try await session.receiveDatagram()
                    let header = try DUMLDatalinkCodec.decodeHeader(from: datagram)
                    livePreviewDatagramCount += 1

                    if header.packetType == DUMLDatalinkCodec.PacketType.handshake.rawValue {
                        livePreviewDiagnostics.handshakePackets += 1
                        if !handshakeAccepted {
                            handshakeAccepted = true
                            let initialWindows = await windows.snapshot()
                            try await session.sendWindowAck(
                                videoSequence: initialWindows.video,
                                ackedDataSequence: initialWindows.ackedData,
                                extraSequence: initialWindows.extra
                            )
                            ackTask = startLivePreviewAckPump(session: session, windows: windows)
                            livePreviewStatus = "UDP session acknowledged; waiting for initial telemetry window…"
                        }
                    } else if header.packetType == DUMLDatalinkCodec.PacketType.telemetry.rawValue {
                        livePreviewDiagnostics.telemetryPackets += 1
                        await windows.observeTelemetry(datagram)
                    } else if header.packetType == DUMLDatalinkCodec.PacketType.ackedData.rawValue {
                        livePreviewDiagnostics.ackedDataPackets += 1
                        await windows.observeAckedData(sequence: header.sequence)
                    } else if header.packetType == DUMLDatalinkCodec.PacketType.video.rawValue {
                        livePreviewDiagnostics.videoPackets += 1
                        livePreviewDiagnostics.latestVideoSequence = header.sequence
                        await windows.observeVideo(sequence: header.sequence)
                    } else {
                        livePreviewDiagnostics.otherPackets += 1
                    }

                    if handshakeAccepted, !started,
                       header.packetType == DUMLDatalinkCodec.PacketType.telemetry.rawValue,
                       datagram.count >= 34 {
                        let seed = try await session.seedClientSequence(fromTelemetryDatagram: datagram)
                        livePreviewDiagnostics.telemetryCursor = seed.telemetryCursor
                        livePreviewDiagnostics.firstClientCommandSequence = seed.firstClientSequence
                        try await sendInitialLiveViewCommands(over: session)
                        started = true
                        livePreviewStatus = "Session ready; requesting live preview from \(host)…"
                        keepaliveTask = startLivePreviewKeepalive(session: session)
                    }

                    guard header.packetType == DUMLDatalinkCodec.PacketType.video.rawValue else {
                        continue
                    }

                    switch try reassembler.append(LiveViewFragment(rawBytes: datagram)) {
                    case .needMoreData:
                        livePreviewDiagnostics.videoFragmentsNeedingMoreData += 1
                    case let .frame(encodedFrame):
                        livePreviewDiagnostics.completedVideoAccessUnits += 1
                        let decoded = try await livePreviewDecoder.decode(encodedFrame)
                        if let latest = decoded.last {
                            livePreviewFrame = latest
                            livePreviewStatus = "Live video · \(CVPixelBufferGetWidth(latest.pixelBuffer))×\(CVPixelBufferGetHeight(latest.pixelBuffer)) · \(livePreviewDatagramCount) UDP packets"
                        }
                    case let .unsupported(reason):
                        livePreviewLogger.error("Live view framing unsupported: \(reason, privacy: .public)")
                        livePreviewStatus = "Video packet framing not recognized: \(reason)"
                    }
                }
            } catch is CancellationError {
                livePreviewStatus = livePreviewFrame == nil ? "Preview stopped" : "Preview stopped; last frame retained"
            } catch {
                livePreviewLogger.error("Live view stopped: \(error.localizedDescription, privacy: .public)")
                livePreviewStatus = "Preview failed: \(error.localizedDescription)"
            }

            await session.close()
            await livePreviewDecoder.reset()
            livePreviewSession = nil
        }
    }

    public func stopLivePreview() {
        livePreviewTask?.cancel()
        livePreviewAckTask?.cancel()
        livePreviewAckTask = nil
        livePreviewFrame = nil
        livePreviewDiagnostics = LivePreviewDiagnostics()
        guard let session = livePreviewSession else {
            livePreviewStatus = "Preview stopped"
            return
        }
        Task {
            await session.close()
            await livePreviewDecoder.reset()
            livePreviewSession = nil
            livePreviewStatus = "Preview stopped"
        }
    }

    private func sendInitialLiveViewCommands(over session: DUMLDatalinkSession) async throws {
        let codec = DUMLBLECodec()
        let registration = PocketLiveViewProfile.appDeviceInfoRegistration(messageID: freshLiveViewMessageID())
        let presence = PocketLiveViewProfile.appPresence(messageID: freshLiveViewMessageID())
        let liveEntry = PocketLiveViewProfile.liveEntryHint(messageID: freshLiveViewMessageID())
        let preview = PocketLiveViewProfile.enablePreview(messageID: freshLiveViewMessageID())

        for packet in [registration, presence] {
            do {
                let sequence = try await session.sendCommand(dumlFrame: codec.encode(packet: packet))
                livePreviewDiagnostics.startupCommandSends.append(LivePreviewCommandSendDiagnostic(
                    cmdSet: packet.cmdSet,
                    cmdID: packet.cmdID,
                    sequence: sequence,
                    sendCompleted: true
                ))
            } catch {
                livePreviewDiagnostics.startupCommandSends.append(LivePreviewCommandSendDiagnostic(
                    cmdSet: packet.cmdSet,
                    cmdID: packet.cmdID,
                    sequence: nil,
                    sendCompleted: false
                ))
                throw error
            }
        }

        for index in PocketLiveViewProfile.statusSubscriptionKeys.indices {
            guard let packet = PocketLiveViewProfile.statusSubscription(
                messageID: freshLiveViewMessageID(),
                index: index
            ) else { continue }
            do {
                _ = try await session.sendCommand(dumlFrame: codec.encode(packet: packet))
                livePreviewDiagnostics.statusSubscriptionsSent += 1
            } catch {
                throw error
            }
        }

        for packet in [liveEntry, preview] {
            do {
                let sequence = try await session.sendCommand(dumlFrame: codec.encode(packet: packet))
                livePreviewDiagnostics.startupCommandSends.append(LivePreviewCommandSendDiagnostic(
                    cmdSet: packet.cmdSet,
                    cmdID: packet.cmdID,
                    sequence: sequence,
                    sendCompleted: true
                ))
            } catch {
                livePreviewDiagnostics.startupCommandSends.append(LivePreviewCommandSendDiagnostic(
                    cmdSet: packet.cmdSet,
                    cmdID: packet.cmdID,
                    sequence: nil,
                    sendCompleted: false
                ))
                throw error
            }
        }
        livePreviewLogger.info("Sent startup sequence 00/81, 00/88, 17 x 00/99, 02/68, 09/A8; local send completion is not camera acknowledgement")
    }

    private func startLivePreviewKeepalive(session: DUMLDatalinkSession) -> Task<Void, Never> {
        Task { [weak self] in
            guard let self else { return }
            let codec = DUMLBLECodec()
            while !Task.isCancelled {
                do {
                    let presence = PocketLiveViewProfile.appPresence(messageID: freshLiveViewMessageID())
                    _ = try await session.sendCommand(dumlFrame: codec.encode(packet: presence))
                    try await Task.sleep(for: .seconds(1))
                } catch is CancellationError {
                    return
                } catch {
                    livePreviewStatus = "Live session keepalive failed: \(error.localizedDescription)"
                    return
                }
            }
        }
    }

    private func startLivePreviewAckPump(
        session: DUMLDatalinkSession,
        windows: LivePreviewAckWindows
    ) -> Task<Void, Never> {
        let task = Task { [weak self] in
            guard let self else { return }
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: .milliseconds(25))
                    let current = await windows.snapshot()
                    try await session.sendWindowAck(
                        videoSequence: current.video,
                        ackedDataSequence: current.ackedData,
                        extraSequence: current.extra
                    )
                } catch is CancellationError {
                    return
                } catch {
                    livePreviewStatus = "Live session acknowledgement failed: \(error.localizedDescription)"
                    return
                }
            }
        }
        livePreviewAckTask = task
        return task
    }

    private func freshLiveViewMessageID() -> UInt16 {
        defer { stationMessageIDCounter &+= 1 }
        return stationMessageIDCounter
    }

    public func startDiscovery() {
        errorMessage = nil
        status = .discovering
        discovery.start()
    }

    public func stopDiscovery() {
        discovery.stop()
        if devices.isEmpty {
            status = .noCamera
        }
    }

    public func select(device: DiscoveredBluetoothDevice) {
        guard device.classification != .unknown else { return }
        selectedDeviceIdentifier = device.id
        if status == .noCamera || status == .discovering {
            status = .cameraFound
        }
    }

    public func connectSelectedDevice() {
        guard !connectionAttemptInProgress else { return }

        guard let selectedDeviceIdentifier else {
            errorMessage = "Select a discovered device first."
            status = .error
            return
        }

        guard devices.contains(where: { $0.id == selectedDeviceIdentifier }) else {
            errorMessage = "The selected device is no longer in the discovery result."
            status = .error
            return
        }

        guard devices.first(where: { $0.id == selectedDeviceIdentifier })?.classification != .unknown else {
            errorMessage = "A generic Bluetooth advertisement is not enough to connect."
            status = .error
            return
        }

        guard let peripheral = discovery.peripheral(for: selectedDeviceIdentifier) else {
            errorMessage = "The exact CoreBluetooth peripheral is no longer available."
            status = .error
            return
        }

        connectionAttemptInProgress = true
        pairingState = .idle
        pairingDetail = ""
        discovery.stop()
        status = .connecting
        errorMessage = nil

        let transport = BLETransport(
            configuration: .pocket3Default,
            targetIdentifier: selectedDeviceIdentifier
        )
        guard transport.attach(peripheral: peripheral) else {
            connectionAttemptInProgress = false
            errorMessage = "The selected CoreBluetooth peripheral could not be attached."
            status = .error
            return
        }
        let selectedDevice = devices.first { $0.id == selectedDeviceIdentifier }
        let model: PocketModel = selectedDevice?.classification == .confirmed
            ? .pocket3
            : .unknown
        let device = PocketDevice(
            identifier: selectedDeviceIdentifier,
            model: model,
            capabilities: .unknown,
            transport: transport,
            codec: DUMLBLECodec()
        )

        Task { [weak self] in
            guard let self else { return }
            await registry.add(device)
            do {
                try await device.connect()
                pairingLogger.info("FFF4 notify enabled=true error=nil (BLETransport.connect returned only after the successful state callback)")
                connectionAttemptInProgress = false
                status = .connected
            } catch {
                connectionAttemptInProgress = false
                status = .error
                errorMessage = error.localizedDescription
            }
        }
    }

    public func disconnect() {
        guard let selectedDeviceIdentifier else {
            status = .noCamera
            return
        }

        Task { [weak self] in
            guard let self,
                  let device = await registry.device(identifier: selectedDeviceIdentifier) else {
                return
            }
            await device.disconnect()
            status = .cameraFound
        }
    }

    public func sendPlaceholderControl(_ intent: CameraControlIntent) {
        guard status == .connected else {
            errorMessage = "Camera controls are available only while connected."
            return
        }

        Task { [weak self] in
            guard let self else { return }
            do {
                try await self.unconfiguredControlClient.send(intent)
            } catch {
                self.errorMessage = error.localizedDescription
            }
        }
    }

    /// Typed next-step API for an explicit caller-provided pairing command.
    /// No pairingToken is stored, guessed, or sent automatically by connect.
    public func sendPairingCommand(
        identifier: String,
        pairingToken: String,
        messageID: UInt16
    ) {
        guard status == .connected else {
            errorMessage = "Connect a Pocket device before sending a pairing command."
            return
        }
        guard let selectedDeviceIdentifier else {
            errorMessage = "Connect a selected device before sending a pairing command."
            return
        }

        let command: Pocket3PairingCommand
        do {
            command = try Pocket3PairingCommand(
                identifier: identifier,
                pairingToken: pairingToken,
                messageID: messageID
            )
        } catch {
            errorMessage = error.localizedDescription
            return
        }

        Task { [weak self] in
            guard let self,
                  let device = await registry.device(identifier: selectedDeviceIdentifier) else {
                return
            }
            do {
                try await device.send(pairingCommand: command)
            } catch {
                self.errorMessage = error.localizedDescription
            }
        }
    }

    /// Runs the single Pocket 4 BLE pairing validation transaction. This does
    /// not issue provisioning, LAN, preview, or camera-control commands.
    public func pairSelectedPocket4() {
        guard status == .connected, let selectedDeviceIdentifier else {
            pairingState = .failed
            pairingDetail = "Connect the selected Pocket 4 first."
            return
        }
        guard !pairingInProgress else { return }

        let identifier = loadOrCreatePairingIdentifier()
        let messageID = UInt16.random(in: .min ... .max)
        let command: Pocket3PairingCommand
        do {
            command = try Pocket3PairingCommand(
                identifier: identifier,
                pairingToken: Pocket4PairingProfile.pairingToken,
                messageID: messageID
            )
        } catch {
            pairingState = .failed
            pairingDetail = "Pairing frame could not be constructed: \(error.localizedDescription)"
            return
        }

        pairingInProgress = true
        activePairingMessageID = messageID
        pairingState = .arming
        pairingDetail = "Waiting for the FFF4 arm write completion."
        errorMessage = nil

        Task { [weak self] in
            guard let self else { return }
            guard let device = await registry.device(identifier: selectedDeviceIdentifier) else {
                finishPairing(state: .failed, detail: "The connected Pocket device session could not be found.")
                return
            }
            startPairingTimeout(for: device, messageID: messageID)
            do {
                // connect() completes only after didUpdateNotificationStateFor
                // confirmed FFF4 isNotifying == true.
                try await device.armPairing()
                pairingLogger.info("FFF4 arm TX=01 00 write=withResponse completion=success")

                let encodedFrame = try command.encoded()
                try self.validatePairingTXFrame(encodedFrame, command: command)
                pairingLogger.info("\(self.txSummary(encodedFrame, command: command), privacy: .public)")

                // Start draining FFF4 before sending 07/45 so an immediate
                // Pocket reply cannot overflow the transport's notification queue.
                var receiveTask: Task<DUMLBLEPacket, Error>? = Task {
                    try await device.receiveDUMLBLEPacket()
                }
                pairingState = .sending
                try await device.send(pairingCommand: command)
                pairingState = .waiting
                pairingDetail = "FFF4 notifications are being read; waiting for the matching 07/45 reply."

                while pairingInProgress {
                    guard let currentReceiveTask = receiveTask else {
                        throw PocketDeviceError.protocolUnavailable(reason: "Pairing RX reader was not active.")
                    }
                    let packet = try await currentReceiveTask.value
                    receiveTask = nil
                    logReceivedPairingFrame(packet)

                    if packet.cmdSet == Pocket3BLEProfile.pairingCommandSet,
                       packet.cmdID == Pocket3BLEProfile.pairingCommandID {
                        guard packet.messageID == messageID,
                              packet.target == Pocket3BLEProfile.pairingResponseTarget else {
                            pairingLogger.info("Ignoring uncorrelated 07/45 frame messageID=\(packet.messageID, privacy: .public) target=\(packet.target, privacy: .public)")
                            receiveTask = Task { try await device.receiveDUMLBLEPacket() }
                            continue
                        }
                        switch Pocket3PairingResponseClassifier.classify(packet) {
                        case .alreadyPaired:
                            finishPairing(
                                state: .paired,
                                detail: "Matching 07/45 response payload 00 01; Pocket reports this client is already paired."
                            )
                            return
                        case .approvalRequired:
                            pairingState = .approvalRequired
                            pairingDetail = "Pocket 4 requested on-device approval. Approve it now; listening for 07/46."
                            pairingLogger.notice("Pocket 4 requires approval on its display")
                        case .approvalRequest:
                            // The request ACK is handled by the branch below.
                            break
                        case let .unrecognized(payload):
                            finishPairing(
                                state: .failed,
                                detail: "Matching 07/45 had an unexpected payload (\(hex(payload))). No further command was sent."
                            )
                            return
                        }
                        receiveTask = Task { try await device.receiveDUMLBLEPacket() }
                        continue
                    }

                    if packet.cmdSet == Pocket3BLEProfile.pairingCommandSet,
                       packet.cmdID == Pocket3BLEProfile.pairingApprovalRequestCommandID,
                       packet.target == Pocket3BLEProfile.pairingResponseTarget {
                        guard pairingState == .approvalRequired else {
                            pairingLogger.info("Ignoring 07/46 outside the approval-required state")
                            receiveTask = Task { try await device.receiveDUMLBLEPacket() }
                            continue
                        }
                        let acknowledgement = Pocket4PairingProfile.approvalAcknowledgement(
                            messageID: packet.messageID
                        )
                        let ackBytes = try DUMLBLECodec().encode(packet: acknowledgement)
                        try self.validateFrame(ackBytes, expected: acknowledgement)
                        pairingLogger.info("\(self.ackSummary(ackBytes, packet: acknowledgement), privacy: .public)")
                        try await device.send(packet: acknowledgement)
                        finishPairing(
                            state: .paired,
                            detail: "Pocket 4 sent 07/46; the reference-backed response ACK was queued. Pairing approval flow observed."
                        )
                        return
                    }

                    receiveTask = Task { try await device.receiveDUMLBLEPacket() }
                }
            } catch {
                guard pairingInProgress else { return }
                pairingLogger.error("Pairing stopped: \(error.localizedDescription, privacy: .public)")
                await device.disconnect()
                finishPairing(state: .failed, detail: "Pairing stopped: \(error.localizedDescription). No fallback command was sent.")
            }
        }
    }

    /// Attempts to use the Mac's active Wi-Fi credentials. This is always
    /// user-triggered; lookup failures reveal the manual entry fallback.
    public func provisionWiFiStationUsingMacWiFi() {
        guard canUseMacWiFiForStationSetup,
              let deviceIdentifier = selectedDeviceIdentifier else {
            return
        }

        let operationID = UUID()
        activeStationSetupID = operationID
        activeStationCredentialSource = .macWiFi
        activeStationSSID = nil
        wifiStationSetupInProgress = true
        showsManualWiFiFallback = false
        wifiPassword = ""
        wifiStationSetupState = .lookingUpMacWiFi
        wifiStationSetupDetail = "Reading the current Wi-Fi name and its saved Keychain password."
        errorMessage = nil

        Task { [weak self] in
            guard let self else { return }
            let result = await macWiFiCredentialProvider.lookupCurrentNetwork()
            guard activeStationSetupID == operationID else { return }

            switch result {
            case let .credentials(credentials):
                activeStationSSID = credentials.ssid
                beginStationProvisioning(
                    ssid: credentials.ssid,
                    password: credentials.password,
                    credentialSource: .macWiFi,
                    deviceIdentifier: deviceIdentifier,
                    operationID: operationID
                )
            case let .unavailable(failure):
                if let ssid = failure.ssid {
                    wifiSSID = ssid
                }
                activeStationSetupID = nil
                activeStationCredentialSource = nil
                activeStationSSID = nil
                wifiStationSetupInProgress = false
                wifiStationSetupState = .manualFallbackRequired
                wifiStationSetupDetail = failure.detail
                showsManualWiFiFallback = true
            }
        }
    }

    /// Submits values only after manual fallback is visible and the user clicks.
    public func provisionWiFiStationManually() {
        guard canProvisionWiFiStationManually,
              let deviceIdentifier = selectedDeviceIdentifier,
              !wifiSSID.isEmpty,
              !wifiPassword.isEmpty else {
            return
        }

        let ssid = wifiSSID
        let password = wifiPassword
        wifiPassword = ""
        let operationID = UUID()
        activeStationSetupID = operationID
        activeStationCredentialSource = .manual
        activeStationSSID = ssid
        wifiStationSetupInProgress = true
        wifiStationSetupState = .readingCurrentMode
        wifiStationSetupDetail = "Checking the camera’s current Wi-Fi mode. Pocket 4 regular behavior is experimental."
        errorMessage = nil

        beginStationProvisioning(
            ssid: ssid,
            password: password,
            credentialSource: .manual,
            deviceIdentifier: deviceIdentifier,
            operationID: operationID
        )
    }

    private func beginStationProvisioning(
        ssid: String,
        password: String,
        credentialSource: StationCredentialSource,
        deviceIdentifier: UUID,
        operationID: UUID
    ) {
        let credentialLease = StationCredentialLease(ssid: ssid, password: password)
        Task { [weak self] in
            defer { credentialLease.clear() }
            guard let self else { return }
            guard activeStationSetupID == operationID else { return }
            guard let device = await registry.device(identifier: deviceIdentifier) else {
                finishStationSetup(
                    state: .failed,
                    detail: "The connected camera session could not be found. Reconnect and confirm app pairing before retrying.",
                    operationID: operationID,
                    credentialSource: credentialSource,
                    suggestedSSID: ssid,
                    showManualFallback: true
                )
                return
            }

            startStationSetupTimeout(for: device, operationID: operationID)
            do {
                wifiStationSetupState = .readingCurrentMode
                wifiStationSetupDetail = "Reading the camera’s current Wi-Fi role. Pocket 4 regular behavior is experimental."
                let roleRequest = Pocket4StationWiFiProfile.readRole(messageID: freshStationMessageID())
                try await device.send(packet: roleRequest)
                let roleReply = try await receiveStationResponse(
                    from: device,
                    commandID: Pocket4StationWiFiProfile.readRoleCommandID,
                    messageID: roleRequest.messageID
                )

                switch Pocket4StationWiFiProfile.classifyRoleResponse(
                    roleReply,
                    messageID: roleRequest.messageID
                ) {
                case .station:
                    break
                case .accessPoint:
                    wifiStationSetupState = .switching
                    wifiStationSetupDetail = "Camera reports AP mode; requesting STA mode."
                    let switchRequest = Pocket4StationWiFiProfile.switchToStation(
                        messageID: freshStationMessageID()
                    )
                    try await device.send(packet: switchRequest)
                    let switchReply = try await receiveStationResponse(
                        from: device,
                        commandID: Pocket4StationWiFiProfile.switchToStationCommandID,
                        messageID: switchRequest.messageID
                    )
                    guard Pocket4StationWiFiProfile.classifySwitchResponse(
                        switchReply,
                        messageID: switchRequest.messageID
                    ) == .accepted else {
                        finishStationSetup(
                            state: .failed,
                            detail: "The camera did not confirm STA mode. The join request was not sent.",
                            operationID: operationID,
                            credentialSource: credentialSource,
                            suggestedSSID: ssid,
                            showManualFallback: true
                        )
                        return
                    }

                    wifiStationSetupState = .verifying
                    wifiStationSetupDetail = "Checking that the camera now reports STA mode."
                    let verifyRequest = Pocket4StationWiFiProfile.readRole(
                        messageID: freshStationMessageID()
                    )
                    try await device.send(packet: verifyRequest)
                    let verifyReply = try await receiveStationResponse(
                        from: device,
                        commandID: Pocket4StationWiFiProfile.readRoleCommandID,
                        messageID: verifyRequest.messageID
                    )
                    guard Pocket4StationWiFiProfile.classifyRoleResponse(
                        verifyReply,
                        messageID: verifyRequest.messageID
                    ) == .station else {
                        finishStationSetup(
                            state: .failed,
                            detail: "STA mode was not confirmed by readback. The join request was not sent.",
                            operationID: operationID,
                            credentialSource: credentialSource,
                            suggestedSSID: ssid,
                            showManualFallback: true
                        )
                        return
                    }

                    wifiStationSetupState = .waitingTenSeconds
                    wifiStationSetupDetail = "STA readback succeeded. Waiting 10 seconds before the join request."
                    try await Task.sleep(for: .seconds(10))
                case .malformed:
                    finishStationSetup(
                        state: .failed,
                        detail: "The camera’s current Wi-Fi role reply was unknown. No mode change or join request was sent.",
                        operationID: operationID,
                        credentialSource: credentialSource,
                        suggestedSSID: ssid,
                        showManualFallback: true
                    )
                    return
                case .unrelated, .accepted, .rejected:
                    finishStationSetup(
                        state: .failed,
                        detail: "The camera’s Wi-Fi role could not be classified. No mode change or join request was sent.",
                        operationID: operationID,
                        credentialSource: credentialSource,
                        suggestedSSID: ssid,
                        showManualFallback: true
                    )
                    return
                }

                wifiStationSetupState = .joining
                wifiStationSetupDetail = "Sending the Wi-Fi join request."
                var joinRequest = try credentialLease.makeJoinPacket(
                    messageID: freshStationMessageID()
                )
                try await device.send(packet: joinRequest)
                let joinMessageID = joinRequest.messageID
                joinRequest = DUMLBLEPacket(
                    target: Pocket4StationWiFiProfile.outgoingTarget,
                    messageID: joinMessageID,
                    flags: Pocket4StationWiFiProfile.flags,
                    cmdSet: Pocket4StationWiFiProfile.commandSet,
                    cmdID: Pocket4StationWiFiProfile.joinStationCommandID
                )
                let joinReply = try await receiveStationResponse(
                    from: device,
                    commandID: Pocket4StationWiFiProfile.joinStationCommandID,
                    messageID: joinMessageID
                )
                guard Pocket4StationWiFiProfile.classifyJoinResponse(
                    joinReply,
                    messageID: joinMessageID
                ) == .accepted else {
                    finishStationSetup(
                        state: .failed,
                        detail: "The camera did not accept the join request. Confirm the network details and explicitly retry.",
                        operationID: operationID,
                        credentialSource: credentialSource,
                        suggestedSSID: ssid,
                        showManualFallback: true
                    )
                    return
                }

                finishStationSetup(
                    state: .joinedAccepted,
                    detail: "Camera accepted join request; LAN connectivity not verified.",
                    operationID: operationID,
                    credentialSource: credentialSource,
                    suggestedSSID: nil,
                    showManualFallback: false
                )
            } catch {
                finishStationSetup(
                    state: .failed,
                    detail: "BLE station setup ended before a correlated reply arrived. Check the camera’s Wi-Fi mode and explicitly retry if appropriate.",
                    operationID: operationID,
                    credentialSource: credentialSource,
                    suggestedSSID: ssid,
                    showManualFallback: true
                )
            }
        }
    }

    private func receiveStationResponse(
        from device: PocketDevice,
        commandID: UInt8,
        messageID: UInt16
    ) async throws -> DUMLBLEPacket {
        while true {
            let packet = try await device.receiveDUMLBLEPacket()
            guard packet.target == Pocket4StationWiFiProfile.responseTarget,
                  packet.messageID == messageID,
                  packet.cmdSet == Pocket4StationWiFiProfile.commandSet,
                  packet.cmdID == commandID else {
                continue
            }
            return packet
        }
    }

    private func startStationSetupTimeout(for device: PocketDevice, operationID: UUID) {
        stationSetupTimeoutTask?.cancel()
        stationSetupTimeoutTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .seconds(60))
            } catch {
                return
            }
            guard let self, activeStationSetupID == operationID else { return }

            let credentialSource = activeStationCredentialSource ?? .manual
            let suggestedSSID = credentialSource == .macWiFi ? activeStationSSID : nil
            stationSetupTimeoutTask = nil
            activeStationSetupID = nil
            activeStationCredentialSource = nil
            activeStationSSID = nil
            wifiStationSetupInProgress = false
            wifiStationSetupState = .timedOut
            wifiStationSetupDetail = "Station setup timed out after 60 seconds. BLE was disconnected to cancel a pending notification read; reconnect and confirm pairing before retrying."
            if let suggestedSSID {
                wifiSSID = suggestedSSID
            }
            showsManualWiFiFallback = true
            status = .cameraFound
            await device.disconnect()
        }
    }

    private func finishStationSetup(
        state: WiFiStationSetupState,
        detail: String,
        operationID: UUID,
        credentialSource: StationCredentialSource,
        suggestedSSID: String?,
        showManualFallback: Bool
    ) {
        guard activeStationSetupID == operationID else { return }
        stationSetupTimeoutTask?.cancel()
        stationSetupTimeoutTask = nil
        activeStationSetupID = nil
        activeStationCredentialSource = nil
        activeStationSSID = nil
        wifiStationSetupInProgress = false
        wifiStationSetupState = state
        wifiStationSetupDetail = detail
        if let suggestedSSID,
           credentialSource == .macWiFi || showManualFallback {
            wifiSSID = suggestedSSID
        }
        showsManualWiFiFallback = showManualFallback
    }

    private func freshStationMessageID() -> UInt16 {
        defer { stationMessageIDCounter &+= 1 }
        return stationMessageIDCounter
    }

    private func loadOrCreatePairingIdentifier() -> String {
        let key = "PocketBridge.Pocket4.pairingClientIdentifier.v1"
        if let saved = UserDefaults.standard.string(forKey: key),
           saved.utf8.count == 32,
           saved.allSatisfy({ $0.isHexDigit }) {
            return saved
        }
        let generated = UUID().uuidString
            .replacingOccurrences(of: "-", with: "")
            .lowercased()
        UserDefaults.standard.set(generated, forKey: key)
        return generated
    }

    private func startPairingTimeout(for device: PocketDevice, messageID: UInt16) {
        pairingTimeoutTask?.cancel()
        pairingTimeoutTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .seconds(90))
            } catch {
                return
            }
            guard let self, pairingInProgress, activePairingMessageID == messageID else { return }
            await device.disconnect()
            status = .cameraFound
            pairingInProgress = false
            pairingState = .timedOut
            pairingDetail = "No matching pairing response or approval flow arrived within 90 seconds. BLE session closed."
            activePairingMessageID = nil
        }
    }

    private func finishPairing(state: PairingValidationState, detail: String) {
        pairingTimeoutTask?.cancel()
        pairingTimeoutTask = nil
        pairingInProgress = false
        activePairingMessageID = nil
        pairingState = state
        pairingDetail = detail
    }

    private func validatePairingTXFrame(
        _ bytes: Data,
        command: Pocket3PairingCommand
    ) throws {
        guard bytes.first == 0x55,
              bytes.count == Pocket3BLEProfile.minimumFrameLength + 1 + 32 + 1 + command.pairingToken.utf8.count else {
            throw ProtocolCodecError.invalidInput(reason: "The encoded 07/45 frame has an unexpected length or SOF.")
        }
        let packet = try DUMLBLECodec().decodePacket(rawBytes: bytes)
        guard packet == command.packet,
              packet.cmdSet == 0x07,
              packet.cmdID == 0x45,
              packet.target == Pocket3BLEProfile.pairingTarget,
              packet.flags == Pocket3BLEProfile.pairingFlags else {
            throw ProtocolCodecError.invalidInput(reason: "The 07/45 frame metadata did not match the verified pairing profile.")
        }
    }

    private func validateFrame(_ bytes: Data, expected: DUMLBLEPacket) throws {
        let decoded = try DUMLBLECodec().decodePacket(rawBytes: bytes)
        guard decoded == expected else {
            throw ProtocolCodecError.invalidInput(reason: "The encoded pairing ACK did not match its verified fields.")
        }
    }

    private func txSummary(_ bytes: Data, command: Pocket3PairingCommand) -> String {
        "TX timestamp=\(ISO8601DateFormatter().string(from: .now)) len=\(bytes.count) SOF=55 totalLength=\(bytes.count) messageID=\(String(format: "%04X", command.messageID)) messageIDBytes=\(String(format: "%02X %02X", bytes[6], bytes[7])) sender=02 receiver=07 target=0702 flags=\(String(format: "%02X", command.packet.flags)) cmd=07/45 payloadLen=\(command.packet.payload.count) CRC8=\(String(format: "%02X", bytes[3]))(valid) CRC16=\(String(format: "%02X %02X", bytes[bytes.count - 2], bytes[bytes.count - 1]))(valid) identifier=<redacted:\(command.identifier.utf8.count) chars> pairingToken=<redacted:\(command.pairingToken.utf8.count) chars>"
    }

    private func ackSummary(_ bytes: Data, packet: DUMLBLEPacket) -> String {
        "TX timestamp=\(ISO8601DateFormatter().string(from: .now)) len=\(bytes.count) SOF=55 totalLength=\(bytes.count) messageID=\(String(format: "%04X", packet.messageID)) messageIDBytes=\(String(format: "%02X %02X", bytes[6], bytes[7])) sender=02 receiver=07 target=0702 flags=\(String(format: "%02X", packet.flags)) cmd=07/46 payload=00 CRC8=\(String(format: "%02X", bytes[3]))(valid) CRC16=\(String(format: "%02X %02X", bytes[bytes.count - 2], bytes[bytes.count - 1]))(valid)"
    }

    private func logReceivedPairingFrame(_ packet: DUMLBLEPacket) {
        let payload = packet.cmdID == Pocket3BLEProfile.pairingApprovalRequestCommandID
            ? "<redacted:\(packet.payload.count) bytes>"
            : hex(packet.payload)
        pairingLogger.info("RX timestamp=\(ISO8601DateFormatter().string(from: .now), privacy: .public) messageID=\(String(format: "%04X", packet.messageID), privacy: .public) sender=\(String(format: "%02X", packet.target & 0x00FF), privacy: .public) receiver=\(String(format: "%02X", packet.target >> 8), privacy: .public) target=\(String(format: "%04X", packet.target), privacy: .public) flags=\(String(format: "%02X", packet.flags), privacy: .public) cmd=\(String(format: "%02X/%02X", packet.cmdSet, packet.cmdID), privacy: .public) payload=\(payload, privacy: .public) CRC8=valid CRC16=valid")
    }

    private func hex(_ data: Data) -> String {
        data.map { String(format: "%02X", $0) }.joined(separator: " ")
    }

    private func applyDiscovery(
        state: BluetoothDiscoveryState,
        devices: [DiscoveredBluetoothDevice]
    ) {
        self.devices = devices
        guard !connectionAttemptInProgress, status != .connected else { return }

        switch state {
        case .idle:
            status = devices.isEmpty ? .noCamera : .cameraFound
        case .discovering:
            status = .discovering
        case .found:
            status = devices.isEmpty ? .discovering : .cameraFound
        case let .unavailable(reason), let .failed(reason):
            status = .error
            errorMessage = reason
        }
    }
}

private enum LocalIPv4Subnet {
    static func hosts(interfaceName: String) -> [String]? {
        var firstInterface: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&firstInterface) == 0, let firstInterface else { return nil }
        defer { freeifaddrs(firstInterface) }

        var current: UnsafeMutablePointer<ifaddrs>? = firstInterface
        while let interface = current?.pointee {
            current = interface.ifa_next
            guard String(cString: interface.ifa_name) == interfaceName,
                  let address = interface.ifa_addr,
                  let netmask = interface.ifa_netmask,
                  address.pointee.sa_family == sa_family_t(AF_INET) else {
                continue
            }

            let ipv4 = UnsafeRawPointer(address).assumingMemoryBound(to: sockaddr_in.self).pointee
            let mask = UnsafeRawPointer(netmask).assumingMemoryBound(to: sockaddr_in.self).pointee
            let hostAddress = UInt32(bigEndian: ipv4.sin_addr.s_addr)
            let subnetMask = UInt32(bigEndian: mask.sin_addr.s_addr)
            let network = hostAddress & subnetMask
            let broadcast = network | ~subnetMask
            guard broadcast > network + 1,
                  broadcast - network <= 1024 else {
                return nil
            }

            return (network + 1..<broadcast)
                .filter { $0 != hostAddress }
                .map { value in
                    "\((value >> 24) & 0xFF).\((value >> 16) & 0xFF).\((value >> 8) & 0xFF).\(value & 0xFF)"
                }
        }
        return nil
    }
}

private actor LivePreviewAckWindows {
    private let baseSequence: UInt16
    private var videoSequence: UInt16
    private var ackedDataSequence: UInt16
    private var extraSequence: UInt16
    private var hasVideo = false
    private var hasAckedData = false

    init(baseSequence: UInt16) {
        self.baseSequence = baseSequence
        self.videoSequence = 0
        self.ackedDataSequence = baseSequence
        self.extraSequence = baseSequence
    }

    func observeTelemetry(_ datagram: Data) {
        guard datagram.count >= 34, datagram[6] == 0x01 else { return }
        if !hasVideo { videoSequence = readLE16(datagram, at: 10) }
        if !hasAckedData { ackedDataSequence = readLE16(datagram, at: 18) }
        extraSequence = readLE16(datagram, at: 26)
    }

    func observeVideo(sequence: UInt16) {
        videoSequence = sequence
        hasVideo = true
    }

    func observeAckedData(sequence: UInt16) {
        ackedDataSequence = sequence
        hasAckedData = true
    }

    func snapshot() -> (video: UInt16, ackedData: UInt16, extra: UInt16) {
        (videoSequence, ackedDataSequence, extraSequence)
    }

    private func readLE16(_ data: Data, at index: Int) -> UInt16 {
        UInt16(data[index]) | (UInt16(data[index + 1]) << 8)
    }
}
