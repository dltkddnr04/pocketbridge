import XCTest

@testable import PocketDevice

final class DeviceStateMachineTests: XCTestCase {
    func testValidLifecycleTransitions() throws {
        var machine = DeviceStateMachine()

        try machine.transition(to: .discovering)
        try machine.transition(to: .found)
        try machine.transition(to: .connecting)
        try machine.transition(to: .connected)

        XCTAssertEqual(machine.state, .connected)
    }

    func testInvalidTransitionPreservesCurrentState() {
        var machine = DeviceStateMachine()

        XCTAssertThrowsError(try machine.transition(to: .connected)) { error in
            guard case let DeviceStateTransitionError.invalidTransition(from, to) = error else {
                return XCTFail("Expected an invalid transition error.")
            }
            XCTAssertEqual(from, .idle)
            XCTAssertEqual(to, .connected)
        }
        XCTAssertEqual(machine.state, .idle)
    }
}
