# PocketBridge Camera Extension boundary

This directory reserves the source boundary for the future CoreMediaIO Camera Extension target. It is intentionally not a fake extension implementation and is not currently a Swift Package target.

When the extension is added in Xcode, it should be a separate Camera Extension target with its own bundle metadata, signing, entitlements, and process lifecycle. It must consume frames through the `VirtualCamera` host contract rather than importing SwiftUI, `PocketTransport`, or DJI protocol code.

The host application owns discovery, transport, protocol handling, live-view reception, VideoToolbox decoding, and the `FrameProvider`/`VirtualCameraBridge` boundary. The extension owns CMIO device/provider registration and publishes the decoded frames as a system camera. The IPC or shared-memory transport between those processes remains a follow-up design decision and must preserve the device identifier for multi-camera support.
