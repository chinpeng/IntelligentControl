import XCTest
@testable import ControlCore

// Real on-disk state, with no dependency on the device Keychain or Screen Time.
final class HardeningTests: XCTestCase {
    private final class Monitor: Monitoring {
        var shielded = Set<AppToken>()
        var registrations = Set<String>()
        var failRegistration = false
        var clears = 0

        func start(id: String, apps: Set<AppToken>, minutes: Int, exemptionEnd: Date?) throws {
            if failRegistration { throw ControlError("Test registration failure") }
            registrations.insert(id)
        }

        func isRegistered(_ id: String) -> Bool { registrations.contains(id) }
        func retire(except id: String?) { registrations = registrations.filter { $0 == id } }
        func shield(_ apps: Set<AppToken>) {
            if !shielded.isEmpty && apps.isEmpty { clears += 1 }
            shielded = apps
        }
    }

    private let monitor = Monitor()
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent(".build/HardeningQA/tests-\(UUID())")
    private var db: Store!

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        db = try Store(directory: directory, monitor: monitor, create: true)
        try send(.refresh(authorized: true))
    }

    override func tearDownWithError() throws {
        db = nil
        try FileManager.default.removeItem(at: directory)
    }

    @discardableResult
    private func send(_ command: Command) throws -> ControlState {
        try db.perform(command, now: now)
    }

    private func startQuiz(_ bank: Bank) throws -> ControlState {
        try send(.updateBank(bank))
        let round = try send(.configure(["A"], 8))
        return try send(.threshold(XCTUnwrap(round.activity)))
    }

    func testResetReopensPendingQuizAndCannotInitializeMissingStore() throws {
        let pending = try startQuiz(Bank())
        var key = try ParentKey(pin: "001234", repeatPin: "001234")
        let code = try XCTUnwrap(key.recoveryToSave)
        key.confirmed = true
        let reset = try key.resetPIN("555000", repeatPin: "555000", recoveryCode: code) { _ in }
        db = nil
        let empty = directory.appendingPathComponent("empty")
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: false)
        XCTAssertThrowsError(try Store(directory: empty, monitor: monitor, create: reset.needsInitialStore))
        db = try Store(directory: directory, monitor: monitor, create: reset.needsInitialStore)
        XCTAssertEqual(try send(.refresh(authorized: true)), pending)
        XCTAssertEqual(monitor.shielded, ["A"])
        XCTAssertEqual(monitor.clears, 0)
    }

    func testBankLossAfterHintPreservesProgressAndRejectsStaleVariantAcrossRestart() throws {
        let bank = Bank(subjects: [.chinese], count: 2)
        let first = try XCTUnwrap(startQuiz(bank).quiz?.question)
        let second = try XCTUnwrap(send(.answer(first.id, first.prompt.answer)).quiz?.question)
        let wrong = try send(.answer(second.id, "错误答案"))
        let stale = try XCTUnwrap(wrong.quiz?.question)
        let empty = try send(.updateBank(Bank(subjects: [], count: 1)))
        XCTAssertNil(empty.quiz?.question)
        XCTAssertEqual(empty.quiz?.count, 2)
        XCTAssertEqual(empty.quiz?.solved, 1)
        XCTAssertEqual(empty.stats, wrong.stats)

        db = try Store(directory: directory, monitor: monitor, create: false)
        for command in [Command.refresh(authorized: true), .nextVariant, .retry] {
            XCTAssertEqual(try send(command), empty)
        }
        XCTAssertThrowsError(try send(.answer(stale.id, stale.prompt.answer)))
        let repaired = try send(.updateBank(bank))
        let fresh = try XCTUnwrap(repaired.quiz?.question)
        XCTAssertTrue(fresh.options.isEmpty)
        XCTAssertThrowsError(try send(.answer(stale.id, stale.prompt.answer)))
        XCTAssertEqual(monitor.shielded, ["A"])
        XCTAssertEqual(monitor.clears, 0)
        let next = try send(.answer(fresh.id, fresh.prompt.answer))
        XCTAssertEqual(next.phase, .idle)
        XCTAssertEqual(next.stats.firstAttempts, 2)
        XCTAssertEqual(next.stats[.firstRight], 1)
        XCTAssertEqual(next.stats[.afterHint], 1)
        XCTAssertEqual(monitor.clears, 1)
    }

    func testRevokedExemptionWithEmptyBankSurvivesRestartAndFailedReselection() throws {
        let pending = try startQuiz(Bank(builtIn: false))
        let once = try send(.exempt(15))
        let expiryID = try XCTUnwrap(once.activity)
        let late = try XCTUnwrap(once.exemptionEnd).addingTimeInterval(1)
        try send(.revokeAccess)
        XCTAssertTrue(monitor.registrations.isEmpty)

        db = try Store(directory: directory, monitor: monitor, create: false)
        let authorized = try send(.refresh(authorized: true))
        XCTAssertEqual(authorized.phase, .needsSetup)
        XCTAssertEqual(authorized.minutes, 8)
        XCTAssertEqual(authorized.quiz, pending.quiz)
        monitor.failRegistration = true
        let failed = try send(.configure(["B"], authorized.minutes))
        XCTAssertEqual(failed.phase, .suspended)
        XCTAssertEqual(monitor.shielded, ["B"])
        monitor.failRegistration = false
        let resumed = try send(.retry)
        XCTAssertEqual(resumed.phase, .pending)
        XCTAssertEqual(resumed.quiz, pending.quiz)
        XCTAssertEqual(try db.perform(.boundary(expiryID), now: late), resumed)
        XCTAssertEqual(try db.perform(.threshold(XCTUnwrap(pending.activity)), now: late), resumed)
        XCTAssertEqual(resumed.stats.firstAttempts, 0)
        XCTAssertEqual(resumed.stats[.parentPass], 0)
        XCTAssertEqual(monitor.shielded, ["B"])
        XCTAssertEqual(monitor.clears, 1, "Only the original exemption allowed access")
    }
}
