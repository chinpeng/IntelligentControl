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

    func testStricterLimitAppliesAcrossRoundsIncludingEarlyGrades() throws {
        for (grade, recall, limit, expected) in [
            (4, 90, 45, 10), (5, 50, 15, 15), (6, 100, 50, 0),
            (7, 50, 0, 0), (2, 60, 40, 20), (8, 50, 50, 50)
        ] {
            let bank = Bank(grade: grade, subjects: [.math], recall: recall, choiceLimit: limit)
            var mix = Mix()
            var choices = 0
            for draw in 1...100 {
                let previousChoice = mix.lastChoice
                let question = try XCTUnwrap(mix.draw(bank))
                if !question.options.isEmpty {
                    XCTAssertFalse(previousChoice)
                    XCTAssertEqual(Set(question.options).count, 4)
                    XCTAssertEqual(question.options.filter(question.prompt.accepts).count, 1)
                    choices += 1
                }
                XCTAssertLessThanOrEqual(choices * 100, expected * draw)
            }
            XCTAssertEqual(choices, expected)
        }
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
        var bank = Bank(grade: 3, subjects: [.english], recall: 50, choiceLimit: 50,
                        builtIn: false, custom: [unsafe])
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
            XCTAssertTrue(question.options.isEmpty)
        }
    }

    func testUnanswerablePendingChoiceIsReplacedWithoutScoringOrLosingProgress() throws {
        let bank = Bank(grade: 3, subjects: [.english], builtIn: false, custom: [spelling])
        var mix = Mix()
        let invalid = Question(card: spelling, index: 0, options: ["dog", "bird", "fish", "duck"])
        var quiz = Challenge(count: 2, solved: 1, mistakes: 1, hinted: true, question: invalid)
        XCTAssertEqual(try quiz.submit(id: invalid.id, input: "bird", bank: bank, mix: &mix), [])
        XCTAssertEqual(quiz.solved, 1)
        let replacement = try XCTUnwrap(quiz.question)
        XCTAssertNotEqual(replacement.id, invalid.id)
        XCTAssertTrue(replacement.options.isEmpty)
        XCTAssertThrowsError(try quiz.submit(id: replacement.id, input: "\u{200B}", bank: bank, mix: &mix))
        XCTAssertEqual(quiz.mistakes, 1)
        XCTAssertEqual(try quiz.submit(id: replacement.id, input: replacement.prompt.answer, bank: bank, mix: &mix),
                       [.afterHint])
    }

    func testNumberPadAndGeneratedOptionsCanActuallySubmitAnAcceptedAnswer() throws {
        var card = Card(grade: 3, subject: .math, hint: "保留前导零。", prompts: [
            Prompt(text: "一写成两位数", answer: "01"), Prompt(text: "二写成两位数", answer: "02")
        ], numeric: true)
        var bank = Bank(grade: 3, subjects: [.math], recall: 50, choiceLimit: 50,
                        builtIn: false, custom: [card])
        var mix = Mix()
        for _ in 1...4 {
            let question = try XCTUnwrap(mix.draw(bank))
            XCTAssertTrue(question.options.isEmpty, "Converting 01 to option 1 changes the declared answer")
        }
        card.prompts[1].answer = "1/2"
        bank.custom = [card]
        XCTAssertNil(mix.draw(bank), "The variant cannot be typed on the number pad")
    }

    func testRepeatedMissesKeepKnowledgePointAndDoNotCountAsFirstRight() throws {
        let bank = Bank(grade: 3, subjects: [.math], recall: 50, choiceLimit: 50, count: 2, hints: false)
        var mix = Mix()
        var quiz = Challenge(count: bank.count)
        quiz.prepare(bank: bank, mix: &mix)
        let first = try XCTUnwrap(quiz.question)
        XCTAssertEqual(try quiz.submit(id: first.id, input: first.prompt.answer, bank: bank, mix: &mix), [.firstRight])
        quiz.prepare(bank: bank, mix: &mix)
        let choice = try XCTUnwrap(quiz.question)
        let miss = try XCTUnwrap(choice.options.first { !choice.prompt.accepts($0) })
        XCTAssertEqual(try quiz.submit(id: choice.id, input: miss, bank: bank, mix: &mix), [.choice, .firstWrong])
        XCTAssertNotNil(quiz.feedback)
        XCTAssertFalse(quiz.hinted)
        for _ in 1...3 {
            let variant = try XCTUnwrap(quiz.question)
            XCTAssertEqual(variant.card, choice.card)
            XCTAssertTrue(variant.options.isEmpty)
            XCTAssertThrowsError(try quiz.submit(id: variant.id, input: variant.prompt.answer, bank: bank, mix: &mix))
            quiz.feedback = nil
            XCTAssertThrowsError(try quiz.submit(id: choice.id, input: choice.prompt.answer, bank: bank, mix: &mix))
            XCTAssertEqual(try quiz.submit(id: variant.id, input: "0", bank: bank, mix: &mix), [.wrongAgain, .hint])
            XCTAssertEqual(quiz.feedback, choice.card.hint)
            XCTAssertNotEqual(variant.prompt.text, quiz.question?.prompt.text)
            XCTAssertFalse(quiz.completed)
        }
        quiz.feedback = nil
        let final = try XCTUnwrap(quiz.question)
        XCTAssertEqual(try quiz.submit(id: final.id, input: final.prompt.answer, bank: bank, mix: &mix), [.afterHint])
        XCTAssertTrue(quiz.completed)
    }
}
