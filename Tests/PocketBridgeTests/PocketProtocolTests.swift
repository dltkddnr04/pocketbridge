import Foundation
import XCTest

@testable import PocketProtocol

final class PocketProtocolTests: XCTestCase {
    func testRawProtocolCodecPreservesBytesWithoutInterpretingLayout() throws {
        let bytes = Data([0x00, 0x7F, 0xA5, 0xFF])
        let codec = RawProtocolCodec()

        let packet = try codec.decode(rawBytes: bytes)

        XCTAssertEqual(packet.rawBytes, bytes)
        XCTAssertEqual(try codec.encode(packet: packet), bytes)
    }

    func testUnconfiguredCodecReportsUnsupportedProtocolBehavior() {
        let codec = UnconfiguredProtocolCodec()
        let packet = ProtocolPacket(rawBytes: Data([0x01]))

        XCTAssertThrowsError(try codec.decode(rawBytes: packet.rawBytes)) { error in
            XCTAssertEqual(
                error as? ProtocolCodecError,
                .unavailable(reason: "No verified protocol framing has been configured. Raw bytes were not interpreted.")
            )
        }
        XCTAssertThrowsError(try codec.encode(packet: packet)) { error in
            XCTAssertEqual(
                error as? ProtocolCodecError,
                .unavailable(reason: "No verified protocol command or packet layout has been configured.")
            )
        }
    }

    func testProtocolConstantsAndCommandMakeUnknownStateExplicit() {
        XCTAssertEqual(ProtocolConstants.unspecified.status, .unspecified)
        XCTAssertEqual(ProtocolCommand.unspecified, .unspecified)
    }

    func testDUMLBLECRCUsesVerifiedInitialVectors() {
        XCTAssertEqual(DUMLBLECRC.crc8(Data()), 0x77)
        XCTAssertEqual(DUMLBLECRC.crc16(Data()), 0x3692)
        XCTAssertEqual(DUMLBLECRC.crc8(Data(), initial: 0x00), 0x00)
        XCTAssertEqual(DUMLBLECRC.crc16(Data(), initial: 0x0000), 0x0000)
    }

    func testDUMLBLECodecRejectsMalformedFrames() {
        let codec = DUMLBLECodec()

        XCTAssertThrowsError(try codec.decodePacket(rawBytes: Data([0x00])))

        var badMagic = Data(repeating: 0x00, count: 13)
        badMagic[1] = 13
        badMagic[2] = 0x04
        XCTAssertThrowsError(try codec.decodePacket(rawBytes: badMagic))

        var badVersion = Data(repeating: 0x00, count: 13)
        badVersion[0] = 0x55
        badVersion[1] = 13
        badVersion[2] = 0x08
        XCTAssertThrowsError(try codec.decodePacket(rawBytes: badVersion))

        var badCRC8 = Data(repeating: 0x00, count: 13)
        badCRC8[0] = 0x55
        badCRC8[1] = 13
        badCRC8[2] = 0x04
        XCTAssertThrowsError(try codec.decodePacket(rawBytes: badCRC8))

        var badCRC16 = Data(repeating: 0x00, count: 13)
        badCRC16[0] = 0x55
        badCRC16[1] = 13
        badCRC16[2] = 0x04
        badCRC16[3] = DUMLBLECRC.crc8(Data(badCRC16.prefix(3)))
        XCTAssertThrowsError(try codec.decodePacket(rawBytes: badCRC16))
    }

    func testPackStringValidatesLengthAndBoundaries() throws {
        XCTAssertEqual(try PackString.encode("abc"), Data([3, 0x61, 0x62, 0x63]))
        XCTAssertThrowsError(try PackString.encode("")) { error in
            XCTAssertEqual(error as? PackStringError, .emptyValue)
        }
        XCTAssertThrowsError(try PackString.encode(String(repeating: "x", count: 256)))
        XCTAssertThrowsError(try PackString.decode(Data([2, 0x61]))) { error in
            XCTAssertEqual(error as? PackStringError, .truncated)
        }
    }

    func testPocket3PairingCommandRequiresCallerSuppliedPairingToken() throws {
        let command = try Pocket3PairingCommand(
            identifier: "PocketBridge",
            pairingToken: "caller-supplied",
            messageID: 0x1234
        )
        XCTAssertEqual(command.identifier, "PocketBridge")
        XCTAssertEqual(command.pairingToken, "caller-supplied")
        XCTAssertEqual(command.messageID, 0x1234)
        XCTAssertEqual(command.packet.target, Pocket3BLEProfile.pairingTarget)
        XCTAssertEqual(command.packet.flags, Pocket3BLEProfile.pairingFlags)
        XCTAssertEqual(command.packet.cmdSet, Pocket3BLEProfile.pairingCommandSet)
        XCTAssertEqual(command.packet.cmdID, Pocket3BLEProfile.pairingCommandID)

        XCTAssertThrowsError(
            try Pocket3PairingCommand(
                identifier: "id",
                pairingToken: "",
                messageID: 0x1234
            )
        )
        XCTAssertThrowsError(
            try Pocket3PairingCommand(
                identifier: "id",
                pairingToken: String(repeating: "x", count: 256),
                messageID: 0x1234
            )
        )
    }

