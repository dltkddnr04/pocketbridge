import XCTest

@testable import PocketDevice
import PocketProtocol
import PocketTransport

private actor QueuedChunkTransport: PocketTransport {
    private var state: TransportConnectionState = .idle
    private var chunks: [Data]

    init(chunks: [Data]) {
        self.chunks = chunks
    }

    var connectionState: TransportConnectionState { state }

    func connect() async throws {
        state = .connected
    }

    func disconnect() async {
        state = .disconnected
    }

    func send(_ data: Data) async throws {}

    func receive() async throws -> Data {
        guard !chunks.isEmpty else {
            throw PocketTransportError.receiveFailed(reason: "No queued test chunk remains.")
        }
        return chunks.removeFirst()
    }
}

final class PocketDeviceModelTests: XCTestCase {
    func testPocket3AndUnknownModelsRemainRepresentable() {
        XCTAssertNotEqual(PocketModel.pocket3, PocketModel.unknown)
        XCTAssertEqual(PocketModel.identified("future-model"), .identified("future-model"))
    }

    func testCapabilitiesDefaultToUnknownAndExposePerCapabilityStatus() {
        let unknown = PocketCapabilities.unknown
        XCTAssertEqual(unknown.status(for: .liveView), .unknown)
        XCTAssertEqual(unknown.status(for: .activeTrack), .unknown)

        let known = PocketCapabilities(
            liveView: .supported,
            activeTrack: .unsupported
        )
        XCTAssertEqual(known.status(for: .liveView), .supported)
        XCTAssertEqual(known.status(for: .activeTrack), .unsupported)
        XCTAssertEqual(known.status(for: .recording), .unknown)
    }

    func testReceiveDUMLBLEPacketRetainsEveryFrameFromOneChunk() async throws {
        let codec = DUMLBLECodec()
        let firstPacket = DUMLBLEPacket(
            target: 0x0702,
            messageID: 0x1234,
            flags: 0x40,
            cmdSet: 0x07,
            cmdID: 0x45,
            payload: Data([0x01, 0x02])
        )
        let secondPacket = DUMLBLEPacket(
            target: 0x0001,
            messageID: 0x4321,
            flags: 0x00,
            cmdSet: 0x02,
            cmdID: 0x10,
            payload: Data([0xAA])
        )
        let oneChunk = try codec.encode(packet: firstPacket)
            + codec.encode(packet: secondPacket)
        let transport = QueuedChunkTransport(chunks: [oneChunk])
        let device = PocketDevice(
            identifier: UUID(),
            transport: transport,
            codec: codec
        )

        try await device.connect()

        let receivedFirstPacket = try await device.receiveDUMLBLEPacket()
        let receivedSecondPacket = try await device.receiveDUMLBLEPacket()
        XCTAssertEqual(receivedFirstPacket, firstPacket)
        XCTAssertEqual(receivedSecondPacket, secondPacket)

        await device.disconnect()
    }
}
