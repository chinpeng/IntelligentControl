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

    // Keep older cards readable for repair, but require every variant to be
    // answerable on the keyboard we present.
    var playable: Bool {
        guard valid && readable else { return false }
        return !numeric || prompts.allSatisfy { prompt in
            prompt.keys.contains { $0.allSatisfy { $0.isASCII && $0.isNumber } }
        }
    }
}

struct Bank: Codable, Equatable {
    static let customLimit = 200

    var grade = 1
    var subjects: Set<Subject> = [.math, .chinese]
    var count = 1
    var hints = true
    var builtIn = true
    var custom: [Card] = []

    var isValid: Bool {
        (1...9).contains(grade) && (1...10).contains(count) &&
            custom.count <= Self.customLimit && custom.allSatisfy(\.valid)
    }

    var pool: [Card] {
        let all = custom + (builtIn ? Lessons.cards(grade) : [])
        return all.filter { $0.grade == grade && subjects.contains($0.subject) && $0.playable }
    }
}

/// A read-only preview. Only an explicit confirmation produces a new bank.
struct QuizImport: Identifiable {
    static let byteLimit = 1_048_576
    static let rowLimit = 500
    private static let columns = ["年级", "科目", "题干", "标准答案", "变式题干", "变式标准答案", "提示"]
    static let template: Data = {
        let lines = [
            columns.joined(separator: ","),
            "1,语文,一（ ）红花,朵,一（ ）小鸟,只,想想合适的量词。",
            "1,数学,口算：10 减 3 等于几？（填数字或汉字）,7|七,口算：10 减 4 等于几？（填数字或汉字）,6|六,从十开始往回数。",
            #"3,英语,"请填空：""Hello, ____!""（世界）",world,"请填空：""Hello, ____!""（朋友）",friend,用英文填写一个单词。"#
        ]
        return Data(("\u{FEFF}" + lines.joined(separator: "\r\n") + "\r\n").utf8)
    }()

    enum Outcome {
        case valid(Card), duplicate(Card), invalid(String)
    }
    struct Row: Identifiable {
        let line: Int
        let outcome: Outcome
        var id: Int { line }
    }

    let id = UUID()
    let rows: [Row]
    let additions: [Card]
    let duplicates: Int
    private let original: [Card]
    var errors: Int { rows.count - additions.count - duplicates }
    var blockedReason: String? {
        if additions.isEmpty { return "没有可追加的新题。" }
        let remaining = Bank.customLimit - original.count
        if additions.count > remaining {
            return "自编题还可添加 \(remaining) 组。请减少文件中的新题或先删除旧题并保存，本次不会截取部分新题。"
        }
        return nil
    }

    func appending(to bank: Bank) throws -> Bank {
        guard original == bank.custom else { throw ControlError("自编题清单已变更，请重新选择文件。") }
        if let blockedReason { throw ControlError(blockedReason) }
        var updated = bank
        updated.custom += additions
        guard updated.isValid else { throw ControlError("请检查题库与规则设置。") }
        return updated
    }

    // Match either stem, even if a later file swaps variants or changes answers.
    private struct Stem: Hashable {
        let grade: Int
        let subject: Subject
        let text: String

        static func keys(_ card: Card) -> [Stem] {
            card.prompts.map { Stem(grade: card.grade, subject: card.subject, text: Prompt.normalize($0.text)) }
        }
    }

    init(data: Data, bank: Bank) throws {
        original = bank.custom
        var seen = Set(original.flatMap(Stem.keys))
        var rows = [Row]()
        var additions = [Card]()
        var duplicates = 0
        for (line, fields) in try Self.parse(data) {
            do {
                let card = try Self.card(fields)
                let keys = Stem.keys(card)
                if seen.isDisjoint(with: keys) {
                    seen.formUnion(keys)
                    additions.append(card)
                    rows.append(Row(line: line, outcome: .valid(card)))
                } else {
                    duplicates += 1
                    rows.append(Row(line: line, outcome: .duplicate(card)))
                }
            } catch {
                rows.append(Row(line: line, outcome: .invalid(error.localizedDescription)))
            }
        }
        self.rows = rows
        self.additions = additions
        self.duplicates = duplicates
    }

    private static func card(_ fields: [String]) throws -> Card {
        guard fields.count == columns.count else { throw ControlError("应为 7 列，请检查分隔符和引号。") }
        guard fields.allSatisfy(Prompt.readable) else { throw ControlError("含不可见字符，请重新输入。") }
        let values = fields.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        for (title, value) in zip(columns, values) {
            guard !value.isEmpty else { throw ControlError("缺少\(title)。") }
            guard value.utf8.count <= 4096 else { throw ControlError("\(title)过长。") }
        }
        guard let grade = Int(Prompt.normalize(values[0])), (1...9).contains(grade) else {
            throw ControlError("年级请填 1–9。")
        }
        guard let subject = Subject(rawValue: values[1]) else { throw ControlError("科目请填语文、数学或英语。") }
        let prompts = [Prompt(text: values[2], answer: values[3]), Prompt(text: values[4], answer: values[5])]
        guard prompts.allSatisfy(\.valid) else {
            throw ControlError("题干最多 300 字；答案最多 200 字，用 | 分隔的每项须为 1–80 字。")
        }
        let card = Card(grade: grade, subject: subject, hint: values[6], prompts: prompts)
        guard card.playable else { throw ControlError("题干与变式须不同，提示最多 150 字。") }
        return card
    }

