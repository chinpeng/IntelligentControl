import XCTest
@testable import ControlCore

private final class Recorder: Monitoring {
    var active: String?
    var minutes: Int?
    var watched = Set<String>()
    var shielded = Set<String>()
    var actions: [String] = []
    var failing = false
    func start(id: String, apps: Set<String>, minutes: Int, exemptionEnd: Date?) throws {
        actions.append("start")
        if failing { throw ControlError("expected failure") }
        XCTAssertFalse(apps.isEmpty)
        active = id
        watched = apps
        self.minutes = minutes
    }
    func isRegistered(_ id: String) -> Bool { active == id }
    func shield(_ apps: Set<String>) {
        shielded = apps
        actions.append(apps.isEmpty ? "clear" : "block")
    }
    func retire(except id: String?) { active = id }
}

final class ControlTests: XCTestCase {
    private let recorder = Recorder()
    private var db: Store!
    private let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent(".build/tests-\(UUID().uuidString)")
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
        XCTAssertNil(recorder.active)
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
