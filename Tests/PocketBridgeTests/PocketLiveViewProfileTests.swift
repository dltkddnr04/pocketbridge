import XCTest

@testable import PocketProtocol

final class PocketLiveViewProfileTests: XCTestCase {
    func testStatusSubscriptionKeysAndIDsMatchReferenceOrder() {
        let expectedKeys = [
            "camcap_mode_profile", "camcap_video_format", "camcap_fov", "camcap_iso",
            "camcap_shutter", "camcap_photo_storage_format", "camcap_color_mode", "cam_storage",
            "cam_status", "timecode_info", "cam_expo_param", "cam_video_param_v2", "cam_record_time",
            "cam_image_effect", "cam_lens_state", "cam_fov", "cam_audio_status_v2"
        ]
        XCTAssertEqual(PocketLiveViewProfile.statusSubscriptionKeys, expectedKeys)
        XCTAssertEqual(expectedKeys.count, 17)
        XCTAssertEqual(PocketLiveViewProfile.firstStatusSubscriptionID, 0x69DF)

        let packets = expectedKeys.indices.compactMap {
            PocketLiveViewProfile.statusSubscription(messageID: UInt16($0 + 1), index: $0)
        }
        XCTAssertEqual(packets.count, 17)
        for (index, packet) in packets.enumerated() {
            XCTAssertEqual(packet.target, 0x2802)
            XCTAssertEqual(packet.messageID, UInt16(index + 1))
            XCTAssertEqual(packet.flags, 0x40)
            XCTAssertEqual(packet.cmdSet, 0x00)
            XCTAssertEqual(packet.cmdID, 0x99)
            XCTAssertEqual(Array(packet.payload[0..<4]), [0x02, 0x02, 0x00, 0x00])
            XCTAssertEqual(readUInt32LE(packet.payload, at: 4), 0x69DF + UInt32(index))
            XCTAssertEqual(Array(packet.payload[8..<11]), [0x00, 0x00, 0x00])
        }
        XCTAssertNil(PocketLiveViewProfile.statusSubscription(messageID: 1, index: 17))
    }

    func testStatusSubscriptionEncodingHasReferenceRoutingAndPayloadLayout() throws {
        let index = 1
        let key = Data("camcap_video_format".utf8)
        let packet = try XCTUnwrap(PocketLiveViewProfile.statusSubscription(messageID: 0x1234, index: index))
        let frame = try DUMLBLECodec().encode(packet: packet)

        XCTAssertEqual(Array(frame[4..<6]), [0x02, 0x28]) // target word 0x2802, little-endian
        XCTAssertEqual(Array(frame[6..<8]), [0x12, 0x34])
        XCTAssertEqual(frame[8], 0x40)
        XCTAssertEqual(Array(frame[9..<11]), [0x00, 0x99])

        let expectedLength = UInt16(key.count + 6)
        var expectedPayload = Data([0x02, 0x02, 0x00, 0x00, 0xE0, 0x69, 0x00, 0x00, 0x00, 0x00, 0x00])
        expectedPayload.append(UInt8(expectedLength & 0xFF))
        expectedPayload.append(UInt8(expectedLength >> 8))
        expectedPayload.append(UInt8(key.count))
        expectedPayload.append(0x00)
        expectedPayload.append(key)
        expectedPayload.append(contentsOf: [0x00, 0x00, 0x00, 0x00])
        XCTAssertEqual(frame.subdata(in: 11..<(frame.count - 2)), expectedPayload)
        XCTAssertEqual(packet.payload.count, 15 + key.count + 4)

        let decoded = try DUMLBLECodec().decodePacket(rawBytes: frame)
        XCTAssertEqual(decoded, packet)
    }

    func testRegistrationPayloadsAndRoutingMatchPublicReference() {
        let info = PocketLiveViewProfile.appDeviceInfoRegistration(messageID: 1)
        XCTAssertEqual((info.target & 0x00FF), 0x02)
        XCTAssertEqual((info.target >> 8), 0x08)
        XCTAssertEqual(info.cmdSet, 0x00)
        XCTAssertEqual(info.cmdID, 0x81)
        XCTAssertEqual(info.flags, 0x80)
        XCTAssertEqual(info.payload.count, 62)
        XCTAssertEqual(Array(info.payload.prefix(4)), [0x00, 0x41, 0x50, 0x50])
        XCTAssertEqual(Array(info.payload[41...51]), [0x02, 0, 0, 0, 0, 0, 0, 0, 0, 0x02, 0x08])

        let presence = PocketLiveViewProfile.appPresence(messageID: 2)
        XCTAssertEqual(presence.target, 0x0801)
        XCTAssertEqual(presence.cmdSet, 0x00)
        XCTAssertEqual(presence.cmdID, 0x88)
        XCTAssertEqual(presence.payload.count, 14)
        XCTAssertEqual(Array(presence.payload[0..<8]), [0x17, 0x00, 0x46, 0x23, 0x7C, 0x41, 0x50, 0x50])
    }

    func testLivePreviewCommandsUseObservedCommandAndPayload() {
        let hint = PocketLiveViewProfile.liveEntryHint(messageID: 3)
        XCTAssertEqual(hint.target, 0x0802)
        XCTAssertEqual(hint.cmdSet, 0x02)
        XCTAssertEqual(hint.cmdID, 0x68)
        XCTAssertEqual(hint.payload, Data([0x08]))

        let enable = PocketLiveViewProfile.enablePreview(messageID: 4)
        XCTAssertEqual(enable.target, 0x0802)
        XCTAssertEqual(enable.cmdSet, 0x09)
        XCTAssertEqual(enable.cmdID, 0xA8)
        XCTAssertEqual(enable.payload, Data([0x00, 0x04, 0x02, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00]))
    }

    private func readUInt32LE(_ data: Data, at offset: Int) -> UInt32 {
        UInt32(data[offset])
            | (UInt32(data[offset + 1]) << 8)
            | (UInt32(data[offset + 2]) << 16)
            | (UInt32(data[offset + 3]) << 24)
    }
}