    // Bound the read itself; provider metadata may be missing or stale.
    init(file: URL, bank: Bank) throws {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var data = Data()
        while data.count <= Self.byteLimit,
              let chunk = try handle.read(upToCount: Self.byteLimit + 1 - data.count), !chunk.isEmpty {
            data.append(chunk)
        }
        try self.init(data: data, bank: bank)
    }

    // Quoted fields can span lines. A broken quote makes record boundaries
    // ambiguous, so reject the file instead of silently merging or splitting rows.
    private static func parse(_ data: Data) throws -> [(Int, [String])] {
        guard data.count <= byteLimit else { throw ControlError("文件请控制在 1 MB 以内。") }
        guard var text = String(data: data, encoding: .utf8) else {
            throw ControlError("文件编码不正确，请导出 UTF-8 CSV。")
        }
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
        text = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")

        enum Mode { case start, plain, quoted, afterQuote }
        var mode = Mode.start
        var records = [(Int, [String])]()
        var fields = [String]()
        var field = ""
        var line = 1
        var start = 1

        func endField() {
            // One extra column is enough to diagnose a malformed row.
            if fields.count <= columns.count { fields.append(field) }
            field = ""
            mode = .start
        }
        func endRow() throws {
            endField()
            defer { fields.removeAll(keepingCapacity: true) }
            if fields.count == 1 && fields[0].allSatisfy(\.isWhitespace) { return }
            guard records.count <= rowLimit else { throw ControlError("每个文件最多 \(rowLimit) 行题目。") }
            records.append((start, fields))
        }
        for scalar in text.unicodeScalars {
            if scalar == "\n" { line += 1 }
            switch (mode, scalar) {
            case (.start, "\""): mode = .quoted
            case (.quoted, "\""): mode = .afterQuote
            case (.afterQuote, "\""): field.append("\""); mode = .quoted
            case (.quoted, _): field.unicodeScalars.append(scalar)
            case (_, ","): endField()
            case (_, "\n"): try endRow(); start = line
            case (.afterQuote, _), (.plain, "\""):
                throw ControlError("第 \(line) 行引号格式错误，请用表格应用重新导出 CSV。")
            default: field.unicodeScalars.append(scalar); mode = .plain
            }
        }
        guard mode != .quoted else { throw ControlError("第 \(start) 行的引号未闭合。") }
        try endRow()
        guard records.first?.1.map({ $0.trimmingCharacters(in: .whitespacesAndNewlines) }) == columns else {
            throw ControlError("请使用模板的 7 列表头和英文逗号，勿更改列名或顺序。")
        }
        guard records.count > 1 else { throw ControlError("没有题目，请在表头下方填写。") }
        return Array(records.dropFirst())
    }
}

struct Mix: Codable, Equatable {
    var previous: String?

    mutating func draw(_ bank: Bank) -> Question? {
        guard bank.isValid, let card = bank.pool.randomElement() else { return nil }
        let indices = card.prompts.indices.filter { card.prompts[$0].text != previous }
        let index = indices.randomElement() ?? 0
        let question = Question(card: card, index: index)
        previous = question.prompt.text
        return question
    }
}

struct Question: Codable, Equatable, Identifiable {
    let id: UUID
    let card: Card
    let index: Int
    var prompt: Prompt { card.prompts[index] }

    // Detect legacy options without keeping them in memory or writing them back.
    private enum CodingKeys: CodingKey { case id, card, index }
    private enum LegacyKeys: CodingKey { case options }
    fileprivate let needsReissue: Bool

    init(card: Card, index: Int) {
        id = UUID()
        self.card = card
        self.index = index
        needsReissue = false
    }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        id = try fields.decode(UUID.self, forKey: .id)
        card = try fields.decode(Card.self, forKey: .card)
        index = try fields.decode(Int.self, forKey: .index)
        let old = try decoder.container(keyedBy: LegacyKeys.self)
        needsReissue = try old.decodeIfPresent([String].self, forKey: .options)?.isEmpty == false
    }

    var playable: Bool {
        !needsReissue && card.playable && card.prompts.indices.contains(index)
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

    // Preserve progress and feedback. Invalidate taps queued against the old ID
    // and ask another prompt from the same card, without recording an attempt.
    mutating func reissueLegacyQuestion(mix: inout Mix) throws {
        guard let current = question, current.needsReissue else { return }
        guard !completed, current.card.valid, current.card.prompts.indices.contains(current.index) else {
            throw ControlError("原有练习进度无效，未解除屏蔽。")
        }
        advanceVariant(from: current, mix: &mix)
    }

    private mutating func advanceVariant(from current: Question, mix: inout Mix) {
        let next = (current.index + 1) % current.card.prompts.count
        question = Question(card: current.card, index: next)
        mix.previous = question?.prompt.text
    }

    mutating func replaceQuestion() {
        question = nil
        feedback = nil
        // A parent edit does not erase a failed first attempt.
    }

    mutating func submit(id: UUID, input: String, bank: Bank, mix: inout Mix) throws -> [Record] {
        guard !completed, feedback == nil, let current = question, !current.needsReissue, current.id == id,
              input.count <= 200, Prompt.readable(input), !Prompt.normalize(input).isEmpty else {
            throw ControlError("请按当前题目作答。")
        }
        // A pending question may predate the stricter input checks. Redraw
        // without counting an attempt or advancing the challenge.
        guard current.playable else {
            replaceQuestion()
            prepare(bank: bank, mix: &mix)
            return []
        }
        var events: [Record] = []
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
            advanceVariant(from: current, mix: &mix)
        }
        return events
    }
}
