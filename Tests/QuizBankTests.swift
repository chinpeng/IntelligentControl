import XCTest
@testable import ControlCore

final class QuizBankTests: XCTestCase {
    private let spelling = Card(grade: 3, subject: .english, hint: "填写单数。", prompts: [
        Prompt(text: "猫的英文", answer: "cat"), Prompt(text: "狗的英文", answer: "dog")
    ])

    func testEnabledSubjectAndGradeApplyToEveryVariant() {
        for grade in 1...9 {
            for subject in Subject.allCases {
                let bank = Bank(grade: grade, subjects: [subject], custom: [spelling])
                let cards = bank.pool
                XCTAssertEqual(cards.count, grade == 3 && subject == .english ? 2 : 1)
                for card in cards {
                    XCTAssertEqual(card.grade, grade)
                    XCTAssertEqual(card.subject, subject)
                    XCTAssertGreaterThanOrEqual(card.prompts.count, 2)
                    for prompt in card.prompts {
                        XCTAssertTrue(prompt.accepts(prompt.answer))
                        if subject == .english && grade <= 4 {
                            XCTAssertTrue(prompt.text.contains("英文"), prompt.text)
                        }
                    }
                }
            }
        }
    }

    func testOldTypedQuestionRetainsIdentityAndProgress() throws {
        let question = Question(card: spelling, index: 0)
        let json = try JSONEncoder().encode(question)
        var old = try XCTUnwrap(JSONSerialization.jsonObject(with: json) as? [String: Any])
        old["options"] = [String]()
        let decoded = try JSONDecoder().decode(Question.self, from: JSONSerialization.data(withJSONObject: old))
        var quiz = Challenge(count: 3, solved: 2, mistakes: 1, hinted: true, question: decoded, feedback: spelling.hint)
        var mix = Mix()
        let original = quiz
        try quiz.reissueLegacyQuestion(mix: &mix)
        XCTAssertEqual(quiz, original)
        XCTAssertEqual(quiz.question, question)
    }

    func testOfflineGradingRejectsHiddenKeysAndUndeclaredEquivalents() {
        for hidden in ["\u{200B}", "\u{FEFF}", "\u{2060}", "\u{0}", "c\u{200E}at"] {
            XCTAssertFalse(Prompt(text: "猫", answer: hidden).accepts(hidden))
        }
        let sentence = Prompt(text: "翻译", answer: "Good day!|Good day！")
        XCTAssertTrue(sentence.accepts(" ＧＯＯＤ　 \n day！ "))
        XCTAssertFalse(sentence.accepts("Good day。"))
        XCTAssertFalse(Prompt(text: "填整数", answer: "1").accepts("01"))
        XCTAssertTrue(Prompt(text: "可填分数", answer: "1|2/2").accepts(" ２/２ "))
    }

    func testUnsafeLegacyCardDoesNotBlockOtherRecallOrUnlockAlone() throws {
        var unsafe = spelling
        unsafe.id = UUID()
        unsafe.prompts[1].answer = "\u{200B}"
        var bank = Bank(grade: 3, subjects: [.english], builtIn: false, custom: [unsafe])
        XCTAssertTrue(bank.isValid, "Previously saved settings must remain readable for repair")
        var mix = Mix()
        var challenge = Challenge(count: 1)
        challenge.prepare(bank: bank, mix: &mix)
        XCTAssertNil(challenge.question)
        XCTAssertFalse(challenge.completed)
        let pending = Question(card: unsafe, index: 0)
        challenge.question = pending
        XCTAssertEqual(try challenge.submit(id: pending.id, input: "cat", bank: bank, mix: &mix), [])
        XCTAssertNil(challenge.question)
        XCTAssertFalse(challenge.completed)
        bank.custom.append(spelling)
        XCTAssertEqual(bank.pool, [spelling])
        for _ in 1...10 {
            let question = try XCTUnwrap(mix.draw(bank))
            XCTAssertEqual(question.card, spelling)
            XCTAssertTrue(question.playable)
        }
    }