    func testPocket4StationWiFiCommandBuildersUseExpectedDUMLFieldsAndPayloads() throws {
        let role = Pocket4StationWiFiProfile.readRole(messageID: 0x1201)
        let switchMode = Pocket4StationWiFiProfile.switchToStation(messageID: 0x1202)
        let join = try Pocket4StationWiFiProfile.joinStation(
            ssid: "ssid",
            password: "pass",
            messageID: 0x1203
        )

        for packet in [role, switchMode, join] {
            XCTAssertEqual(packet.target, 0x0702)
            XCTAssertEqual(packet.flags, 0x40)
            XCTAssertEqual(packet.cmdSet, 0x07)
        }
        XCTAssertEqual([role.messageID, switchMode.messageID, join.messageID], [0x1201, 0x1202, 0x1203])
        XCTAssertEqual(role.cmdID, 0x39)
        XCTAssertEqual(role.payload, Data([0x00]))
        XCTAssertEqual(switchMode.cmdID, 0x48)
        XCTAssertEqual(switchMode.payload, Data([0x01]))
        XCTAssertEqual(join.cmdID, 0x47)
        XCTAssertEqual(
            join.payload,
            Data([0x04]) + Data("ssid".utf8) + Data([0x04]) + Data("pass".utf8)
        )
        XCTAssertThrowsError(
            try Pocket4StationWiFiProfile.joinStation(ssid: "", password: "pass", messageID: 1)
        )
        XCTAssertThrowsError(
            try Pocket4StationWiFiProfile.joinStation(ssid: "ssid", password: "", messageID: 1)
        )
    }

    func testPocket4StationWiFiResponseClassifierRequiresCorrelationAndExactRolePayloads() {
        let accessPoint = stationWiFiResponse(
            target: 0x0207,
            messageID: 0x2201,
            commandID: 0x39,
            payload: Data([0x00, 0x00])
        )
        let station = stationWiFiResponse(
            target: 0x0207,
            messageID: 0x2201,
            commandID: 0x39,
            payload: Data([0x00, 0x01])
        )
        XCTAssertEqual(Pocket4StationWiFiProfile.classifyRoleResponse(accessPoint, messageID: 0x2201), .accessPoint)
        XCTAssertEqual(Pocket4StationWiFiProfile.classifyRoleResponse(station, messageID: 0x2201), .station)

        for payload in [Data(), Data([0x00]), Data([0x00, 0x02]), Data([0x00, 0x01, 0x00])] {
            let malformed = stationWiFiResponse(
                target: 0x0207,
                messageID: 0x2201,
                commandID: 0x39,
                payload: payload
            )
            XCTAssertEqual(
                Pocket4StationWiFiProfile.classifyRoleResponse(malformed, messageID: 0x2201),
                .malformed
            )
        }

        let wrongMessage = stationWiFiResponse(
            target: 0x0207,
            messageID: 0x2202,
            commandID: 0x39,
            payload: Data([0x00, 0x01])
        )
        let wrongTarget = stationWiFiResponse(
            target: 0x0702,
            messageID: 0x2201,
            commandID: 0x39,
            payload: Data([0x00, 0x01])
        )
        let wrongCommand = stationWiFiResponse(
            target: 0x0207,
            messageID: 0x2201,
            commandID: 0x48,
            payload: Data([0x00, 0x01])
        )
        XCTAssertEqual(Pocket4StationWiFiProfile.classifyRoleResponse(wrongMessage, messageID: 0x2201), .unrelated)
        XCTAssertEqual(Pocket4StationWiFiProfile.classifyRoleResponse(wrongTarget, messageID: 0x2201), .unrelated)
        XCTAssertEqual(Pocket4StationWiFiProfile.classifyRoleResponse(wrongCommand, messageID: 0x2201), .unrelated)
    }

    func testPocket4StationWiFiResponseClassifierUsesOnlyDocumentedAcknowledgements() {
        let switchAccepted = stationWiFiResponse(
            target: 0x0207,
            messageID: 0x2301,
            commandID: 0x48,
            payload: Data([0x00, 0x00])
        )
        let switchUnexpected = stationWiFiResponse(
            target: 0x0207,
            messageID: 0x2301,
            commandID: 0x48,
            payload: Data([0x00, 0x00, 0x00])
        )
        XCTAssertEqual(Pocket4StationWiFiProfile.classifySwitchResponse(switchAccepted, messageID: 0x2301), .accepted)
        XCTAssertEqual(Pocket4StationWiFiProfile.classifySwitchResponse(switchUnexpected, messageID: 0x2301), .rejected)

        for payload in [Data([0x00, 0x00]), Data([0x00, 0x00, 0x00])] {
            let accepted = stationWiFiResponse(
                target: 0x0207,
                messageID: 0x2302,
                commandID: 0x47,
                payload: payload
            )
            XCTAssertEqual(Pocket4StationWiFiProfile.classifyJoinResponse(accepted, messageID: 0x2302), .accepted)
        }
        let joinRejected = stationWiFiResponse(
            target: 0x0207,
            messageID: 0x2302,
            commandID: 0x47,
            payload: Data([0x00, 0x01])
        )
        XCTAssertEqual(Pocket4StationWiFiProfile.classifyJoinResponse(joinRejected, messageID: 0x2302), .rejected)
    }

