import SQLite3
import XCTest
@testable import ControlCore

private final class Recorder: Monitoring {
    struct Registration { let exemptionEnd: Date? }
    var registrations: [String: Registration] = [:]
    var minutes: Int?
    var watched = Set<String>()
    var shielded = Set<String>()
    var actions: [String] = []
    var failing = false
    func start(id: String, apps: Set<String>, minutes: Int, exemptionEnd: Date?) throws {
        actions.append("start")
        if failing { throw ControlError("expected failure") }
        XCTAssertFalse(apps.isEmpty)
        registrations[id] = Registration(exemptionEnd: exemptionEnd)
        watched = apps
        self.minutes = minutes
    }
    func isRegistered(_ id: String) -> Bool { registrations.keys.contains(id) }
    func shield(_ apps: Set<String>) {
        shielded = apps
        actions.append(apps.isEmpty ? "clear" : "block")
    }
    func retire(except id: String?) { registrations = registrations.filter { $0.key == id } }
}

final class ControlTests: XCTestCase {
    private let recorder = Recorder()
    private var db: Store!
    private let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent(".build/CoreQA/tests-\(UUID().uuidString)")
    private var now = Date(timeIntervalSince1970: 1_800_000_000)
    private let apps: Set<String> = ["A", "B"]

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        db = try Store(directory: folder, monitor: recorder, create: true)
        try runCommand(.refresh(authorized: true))
    }

    override func tearDownWithError() throws {
        db = nil
        try FileManager.default.removeItem(at: folder)
    }

    @discardableResult
    private func runCommand(_ command: Command) throws -> ControlState {
        try db.perform(command, now: now)
    }

    private func trigger() throws -> ControlState {
        let round = try runCommand(.configure(apps, 5))
        return try runCommand(.threshold(XCTUnwrap(round.activity)))
    }

    func testRoundOrderAndRepeatedThreshold() throws {
        let round = try runCommand(.configure(apps, 5))
        let id = try XCTUnwrap(round.activity)
        XCTAssertEqual(recorder.watched, apps)
        XCTAssertEqual(recorder.minutes, 5)
        db = try Store(directory: folder, monitor: recorder, create: false)
        XCTAssertEqual(try runCommand(.refresh(authorized: true)).activity, id)
        let pending = try runCommand(.threshold(id))
        XCTAssertEqual(recorder.shielded, apps)
        let q = try XCTUnwrap(pending.quiz?.question)
        recorder.actions = []
        let next = try runCommand(.answer(q.id, q.prompt.answer))
        XCTAssertEqual(recorder.actions, ["start", "clear"])
        XCTAssertNotEqual(next.activity, id)
        XCTAssertEqual(try runCommand(.threshold(id)), next)
        let second = try runCommand(.threshold(XCTUnwrap(next.activity)))
        XCTAssertEqual(second.stats[.threshold], 2)
        XCTAssertEqual(second.stats[.firstRight], 1)
        XCTAssertEqual(second.phase, .pending)
    }

    func testScopeLimitAndPendingReconfiguration() throws {
        XCTAssertEqual(try runCommand(.configure([], 5)).phase, .needsSetup)
        XCTAssertTrue(recorder.registrations.isEmpty)
        XCTAssertThrowsError(try runCommand(.configure(Set((0...50).map(String.init)), 5)))
        XCTAssertThrowsError(try runCommand(.configure(apps, 0)))
        let original = try trigger()
        let changed = try runCommand(.configure(["C"], 8))
        XCTAssertEqual(recorder.shielded, ["C"])
        XCTAssertEqual(recorder.minutes, 8)
        XCTAssertEqual(changed.quiz, original.quiz)
        let empty = try runCommand(.configure([], 7))
        XCTAssertNil(empty.activity)
        XCTAssertNotNil(empty.quiz)
        XCTAssertTrue(recorder.shielded.isEmpty)
        XCTAssertEqual(try runCommand(.configure(apps, 7)).quiz, original.quiz)
        XCTAssertEqual(recorder.shielded, apps)
    }

    func testTemporaryUnknownStatusPreservesRoundButDenialRetiresOldEvents() throws {
        let initial = try runCommand(.refresh(authorized: true))
        XCTAssertEqual(initial.minutes, 5)
        let maximum = Set((1...50).map(String.init))
        let started = try runCommand(.configure(maximum, 12))
        let id = try XCTUnwrap(started.activity)
        XCTAssertEqual(recorder.watched, maximum)
        XCTAssertEqual(recorder.minutes, 12)
        let unknown = try runCommand(.refresh(authorized: false))
        XCTAssertEqual(unknown.phase, .suspended)
        XCTAssertEqual(unknown.activity, id)
        XCTAssertEqual(unknown.apps, maximum)
        XCTAssertEqual(try runCommand(.refresh(authorized: true)), started)
        let revoked = try runCommand(.revokeAccess)
        XCTAssertTrue(revoked.apps.isEmpty)
        XCTAssertNil(revoked.activity)
        XCTAssertNil(revoked.registeredAt)
        XCTAssertTrue(recorder.registrations.isEmpty)
        XCTAssertThrowsError(try runCommand(.configure(maximum, 12)))
        XCTAssertEqual(try runCommand(.threshold(id)), revoked)
        db = try Store(directory: folder, monitor: recorder, create: false)
        let restored = try runCommand(.refresh(authorized: true))
        XCTAssertEqual(restored.phase, .needsSetup)
        XCTAssertEqual(restored.minutes, 12)
        XCTAssertTrue(recorder.registrations.isEmpty)
        let selected = try runCommand(.configure(["C"], restored.minutes))
        XCTAssertNotEqual(selected.activity, id)
        XCTAssertEqual(recorder.watched, ["C"])
        XCTAssertEqual(try runCommand(.threshold(id)), selected)
        XCTAssertEqual(try runCommand(.boundary(id)), selected)
        XCTAssertTrue(recorder.shielded.isEmpty)
    }

    func testRevocationFreezesPendingHintUntilReselection() throws {
        let question = try XCTUnwrap(trigger().quiz?.question)
        let hinted = try runCommand(.answer(question.id, "错误答案"))
        let variant = try XCTUnwrap(hinted.quiz?.question)
        XCTAssertNotNil(hinted.quiz?.feedback)
        try runCommand(.revokeAccess)
        let setup = try runCommand(.refresh(authorized: true))
        XCTAssertEqual(setup.quiz, hinted.quiz)
        for command in [Command.nextVariant, .answer(variant.id, variant.prompt.answer), .parentPass, .retry] {
            XCTAssertEqual(try runCommand(command), setup)
        }
        let resumed = try runCommand(.configure(["C"], 7))
        XCTAssertEqual(resumed.quiz, hinted.quiz)
        XCTAssertEqual(resumed.phase, .pending)
        XCTAssertEqual(recorder.shielded, ["C"])
        try runCommand(.nextVariant)
        let allowed = try runCommand(.answer(variant.id, variant.prompt.answer))
        XCTAssertEqual(allowed.stats[.afterHint], 1)
        XCTAssertEqual(allowed.stats[.parentPass], 0)
        XCTAssertEqual(allowed.phase, .idle)
        XCTAssertTrue(recorder.shielded.isEmpty)
    }

    func testFailureRetainsAnswerAndShieldUntilRetry() throws {
        let q = try XCTUnwrap(trigger().quiz?.question)
        recorder.failing = true
        let blocked = try runCommand(.answer(q.id, q.prompt.answer))
        XCTAssertEqual(blocked.phase, .suspended)
        XCTAssertTrue(blocked.quiz?.completed == true)
        XCTAssertEqual(recorder.shielded, apps)
        XCTAssertEqual(try runCommand(.refresh(authorized: true)), blocked)
        recorder.failing = false
        let allowed = try runCommand(.retry)
        XCTAssertEqual(allowed.stats[.firstRight], 1)
        XCTAssertNil(allowed.quiz)
        XCTAssertTrue(recorder.shielded.isEmpty)
    }

    func testFailedScopeChangeDoesNotApplyOldThresholdToNewApps() throws {
        let old = try XCTUnwrap(runCommand(.configure(apps, 5)).activity)
        recorder.failing = true
        let failure = try runCommand(.configure(["C"], 12))
        XCTAssertEqual(failure.phase, .suspended)
        XCTAssertEqual(recorder.shielded, ["C"])
        XCTAssertEqual(try runCommand(.threshold(old)).stats[.threshold], 0)
        recorder.failing = false
        let retried = try runCommand(.retry)
        XCTAssertEqual(retried.phase, .idle)
        XCTAssertNil(retried.quiz)
        XCTAssertEqual(recorder.watched, ["C"])
        XCTAssertEqual(recorder.minutes, 12)
        XCTAssertEqual(try runCommand(.boundary(old)), retried)
    }

    func testAbortedHistoryInsertRollsBackAnswerAndProvisionalSchedule() throws {
        let blocked = try trigger()
        let question = try XCTUnwrap(blocked.quiz?.question)
        let old = try XCTUnwrap(blocked.activity)
        var handle: OpaquePointer?
        XCTAssertEqual(sqlite3_open(folder.appendingPathComponent("control.sqlite").path, &handle), SQLITE_OK)
        defer { sqlite3_close(handle) }
        XCTAssertEqual(sqlite3_exec(handle, """
            CREATE TRIGGER fail_history BEFORE INSERT ON history
            BEGIN SELECT RAISE(ABORT, 'test failure'); END;
            """, nil, nil, nil), SQLITE_OK)
        let answer = Command.answer(question.id, question.prompt.answer)
        XCTAssertThrowsError(try runCommand(answer))
        XCTAssertThrowsError(try runCommand(.configure(["C"], 9)))
        XCTAssertEqual(recorder.shielded, apps)
        XCTAssertEqual(Set(recorder.registrations.keys), [old])
        XCTAssertEqual(sqlite3_exec(handle, "DROP TRIGGER fail_history", nil, nil, nil), SQLITE_OK)
        db = try Store(directory: folder, monitor: recorder, create: false)
        XCTAssertEqual(try runCommand(.refresh(authorized: true)), blocked)
        let result = try runCommand(answer)
        XCTAssertEqual(result.stats[.firstRight], 1)
        XCTAssertEqual(result.phase, .idle)
        XCTAssertEqual(recorder.registrations.count, 1)
    }

    func testFailedParentPassCannotBeGrantedByChildRetry() throws {
        let pending = try trigger()
        recorder.failing = true
        let failed = try runCommand(.parentPass)
        XCTAssertEqual(failed.phase, .suspended)
        XCTAssertEqual(failed.stats[.parentPass], 0)
        recorder.failing = false
        let retry = try runCommand(.retry)
        XCTAssertEqual(retry.quiz, pending.quiz)
        XCTAssertEqual(recorder.shielded, apps)
        let allowed = try runCommand(.parentPass)
        XCTAssertEqual(allowed.phase, .idle)
        XCTAssertEqual(allowed.stats[.parentPass], 1)
        XCTAssertEqual(allowed.stats.firstAttempts, 0)
    }

    func testTwoCompleteRoundsAcrossAppAndExtensionConnections() throws {
        let callback = try Store(directory: folder, monitor: recorder, create: false)
        var bank = Bank()
        bank.grade = 5
        bank.subjects = [.math]
        bank.recall = 50
        bank.choiceLimit = 50
        bank.count = 2
        try runCommand(.updateBank(bank))
        var state = try runCommand(.configure(apps, 5))
        for round in 1...2 {
            let id = try XCTUnwrap(state.activity)
            let pending = try callback.perform(.threshold(id), now: now)
            XCTAssertEqual(try callback.perform(.threshold(id), now: now), pending)
            XCTAssertEqual(try runCommand(.refresh(authorized: true)), pending)
            let recall = try XCTUnwrap(pending.quiz?.question)
            XCTAssertTrue(recall.options.isEmpty)
            let second = try runCommand(.answer(recall.id, recall.prompt.answer))
            XCTAssertThrowsError(try runCommand(.answer(recall.id, recall.prompt.answer)))
            let choice = try XCTUnwrap(second.quiz?.question)
            XCTAssertEqual(choice.options.count, 4)
            let wrong = try XCTUnwrap(choice.options.first { !choice.prompt.accepts($0) })
            try runCommand(.answer(choice.id, wrong))
            db = try Store(directory: folder, monitor: recorder, create: false)
            let variant = try XCTUnwrap(runCommand(.nextVariant).quiz?.question)
            for option in choice.options { XCTAssertThrowsError(try runCommand(.answer(choice.id, option))) }
            XCTAssertEqual(recorder.shielded, apps)
            XCTAssertTrue(variant.options.isEmpty)
            state = try runCommand(.answer(variant.id, variant.prompt.answer))
            XCTAssertNotEqual(state.activity, id)
            XCTAssertEqual(try callback.perform(.threshold(id), now: now), state)
            XCTAssertEqual(state.phase, .idle)
            XCTAssertEqual(state.stats.firstAttempts, round * 2)
            for record in [Record.threshold, .choice, .hint, .firstRight, .firstWrong, .afterHint, .variant] {
                XCTAssertEqual(state.stats[record], round, record.rawValue)
            }
            XCTAssertTrue(recorder.shielded.isEmpty)
        }
    }

    func testWrongHintVariantPersistsAcrossReopenAndStaleAnswersFail() throws {
        let q = try XCTUnwrap(trigger().quiz?.question)
        let wrong = try runCommand(.answer(q.id, "错"))
        XCTAssertNotNil(wrong.quiz?.feedback)
        try db.checkpoint()
        db = try Store(directory: folder, monitor: recorder, create: false)
        XCTAssertEqual(try runCommand(.refresh(authorized: true)), wrong)
        let v = try XCTUnwrap(wrong.quiz?.question)
        XCTAssertNotEqual(v.prompt.text, q.prompt.text)
        XCTAssertEqual(v.card.id, q.card.id)
        XCTAssertThrowsError(try runCommand(.answer(v.id, v.prompt.answer)))
        try runCommand(.nextVariant)
        XCTAssertThrowsError(try runCommand(.answer(q.id, q.prompt.answer)))
        let result = try runCommand(.answer(v.id, v.prompt.answer))
        XCTAssertEqual(result.stats.firstAttempts, 1)
        XCTAssertEqual(result.stats[.firstRight], 0)
        XCTAssertEqual(result.stats[.afterHint], 1)
        XCTAssertEqual(result.stats[.variant], 1)
        XCTAssertEqual(result.stats[.hint], 1)
    }

    func testChoiceCannotBeRetried() throws {
        var bank = Bank()
        bank.grade = 5
        bank.subjects = [.math]
        bank.recall = 50
        bank.choiceLimit = 50
        bank.count = 2
        try runCommand(.updateBank(bank))
        let q = try XCTUnwrap(trigger().quiz?.question)
        let second = try runCommand(.answer(q.id, q.prompt.answer))
        XCTAssertEqual(recorder.shielded, apps)
        let pick = try XCTUnwrap(second.quiz?.question)
        XCTAssertEqual(pick.options.count, 4)
        let wrong = try XCTUnwrap(pick.options.first { !pick.prompt.accepts($0) })
        try runCommand(.answer(pick.id, wrong))
        let variant = try runCommand(.nextVariant)
        XCTAssertEqual(variant.stats[.choice], 1)
        XCTAssertEqual(variant.quiz?.question?.options, [])
        XCTAssertThrowsError(try runCommand(.answer(pick.id, pick.prompt.answer)))
        XCTAssertEqual(recorder.shielded, apps)
    }

    func testNoBankAndGuardianPass() throws {
        var bank = Bank()
        bank.builtIn = false
        try runCommand(.updateBank(bank))
        let pending = try trigger()
        XCTAssertNotNil(pending.quiz)
        XCTAssertNil(pending.quiz?.question)
        XCTAssertEqual(recorder.shielded, apps)
        let parent = try runCommand(.parentPass)
        XCTAssertEqual(parent.stats.firstAttempts, 0)
        XCTAssertEqual(parent.stats[.parentPass], 1)
        XCTAssertEqual(parent.phase, .idle)
        try runCommand(.threshold(XCTUnwrap(parent.activity)))
        bank.builtIn = true
        XCTAssertNotNil(try runCommand(.updateBank(bank)).quiz?.question)
    }

    func testExpiryAndNextDayWithPendingQuiz() throws {
        let before = try trigger()
        now.addTimeInterval(86_400)
        XCTAssertEqual(try runCommand(.boundary(XCTUnwrap(before.activity))).quiz, before.quiz)
        XCTAssertThrowsError(try runCommand(.exempt(14)))
        let once = try runCommand(.exempt(15))
        XCTAssertEqual(once.phase, .exemption)
        XCTAssertEqual(once.quiz, before.quiz)
        XCTAssertTrue(recorder.shielded.isEmpty)
        XCTAssertThrowsError(try runCommand(.exempt(30)))
        now = try XCTUnwrap(once.exemptionEnd)
        recorder.failing = true
        let expired = try runCommand(.boundary(XCTUnwrap(once.activity)))
        XCTAssertEqual(expired.phase, .suspended)
        XCTAssertEqual(recorder.shielded, apps)
        recorder.failing = false
        let retried = try runCommand(.retry)
        XCTAssertEqual(retried.phase, .pending)
        XCTAssertEqual(retried.quiz, before.quiz)
        XCTAssertEqual(retried.stats[.exemption], 1)
    }

    func testNewDayAndExpiryWithoutPendingQuiz() throws {
        let initial = try runCommand(.configure(apps, 6))
        now.addTimeInterval(86_400)
        let today = try runCommand(.refresh(authorized: true))
        XCTAssertNotEqual(today.activity, initial.activity)
        let once = try runCommand(.exempt(15))
        now.addTimeInterval(901)
        let resumed = try runCommand(.refresh(authorized: true))
        XCTAssertNotEqual(resumed.activity, once.activity)
        XCTAssertEqual(resumed.phase, .idle)
        XCTAssertEqual(try runCommand(.boundary(XCTUnwrap(once.activity))), resumed)
    }

    func testLateThresholdBeforeNewDayBoundaryDoesNotCreateDebt() throws {
        let yesterday = try runCommand(.configure(apps, 9))
        let stale = try XCTUnwrap(yesterday.activity)
        now.addTimeInterval(86_400)
        let today = try runCommand(.threshold(stale))
        XCTAssertEqual(today.phase, .idle)
        XCTAssertEqual(today.stats[.threshold], 0)
        XCTAssertNotEqual(today.activity, stale)
        XCTAssertEqual(recorder.minutes, 9)
        XCTAssertTrue(recorder.shielded.isEmpty)
        XCTAssertEqual(try runCommand(.boundary(stale)), today)
        let pending = try runCommand(.threshold(XCTUnwrap(today.activity)))
        XCTAssertEqual(pending.stats[.threshold], 1)
        XCTAssertEqual(recorder.shielded, apps)
    }

    func testRepairedExemptionDoesNotExtendDeadlineOrCountTwice() throws {
        let pending = try trigger()
        now.addTimeInterval(0.75)
        let once = try runCommand(.exempt(15))
        let deadline = try XCTUnwrap(once.exemptionEnd)
        XCTAssertGreaterThanOrEqual(deadline.timeIntervalSince(now), 900)
        XCTAssertLessThan(deadline.timeIntervalSince(now), 901)
        now.addTimeInterval(880)
        recorder.registrations.removeAll()
        db = try Store(directory: folder, monitor: recorder, create: false)
        let restored = try runCommand(.refresh(authorized: true))
        let restoredID = try XCTUnwrap(restored.activity)
        XCTAssertNotEqual(restoredID, once.activity)
        XCTAssertEqual(recorder.registrations[restoredID]?.exemptionEnd, deadline)
        XCTAssertEqual(restored.stats[.exemption], 1)
        XCTAssertEqual(try runCommand(.boundary(XCTUnwrap(once.activity))), restored)
        XCTAssertEqual(try runCommand(.threshold(XCTUnwrap(pending.activity))), restored)
        now = deadline
        let expired = try runCommand(.boundary(restoredID))
        XCTAssertEqual(expired.stats[.expired], 1)
        XCTAssertEqual(expired.quiz, pending.quiz)
        XCTAssertEqual(recorder.shielded, apps)
        XCTAssertEqual(try runCommand(.boundary(restoredID)), expired)
    }

    func testCustomBankValidationAndReportAfterUnhintedRetry() throws {
        var bank = Bank()
        bank.builtIn = false
        bank.hints = false
        bank.subjects = [.english]
        bank.custom = [Card(grade: 1, subject: .english, hint: "拼写", prompts: [
            Prompt(text: "蓝色", answer: "blue"), Prompt(text: "红色", answer: "red")
        ])]
        try runCommand(.updateBank(bank))
        var invalid = bank
        invalid.custom[0].prompts[1].answer = "red| "
        XCTAssertThrowsError(try runCommand(.updateBank(invalid)))
        invalid.custom[0].prompts[1] = bank.custom[0].prompts[0]
        XCTAssertThrowsError(try runCommand(.updateBank(invalid)))
        let pending = try trigger()
        let first = try XCTUnwrap(pending.quiz?.question)
        XCTAssertThrowsError(try runCommand(.answer(first.id, "  ")))
        try runCommand(.answer(first.id, "错误"))
        db = try Store(directory: folder, monitor: recorder, create: false)
        let variant = try XCTUnwrap(runCommand(.nextVariant).quiz?.question)
        let input = variant.prompt.text == "红色" ? " ＲＥＤ " : " ＢＬＵＥ "
        let result = try runCommand(.answer(variant.id, input))
        XCTAssertEqual(result.bank, bank)
        XCTAssertEqual(result.stats.firstAttempts, 1)
        XCTAssertEqual(result.stats[.firstWrong], 1)
        XCTAssertEqual(result.stats[.afterRetry], 1)
        XCTAssertEqual(result.stats[.hint], 0)
        XCTAssertEqual(result.stats[.afterHint], 0)
        XCTAssertEqual(result.phase, .idle)
    }

    func testLostPermissionAndInterruptedCommit() throws {
        try runCommand(.configure(apps, 5))
        recorder.shielded = apps
        let recovered = try runCommand(.refresh(authorized: true))
        XCTAssertEqual(recovered.phase, .pending)
        XCTAssertEqual(try runCommand(.refresh(authorized: false)).phase, .suspended)
        XCTAssertEqual(try runCommand(.refresh(authorized: true)).quiz, recovered.quiz)
        XCTAssertEqual(recorder.shielded, apps)
    }

    func testOfflineNormalizationAndAlternatives() {
        XCTAssertTrue(Prompt(text: "x", answer: "One Two").accepts(" ＯＮＥ　   Two "))
        XCTAssertTrue(Prompt(text: "x", answer: "1|2/2").accepts("２/２"))
        XCTAssertFalse(Prompt(text: "x", answer: "1").accepts("2/2"))
        XCTAssertFalse(Prompt(text: "x", answer: "好").accepts("好。"))
        XCTAssertFalse(Prompt(text: "x", answer: "好|").accepts(" "))
    }

    func testGradeCoverageAndChoiceLimit() throws {
        for grade in 1...9 {
            var bank = Bank()
            bank.grade = grade
            XCTAssertEqual(Set(bank.pool.map(\.subject)), [.chinese, .math])
            bank.subjects.insert(.english)
            XCTAssertEqual(bank.pool.count, 3)
            var mix = Mix()
            var choices = 0
            for _ in 1...100 {
                let previous = mix.lastChoice
                let next = try XCTUnwrap(mix.draw(bank))
                if !next.options.isEmpty {
                    XCTAssertFalse(previous)
                    XCTAssertEqual(Set(next.options).count, 4)
                    XCTAssertTrue(next.options.contains(next.prompt.answer))
                    choices += 1
                }
            }
            XCTAssertEqual(choices, grade < 3 ? 10 : 20)
        }
    }
}
