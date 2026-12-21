import SQLite3
import XCTest
@testable import ControlCore

final class QuizImportTests: XCTestCase {
    private let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    private let header = "年级,科目,题干,标准答案,变式题干,变式标准答案,提示"
    private let spelling = "3,英语,Spell 猫,cat,Spell 狗,dog,填单数。"

    private func preview(_ rows: [String], bank: Bank = Bank()) throws -> QuizImport {
        let csv = ([header] + rows).joined(separator: "\n")
        return try QuizImport(data: Data(csv.utf8), bank: bank)
    }

    private func temporaryFolder() throws -> URL {
        let folder = root.appendingPathComponent(".build/ImportQA/tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: folder) }
        return folder
    }

    func testExportedTemplateAndExampleBothImportWithBuiltInsEnabled() throws {
        let file = root.appendingPathComponent("QuizTemplate.csv")
        let example = try Data(contentsOf: file)
        XCTAssertTrue(QuizImport.template.starts(with: [0xEF, 0xBB, 0xBF]))
        // The app exports BOM + CRLF for spreadsheets; the repository example is plain UTF-8.
        let exported = String(decoding: QuizImport.template.dropFirst(3), as: UTF8.self)
        XCTAssertEqual(exported.replacingOccurrences(of: "\r\n", with: "\n"), String(decoding: example, as: UTF8.self))
        for report in try [QuizImport(file: file, bank: Bank()), QuizImport(data: QuizImport.template, bank: Bank())] {
            let updated = try report.appending(to: Bank())
            XCTAssertEqual(updated.custom.map(\.subject), [.chinese, .math, .english])
            XCTAssertTrue(updated.builtIn)
            XCTAssertEqual(updated.pool.count, 4)
            XCTAssertTrue(updated.custom[1].prompts[0].accepts("７"))
            XCTAssertTrue(updated.custom[1].prompts[0].accepts("七"))
            XCTAssertEqual(updated.custom[2].prompts[0].text, "请填空：\"Hello, ____!\"（世界）")
        }
    }

    func testQuotedNewlinesEscapesAndPhysicalLineNumbers() throws {
        let csv = "\(header)\r\n\r\n ３ , 英语 ,\"Say \"\"hi\"\",\r\nplease\",hi,问好,Hello,\"先读,再拼。\"\r\n少一列,英语"
        let report = try QuizImport(data: Data(csv.utf8), bank: Bank())
        XCTAssertEqual(report.rows.map(\.line), [3, 5])
        XCTAssertEqual(report.errors, 1)
        let card = try XCTUnwrap(report.additions.first)
        XCTAssertEqual(card.grade, 3)
        XCTAssertEqual(card.prompts[0].text, "Say \"hi\",\nplease")
        XCTAssertEqual(card.hint, "先读,再拼。")
    }

    func testPreviewSkipsInvalidAndNormalizedDuplicatesWithoutOverwritingExistingCards() throws {
        let old = try preview([spelling]).appending(to: Bank())
        let report = try preview([
            "3,英语,ＳＰＥＬＬ   狗,wrong,新题,other,已存在的变式",
            "3,英语,Spell 鸭,duck,Spell 鹅,goose,填单数",
            "3,英语,Spell 鹅,goose,Spell 鸭,duck,顺序调换",
            "3,英语,Spell 鹅,wrong,另一题,other,冲突",
            "0,英语,Spell 猫,cat,Spell 狗,dog,错误年级",
            "2,英语,Spell 猫,cat,Spell 狗,dog,年级不同",
            "3,语文,Spell 猫,猫,Spell 狗,狗,科目不同"
        ], bank: old)
        XCTAssertEqual(report.additions.count, 3)
        XCTAssertEqual(report.duplicates, 3)
        XCTAssertEqual(report.errors, 1)
        XCTAssertEqual(old.custom.count, 1)
        let updated = try report.appending(to: old)
        XCTAssertEqual(updated.custom, old.custom + report.additions)
        XCTAssertThrowsError(try report.appending(to: updated), "Stale previews cannot overwrite a later save")
        let rerun = try preview([spelling], bank: updated)
        XCTAssertEqual(rerun.duplicates, 1)
        XCTAssertThrowsError(try rerun.appending(to: updated))
    }

    func testInvalidRowsExplainWhyAndCannotBeConfirmedAlone() throws {
        let long = String(repeating: "字", count: 301)
        let bad = [
            "10,英语,A,a,B,b,提示", "1,科学,A,a,B,b,提示", "1,语文,A,a,B,b, ",
            "1,语文,A,a,B,,提示", "1,语文,A,a|  |b,B,b,提示", "1,语文,A,a,ａ,b,提示",
            "1,语文,A,a,B,b,\u{200B}", "1,语文,A,a,B,b\u{0},提示", "1,语文,A,a,B,\u{FEFF}b,提示",
            "1,语文,\(long),a,B,b,提示", "1,语文,A,\(long.prefix(81)),B,b,提示",
            "1,语文,A,a,B,b,\(long.prefix(151))", "1,语文,A,a,B,b", "1,语文,A,a,B,b,提示,多一列"
        ]
        let report = try preview(bad)
        XCTAssertEqual(report.errors, bad.count)
        for row in report.rows {
            guard case .invalid(let reason) = row.outcome else { return XCTFail("第 \(row.line) 行未拒绝") }
            XCTAssertFalse(reason.isEmpty)
        }
        XCTAssertThrowsError(try report.appending(to: Bank()))
    }

    func testMalformedFilesNeverProducePartialImport() {
        for text in ["", header, "错误的表头\n\(spelling)", "\(header)\n\(spelling)\n\"未闭合",
                     "\(header)\n\(spelling)\n1,\"语文\"错,A,a,B,b,提示", "\(header)\n1,语\"文,A,a,B,b,提示"] {
            XCTAssertThrowsError(try QuizImport(data: Data(text.utf8), bank: Bank()))
        }
        XCTAssertThrowsError(try QuizImport(data: Data([0xFF, 0xFE]), bank: Bank()))
    }

    func testFileAndRowLimitsAndNoSilentTruncationAtBankCapacity() throws {
        let file = try temporaryFolder().appendingPathComponent("large.csv")
        try Data(repeating: 0x20, count: QuizImport.byteLimit + 1).write(to: file)
        XCTAssertThrowsError(try QuizImport(file: file, bank: Bank())) {
            XCTAssertTrue($0.localizedDescription.contains("1 MB"))
        }
        let repeated = Array(repeating: spelling, count: QuizImport.rowLimit)
        XCTAssertEqual(try preview(repeated).duplicates, repeated.count - 1)
        XCTAssertThrowsError(try preview(repeated + [spelling]))
        let rows = (1...Bank.customLimit).map { "1,数学,题\($0),1,变式\($0),2,提示" }
        let almost = try preview(Array(rows.dropLast())).appending(to: Bank())
        let last = try XCTUnwrap(rows.last)
        let excess = try preview([last, spelling], bank: almost)
        XCTAssertNotNil(excess.blockedReason)
        XCTAssertThrowsError(try excess.appending(to: almost))
        XCTAssertEqual(try preview([last], bank: almost).appending(to: almost).custom.count, Bank.customLimit)
    }

    func testImportedCardsUseExistingScopeOfflineGradingAndHintedVariant() throws {
        let scope = Bank(grade: 3, subjects: [.math], recall: 90, choiceLimit: 5, count: 2, builtIn: false)
        var bank = try preview([spelling], bank: scope).appending(to: scope)
        XCTAssertEqual(bank, Bank(grade: 3, subjects: [.math], recall: 90, choiceLimit: 5,
                                  count: 2, builtIn: false, custom: bank.custom))
        XCTAssertTrue(bank.pool.isEmpty)
        bank.subjects.insert(.english)
        var mix = Mix()
        var challenge = Challenge(count: bank.count)
        challenge.prepare(bank: bank, mix: &mix)
        let first = try XCTUnwrap(challenge.question)
        XCTAssertTrue(first.options.isEmpty)
        XCTAssertEqual(try challenge.submit(id: first.id, input: "wrong", bank: bank, mix: &mix), [.firstWrong, .hint])
        XCTAssertEqual(challenge.feedback, "填单数。")
        let variant = try XCTUnwrap(challenge.question)
        XCTAssertNotEqual(variant.prompt, first.prompt)
        challenge.feedback = nil
        XCTAssertEqual(try challenge.submit(id: variant.id, input: variant.prompt.answer.uppercased(),
                                            bank: bank, mix: &mix), [.afterHint])
        XCTAssertFalse(challenge.completed)
    }

    func testPreviewCancellationAndWriteFailurePreserveSQLiteAndSuccessSurvivesReopen() throws {
        let folder = try temporaryFolder()
        let monitor = ImportMonitor()
        var store = try Store(directory: folder, monitor: monitor, create: true)
        let original = try preview([spelling]).appending(to: Bank())
        _ = try store.perform(.updateBank(original))
        let report = try QuizImport(data: QuizImport.template, bank: original)
        XCTAssertEqual(try store.perform(.refresh(authorized: false)).bank, original)
        let updated = try report.appending(to: original)
        let command = Command.updateBank(updated)
        XCTAssertTrue(command.requiresParentSession)
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open_v2(folder.appendingPathComponent("control.sqlite").path,
                                       &db, SQLITE_OPEN_READWRITE, nil), SQLITE_OK)
        defer { sqlite3_close(db) }
        let fail = "CREATE TRIGGER skip BEFORE UPDATE ON control BEGIN SELECT RAISE(IGNORE); END"
        XCTAssertEqual(sqlite3_exec(db, fail, nil, nil, nil), SQLITE_OK)
        XCTAssertThrowsError(try store.perform(command))
        XCTAssertEqual(try store.perform(.refresh(authorized: false)).bank, original)
        XCTAssertEqual(sqlite3_exec(db, "DROP TRIGGER skip", nil, nil, nil), SQLITE_OK)
        _ = try store.perform(command)
        store = try Store(directory: folder, monitor: monitor, create: false)
        let restored = try store.perform(.refresh(authorized: false)).bank
        XCTAssertEqual(restored, updated)
        XCTAssertEqual(try QuizImport(data: QuizImport.template, bank: restored).duplicates, 3)
    }
}

private struct ImportMonitor: Monitoring {
    let shielded = Set<String>()
    func start(id: String, apps: Set<String>, minutes: Int, exemptionEnd: Date?) throws { XCTFail() }
    func isRegistered(_ id: String) -> Bool { false }
    func shield(_ apps: Set<String>) {}
    func retire(except id: String?) {}
}
