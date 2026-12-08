# Pocket 3 protocol provenance

This document records facts used by the BLE foundation. It is a provenance
record, not an official DJI specification. DJI has not published the Osmo
Pocket 3 control protocol. Values below are used only where public
reverse-engineering sources agree or explicitly report a Pocket 3 hardware
observation.

No source implementation was copied into PocketBridge. The Swift code is an
independent implementation of the documented wire facts. Payloads containing
identifiers, pairing tokens, SSIDs, or passwords are never written to the default
diagnostic log.

## Upstream projects and licenses

| Project | Use in this project | Reported license / reuse decision |
| --- | --- | --- |
| [OpenPocketCine](https://github.com/erik-sutton95/OpenPocketCine) and its [protocol handbook](https://openpocketcine.app/docs/protocol/ble/) | Pocket 3 hardware observations, BLE pairing and station-mode notes | Apache-2.0. Facts are cited; no source code copied. |
| [Osmosis](https://github.com/KonradIT/osmosis) | Cross-check of BLE service/characteristic map and DUML framing | MIT. Facts are cited; no source code copied. |
| [djictl](https://github.com/xaionaro-go/djictl) | Independent Go implementation and reverse-engineering reference | CC0-1.0 as reported by its README. No source code copied. |
| [dji-osmo-ble-protocol](https://github.com/triwav/dji-osmo-ble-protocol) / [lib-osmo-ble](https://github.com/yigitkonur/lib-osmo-ble) | Pocket 3 macOS BLE verification, characteristic behavior, endian and pairing notes | The fork says individual files have their own licenses; the upstream package declares ISC. No source code copied. |
| [DJI-Wifi-Connect](https://github.com/sniffingpickles/DJI-Wifi-Connect) | Independent Pocket 3 Python BLE and Wi-Fi implementation | MIT. Facts are cited; no source code copied. |

Where a repository has conflicting or unclear licensing for a particular
file, PocketBridge uses only protocol facts and does not vendor or translate
that file.

## Evidence levels

- **Verified** means a source explicitly reports a Pocket 3 hardware test or
  multiple independent implementations agree on the same behavior.
- **Cross-checked** means the wire fact agrees across at least two independent
  projects, but Pocket 3 coverage or firmware scope is narrower.
- **Experimental** means a Pocket 3 observation exists but the source limits
  firmware/topology/response coverage.
- **Unverified** means the value is intentionally not implemented.

## PocketBridge direct hardware observation

Separate from public reverse-engineering evidence, PocketBridge directly
observed this DJI Osmo Pocket 4 advertisement on macOS with an unrestricted
CoreBluetooth scan on 2026-09-24:

| Device | Observed advertisement | Interpretation boundary |
| --- | --- | --- |
| DJI Osmo Pocket 4 | Peripheral `E4B585B4-AD33-DB51-BD4A-892DE3342122`; peripheral/local name `YunThirdEye`; service `FFF0`; manufacturer bytes `AA 08 21 00 00 04 00 00 08 C2 15 A0 00 00 00 00`; RSSI about `-38 dBm` | Appeared immediately after Pocket 4 power-on and was absent in the preceding powered-off baseline. `0x21` is recorded only as an observed marker; its meaning and invariance are not established. |

On 2026-09-24, a separate read-only CoreBluetooth probe rescanned the same
peripheral, observed its advertisement, connected, and completed service and
characteristic discovery. It performed no characteristic reads, writes, or
notification subscriptions.

| Device | Direct GATT observation |
| --- | --- |
| DJI Osmo Pocket 4 (`E4B585B4-AD33-DB51-BD4A-892DE3342122`) | `didConnect` succeeded. Discovered service: `FFF0` (primary). Characteristics: `FFF3` `[read, write, notify, indicate]`; `FFF4` `[read, write, notify, indicate]`; `FFF5` `[read, writeWithoutResponse, write, notify, indicate]`. |

During PocketBridge pairing validation on 2026-09-24, the Pocket 4 returned a
valid DUML `07/45` response with the request's message ID and payload `00 01`
(CRC8/CRC16 valid). The response target was `0x0207`, the reverse of the
request target `0x0702`. The app previously required the request target on the
response and therefore discarded this matching reply. This direct observation
is specific to the tested Pocket 4 session; it does not establish firmware-wide
behavior.

Mimo displayed `YouThirdEye` during this test while the raw advertisement name
was `YunThirdEye`. Device names are metadata only and are not Pocket
classification criteria.

On 2026-09-24 the operator manually entered the current Wi-Fi SSID/password
after automatic Mac Wi-Fi credential lookup failed. The Pocket 4 returned the
existing `07/47` join-request accepted response. This confirms acceptance of
that command request only; STA association, LAN identity, and video were not
verified by that response.

## Protocol matrix

| Feature | Protocol | Pocket 3 verified | Confidence | Source |
| --- | --- | --- | --- | --- |
| Discovery | BLE advertisement; scan without requiring manufacturer data | Yes: Pocket 3 may omit manufacturer data. When present, model bytes `20 00` are reported as Pocket 3 by independent implementations. | Cross-checked; advertisement variants remain possible | [OpenPocketCine BLE scan](https://openpocketcine.app/docs/protocol/ble/), [lib-osmo-ble](https://github.com/yigitkonur/lib-osmo-ble/blob/main/PROTOCOL.md), [DJI-Wifi-Connect ble.py](https://github.com/sniffingpickles/DJI-Wifi-Connect/blob/main/pocket3/ble.py) |
| GATT service | BLE service `fff0` | Yes in Pocket 3 protocol references | Cross-checked | [Osmosis protocol map](https://github.com/KonradIT/osmosis/blob/main/docs/01-protocol-map.md), [lib-osmo-ble](https://github.com/yigitkonur/lib-osmo-ble/blob/main/PROTOCOL.md) |
| Pairing/request notifications | BLE characteristic `fff4`; write `01 00` arms app-level pairing; subscribe to notifications | Yes in Pocket 3 references | Cross-checked | [OpenPocketCine BLE pairing](https://openpocketcine.app/docs/protocol/ble/), [lib-osmo-ble](https://github.com/yigitkonur/lib-osmo-ble/blob/main/PROTOCOL.md) |
| DUML command writes | BLE characteristic `fff5`, write-without-response | Yes; writing DUML to `fff3` is reported to be ignored | Cross-checked | [lib-osmo-ble](https://github.com/yigitkonur/lib-osmo-ble/blob/main/PROTOCOL.md), [dji-osmo-ble-protocol](https://github.com/triwav/dji-osmo-ble-protocol), [DJI-Wifi-Connect ble.py](https://github.com/sniffingpickles/DJI-Wifi-Connect/blob/main/pocket3/ble.py) |
| DUML notifications | `fff4` receives Pocket 3 responses/telemetry; `fff5` may be subscribed but is not observed as the Pocket 3 data channel in one reference | Yes for `fff4`; other characteristic behavior is model-sensitive | Cross-checked | [lib-osmo-ble](https://github.com/yigitkonur/lib-osmo-ble/blob/main/PROTOCOL.md), [Osmosis protocol map](https://github.com/KonradIT/osmosis/blob/main/docs/01-protocol-map.md) |
| Pairing/session | DUML `07/45`, target `0x0702`, payload `PackString(identifier) + PackString(pairingToken)`; `00 01` already paired, `00 02` approval required; `07/46` approval request | Reported as a complete Pocket 3 BLE flow; pairing-token semantics and value are firmware/app dependent | Cross-checked | [OpenPocketCine BLE pairing](https://openpocketcine.app/docs/protocol/ble/), [lib-osmo-ble pairing flow](https://github.com/yigitkonur/lib-osmo-ble/blob/main/PROTOCOL.md) |
| Frame | DUML-over-BLE: SOF `55`, 10-bit total length, version bits, CRC8, target, message ID, 3-byte type `[flags, cmdSet, cmdId]`, payload, CRC16 | Yes in Pocket 3 references | Cross-checked | [lib-osmo-ble protocol](https://github.com/yigitkonur/lib-osmo-ble/blob/main/PROTOCOL.md), [Osmosis protocol map](https://github.com/KonradIT/osmosis/blob/main/docs/01-protocol-map.md), [DJI-Wifi-Connect README](https://github.com/sniffingpickles/DJI-Wifi-Connect#protocol-overview) |
| Message ID endian | BLE message ID is big-endian on the wire | Yes in current macOS/Pocket 3 reference; one Python implementation differs and is not used for this field | Cross-checked with a known discrepancy | [lib-osmo-ble](https://github.com/yigitkonur/lib-osmo-ble/blob/main/PROTOCOL.md), [Osmosis protocol map](https://github.com/KonradIT/osmosis/blob/main/docs/01-protocol-map.md), [DJI-Wifi-Connect ble.py](https://github.com/sniffingpickles/DJI-Wifi-Connect/blob/main/pocket3/ble.py) |
| CRC | CRC8 reflected polynomial `0x8C`, init `0x77`; CRC16 reflected polynomial `0x8408`, init `0x3692`; CRC16 is little-endian on wire | Reported for Pocket 3 DUML frames | Cross-checked | [DJI-Wifi-Connect ble.py](https://github.com/sniffingpickles/DJI-Wifi-Connect/blob/main/pocket3/ble.py), [lib-osmo-ble protocol](https://github.com/yigitkonur/lib-osmo-ble/blob/main/PROTOCOL.md) |
| Wi-Fi AP credentials | Camera-AP credential read commands are documented for other verified Osmo models; Pocket 3-specific readback is not promoted here | No sufficient Pocket 3 evidence for this step | Unverified | [Osmosis protocol map](https://github.com/KonradIT/osmosis/blob/main/docs/01-protocol-map.md) |
| Experimental STA provisioning in PocketBridge | Outgoing `07/39 00` reads the role (`00 00` AP, `00 01` STA). If AP: `07/48 01`, require `00 00`, then read `07/39 00` and require `00 01`; wait 10 seconds; send `07/47` with `PackString(SSID) + PackString(password)`. Join reply accepts exactly `00 00` or `00 00 00`. Outgoing target `0x0702`, flags `0x40`; replies are correlated at incoming target `0x0207`. | OpenPocketCine reports Pocket 4 Pro hardware observations and a separate Pocket 3 station experiment. These references motivate this command path but do not establish Pocket 4 regular compatibility. Pocket 4 regular STA behavior is unverified. | Experimental | [OpenPocketCine Pocket 4 Pro station observation](https://openpocketcine.app/docs/protocol/ble/#experimental-station-wi-fi-without-livestream-mode), [OpenPocketCine Pocket 3 station experiment](https://openpocketcine.app/docs/protocol/ble/#pocket-3-station-mode-experiment) |
| LAN control | TCP `7001` / UDP `9004` after station join | Reported in Pocket 3 station experiment | Experimental | [OpenPocketCine Pocket 3 station experiment](https://openpocketcine.app/docs/protocol/ble/#pocket-3-station-mode-experiment), [DJI-Wifi-Connect README](https://github.com/sniffingpickles/DJI-Wifi-Connect#protocol-overview) |
| Live view | Pocket-family UDP DUML datalink on remote port `9004`, pktType `0x02`; P4/P4 Pro HEVC and Pocket 3 AVC/H.264 have been observed; AU marker `00 00 01 FF` declares body length | Pocket 3: AVC/H.264 720p ~25 fps observed. Pocket 4: public reference observes HEVC Main 1280×720 ~25 fps; PocketBridge has not yet verified a P4 frame on hardware. Runtime codec detection uses AVC SPS/PPS or HEVC VPS/SPS/PPS, never model name. | Experimental | [OpenPocketCine live view](https://openpocketcine.app/docs/protocol/live-view/), [DUML transport](https://openpocketcine.app/docs/protocol/duml-transport/), [Pocket 3 findings](https://openpocketcine.app/docs/protocol/pocket3/) |
| Gimbal/PTZ control | LAN UDP DUML: `04/01` stick, `04/4C` recenter/mode, `04/50` mode/speed parameters | Public Pocket 3 observations; not hardware-verified by PocketBridge on regular Pocket 4. BLE is not assumed as the control transport. | Experimental | [OpenPocketCine command catalog](https://openpocketcine.app/docs/protocol/commands/), [Pocket 3 gimbal survey](https://openpocketcine.app/docs/devices/pocket-3/controls/) |
| Recording / video format | LAN UDP DUML: `02/02` start/stop and `02/18` resolution/FPS | Public command catalog; PocketBridge has not confirmed request acceptance or resulting camera state on regular Pocket 4. | Experimental | [OpenPocketCine command catalog](https://openpocketcine.app/docs/protocol/commands/) |
| ActiveTrack | `02/A6` tracking-box layout is published, but the embedded `u16` target identifier semantics are unresolved; `02/A5` reports tracking status | No PocketBridge hardware validation. UI allows a local ROI selection only; no ActiveTrack command is sent. | Unverified | [OpenPocketCine command catalog](https://openpocketcine.app/docs/protocol/commands/) |

## Implementation policy

PocketBridge implements the BLE profile, model-evidence classifier, DUML frame
codec, pairing command representation, GATT session behavior, and the bounded
experimental STA provisioning flow above. It now also contains a reference-
backed UDP datalink envelope, a user-confirmed TCP 7001 candidate scan, Pocket
live-view startup commands, packet reassembly, runtime AVC/HEVC parameter-set
detection, VideoToolbox decoding, and SwiftUI preview rendering. These new LAN
and preview paths are experimental and have not yet been verified against the
operator's physical Pocket 4.

Gimbal and capture controls are also experimental and route over the active
LAN DUML session, never the BLE transport. Their command shapes are
reimplementations of public OpenPocketCine catalog facts and Pocket 3 gimbal
observations; regular Pocket 4 request acceptance and state readback remain
unverified. UI status therefore reports only that a command was sent. The
ActiveTrack target box can be selected on the preview locally, but its send
action remains disabled until the target identifier field is understood.

The pairing identifier and pairing token are caller-provided. Pairing-token
semantics are intentionally uncommitted, and no default token or credential is
embedded because public implementations and camera firmware may vary. Wi-Fi
credentials are obtained only after an explicit user action, held transiently,
and excluded from persistence and logs. macOS may withhold the current SSID
until Location Services access is authorized; PocketBridge uses the interface
vended by `CWWiFiClient.shared()` and tries the user then system Keychain for
that SSID. It falls back to manual entry when SSID or saved-password retrieval
is unavailable.

## Experimental Pocket 4 regular STA boundary

The UI labels this path Experimental. OpenPocketCine reports Pocket 4 Pro and
Pocket 3 STA experiments. PocketBridge has now observed the regular Pocket 4
returning the join-request-accepted response after manual SSID/password entry.
This does not verify that the camera associated with the AP or that the LAN
session works. The incoming target `0x0207` is based on the direct Pocket 4
pairing response direction observed for this app, not a verified STA response
capture from Pocket 4 regular.

A `07/47` success reply means only that the camera accepted the join request.
PocketBridge now scans the current Mac Wi-Fi subnet for a TCP 7001 listener.
That read-only port check is only a candidate hint, not Pocket identity. The
operator must select a candidate before the app sends the LAN pairing poke,
opens UDP 9004, and requests preview. Pocket 4 regular identity matching and
preview success remain pending physical validation.

The Pocket 3 STA observation is bounded. The reported command responses and
join result, TCP `7001` / UDP `9004` reachability, matching LAN identity, and a
short preview/control observation are evidence for that tested setup only. Long
duration stability, packet-loss behavior, cold-boot behavior, other firmware
versions, AP restoration, and other AP/network edge cases remain unverified.

The model classifier and generic Pocket candidate classifier use advertisement
evidence rather than device names:

1. `confirmedPocket3` requires the documented DJI/Xtra manufacturer company
   identifier plus model bytes `20 00`.
2. A generic DJI Pocket candidate requires service `FFF0` and manufacturer
   company identifier `0x08AA` with manufacturer payload present. The evidence
   is surfaced in the device list. The Pocket 4 observation's `0x21` byte is
   shown only as an observed marker and is not a standalone classifier rule.

Partial advertisements are accumulated by peripheral identifier, so later
service or manufacturer fields can enrich earlier callbacks. Name-only and
service-only advertisements are not classified as Pocket devices.

## Live-view interpretation boundary

The Pocket 3 observation recorded here is AVC/H.264, 720p, approximately 25
fps. HEVC live-view observations from Pocket 4/Pocket 4 Pro material must not
be assigned to Pocket 3. Future `LiveView` and `VideoPipeline` code must detect
the codec from the received bitstream's parameter sets at runtime: AVC uses
SPS/PPS, while HEVC uses VPS/SPS/PPS. No model-only codec assumption belongs in
the BLE foundation.

## Gimbal transport boundary

Camera-control intent is transport-independent. A valid BLE DUML frame is not
itself evidence that the gimbal will move; some Pocket 3 observations require
an active Wi-Fi/LAN session. The current step therefore defines no gimbal
command implementation and does not bind future gimbal control to BLE.
