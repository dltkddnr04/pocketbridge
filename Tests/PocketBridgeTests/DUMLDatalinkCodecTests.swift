import Foundation
import XCTest

@testable import PocketProtocol
@testable import PocketTransport

final class DUMLDatalinkCodecTests: XCTestCase {
    func testHandshakeUsesFreshAlignedBaseSequenceAndValidEnvelope() throws {
        let datagram = try DUMLDatalinkCodec.handshakeDatagram(
            sessionID: 0x1234,
            sequence: 0x5678,
            baseSequence: 0x9AB0
        )

        XCTAssertEqual(datagram.count, 48)
        XCTAssertEqual(Array(datagram[8..<10]), [0xB0, 0x9A])
        let header = try DUMLDatalinkCodec.decodeHeader(from: datagram)
        XCTAssertEqual(header.sessionID, 0x1234)
        XCTAssertEqual(header.sequence, 0x5678)
        XCTAssertEqual(header.packetType, DUMLDatalinkCodec.PacketType.handshake.rawValue)
    }

    func testHandshakeRejectsUnalignedBaseSequence() {
        XCTAssertThrowsError(
            try DUMLDatalinkCodec.handshakeDatagram(
                sessionID: 1,
                sequence: 8,
                baseSequence: 3
            )
        ) { error in
            XCTAssertEqual(error as? DUMLDatalinkCodec.CodecError, .sequenceMustBeEightAligned)
        }
    }

    func testWindowAckHasThreeDuplicatedLittleEndianCursors() throws {
        let datagram = try DUMLDatalinkCodec.windowAckDatagram(
            sessionID: 7,
            videoSequence: 0x1238,
            ackedDataSequence: 0x4560,
            extraSequence: 0x7890
        )

        XCTAssertEqual(datagram.count, 34)
        XCTAssertEqual(try DUMLDatalinkCodec.decodeHeader(from: datagram).sequence, 0)
        XCTAssertEqual(Array(datagram[8..<16]), [0x38, 0x12, 0x38, 0x12, 0, 0, 0, 0])
        XCTAssertEqual(Array(datagram[16..<24]), [0x60, 0x45, 0x60, 0x45, 0, 0, 0, 0])
        XCTAssertEqual(Array(datagram[24..<32]), [0x90, 0x78, 0x90, 0x78, 0, 0, 0, 0])
    }

    func testFirstClientSequenceFollowsTelemetryCursorWithUInt16Wraparound() {
        XCTAssertEqual(DUMLDatalinkSession.firstClientSequence(afterTelemetryCursor: 39_936), 39_944)
        XCTAssertEqual(DUMLDatalinkSession.firstClientSequence(afterTelemetryCursor: 0xFFF8), 0)
    }

    func testHeaderRejectsLengthAndXORCorruption() throws {
        let valid = try DUMLDatalinkCodec.handshakeDatagram(
            sessionID: 1,
            sequence: 8,
            baseSequence: 16
        )
        var wrongLength = valid
        wrongLength[0] ^= 1
        XCTAssertThrowsError(try DUMLDatalinkCodec.decodeHeader(from: wrongLength))

        var wrongXOR = valid
        wrongXOR[7] ^= 1
        XCTAssertThrowsError(try DUMLDatalinkCodec.decodeHeader(from: wrongXOR)) { error in
            XCTAssertEqual(error as? DUMLDatalinkCodec.CodecError, .invalidHeaderChecksum)
        }
    }
}
