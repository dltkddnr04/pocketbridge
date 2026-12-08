import Foundation
import XCTest

@testable import LiveView
@testable import VideoPipeline

final class LiveViewVideoPipelineTests: XCTestCase {
    func testPocketReassemblerRejectsShortAndWrongPacketTypeDatagrams() throws {
        var reassembler = PocketLiveViewFragmentReassembler()

        XCTAssertEqual(
            try reassembler.append(LiveViewFragment(rawBytes: Data(repeating: 0, count: 19))),
            .unsupported(reason: "Pocket live-view datagram is shorter than its headers and payload.")
        )

        XCTAssertEqual(
            try reassembler.append(LiveViewFragment(rawBytes: packet(type: 0x01, sequence: 0, payload: [0x00]))),
            .unsupported(reason: "Expected Pocket live-view datalink packet type 0x02.")
        )
    }

    func testPocketReassemblerEmitsExactDeclaredBodyAcrossDatagrams() throws {
        // Synthetic transport datagrams for parser coverage; these are not DJI captures.
        let encodedBody: [UInt8] = [0x00, 0x00, 0x00, 0x01, 0x65, 0x88, 0x84]
        let accessUnit = pocketAccessUnit(body: encodedBody, metadata: [1, 2, 3, 4, 5, 6, 7, 8])
        var reassembler = PocketLiveViewFragmentReassembler()

        let first = Array(accessUnit.prefix(11))
        let second = Array(accessUnit.dropFirst(first.count))
        XCTAssertEqual(
            try reassembler.append(LiveViewFragment(rawBytes: packet(
                sequence: 0xFFF8,
                group: 1,
                index: 0,
                payload: first
            ))),
            .needMoreData
        )

        let result = try reassembler.append(LiveViewFragment(rawBytes: packet(
            sequence: 0,
            group: 2,
            index: 1,
            payload: second
        )))
        XCTAssertEqual(result, .frame(EncodedVideoFrame(data: Data(encodedBody))))
    }

    func testPocketReassemblerReportsOversizedDeclaredBodyWithoutAllocatingIt() throws {
        var malformedHeader: [UInt8] = [0x00, 0x00, 0x01, 0xFF]
        malformedHeader += [0xFF, 0xFF, 0xFF, 0xFF]
        malformedHeader += Array(repeating: 0, count: 8)
        var reassembler = PocketLiveViewFragmentReassembler()

        XCTAssertEqual(
            try reassembler.append(LiveViewFragment(rawBytes: packet(
                sequence: 40,
                payload: malformedHeader
            ))),
            .unsupported(reason: "Pocket live-view AU declares an empty or oversized encoded body.")
        )
    }

    func testPocketReassemblerDiscardsPartialPictureAfterSequenceGap() throws {
        // Synthetic transport datagrams for parser coverage; these are not DJI captures.
        let original = pocketAccessUnit(body: [0x00, 0x00, 0x01, 0x65, 0x80])
        let replacement = pocketAccessUnit(body: [0x00, 0x00, 0x01, 0x65, 0x81])
        var reassembler = PocketLiveViewFragmentReassembler()

        XCTAssertEqual(
            try reassembler.append(LiveViewFragment(rawBytes: packet(
                sequence: 100,
                payload: Array(original.prefix(19))
            ))),
            .needMoreData
        )
        XCTAssertEqual(
            try reassembler.append(LiveViewFragment(rawBytes: packet(
                sequence: 116,
                payload: Array(original.dropFirst(19))
            ))),
            .needMoreData
        )
        XCTAssertEqual(
            try reassembler.append(LiveViewFragment(rawBytes: packet(sequence: 124, payload: replacement))),
            .frame(EncodedVideoFrame(data: Data([0x00, 0x00, 0x01, 0x65, 0x81])))
        )
    }

