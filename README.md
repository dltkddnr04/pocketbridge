# PocketBridge

PocketBridge is an open-source, native macOS application that aims to make supported DJI Osmo Pocket cameras usable as low-latency wireless cameras on macOS.

The project is unofficial and is not affiliated with, sponsored by, or approved by DJI. The first hardware target is DJI Osmo Pocket 3; the architecture intentionally leaves room for additional Pocket models and multiple cameras on one LAN.

## Supported platform

PocketBridge supports **macOS on Apple Silicon (arm64) only**. Intel Macs (x86_64) are unsupported.

## Current status

> **Development status:** A physical test device is no longer available, which makes further development and hardware validation difficult at this time.

The app is beyond the initial skeleton. Pocket 4 discovery, GATT inspection,
and app-level BLE pairing have been observed on hardware. Manual Wi-Fi
credentials produced a Pocket 4 join-request-accepted response; this does not
yet prove LAN association or camera identity.

The current branch contains a reference-backed but hardware-unverified LAN
preview path: subnet scan for TCP 7001 candidates, TCP pairing poke, UDP 9004
DUML session framing, live-view command startup, packet reassembly, runtime
AVC/HEVC parameter-set detection, VideoToolbox decode, and in-app preview.
Treat Pocket 4 video as experimental until the stream is confirmed on the
physical camera. No virtual camera or controls are implemented.

## Long-term goal

The intended data path is:

```text
Pocket
  -> BLE provisioning / LAN
  -> PocketTransport (BLE provisioning, TCP 7001 / UDP 9004 datalink)
  -> PocketProtocol (DUML framing and verified command profiles)
  -> LiveViewReceiver (UDP fragment/AU reassembly)
  -> encoded access units
  -> VideoToolbox
  -> CVPixelBuffer
  -> SwiftUI preview
  -> FrameProvider
  -> CoreMediaIO Camera Extension
  -> macOS virtual camera
```

The control path is:

```text
SwiftUI
  -> PocketDevice
  -> CameraControl
  -> PocketProtocol
  -> PocketTransport
  -> Pocket
```

Planned capabilities include BLE discovery and Wi-Fi provisioning, direct LAN live view, hardware H.264/HEVC decoding, a system-wide virtual camera, pan/tilt/recenter, gimbal modes, recording, and eventually ActiveTrack. Multi-camera operation is a design constraint from the beginning rather than a later singleton-to-registry rewrite.

## Build and test

The package targets macOS 13 or later and has no third-party runtime dependencies.

```sh
swift package describe
swift test
swift run PocketBridgeApp
```

The app runs without a camera and shows an explicit preview placeholder until
a decoded frame arrives. A LAN TCP 7001 hit is only a candidate; the operator
must select it before PocketBridge sends protocol data. Preview has not yet
been validated end-to-end on a regular Pocket 4.

## Not implemented yet

- regular Pocket 4 STA/LAN identity and live-view hardware validation;
- long-duration stream stability, loss recovery, cold-boot reconnect, and firmware coverage;
- CoreMediaIO Camera Extension target and its interprocess frame transport;
- verified camera control command mapping and ActiveTrack.

See [docs/architecture.md](docs/architecture.md) for the module boundaries and data-flow decisions.
