import XCTest
@testable import ControlCore

// Test-only credentials. No Keychain, Apple Account or real device is used.
final class ParentAccessTests: XCTestCase {
    func testPINEnrollmentAndRecoveryAreSeparate() throws {
        for invalid in ["", "00123", "0012345", "１２３４５６", "12345a"] {
            XCTAssertThrowsError(try ParentKey(pin: invalid, repeatPin: invalid))
        }
        XCTAssertThrowsError(try ParentKey(pin: "001234", repeatPin: "001235"))
        var key = try ParentKey(pin: "001234", repeatPin: "001234")
        let recovery = try XCTUnwrap(key.recoveryToSave)
        key.confirmed = true
        XCTAssertNil(key.recoveryToSave)
        XCTAssertFalse(try key.attempt(recovery))
        XCTAssertFalse(try key.attempt("001234", recoveryMode: true))
        XCTAssertTrue(try key.attempt(recovery.lowercased(), recoveryMode: true))
        var replacement = try ParentKey(pin: "555000", repeatPin: "555000")
        XCTAssertFalse(try replacement.attempt(recovery, recoveryMode: true))
        XCTAssertFalse(try replacement.attempt("001234"))
        XCTAssertTrue(try replacement.attempt("555000"))
    }

    func testCooldownSurvivesSerializationAndAlsoAppliesToRecovery() throws {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        var key = try ParentKey(pin: "001234", repeatPin: "001234")
        let recovery = try XCTUnwrap(key.recoveryToSave)
        for attempt in 1...5 {
            XCTAssertFalse(try key.attempt("wrong", recoveryMode: attempt.isMultiple(of: 2), now: start))
            key = try JSONDecoder().decode(ParentKey.self, from: JSONEncoder().encode(key))
        }
        XCTAssertThrowsError(try key.attempt("001234", now: start.addingTimeInterval(59)))
        XCTAssertThrowsError(try key.attempt(recovery, recoveryMode: true, now: start.addingTimeInterval(59)))
        XCTAssertTrue(try key.attempt("001234", now: start.addingTimeInterval(60)))
    }

    func testExistingKeyPayloadAndSuccessfulLoginResetFailures() throws {
        let data = Data(#"{"pin":"045612","recovery":"TEST-ONLY","failures":4,"confirmed":true}"#.utf8)
        var key = try JSONDecoder().decode(ParentKey.self, from: data)
        XCTAssertNil(key.recoveryToSave)
        XCTAssertTrue(try key.attempt("045612"))
        XCTAssertFalse(try key.attempt("000000"))
        XCTAssertTrue(try key.attempt("045612"))
    }

    func testSessionDeadlineAndPrivilegedCommands() {
        let start = ContinuousClock.now
        let session = ParentSession(start: start)
        XCTAssertTrue(session.isActive(at: start.advanced(by: .seconds(299))))
        XCTAssertFalse(session.isActive(at: start.advanced(by: .seconds(300))))
        XCTAssertFalse(session.isActive(at: start.advanced(by: .seconds(301))))
        for command in [Command.configure([], 5), .updateBank(Bank()), .parentPass, .exempt(15)] {
            XCTAssertTrue(command.requiresParentSession)
        }
        for command in [Command.answer(UUID(), "2"), .nextVariant, .retry] {
            XCTAssertFalse(command.requiresParentSession)
        }
    }
}