    func testPocketReassemblerDiscardsPartialPictureAfterReorderedDatagram() throws {
        // Synthetic transport datagrams for parser coverage; these are not DJI captures.
        let original = pocketAccessUnit(body: [0x00, 0x00, 0x01, 0x65, 0x80])
        let replacement = pocketAccessUnit(body: [0x00, 0x00, 0x01, 0x65, 0x82])
        var reassembler = PocketLiveViewFragmentReassembler()

        XCTAssertEqual(
            try reassembler.append(LiveViewFragment(rawBytes: packet(
                sequence: 100,
                payload: Array(original.prefix(19))
            ))),
            .needMoreData
        )
        XCTAssertEqual(
            try reassembler.append(LiveViewFragment(rawBytes: packet(
                sequence: 92,
                payload: Array(original.dropFirst(19))
            ))),
            .needMoreData
        )
        XCTAssertEqual(
            try reassembler.append(LiveViewFragment(rawBytes: packet(
                sequence: 108,
                payload: Array(original.dropFirst(19))
            ))),
            .needMoreData
        )
        XCTAssertEqual(
            try reassembler.append(LiveViewFragment(rawBytes: packet(sequence: 116, payload: replacement))),
            .frame(EncodedVideoFrame(data: Data([0x00, 0x00, 0x01, 0x65, 0x82])))
        )
    }

    func testSyntheticAnnexBParameterSetsSelectAVCOnlyAfterSPSAndPPS() throws {
        // Minimal synthetic elementary-stream NALs; these are not camera captures.
        let sps = annexB([0x67, 0x64, 0x00, 0x1F, 0x80])
        let pps = annexB([0x68, 0xEE, 0x06, 0xF2, 0x80])
        var detector = AnnexBParameterSetDetector()

        XCTAssertNil(try detector.inspect(accessUnit: sps))
        XCTAssertEqual(try detector.inspect(accessUnit: pps), .h264)
    }

    func testSyntheticAnnexBParameterSetsSelectHEVCAfterVpsSpsAndPps() throws {
        // Minimal synthetic elementary-stream NALs; these are not camera captures.
        let vps = annexB([0x40, 0x01, 0x80])
        let sps = annexB([0x42, 0x01, 0x80])
        let pps = annexB([0x44, 0x01, 0x80])
        var detector = AnnexBParameterSetDetector()

        XCTAssertNil(try detector.inspect(accessUnit: vps))
        XCTAssertNil(try detector.inspect(accessUnit: sps))
        XCTAssertEqual(try detector.inspect(accessUnit: pps), .hevc)
    }

    func testAmbiguousSyntheticNAL0x28DoesNotSelectAVC() throws {
        // 0x28 is intentionally tested without any AVC SPS; it is ambiguous with HEVC IRAP.
        // This is synthetic elementary-stream data, not a camera capture.
        var detector = AnnexBParameterSetDetector()

        XCTAssertNil(try detector.inspect(accessUnit: annexB([0x28, 0x01, 0x80])))
        XCTAssertNil(detector.detectedCodec)
    }

    func testVideoToolboxDecoderCanStartWithoutConfigureAndReportsMissingSets() async {
        // Synthetic elementary-stream data; this validates runtime setup without invoking VT decode.
        let decoder = VideoToolboxDecoder()
        do {
            _ = try await decoder.decode(EncodedVideoFrame(data: annexB([0x61, 0x80])))
            XCTFail("An inter NAL without detected parameter sets must report a typed error.")
        } catch let error as VideoDecoderError {
            XCTAssertEqual(
                error,
                .parameterSetsMissing(
                    reason: "A complete AVC SPS/PPS or HEVC VPS/SPS/PPS set has not arrived."
                )
            )
        } catch {
            XCTFail("Unexpected decoder error: \(error)")
        }
    }

    private func pocketAccessUnit(body: [UInt8], metadata: [UInt8] = Array(repeating: 0, count: 8)) -> [UInt8] {
        precondition(metadata.count == 8)
        var result: [UInt8] = [0x00, 0x00, 0x01, 0xFF]
        let length = UInt32(body.count)
        result += [
            UInt8(length & 0xFF),
            UInt8((length >> 8) & 0xFF),
            UInt8((length >> 16) & 0xFF),
            UInt8((length >> 24) & 0xFF)
        ]
        result += metadata
        result += body
        return result
    }

    private func packet(
        type: UInt8 = 0x02,
        sequence: UInt16,
        group: UInt8 = 0,
        index: UInt8 = 0,
        payload: [UInt8]
    ) -> Data {
        // Synthetic packet builder using the documented offsets; not a DJI capture.
        var bytes = [UInt8](repeating: 0, count: 20)
        bytes[4] = UInt8(sequence & 0xFF)
        bytes[5] = UInt8(sequence >> 8)
        bytes[6] = type
        bytes[16] = group
        bytes[17] = 0x0E
        bytes[18] = index
        bytes += payload
        return Data(bytes)
    }

    private func annexB(_ nalUnit: [UInt8]) -> Data {
        Data([0x00, 0x00, 0x01] + nalUnit)
    }
}