    // Synthetic typed packets for classifier coverage; these are not DJI captures.
    private func stationWiFiResponse(
        target: UInt16,
        messageID: UInt16,
        commandID: UInt8,
        payload: Data
    ) -> DUMLBLEPacket {
        DUMLBLEPacket(
            target: target,
            messageID: messageID,
            flags: 0,
            cmdSet: 0x07,
            cmdID: commandID,
            payload: payload
        )
    }

    func testPocket3PairingResponseClassifierUsesVerifiedResponseShapes() {
        let alreadyPaired = DUMLBLEPacket(
            target: Pocket3BLEProfile.pairingResponseTarget,
            messageID: 0x1234,
            flags: 0,
            cmdSet: Pocket3BLEProfile.pairingCommandSet,
            cmdID: Pocket3BLEProfile.pairingCommandID,
            payload: Data([0x00, 0x01])
        )
        XCTAssertEqual(
            Pocket3PairingResponseClassifier.classify(alreadyPaired),
            .alreadyPaired
        )

        let approvalRequest = DUMLBLEPacket(
            target: Pocket3BLEProfile.pairingResponseTarget,
            messageID: 0x1234,
            flags: 0,
            cmdSet: Pocket3BLEProfile.pairingCommandSet,
            cmdID: Pocket3BLEProfile.pairingApprovalRequestCommandID
        )
        XCTAssertEqual(
            Pocket3PairingResponseClassifier.classify(approvalRequest),
            .approvalRequest
        )

        let unrelatedPacket = DUMLBLEPacket(
            target: 0x0001,
            messageID: 0x1234,
            flags: 0,
            cmdSet: Pocket3BLEProfile.pairingCommandSet,
            cmdID: Pocket3BLEProfile.pairingCommandID,
            payload: Data([0x00, 0x01])
        )
        XCTAssertEqual(
            Pocket3PairingResponseClassifier.classify(unrelatedPacket),
            .unrecognized(payload: Data([0x00, 0x01]))
        )
    }

    func testDUMLBLEStreamDecoderIsCodecSelfConsistentForSplitAndMultipleFrames() throws {
        // This constructs frames through our codec only; it is not a copied or
        // claimed DJI hardware fixture.
        let codec = DUMLBLECodec()
        let first = try codec.encode(packet: DUMLBLEPacket(
            target: 0x0702,
            messageID: 0x1234,
            flags: 0x40,
            cmdSet: 0x07,
            cmdID: 0x45,
            payload: Data([0x01, 0x02])
        ))
        let second = try codec.encode(packet: DUMLBLEPacket(
            target: 0x0001,
            messageID: 0x4321,
            flags: 0x00,
            cmdSet: 0x02,
            cmdID: 0x10,
            payload: Data([0xAA])
        ))

        var decoder = DUMLBLEStreamDecoder(codec: codec)
        let splitIndex = first.count / 2
        XCTAssertEqual(try decoder.append(Data(first.prefix(splitIndex))), [])
        XCTAssertEqual(decoder.bufferedByteCount, splitIndex)
        XCTAssertEqual(
            try decoder.append(Data(first.dropFirst(splitIndex))),
            [try codec.decodePacket(rawBytes: first)]
        )
        XCTAssertEqual(decoder.bufferedByteCount, 0)

        let packets = try decoder.append(first + second)
        XCTAssertEqual(
            packets,
            [
                try codec.decodePacket(rawBytes: first),
                try codec.decodePacket(rawBytes: second)
            ]
        )
        XCTAssertEqual(decoder.bufferedByteCount, 0)
    }

    func testPocket3AdvertisementClassifierNeverConfirmsNameOnly() {
        let nameOnly = Pocket3AdvertisementClassifier.classify(name: "DJI Pocket 3")
        guard case let .unknown(evidence) = nameOnly else {
            return XCTFail("A name alone must not confirm or candidate-classify Pocket 3.")
        }
        XCTAssertTrue(evidence.nameMatchesPocket3Pattern)

        let candidate = Pocket3AdvertisementClassifier.classify(
            name: "DJI Pocket 3",
            serviceUUIDStrings: ["FFF0"]
        )
        guard case .pocket3Candidate = candidate else {
            return XCTFail("FFF0 plus a conservative name should be a candidate.")
        }

        let confirmed = Pocket3AdvertisementClassifier.classify(
            name: nil,
            manufacturerData: Data([0xAA, 0x08, 0x20, 0x00])
        )
        guard case .confirmed = confirmed else {
            return XCTFail("Documented company/model bytes should confirm Pocket 3.")
        }
    }
}
