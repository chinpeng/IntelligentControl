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
    }

    func testInterruptedResetKeepsExistingStoreAndRotatesBothCredentials() throws {
        var key = try ParentKey(pin: "001234", repeatPin: "001234")
        let recovery = try XCTUnwrap(key.recoveryToSave)
        XCTAssertTrue(key.needsInitialStore)
        key.confirmed = true
        var writes: [Data] = []
        let saved = try key.resetPIN("555000", repeatPin: "555000", recoveryCode: recovery.lowercased()) {
            writes.append(try JSONEncoder().encode($0))
        }
        XCTAssertEqual(writes.count, 1)
        var replacement = try JSONDecoder().decode(ParentKey.self, from: XCTUnwrap(writes.first))
        XCTAssertFalse(replacement.needsInitialStore)
        XCTAssertFalse(key.isConfirmation(of: replacement))
        XCTAssertFalse(try replacement.attempt(recovery, recoveryMode: true))
        XCTAssertFalse(try replacement.attempt("001234"))
        XCTAssertTrue(try replacement.attempt("555000"))
        let newCode = try XCTUnwrap(replacement.recoveryToSave)
        XCTAssertEqual(saved.recoveryToSave, newCode)
        XCTAssertNotEqual(newCode, recovery)

        // Another reset before confirmation must not grant initial setup either.
        var next = try replacement.resetPIN("123456", repeatPin: "123456", recoveryCode: newCode) { _ in }
        XCTAssertFalse(next.needsInitialStore)
        let pending = next
        next.confirmed = true
        XCTAssertTrue(next.isConfirmation(of: pending))
        XCTAssertFalse(next.isConfirmation(of: next))
        XCTAssertNil(next.recoveryToSave)
    }

    func testResetDuringFirstEnrollmentStillAllowsInitialSetup() throws {
        let key = try ParentKey(pin: "001234", repeatPin: "001234")
        let code = try XCTUnwrap(key.recoveryToSave)
        var replacement = try key.resetPIN("555000", repeatPin: "555000", recoveryCode: code) { _ in }
        XCTAssertTrue(replacement.needsInitialStore)
        replacement.confirmed = true
        XCTAssertFalse(replacement.needsInitialStore)
    }

    func testInvalidReplacementAndFailedWriteKeepCurrentCredentials() throws {
        var key = try ParentKey(pin: "001234", repeatPin: "001234")
        let code = try XCTUnwrap(key.recoveryToSave)
        key.confirmed = true
        for (pin, repeated) in [("555000", "555001"), ("123", "123"), ("001234", "001234")] {
            XCTAssertThrowsError(try key.resetPIN(pin, repeatPin: repeated, recoveryCode: code) { _ in
                XCTFail("Invalid replacement should not reach storage")
            })
        }
        enum SaveError: Error { case unavailable }
        XCTAssertThrowsError(try key.resetPIN("555000", repeatPin: "555000", recoveryCode: code) { _ in
            throw SaveError.unavailable
        }) { XCTAssertTrue($0 is SaveError) }
        XCTAssertTrue(try key.attempt("001234"))
        XCTAssertTrue(try key.attempt(code, recoveryMode: true))
        XCTAssertFalse(try key.attempt("555000"))
    }

    func testRejectedResetPersistsSharedCooldownBeforeReturningError() throws {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        var key = try ParentKey(pin: "001234", repeatPin: "001234")
        let code = try XCTUnwrap(key.recoveryToSave)
        key.confirmed = true
        for _ in 1...4 { XCTAssertFalse(try key.attempt("wrong", now: start)) }
        var persisted: Data?
        XCTAssertThrowsError(try key.resetPIN("555000", repeatPin: "555000", recoveryCode: "wrong", now: start) {
            persisted = try JSONEncoder().encode($0)
        })
        var loaded = try JSONDecoder().decode(ParentKey.self, from: XCTUnwrap(persisted))
        XCTAssertThrowsError(try loaded.attempt("001234", now: start.addingTimeInterval(59)))
        XCTAssertThrowsError(try loaded.resetPIN("555000", repeatPin: "555000", recoveryCode: code,
                                               now: start.addingTimeInterval(59)) { _ in XCTFail("Blocked") })
        let reset = try loaded.resetPIN("555000", repeatPin: "555000", recoveryCode: code,
                                        now: start.addingTimeInterval(60)) { _ in }
        XCTAssertFalse(reset.needsInitialStore)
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
        XCTAssertFalse(key.needsInitialStore)
        XCTAssertNil(key.recoveryToSave)
        XCTAssertTrue(try key.attempt("045612"))
        XCTAssertFalse(try key.attempt("000000"))
        XCTAssertTrue(try key.attempt("045612"))
    }

    func testDamagedPayloadCannotAuthorizeOrReplacePIN() throws {
        for data in [
            #"{"pin":"","recovery":"TEST-ONLY","failures":0,"confirmed":true}"#,
            #"{"pin":"045612","recovery":"","failures":0,"confirmed":true}"#,
            #"{"pin":"045612","recovery":"TEST-ONLY","failures":-1,"confirmed":true}"#
        ] {
            var key = try JSONDecoder().decode(ParentKey.self, from: Data(data.utf8))
            XCTAssertThrowsError(try key.attempt(""))
            XCTAssertThrowsError(try key.attempt("045612"))
            XCTAssertThrowsError(try key.resetPIN("555000", repeatPin: "555000", recoveryCode: "") { _ in
                XCTFail("A damaged item must not be overwritten")
            })
        }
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
