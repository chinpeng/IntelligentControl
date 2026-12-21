import SQLite3
import XCTest
@testable import ControlCore

private final class ReportMonitor: Monitoring {
    var shielded = Set<String>()
    var activities = Set<String>()
    func start(id: String, apps: Set<String>, minutes: Int, exemptionEnd: Date?) throws {
        activities.insert(id)
    }
    func isRegistered(_ id: String) -> Bool { activities.contains(id) }
    func shield(_ apps: Set<String>) { shielded = apps }
    func retire(except id: String?) { activities = activities.filter { $0 == id } }
}

final class ReportsStorageTests: XCTestCase {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private let monitor = ReportMonitor()
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private var store: Store!
    private var reader: OpaquePointer?

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        store = try Store(directory: folder, monitor: monitor, create: true)
        XCTAssertEqual(sqlite3_open_v2(folder.appendingPathComponent("control.sqlite").path,
                                       &reader, SQLITE_OPEN_READWRITE, nil), SQLITE_OK)
        try send(.refresh(authorized: true))
        try send(.configure(["A"], 7))
    }

    override func tearDownWithError() throws {
        sqlite3_close(reader)
        store = nil
        try FileManager.default.removeItem(at: folder)
    }

    @discardableResult
    private func send(_ command: Command) throws -> ControlState {
        try store.perform(command, now: now)
    }

    private func execute(_ sql: String) throws {
        guard sqlite3_exec(reader, sql, nil, nil, nil) == SQLITE_OK else {
            throw ControlError(String(cString: sqlite3_errmsg(reader)))
        }
    }

    // Inspect SQLite directly: no refresh, checkpoint or closing the writer
    // can make an uncommitted result appear to have been persisted.
    private func snapshot() throws -> ControlState {
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        let sql = "SELECT payload FROM control WHERE id=1"
        XCTAssertEqual(sqlite3_prepare_v2(reader, sql, -1, &statement, nil), SQLITE_OK)
        XCTAssertEqual(sqlite3_step(statement), SQLITE_ROW)
        let data = Data(bytes: try XCTUnwrap(sqlite3_column_blob(statement, 0)),
                        count: Int(sqlite3_column_bytes(statement, 0)))
        return try JSONDecoder().decode(ControlState.self, from: data)
    }

    private func column(_ sql: String) throws -> [String] {
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        XCTAssertEqual(sqlite3_prepare_v2(reader, sql, -1, &statement, nil), SQLITE_OK)
        var rows = [String]()
        var status = sqlite3_step(statement)
        while status == SQLITE_ROW {
            rows.append(String(cString: try XCTUnwrap(sqlite3_column_text(statement, 0))))
            status = sqlite3_step(statement)
        }
        XCTAssertEqual(status, SQLITE_DONE)
        return rows
    }

    private func pendingQuestion() throws -> Question {
        let round = try XCTUnwrap(snapshot().activity)
        return try XCTUnwrap(send(.threshold(round)).quiz?.question)
    }

    func testLegacySelectionIsReissuedOnceAndOldTapsCannotUnlock() throws {
        let card = Card(grade: 1, subject: .math, hint: "加法", prompts: [
            Prompt(text: "1 + 2", answer: "3"), Prompt(text: "4 + 5", answer: "9")
        ], numeric: true)
        let bank = Bank(subjects: [.math], count: 2, builtIn: false, custom: [card])
        try send(.updateBank(bank))
        let first = try pendingQuestion()
        let pending = try send(.answer(first.id, first.prompt.answer))
        let old = try XCTUnwrap(pending.quiz?.question)
        try execute("""
            UPDATE control SET payload = CAST(json_set(CAST(payload AS TEXT),
                '$.bank.recall', 50, '$.bank.choiceLimit', 50,
                '$.mix.credit', 150, '$.mix.lastChoice', json('true'),
                '$.quiz.question.options', json_array('1','2','3','9'),
                '$.stats.counts[#]', 'choice', '$.stats.counts[#]', 1) AS BLOB);
            INSERT INTO history VALUES (0, 'choice');
            """)
        let history = try column("SELECT kind FROM history ORDER BY rowid")
        let payload = try column("SELECT hex(payload) FROM control")
        XCTAssertThrowsError(try send(.answer(old.id, old.prompt.answer)))
        try execute("CREATE TRIGGER skip BEFORE UPDATE ON control BEGIN SELECT RAISE(IGNORE); END")
        XCTAssertThrowsError(try send(.refresh(authorized: true)))
        XCTAssertEqual(try column("SELECT hex(payload) FROM control"), payload)
        XCTAssertEqual(monitor.shielded, ["A"])
        try execute("DROP TRIGGER skip")

        let restored = try send(.refresh(authorized: true))
        let fresh = try XCTUnwrap(restored.quiz?.question)
        XCTAssertEqual(restored.phase, .pending)
        XCTAssertEqual(restored.quiz?.solved, 1)
        XCTAssertEqual(restored.bank, bank)
        XCTAssertEqual(restored.activity, pending.activity)
        XCTAssertEqual(restored.stats[.legacyChoice], 1)
        XCTAssertEqual(restored.stats.firstAttempts, 1)
        XCTAssertEqual(fresh.card, old.card)
        XCTAssertNotEqual(fresh.prompt, old.prompt)
        XCTAssertNotEqual(fresh.id, old.id)
        let json = try XCTUnwrap(column("SELECT CAST(payload AS TEXT) FROM control").first)
        for key in ["options", "recall", "choiceLimit", "credit", "lastChoice"] {
            XCTAssertFalse(json.contains("\"\(key)\""))
        }
        store = try Store(directory: folder, monitor: monitor, create: false)
        XCTAssertEqual(try send(.refresh(authorized: true)), restored)
        for input in ["1", "2", "3", "9"] { XCTAssertThrowsError(try send(.answer(old.id, input))) }
        XCTAssertEqual(try column("SELECT kind FROM history ORDER BY rowid"), history)
        XCTAssertEqual(monitor.shielded, ["A"])
        let solved = try send(.answer(fresh.id, fresh.prompt.answer))
        XCTAssertEqual(solved.phase, .idle)
        XCTAssertEqual(solved.stats[.firstRight], 2)
        XCTAssertEqual(solved.stats[.legacyChoice], 1)
        XCTAssertEqual(try column("SELECT kind FROM history WHERE kind='choice'"), ["choice"])
    }

    func testScoresAndEventsCommitImmediatelyWithoutCheckpoint() throws {
        XCTAssertEqual(try column("PRAGMA journal_mode"), ["wal"])
        let first = try pendingQuestion()
        let right = try send(.answer(first.id, first.prompt.answer))
        XCTAssertEqual(try snapshot(), right)

        var question = try pendingQuestion()
        for _ in 1...2 {
            let miss = try send(.answer(question.id, "错误"))
            XCTAssertEqual(try snapshot(), miss)
            question = try XCTUnwrap(send(.nextVariant).quiz?.question)
        }
        let learned = try send(.answer(question.id, question.prompt.answer))
        XCTAssertEqual(try snapshot(), learned)
        _ = try pendingQuestion()
        let skipped = try send(.parentPass)
        XCTAssertEqual(try snapshot(), skipped)
        XCTAssertEqual(skipped.stats.firstAttempts, 2)
        XCTAssertEqual(skipped.stats[.firstRight], 1)
        XCTAssertEqual(skipped.stats[.afterHint], 1)
        XCTAssertEqual(skipped.stats[.parentPass], 1)
        XCTAssertEqual(try column("SELECT kind FROM history WHERE kind NOT IN ('registered', 'threshold') ORDER BY rowid"),
                       ["firstRight", "firstWrong", "hint", "variant", "wrongAgain", "hint",
                        "variant", "afterHint", "parentPass"])
    }

    func testPassiveCheckpointLeavesReadersAndBusinessStateAlone() throws {
        try execute("BEGIN")
        let before = try snapshot()
        let events = try column("SELECT kind FROM history ORDER BY rowid")
        let pending = try send(.threshold(XCTUnwrap(before.activity)))
        XCTAssertFalse(try store.checkpoint())
        XCTAssertEqual(try snapshot(), before)
        try execute("COMMIT")
        XCTAssertEqual(try snapshot(), pending)
        XCTAssertTrue(try store.checkpoint())
        XCTAssertEqual(try snapshot(), pending)
        XCTAssertEqual(try column("SELECT kind FROM history ORDER BY rowid"), events + ["threshold"])
        XCTAssertEqual(monitor.shielded, ["A"])
    }

    func testSkippedWriteRollsBackStateAndHistoryBeforeUnshielding() throws {
        let question = try pendingQuestion()
        let before = try snapshot()
        let events = try column("SELECT kind FROM history ORDER BY rowid")
        for operation in ["UPDATE ON control", "INSERT ON history WHEN NEW.kind='registered'"] {
            try execute("CREATE TRIGGER skip BEFORE \(operation) BEGIN SELECT RAISE(IGNORE); END")
            XCTAssertThrowsError(try send(.answer(question.id, question.prompt.answer)))
            XCTAssertEqual(try snapshot(), before)
            XCTAssertEqual(try column("SELECT kind FROM history ORDER BY rowid"), events)
            XCTAssertEqual(monitor.activities, [try XCTUnwrap(before.activity)])
            XCTAssertEqual(monitor.shielded, ["A"])
            try execute("DROP TRIGGER skip")
        }
        XCTAssertEqual(try send(.answer(question.id, question.prompt.answer)).stats[.firstRight], 1)
    }

    func testRecoveryPreservesExistingDataAndDoesNotReseedMissingState() throws {
        _ = try pendingQuestion()
        let before = try snapshot()
        let events = try column("SELECT kind FROM history ORDER BY rowid")
        store = try Store(directory: folder, monitor: monitor, create: true)
        XCTAssertEqual(try snapshot(), before)
        try execute("DELETE FROM control")
        XCTAssertThrowsError(try Store(directory: folder, monitor: monitor, create: true))
        XCTAssertTrue(try column("SELECT id FROM control").isEmpty)
        XCTAssertEqual(try column("SELECT kind FROM history ORDER BY rowid"), events)
        XCTAssertEqual(monitor.shielded, ["A"])
    }

    func testCorruptProgressCannotCompleteQuizOrOverwriteOriginalRow() throws {
        _ = try pendingQuestion()
        try execute("UPDATE control SET payload=CAST(json_set(CAST(payload AS TEXT), '$.quiz.count', 0) AS BLOB)")
        let damaged = try column("SELECT hex(payload) FROM control")
        XCTAssertThrowsError(try send(.retry))
        XCTAssertThrowsError(try send(.refresh(authorized: true)))
        XCTAssertEqual(try column("SELECT hex(payload) FROM control"), damaged)
        XCTAssertEqual(monitor.shielded, ["A"])
    }

    func testLegacyUnplayableCardRemainsReadableForRepair() throws {
        let legacy = Card(grade: 1, subject: .math, hint: "填分数", prompts: [
            Prompt(text: "一半", answer: "1/2"), Prompt(text: "四分之一", answer: "1/4")
        ], numeric: true)
        let saved = try send(.updateBank(Bank(builtIn: false, custom: [legacy])))
        store = try Store(directory: folder, monitor: monitor, create: false)
        let pending = try send(.threshold(XCTUnwrap(saved.activity)))
        XCTAssertEqual(pending.bank.custom, [legacy])
        XCTAssertEqual(pending.phase, .pending)
        XCTAssertNil(pending.quiz?.question)
        XCTAssertNotNil(try send(.updateBank(Bank())).quiz?.question)
        XCTAssertEqual(monitor.shielded, ["A"])
    }

    func testUnknownAuthorizationAndRevocationPersistDifferentStates() throws {
        let question = try pendingQuestion()
        let missed = try send(.answer(question.id, "错误"))
        let once = try send(.exempt(15))
        try send(.refresh(authorized: false))
        let unknown = try snapshot()
        XCTAssertEqual(unknown.apps, ["A"])
        XCTAssertEqual(unknown.activity, once.activity)
        XCTAssertEqual(unknown.exemptionEnd, once.exemptionEnd)
        try send(.revokeAccess)
        let revoked = try snapshot()
        XCTAssertFalse(revoked.authorized)
        XCTAssertTrue(revoked.apps.isEmpty)
        XCTAssertNil(revoked.activity)
        XCTAssertNil(revoked.exemptionEnd)
        XCTAssertEqual(revoked.minutes, 7)
        XCTAssertEqual(revoked.quiz, missed.quiz)
        XCTAssertEqual(revoked.stats, once.stats)
        store = try Store(directory: folder, monitor: monitor, create: false)
        XCTAssertEqual(try send(.refresh(authorized: false)), revoked)
    }
}
