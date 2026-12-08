import Foundation
import AppKit
import CoreImage
import CoreVideo
import SwiftUI

import CameraControl
import DeviceDiscovery
import PocketProtocol

@MainActor
struct ContentView: View {
    private static let previewImageContext = CIContext()
    @ObservedObject var model: AppModel
    @State private var selectedResolution = Pocket4LANControlProfile.VideoResolution.p4K
    @State private var selectedFrameRate = Pocket4LANControlProfile.VideoFrameRate.fps30
    @State private var selectedGimbalMode = Pocket4LANControlProfile.GimbalMode.follow
    @State private var selectedGimbalSpeed = Pocket4LANControlProfile.GimbalSpeed.normal
    @State private var isSelectingActiveTrackTarget = false
    @State private var activeTrackSelection: CGRect?
    @State private var selectionStart: CGPoint?

    var body: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Text("PocketBridge")
                        .font(.title)
                    Spacer()
                    Text(model.statusText)
                        .font(.headline)
                }

                HStack(alignment: .top, spacing: 16) {
                    previewPanel
                    controlsPanel
                }

                diagnosticScanPanel
                pairingValidationPanel
                wifiStationSetupPanel
                lanPreviewSetupPanel
                deviceInformationPanel
            }
            .padding(24)
            .frame(minWidth: 760, maxWidth: 1280, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .center)
        }
    }

    private var pairingValidationPanel: some View {
        GroupBox("Pocket 4 BLE Pairing Validation") {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(model.pairingState.rawValue)
                        .font(.headline)
                    Spacer()
                    Button("Begin Pairing Validation") {
                        model.pairSelectedPocket4()
                    }
                    .disabled(!model.canPairSelectedPocket4)
                }
                if !model.pairingDetail.isEmpty {
                    Text(model.pairingDetail)
                        .foregroundStyle(model.pairingState == .failed || model.pairingState == .timedOut ? Color.red : Color.secondary)
                }
                Text("Uses the app's persistent client identifier. Only BLE pairing (07/45 and, if requested, 07/46 ACK) is sent.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var wifiStationSetupPanel: some View {
        GroupBox("Wi-Fi Station Setup (Experimental)") {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(model.wifiStationSetupState.rawValue)
                        .font(.headline)
                    Spacer()
                    Button("Use This Mac’s Wi-Fi") {
                        model.provisionWiFiStationUsingMacWiFi()
                    }
                    .disabled(!model.canUseMacWiFiForStationSetup)
                }

                if !model.wifiStationSetupDetail.isEmpty {
                    Text(model.wifiStationSetupDetail)
                        .foregroundStyle(
                            model.wifiStationSetupState == .failed
                                || model.wifiStationSetupState == .timedOut
                                ? Color.red
                                : Color.secondary
                        )
                }

                Text("This asks the camera to join the Mac’s current network. A successful reply does not verify LAN connectivity or video. Pocket 4 regular behavior is unverified; references cover Pocket 4 Pro and Pocket 3.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text("macOS may request Location Services permission to reveal the current Wi-Fi name. Credentials are not saved.")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                if model.showsManualWiFiFallback {
                    Divider()
                    Text("Manual fallback")
                        .font(.subheadline.weight(.semibold))
                    TextField("Wi-Fi network name (SSID)", text: $model.wifiSSID)
                        .disabled(model.wifiStationSetupInProgress)
                    SecureField("Wi-Fi password", text: $model.wifiPassword)
                        .disabled(model.wifiStationSetupInProgress)
                    Button("Retry with Manual Details") {
                        model.provisionWiFiStationManually()
                    }
                    .disabled(!model.canProvisionWiFiStationManually)
                    .help("Requires an active BLE connection and confirmed app pairing.")
                } else if model.wifiStationSetupState == .idle {
                    Text("Available after BLE connection and confirmed app pairing.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if model.wifiStationSetupState == .joinedAccepted {
                    Text("The camera accepted the join request. Preview still requires the Pocket to actually join the LAN and respond on TCP 7001 / UDP 9004.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var diagnosticScanPanel: some View {
        GroupBox("Bluetooth Diagnostic Scan") {
            HStack(alignment: .top, spacing: 20) {
                diagnosticFact(
                    title: "Authorization",
                    value: model.discoveryDiagnostics.authorizationStatus.rawValue
                )
                diagnosticFact(
                    title: "Central state",
                    value: model.discoveryDiagnostics.centralState.rawValue
                )
                diagnosticFact(
                    title: "Scanning",
                    value: model.discoveryDiagnostics.isScanning ? "Yes" : "No"
                )
                diagnosticFact(
                    title: "Scan requested",
                    value: model.discoveryDiagnostics.scanRequested ? "Yes" : "No"
                )
                diagnosticFact(
                    title: "Callbacks",
                    value: String(model.discoveryDiagnostics.callbackCount)
                )
                diagnosticFact(
                    title: "Merged peripherals",
                    value: String(model.devices.count)
                )
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var lanPreviewSetupPanel: some View {
        GroupBox("LAN Video Preview (Experimental)") {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Button(model.lanCameraScanInProgress ? "Scanning LAN…" : "Find Pocket on This LAN") {
                        model.discoverLanCameraCandidates()
                    }
                    .disabled(!model.canScanForLanCamera)
                    Text("Searches the current Wi-Fi subnet for TCP 7001; no camera command is sent.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if !model.lanCameraScanDetail.isEmpty {
                    Text(model.lanCameraScanDetail)
                        .font(.callout)
                        .foregroundStyle(model.lanCameraCandidates.isEmpty && !model.lanCameraScanInProgress ? Color.secondary : Color.primary)
                } else {
                    Text("The Pocket and this Mac must be on the same LAN. A join response alone does not confirm that.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if !model.lanCameraCandidates.isEmpty {
                    HStack(spacing: 8) {
                        Text("TCP 7001 candidates:")
                        ForEach(model.lanCameraCandidates, id: \.self) { host in
                            Button(host) {
                                model.selectedLanCameraHost = host
                            }
                            .buttonStyle(.bordered)
                            .tint(model.selectedLanCameraHost == host ? .accentColor : .secondary)
                        }
                    }
                }

                HStack {
                    TextField("Pocket LAN IPv4 address", text: $model.selectedLanCameraHost)
                        .frame(maxWidth: 240)
                    Button("Start Live Preview") {
                        model.startLivePreview()
                    }
                    .disabled(!model.canStartLivePreview)
                    Button("Stop Preview") {
                        model.stopLivePreview()
                    }
                    .disabled(!model.isLivePreviewActive)
                }
                Text(model.livePreviewStatus)
                    .font(.callout)
                    .foregroundStyle(model.livePreviewStatus.localizedCaseInsensitiveContains("failed") ? Color.red : Color.secondary)
                if model.livePreviewDatagramCount > 0 {
                    Text("UDP datagrams received: \(model.livePreviewDatagramCount)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text("Packets · handshake \(model.livePreviewDiagnostics.handshakePackets) · telemetry \(model.livePreviewDiagnostics.telemetryPackets) · video \(model.livePreviewDiagnostics.videoPackets) · acked data \(model.livePreviewDiagnostics.ackedDataPackets) · other \(model.livePreviewDiagnostics.otherPackets)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text("Video · fragments awaiting more data \(model.livePreviewDiagnostics.videoFragmentsNeedingMoreData) · complete AUs/frames \(model.livePreviewDiagnostics.completedVideoAccessUnits) · latest sequence \(model.livePreviewDiagnostics.latestVideoSequence.map(String.init) ?? "none")")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if let cursor = model.livePreviewDiagnostics.telemetryCursor,
                       let firstSequence = model.livePreviewDiagnostics.firstClientCommandSequence {
                        Text("Initial telemetry cursor: \(String(format: "%04X", cursor)) → first client command sequence: \(String(format: "%04X", firstSequence))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if !model.livePreviewDiagnostics.startupCommandSends.isEmpty {
                        Text("Local UDP TX (send callback; not camera ACK):")
                            .font(.caption.weight(.medium))
                        ForEach(model.livePreviewDiagnostics.startupCommandSends) { send in
                            Text("\(String(format: "%02X/%02X", send.cmdSet, send.cmdID)) · sequence \(send.sequence.map { String(format: "%04X", $0) } ?? "unknown") · \(send.sendCompleted ? "send completed" : "not completed")")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Text("00/99 status subscriptions · local sends completed: \(model.livePreviewDiagnostics.statusSubscriptionsSent)/\(PocketLiveViewProfile.statusSubscriptionKeys.count)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text("A successful send callback confirms local UDP send completion only; it does not prove the Pocket received or accepted the command.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func diagnosticFact(title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.callout)
        }
    }

    private var previewPanel: some View {
        GroupBox("Preview") {
            VStack(spacing: 10) {
                if let frame = model.livePreviewFrame,
                   let cgImage = Self.previewImageContext.createCGImage(
                       CIImage(cvPixelBuffer: frame.pixelBuffer),
                       from: CGRect(
                           x: 0,
                           y: 0,
                           width: CVPixelBufferGetWidth(frame.pixelBuffer),
                           height: CVPixelBufferGetHeight(frame.pixelBuffer)
                       )
                   ) {
                    Image(nsImage: NSImage(
                        cgImage: cgImage,
                        size: NSSize(width: cgImage.width, height: cgImage.height)
                    ))
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(maxWidth: .infinity, minHeight: 220, maxHeight: 480)
                    .background(Color.black)
                    .overlay {
                        GeometryReader { _ in
                            if let activeTrackSelection {
                                RoundedRectangle(cornerRadius: 4)
                                    .stroke(Color.green, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                                    .frame(width: activeTrackSelection.width, height: activeTrackSelection.height)
                                    .position(x: activeTrackSelection.midX, y: activeTrackSelection.midY)
                            }
                            if isSelectingActiveTrackTarget {
                                Color.clear
                                    .contentShape(Rectangle())
                                    .gesture(
                                        DragGesture(minimumDistance: 2)
                                            .onChanged { value in
                                                if selectionStart == nil { selectionStart = value.startLocation }
                                                guard let selectionStart else { return }
                                                activeTrackSelection = CGRect(
                                                    x: min(selectionStart.x, value.location.x),
                                                    y: min(selectionStart.y, value.location.y),
                                                    width: abs(selectionStart.x - value.location.x),
                                                    height: abs(selectionStart.y - value.location.y)
                                                )
                                            }
                                            .onEnded { _ in selectionStart = nil }
                                    )
                            }
                        }
                    }
                } else {
                    VStack(spacing: 12) {
                        Image(systemName: "video.slash")
                            .font(.system(size: 42))
                        Text("Live preview unavailable")
                            .font(.headline)
                        Text(model.livePreviewStatus == "Not started"
                             ? "Find the Pocket on this LAN, then start preview."
                             : model.livePreviewStatus)
                            .multilineTextAlignment(.center)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, minHeight: 220)
                }

                HStack {
                    Toggle("Select ActiveTrack target", isOn: $isSelectingActiveTrackTarget)
                    Button("Lock target") {}
                        .disabled(true)
                        .help("ActiveTrack's target identifier field is not yet verified; no command is sent.")
                }
                .font(.caption)
                Text(activeTrackSelection == nil
                     ? "ActiveTrack is not yet available: Pocket 4 target-command semantics need verification."
                     : "Target area selected locally only; lock is disabled until the Pocket 4 target-ID field is verified.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private var controlsPanel: some View {
        GroupBox("Camera Controls · Experimental") {
            VStack(alignment: .leading, spacing: 12) {
                Text("Drag to pan / tilt")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                panTiltPad

                HStack {
                    Button("Recenter") { model.recenterGimbal() }
                    Picker("Mode", selection: $selectedGimbalMode) {
                        Text("Follow").tag(Pocket4LANControlProfile.GimbalMode.follow)
                        Text("Tilt Lock").tag(Pocket4LANControlProfile.GimbalMode.tiltLocked)
                        Text("FPV").tag(Pocket4LANControlProfile.GimbalMode.fpv)
                    }
                    .labelsHidden()
                    .onChange(of: selectedGimbalMode) { mode in model.setGimbalMode(mode) }
                }

                Picker("Gimbal speed", selection: $selectedGimbalSpeed) {
                    Text("Slow").tag(Pocket4LANControlProfile.GimbalSpeed.slow)
                    Text("Normal").tag(Pocket4LANControlProfile.GimbalSpeed.normal)
                    Text("Fast").tag(Pocket4LANControlProfile.GimbalSpeed.fast)
                }
                .onChange(of: selectedGimbalSpeed) { speed in model.setGimbalSpeed(speed) }

                Divider()
                Text("Capture")
                    .font(.subheadline.weight(.semibold))
                Button(model.recordingRequestActive ? "Stop Recording" : "Start Recording") {
                    model.setRecordingRequest(!model.recordingRequestActive)
                }

                HStack {
                    Picker("Resolution", selection: $selectedResolution) {
                        Text("1080p").tag(Pocket4LANControlProfile.VideoResolution.p1080)
                        Text("4K").tag(Pocket4LANControlProfile.VideoResolution.p4K)
                    }
                    Picker("FPS", selection: $selectedFrameRate) {
                        Text("24").tag(Pocket4LANControlProfile.VideoFrameRate.fps24)
                        Text("30").tag(Pocket4LANControlProfile.VideoFrameRate.fps30)
                        Text("60").tag(Pocket4LANControlProfile.VideoFrameRate.fps60)
                    }
                }
                Button("Request Video Format") {
                    model.setVideoFormat(resolution: selectedResolution, frameRate: selectedFrameRate)
                }
                Text(model.cameraControlStatus)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text("Requires active live video. Commands use LAN; Pocket 4 acceptance/readback is unverified.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .disabled(!model.canUseLiveCameraControls)
        }
        .frame(width: 300)
    }

    private var panTiltPad: some View {
        GeometryReader { geometry in
            let radius = min(geometry.size.width / 2, 75)
            ZStack {
                Circle().fill(Color.secondary.opacity(0.16))
                Circle().stroke(Color.secondary.opacity(0.45), lineWidth: 1)
                Rectangle().fill(Color.secondary.opacity(0.25)).frame(width: 1)
                Rectangle().fill(Color.secondary.opacity(0.25)).frame(height: 1)
                Circle().fill(Color.accentColor).frame(width: 36, height: 36)
            }
            .frame(width: radius * 2, height: radius * 2)
            .frame(maxWidth: .infinity, alignment: .center)
            .contentShape(Circle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        let x = min(max((value.location.x - geometry.size.width / 2) / radius, -1), 1)
                        let y = min(max((geometry.size.height / 2 - value.location.y) / radius, -1), 1)
                        model.sendPanTilt(pan: x, tilt: y)
                    }
                    .onEnded { _ in model.sendPanTilt(pan: 0, tilt: 0, force: true) }
            )
        }
        .frame(height: 150)
    }

    private var deviceInformationPanel: some View {
        GroupBox("Pocket Candidates") {
            VStack(alignment: .leading, spacing: 8) {
                let pocketCandidates = model.devices.filter { $0.classification != .unknown }

                HStack {
                    Button("Start Discovery") {
                        model.startDiscovery()
                    }
                    Button("Stop") {
                        model.stopDiscovery()
                    }
                    Button("Connect Selected") {
                        model.connectSelectedDevice()
                    }
                    .disabled(!model.canConnectSelectedDevice)
                    Button("Disconnect") {
                        model.disconnect()
                    }
                }

                Text("Status: \(model.statusText)")
                Text("Selected: \(model.selectedDeviceText)")

                if let errorMessage = model.errorMessage {
                    Text("Error: \(errorMessage)")
                        .foregroundStyle(.red)
                }

                if pocketCandidates.isEmpty {
                    Text("No Pocket candidates found")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(pocketCandidates) { device in
                        let isSelected = model.selectedDeviceIdentifier == device.id

                        Button {
                            model.select(device: device)
                        } label: {
                            HStack(spacing: 12) {
                                peripheralSummary(device)
                                Spacer(minLength: 0)
                                if isSelected {
                                    Label("Selected", systemImage: "checkmark.circle.fill")
                                        .font(.callout.weight(.semibold))
                                        .foregroundStyle(Color.accentColor)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(10)
                            .background {
                                RoundedRectangle(cornerRadius: 8)
                                    .fill(isSelected ? Color.accentColor.opacity(0.13) : Color.clear)
                            }
                            .overlay {
                                RoundedRectangle(cornerRadius: 8)
                                    .strokeBorder(
                                        isSelected ? Color.accentColor.opacity(0.8) : Color.secondary.opacity(0.2),
                                        lineWidth: isSelected ? 1.5 : 1
                                    )
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func peripheralSummary(_ device: DiscoveredBluetoothDevice) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(device.name ?? "Unnamed Bluetooth device")
                Spacer()
                Text(device.classification.label)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 8) {
                Text("RSSI \(device.rssi) dBm")
                Text("Advertisements \(device.advertisementCount)")
                if !device.advertisedServiceIdentifiers.isEmpty {
                    Text(device.advertisedServiceIdentifiers.joined(separator: ", "))
                }
                if let companyIdentifier = device.manufacturerSummary.companyIdentifier {
                    Text(String(format: "Company %04X", companyIdentifier))
                } else {
                    Text("Manufacturer data unavailable")
                }
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
            if !device.classificationEvidence.isEmpty {
                Text(device.classificationEvidence.joined(separator: " · "))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

private extension BluetoothSupportStatus {
    var label: String {
        switch self {
        case .unknown:
            return "Unconfirmed"
        case .matchedConfiguredService:
            return "Pocket service observed"
        case .pocket3Confirmed:
            return "Pocket 3 confirmed"
        case .pocket3Candidate:
            return "Pocket 3 candidate"
        case .pocketCandidate:
            return "DJI Pocket candidate"
        }
    }
}

private extension BluetoothDeviceClassification {
    var label: String {
        switch self {
        case .confirmed:
            return "Pocket 3 confirmed"
        case .pocket3Candidate:
            return "Pocket 3 candidate"
        case .pocketCandidate:
            return "DJI Pocket candidate"
        case .unknown:
            return "Generic advertisement"
        }
    }
}