    func testLegacyQuestionCannotBeSubmittedBeforeReissueAndRetainsMistakes() throws {
        let bank = Bank(grade: 3, subjects: [.english], builtIn: false, custom: [spelling])
        var mix = Mix()
        let old = Question(card: spelling, index: 0)
        let json = try JSONEncoder().encode(old)
        var row = try XCTUnwrap(JSONSerialization.jsonObject(with: json) as? [String: Any])
        row["options"] = ["cat", "bird", "fish", "duck"]
        let pending = try JSONDecoder().decode(Question.self, from: JSONSerialization.data(withJSONObject: row))
        var quiz = Challenge(count: 2, solved: 1, mistakes: 1, hinted: true, question: pending)
        XCTAssertThrowsError(try quiz.submit(id: old.id, input: "cat", bank: bank, mix: &mix))
        try quiz.reissueLegacyQuestion(mix: &mix)
        XCTAssertEqual(quiz.solved, 1)
        let replacement = try XCTUnwrap(quiz.question)
        XCTAssertNotEqual(replacement.id, old.id)
        XCTAssertEqual(replacement.prompt.text, "狗的英文")
        XCTAssertThrowsError(try quiz.submit(id: replacement.id, input: "\u{200B}", bank: bank, mix: &mix))
        XCTAssertEqual(quiz.mistakes, 1)
        XCTAssertEqual(try quiz.submit(id: replacement.id, input: replacement.prompt.answer, bank: bank, mix: &mix),
                       [.afterHint])
    }

    func testNumberPadPreservesLeadingZerosAndRejectsUntypableAnswers() throws {
        var card = Card(grade: 3, subject: .math, hint: "保留前导零。", prompts: [
            Prompt(text: "一写成两位数", answer: "01"), Prompt(text: "二写成两位数", answer: "02")
        ], numeric: true)
        var bank = Bank(grade: 3, subjects: [.math], builtIn: false, custom: [card])
        var mix = Mix()
        for _ in 1...4 {
            let question = try XCTUnwrap(mix.draw(bank))
            XCTAssertTrue(question.prompt.accepts(question.prompt.answer))
            XCTAssertFalse(question.prompt.accepts(String(question.prompt.answer.dropFirst())))
        }
        card.prompts[1].answer = "1/2"
        bank.custom = [card]
        XCTAssertNil(mix.draw(bank), "The variant cannot be typed on the number pad")
    }

    func testRepeatedMissesKeepKnowledgePointAndDoNotCountAsFirstRight() throws {
        let bank = Bank(grade: 3, subjects: [.math], count: 2, hints: false)
        var mix = Mix()
        var quiz = Challenge(count: bank.count)
        quiz.prepare(bank: bank, mix: &mix)
        let first = try XCTUnwrap(quiz.question)
        XCTAssertEqual(try quiz.submit(id: first.id, input: first.prompt.answer, bank: bank, mix: &mix), [.firstRight])
        quiz.prepare(bank: bank, mix: &mix)
        let missed = try XCTUnwrap(quiz.question)
        XCTAssertEqual(try quiz.submit(id: missed.id, input: "0", bank: bank, mix: &mix), [.firstWrong])
        XCTAssertNotNil(quiz.feedback)
        XCTAssertFalse(quiz.hinted)
        for _ in 1...3 {
            let variant = try XCTUnwrap(quiz.question)
            XCTAssertEqual(variant.card, missed.card)
            XCTAssertThrowsError(try quiz.submit(id: variant.id, input: variant.prompt.answer, bank: bank, mix: &mix))
            quiz.feedback = nil
            XCTAssertThrowsError(try quiz.submit(id: missed.id, input: missed.prompt.answer, bank: bank, mix: &mix))
            XCTAssertEqual(try quiz.submit(id: variant.id, input: "0", bank: bank, mix: &mix), [.wrongAgain, .hint])
            XCTAssertEqual(quiz.feedback, missed.card.hint)
            XCTAssertNotEqual(variant.prompt.text, quiz.question?.prompt.text)
            XCTAssertFalse(quiz.completed)
        }
        quiz.feedback = nil
        let final = try XCTUnwrap(quiz.question)
        XCTAssertEqual(try quiz.submit(id: final.id, input: final.prompt.answer, bank: bank, mix: &mix), [.afterHint])
        XCTAssertTrue(quiz.completed)
    }
}
