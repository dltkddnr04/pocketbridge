# PocketBridge architecture

## Guiding constraints

PocketBridge is a native macOS Swift application. SwiftUI owns presentation, while device, protocol, transport, and media code remain framework-appropriate and independently testable. Undocumented DJI behavior is treated as an external contract that must be verified before it becomes code. The foundation therefore models unconfigured protocol stages explicitly instead of filling gaps with plausible packet formats.

Supported platform: **macOS on Apple Silicon (arm64) only**. Intel Macs (x86_64) are unsupported. The Xcode app target selects arm64 and excludes x86_64 for the app and its Swift Package dependencies.

The code is organized as Swift Package targets so pure and hardware-facing responsibilities have visible boundaries. The package is also suitable for opening in Xcode later when the application and CoreMediaIO extension targets are added to an Xcode project.

## Components

### PocketBridgeApp

The executable target contains SwiftUI lifecycle, the main-actor application model, discovery/STA/preview workflow state, and presentation. It coordinates actions but delegates packet framing, socket lifecycle, reassembly, and decode to the corresponding modules.

### DeviceDiscovery

Owns the CoreBluetooth central-manager skeleton and discovery observations. Discovery is conservative: a device is not declared to be a Pocket merely because its local name looks familiar. Verified service identifiers can be supplied later through configuration without changing the UI or device model.

### PocketProtocol

Owns protocol-neutral packet framing values and the eventual DJI/DUML codec boundary. Raw bytes can be carried without pretending to know their header, length, checksum, or command layout. Verified command definitions belong here, never in SwiftUI or a network receiver.

### PocketTransport

Owns connection lifecycle and byte delivery over BLE and LAN. `DUMLDatalinkSession` keeps the TCP 7001 poke session open and uses one UDP 9004 socket for the datalink. The current LAN host is an operator-confirmed TCP 7001 candidate; reachability is not identity proof. BLE and LAN remain separate transports.

### PocketDevice

Represents one physical camera and its capabilities, identity, connection snapshot, and high-level lifecycle. A registry/actor can own more than one device. The pure state machine is intentionally separate so transitions can be tested without Bluetooth hardware.

### LiveView

Receives UDP pktType `0x02` datagrams and reassembles the documented DJI access-unit marker and length across fragments. It validates sequence progression and discards partial AUs after gaps. This parser is unit tested with explicitly synthetic test data; no raw camera capture is stored in the repository.

### VideoPipeline

Detects AVC/H.264 from SPS/PPS or HEVC from VPS/SPS/PPS at runtime, creates a CoreMedia format description, decodes through VideoToolbox, and publishes `CVPixelBuffer` frames. The preview renderer does not know how UDP packets arrived.

The eventual codec choice is derived from received parameter sets at runtime:
AVC/H.264 uses SPS/PPS and HEVC uses VPS/SPS/PPS. Pocket model identity must
not select a codec by itself.

### VirtualCamera

Defines the host-side process boundary for a future CoreMediaIO Camera Extension. The bridge accepts decoded frames and exposes lifecycle/error semantics without pretending to be a complete CMIO extension. The eventual extension target will consume this contract from a separate process and publish a system camera.

### CameraControl

Owns intent-level pan/tilt, recenter, gimbal mode, recording, and future ActiveTrack operations. It depends on a command client boundary rather than embedding DUML identifiers or assuming BLE is the final transport. Pocket 3 observations show that a valid BLE gimbal command does not necessarily cause movement, so a future LAN/UDP DUML session must remain a valid implementation path. Unsupported capabilities are explicit results.

The current macOS controls use the active UDP 9004 DUML datalink session for
experimental pan/tilt, recenter, gimbal mode/speed, recording and video-format
requests. Their wire shapes come from the OpenPocketCine public command catalog
and Pocket 3 gimbal observations; PocketBridge has not yet verified regular
Pocket 4 acceptance or readback. ActiveTrack is a local preview-region
selection only: its command is disabled while a documented target-identifier
field remains ambiguous.

## Data flows

### Media path

```text
Pocket
  -> BLE STA provisioning
  -> TCP 7001 pairing poke + UDP 9004 session handshake
  -> PocketTransport (bytes and lifecycle)
  -> PocketProtocol (verified framing/commands)
  -> LiveViewReceiver (pktType 0x02 reassembly)
  -> EncodedVideoFrame
  -> parameter-set codec detection
  -> VideoPipeline / VideoToolbox
  -> DecodedFrame (CVPixelBuffer)
  -> Preview renderer
  -> FrameProvider
  -> host ↔ CoreMediaIO Camera Extension boundary
  -> macOS virtual camera clients
```

### Control path

```text
SwiftUI intent
  -> CameraControl intent / PocketProtocol command profile
  -> active UDP DUMLDatalinkSession
  -> Pocket
```

The same device identifier must remain attached to discovery, transport, encoded frames, decoded frames, and control routing so multiple cameras can share a process without global camera state.

The Pocket 4 STA join response currently proves only command acceptance. The
app scans the Mac's Wi-Fi subnet for TCP 7001 listeners without sending DUML,
then requires explicit candidate selection before the TCP/UDP protocol session
starts. End-to-end Pocket 4 LAN identity and preview remain experimental until
confirmed on hardware.

## Concurrency

UI-facing observable state is main-actor isolated. Mutable transport, discovery, and device registries use actors or structured asynchronous streams. Values crossing those boundaries are small `Sendable` domain snapshots where practical. The video path is kept independent of SwiftUI so a future extension process can consume frames without importing presentation code.

## CoreMediaIO extension boundary

The first package does not claim to implement a working camera extension. A production extension will need its own Xcode Camera Extension target, bundle metadata, signing/entitlements, and a supported host/extension IPC or shared transport mechanism. `VirtualCamera` is the deliberate seam for that work: the host publishes decoded frames and the extension owns CMIO device/provider lifecycle. Keeping that process boundary explicit avoids coupling the first preview implementation to extension-only APIs.

## Verification policy for DJI protocol work

Before adding a UUID, command, packet layout, checksum, stream port, or codec-header assumption, record its source: a packet capture, public reverse-engineering document, or verified implementation. Until then, the relevant abstraction returns an explicit unconfigured/unsupported result. Tests cover raw-byte preservation and state transitions, not invented DJI packets.
