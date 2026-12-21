import Foundation

enum Subject: String, CaseIterable, Codable {
    case math = "数学", chinese = "语文", english = "英语"
}

struct Prompt: Codable, Equatable {
    var text: String
    var answer: String

    static func normalize(_ text: String) -> String {
        let mapped = text.unicodeScalars.map { scalar -> UnicodeScalar in
            switch scalar.value {
            case 0xFF10...0xFF19, 0xFF21...0xFF3A, 0xFF41...0xFF5A:
                return UnicodeScalar(scalar.value - 0xFEE0)!
            default: return scalar
            }
        }
        return String(String.UnicodeScalarView(mapped))
            .split(whereSeparator: \.isWhitespace).joined(separator: " ").lowercased()
    }

    var keys: [String] {
        answer.components(separatedBy: "|").map(Self.normalize)
    }
    var valid: Bool {
        !Self.normalize(text).isEmpty && text.count <= 300 && answer.count <= 200 &&
            keys.allSatisfy { !$0.isEmpty && $0.count <= 80 }
    }

    // Reject invisible characters rather than silently stripping them into a match.
    static func readable(_ text: String) -> Bool {
        text.unicodeScalars.allSatisfy {
            let properties = $0.properties
            return properties.isWhitespace || (!properties.isDefaultIgnorableCodePoint &&
                properties.generalCategory != .control && properties.generalCategory != .format)
        }
    }

    func accepts(_ input: String) -> Bool {
        let normalized = Self.normalize(input)
        return valid && Self.readable(answer) && !normalized.isEmpty && keys.contains(normalized)
    }
}

struct Card: Identifiable, Codable, Equatable {
    var id = UUID()
    var grade: Int
    var subject: Subject
    var hint: String
    var prompts: [Prompt]
    var numeric = false

    var valid: Bool {
        (1...9).contains(grade) && !Prompt.normalize(hint).isEmpty && hint.count <= 150 &&
            prompts.count >= 2 && prompts.allSatisfy(\.valid) &&
            Set(prompts.map { Prompt.normalize($0.text) }).count == prompts.count
    }

    var readable: Bool {
        Prompt.readable(hint) && prompts.allSatisfy { Prompt.readable($0.text) && Prompt.readable($0.answer) }
    }

    // Keep old saved cards readable for the parent to repair. A card can be drawn
    // only if every variant can also be answered without the choice buttons.
    var playable: Bool {
        guard valid && readable else { return false }
        return !numeric || prompts.allSatisfy { prompt in
            prompt.keys.contains { $0.allSatisfy { $0.isASCII && $0.isNumber } }
        }
    }
}

struct Bank: Codable, Equatable {
    var grade = 1
    var subjects: Set<Subject> = [.math, .chinese]
    var recall = 80
    var choiceLimit = 20
    var count = 1
    var hints = true
    var builtIn = true
    var custom: [Card] = []

    var isValid: Bool {
        (1...9).contains(grade) && (1...10).contains(count) && (50...100).contains(recall) &&
            (0...50).contains(choiceLimit) && custom.count <= 200 && custom.allSatisfy(\.valid)
    }

    var pool: [Card] {
        let all = custom + (builtIn ? Lessons.cards(grade) : [])
        return all.filter { $0.grade == grade && subjects.contains($0.subject) && $0.playable }
    }
}

struct Mix: Codable, Equatable {
    var credit = 0
    var lastChoice = false
    var previous: String?

    mutating func draw(_ bank: Bank) -> Question? {
        guard bank.isValid else { return nil }
        let pool = bank.pool
        guard !pool.isEmpty else { return nil }
        let cap = min(100 - bank.recall, bank.choiceLimit)
        credit = min(credit + (bank.grade <= 2 ? cap / 2 : cap), 150)
        let choices = pool.filter { $0.subject == .math && $0.numeric }
        let choose = !lastChoice && credit >= 100 && !choices.isEmpty
        guard let card = (choose ? choices : pool).randomElement() else { return nil }
        let indices = card.prompts.indices.filter { card.prompts[$0].text != previous }
        let index = indices.randomElement() ?? 0
        var question = Question(card: card, index: index)
        if choose, let number = Int(question.prompt.answer), (0...100_000).contains(number),
           question.prompt.accepts(String(number)) {
            let base = max(0, number - Int.random(in: 0...3))
            question.options = (base...(base + 3)).map(String.init).shuffled()
            credit -= 100
        }
        previous = question.prompt.text
        lastChoice = !question.options.isEmpty
        return question
    }
}

struct Question: Codable, Equatable, Identifiable {
    var id = UUID()
    let card: Card
    let index: Int
    var options: [String] = []
    var prompt: Prompt { card.prompts[index] }

    var playable: Bool {
        guard card.playable, card.prompts.indices.contains(index) else { return false }
        return options.isEmpty || (options.count == 4 && Set(options).count == 4 &&
            options.filter(prompt.accepts).count == 1)
    }
}

struct Challenge: Codable, Equatable {
    let count: Int
    var solved = 0
    var mistakes = 0
    var hinted = false
    var question: Question?
    var feedback: String?
    var completed: Bool { solved >= count }

    mutating func prepare(bank: Bank, mix: inout Mix) {
        question = mix.draw(bank)
    }

    mutating func replaceQuestion() {
        question = nil
        feedback = nil
        // A parent edit does not erase a failed first attempt.
    }

    mutating func submit(id: UUID, input: String, bank: Bank, mix: inout Mix) throws -> [Record] {
        guard !completed, feedback == nil, let current = question, current.id == id,
              input.count <= 200, Prompt.readable(input), !Prompt.normalize(input).isEmpty,
              current.options.isEmpty || current.options.contains(input) else {
            throw ControlError("请按当前题目作答。")
        }
        // A pending question may predate the stricter input checks. Redraw
        // without counting an attempt or advancing the challenge.
        guard current.playable else {
            replaceQuestion()
            prepare(bank: bank, mix: &mix)
            return []
        }
        var events: [Record] = current.options.isEmpty ? [] : [.choice]
        if current.prompt.accepts(input) {
            events.append(mistakes == 0 ? .firstRight : (hinted ? .afterHint : .afterRetry))
            solved += 1
            mistakes = 0
            hinted = false
            question = nil
        } else {
            events.append(mistakes == 0 ? .firstWrong : .wrongAgain)
            mistakes += 1
            if bank.hints || mistakes > 1 {
                feedback = current.card.hint
                events.append(.hint)
                hinted = true
            } else {
                feedback = "再仔细想想，下一题考查同一个知识点。"
            }
            let next = (current.index + 1) % current.card.prompts.count
            question = Question(card: current.card, index: next)
            mix.previous = question?.prompt.text
            mix.lastChoice = false
        }
        return events
    }
}
