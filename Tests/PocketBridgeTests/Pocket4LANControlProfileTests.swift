import XCTest

@testable import PocketProtocol

final class Pocket4LANControlProfileTests: XCTestCase {
    func testPanTiltUsesTenBytePayloadAndClampsNormalizedAxes() {
        let packet = Pocket4LANControlProfile.panTilt(pan: 2, tilt: -2, messageID: 0x1234)

        XCTAssertEqual(packet.target, 0x0402)
        XCTAssertEqual(packet.messageID, 0x1234)
        XCTAssertEqual(packet.flags, 0x00)
        XCTAssertEqual(packet.cmdSet, 0x04)
        XCTAssertEqual(packet.cmdID, 0x01)
        XCTAssertEqual(packet.payload.count, 10)
        XCTAssertEqual(packet.payload, Data([0x26, 0x06, 0x00, 0x00, 0xDA, 0x01, 0x00, 0x80, 0x22, 0x00]))
    }

    func testRecenterAndGimbalModesUseDocumentedCommands() {
        let recenter = Pocket4LANControlProfile.recenter(messageID: 7)
        XCTAssertEqual(recenter.target, 0x0402)
        XCTAssertEqual(recenter.flags, 0x40)
        XCTAssertEqual(recenter.cmdSet, 0x04)
        XCTAssertEqual(recenter.cmdID, 0x4C)
        XCTAssertEqual(recenter.payload, Data([0xFE, 0x08]))

        let follow = Pocket4LANControlProfile.gimbalMode(.follow, messageID: 10)
        XCTAssertEqual(follow.map(\.payload), [Data([0x02, 0x08]), Data([0x00, 0x04, 0x01, 0x00])])
        let tiltLocked = Pocket4LANControlProfile.gimbalMode(.tiltLocked, messageID: 12)
        XCTAssertEqual(tiltLocked.map(\.payload), [Data([0x02, 0x08]), Data([0x00, 0x04, 0x01, 0x01])])
        let fpv = Pocket4LANControlProfile.gimbalMode(.fpv, messageID: 14)
        XCTAssertEqual(fpv.map(\.payload), [Data([0x01, 0x08])])
    }

    func testGimbalSpeedRecordingAndVideoFormatPackets() {
        let speed = Pocket4LANControlProfile.gimbalSpeed(.slow, messageID: 20)
        XCTAssertEqual(speed.target, 0x0402)
        XCTAssertEqual(speed.cmdSet, 0x04)
        XCTAssertEqual(speed.cmdID, 0x50)
        XCTAssertEqual(speed.payload, Data([0x00, 0x05, 0x01, 0x02]))

        let start = Pocket4LANControlProfile.recording(start: true, messageID: 21)
        XCTAssertEqual(start.target, 0x0102)
        XCTAssertEqual(start.flags, 0x40)
        XCTAssertEqual(start.cmdSet, 0x02)
        XCTAssertEqual(start.cmdID, 0x02)
        XCTAssertEqual(start.payload, Data([0x01]))

        let format = Pocket4LANControlProfile.videoFormat(
            resolution: .p4K,
            frameRate: .fps30,
            messageID: 22
        )
        XCTAssertEqual(format.target, 0x0102)
        XCTAssertEqual(format.cmdSet, 0x02)
        XCTAssertEqual(format.cmdID, 0x18)
        XCTAssertEqual(format.payload, Data([0x10, 0x03, 0x00, 0x00, 0x00]))
    }
}
