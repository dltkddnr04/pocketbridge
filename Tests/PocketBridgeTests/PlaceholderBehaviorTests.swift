import Foundation
import XCTest

@testable import CameraControl
@testable import DeviceDiscovery
@testable import LiveView
@testable import PocketTransport

final class PlaceholderBehaviorTests: XCTestCase {
    func testUnconfiguredLiveViewReceiverDoesNotInterpretBytes() async throws {
        let receiver = UnconfiguredLiveViewReceiver()

        let result = await receiver.ingest(Data([0x10, 0x20]))

        XCTAssertEqual(
            result,
            .unsupported(reason: "Live view transport and stream framing are not configured.")
        )
    }

    func testUnconfiguredTransportReportsUnavailable() async {
        let transport = UnconfiguredTransport()

        do {
            try await transport.connect()
            XCTFail("An unconfigured transport must not connect.")
        } catch let error as PocketTransportError {
            XCTAssertEqual(
                error,
                .unavailable(reason: "No transport endpoint has been configured.")
            )
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testPocket3BLEConfigurationUsesVerifiedCharacteristics() {
        let configuration = BLETransportConfiguration.pocket3Default

        XCTAssertEqual(configuration.serviceUUIDStrings, ["FFF0"])
        XCTAssertEqual(configuration.notifyCharacteristicUUIDString, "FFF4")
        XCTAssertEqual(configuration.writeCharacteristicUUIDString, "FFF5")
        XCTAssertGreaterThan(configuration.connectionTimeout, .zero)
    }

    func testPocket4AdvertisementUsesAccumulatedEvidenceNotItsName() {
        let identifier = UUID(uuidString: "E4B585B4-AD33-DB51-BD4A-892DE3342122")!
        let firstAdvertisement = BluetoothDeviceMerger.mergingAdvertisement(
            id: identifier,
            current: nil,
            name: "YunThirdEye",
            advertisedServiceIdentifiers: ["FFF0"],
            rssi: -38,
            manufacturerSummary: nil
        )
        XCTAssertEqual(firstAdvertisement.classification, .unknown)

        let mergedAdvertisement = BluetoothDeviceMerger.mergingAdvertisement(
            id: identifier,
            current: firstAdvertisement,
            name: nil,
            advertisedServiceIdentifiers: [],
            rssi: -38,
            manufacturerSummary: BluetoothManufacturerSummary(
                companyIdentifier: 0x08AA,
                modelBytes: Data([0x21, 0x00]),
                dataLength: 16
            )
        )

        XCTAssertEqual(mergedAdvertisement.name, "YunThirdEye")
        XCTAssertEqual(mergedAdvertisement.classification, .pocketCandidate)
        XCTAssertEqual(mergedAdvertisement.supportStatus, .pocketCandidate)
        XCTAssertEqual(mergedAdvertisement.advertisedServiceIdentifiers, ["FFF0"])
        XCTAssertEqual(mergedAdvertisement.rssi, -38)
        XCTAssertTrue(mergedAdvertisement.classificationEvidence.contains("service FFF0"))
        XCTAssertTrue(mergedAdvertisement.classificationEvidence.contains("manufacturer 0x08AA"))
        XCTAssertTrue(mergedAdvertisement.classificationEvidence.contains("observed model marker 0x21"))

        let partialRepeat = BluetoothDeviceMerger.mergingAdvertisement(
            id: identifier,
            current: mergedAdvertisement,
            name: nil,
            advertisedServiceIdentifiers: [],
            rssi: -39,
            manufacturerSummary: BluetoothManufacturerSummary(
                companyIdentifier: 0x08AA,
                modelBytes: nil,
                dataLength: 2
            )
        )
        XCTAssertEqual(partialRepeat.manufacturerSummary.dataLength, 16)
        XCTAssertEqual(partialRepeat.classification, .pocketCandidate)
        XCTAssertEqual(partialRepeat.rssi, -39)
    }

    func testPocketNameAloneNeverClassifiesAsSupportedDevice() {
        XCTAssertEqual(
            BluetoothAdvertisementClassifier.classify(
                name: "YunThirdEye",
                serviceIdentifiers: [],
                manufacturerSummary: .init()
            ),
            .unknown
        )
    }

    func testBLEDiagnosticsDoNotIncludeRawBytesByDefault() {
        let store = BLEDiagnosticEventStore()
        store.record(BLEDiagnosticEvent(
            deviceIdentifier: UUID(),
            direction: .tx,
            length: 4
        ))

        XCTAssertNil(store.events.first?.rawBytes)
    }

    func testCameraControlPlaceholderDoesNotInventCommands() async {
        let client = UnconfiguredCameraControlClient()

        do {
            try await client.send(.recenter)
            XCTFail("An unconfigured client must not send a command.")
        } catch let error as CameraControlError {
            XCTAssertEqual(
                error,
                .protocolUnavailable(reason: "No verified camera-control command encoder is configured.")
            )
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }
}
