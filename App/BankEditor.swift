import SwiftUI
import UniformTypeIdentifiers

struct BankEditor: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State var bank: Bank
    @State private var original = Prompt(text: "", answer: "")
    @State private var variant = Prompt(text: "", answer: "")
    @State private var hint = ""
    @State private var subject = Subject.chinese
    @State private var error: String?
    @State private var busy = false

    private var draft: Card {
        Card(grade: bank.grade, subject: subject, hint: hint, prompts: [original, variant])
    }

    var body: some View {
        Form {
            Section("出题范围") {
                Stepper("\(bank.grade) 年级", value: $bank.grade, in: 1...9)
                ForEach(Subject.allCases, id: \.self) { item in
                    Toggle(item.rawValue, isOn: Binding(
                        get: { bank.subjects.contains(item) },
                        set: { enabled in
                            if enabled { bank.subjects.insert(item) } else { bank.subjects.remove(item) }
                        }))
                }
                Toggle("使用内置题库", isOn: $bank.builtIn)
                if bank.pool.isEmpty {
                    Text("当前年级没有可用题目。请启用有题的科目或补题，否则屏蔽后需家长临时放行。").foregroundStyle(.orange)
                }
            }
            Section {
                Stepper("每次 \(bank.count) 题", value: $bank.count, in: 1...10)
                Stepper("主动回忆至少 \(bank.recall)%", value: $bank.recall, in: 50...100, step: 5)
                Stepper("单选上限 \(bank.choiceLimit)%", value: $bank.choiceLimit, in: 0...50, step: 5)
                Toggle("第一次答错就提示", isOn: $bank.hints)
            } footer: {
                Text("建议 1 题、回忆 80%、单选至多 20%，取较严限制。一二年级单选比例再减半。连续出错会提示。已开始的练习保留进度和原定题量。")
            }
            ImportSection(bank: $bank, busy: $busy)
            Section("自编短填空 · \(bank.grade) 年级") {
                Picker("科目", selection: $subject) {
                    ForEach(Subject.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                if !bank.subjects.contains(subject) {
                    Text("尚未启用\(subject.rawValue)，添加后需在「出题范围」开启才会抽到。").foregroundStyle(.orange)
                }
                TextField("题干", text: $original.text)
                TextField("标准答案", text: $original.answer)
                TextField("同知识点的不同变式题干", text: $variant.text)
                TextField("变式标准答案", text: $variant.answer)
                TextField("提示（不要直接写答案）", text: $hint)
                Text("请在题干写明允许的答案形式。用 | 分隔等价写法，例如 1|2/2，标点也需明确列出。请自行核对准确性。")
                    .font(.footnote).foregroundStyle(.secondary)
                if !draft.readable {
                    Text("含不可见字符，请重新输入题目、答案或提示。").foregroundStyle(.orange)
                }
                Button("添加到下方清单") {
                    bank.custom.append(draft)
                    original = Prompt(text: "", answer: "")
                    variant = original
                    hint = ""
                }.disabled(!draft.playable || bank.custom.count >= Bank.customLimit)
            }
            Section("自编题清单 · 左滑删除") {
                ForEach(bank.custom) { card in
                    VStack(alignment: .leading) {
                        Text("\(card.grade) 年级 · \(card.subject.rawValue)").font(.caption)
                        if !card.playable {
                            Text("此题或变式无法可靠判分，已停用。请左滑删除后重新添加。").foregroundStyle(.orange)
                        }
                        ForEach(card.prompts, id: \.text) { item in Text("\(item.text) → \(item.answer)") }
                    }
                }.onDelete { bank.custom.remove(atOffsets: $0) }
            }
            if let error { Text(error).foregroundStyle(.red) }
        }
        .disabled(busy)
        .navigationTitle("题库与规则")
        .toolbar {
            Button("保存") {
                busy = true
                Task {
                    defer { busy = false }
                    do {
                        try await model.send(.updateBank(bank))
                        dismiss()
                    } catch { self.error = error.localizedDescription }
                }
            }.disabled(busy)
        }
    }
}

private struct QuizTemplate: Transferable {
    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .commaSeparatedText) { _ in QuizImport.template }
    }
}

private struct ImportSection: View {
    @EnvironmentObject private var model: AppModel
    @Binding var bank: Bank
    @Binding var busy: Bool
    @State private var exporting = false
    @State private var picking = false
    @State private var preview: QuizImport?
    @State private var message: String?

    private var unsavedCards: Bool { bank.custom != model.state?.bank.custom }

    var body: some View {
        Section {
            Button("导出 CSV 模板", systemImage: "square.and.arrow.up") {
                message = nil
                exporting = true
            }
            Button("从 CSV 导入题库", systemImage: "square.and.arrow.down") {
                message = nil
                picking = true
            }.disabled(unsavedCards)
            if unsavedCards {
                Text("自编题清单有改动，请先保存，再回来导入。").foregroundStyle(.secondary)
            } else if busy {
                ProgressView()
            } else if let message {
                Text(message)
            }
        } header: {
            Text("批量导入 · 自编题 \(bank.custom.count)/\(Bank.customLimit) 组")
        } footer: {
            Text("用 Numbers 或 Excel 替换示例，保留表头，导出 UTF-8 CSV（最多 1 MB、\(QuizImport.rowLimit) 行题目）。每行填年级 1–9、科目（语文/数学/英语）、题干和答案、同知识点的不同变式和答案、提示。等价答案用 | 分隔。")
        }
        .fileExporter(isPresented: $exporting, item: QuizTemplate(), contentTypes: [.commaSeparatedText],
                      defaultFilename: "答题时光题库模板") { result in
            if case .failure(let error) = result { message = "导出失败：\(error.localizedDescription)" }
        }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.commaSeparatedText]) { result in
            guard model.checkSession() else { return }
            busy = true
            Task {
                defer { busy = false }
                do {
                    let url = try result.get()
                    let report = try await Task.detached(priority: .userInitiated) { [bank] in
                        try Self.read(url, bank: bank)
                    }.value
                    guard model.checkSession() else { return }
                    preview = report
                } catch {
                    message = "未导入：\(error.localizedDescription)"
                }
            }
        }
        .sheet(item: $preview) { report in
            ImportPreview(report: report, bank: $bank, message: $message)
        }
    }

    nonisolated private static func read(_ url: URL, bank: Bank) throws -> QuizImport {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        var error: NSError?
        var result: Result<QuizImport, Error>?
        NSFileCoordinator().coordinate(readingItemAt: url, options: .withoutChanges, error: &error) { file in
            result = Result { try QuizImport(file: file, bank: bank) }
        }
        if let error { throw error }
        guard let result else { throw ControlError("文件不可用，请先保存到本机。") }
        return try result.get()
    }
}

private struct ImportPreview: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let report: QuizImport
    @Binding var bank: Bank
    @Binding var message: String?
    @State private var saving = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text("有效 \(report.additions.count) · 重复 \(report.duplicates) · 错误 \(report.errors)")
                        .font(.headline)
                    if let reason = report.blockedReason { Text(reason).foregroundStyle(.orange) }
                    Text("仅保存有效新题，跳过错误和重复行。同年级同科目下，题干或变式与自编题清单或文件中前面的有效题重复时，整组跳过。请核对答案和提示。")
                    Text("导入不改变内置题库和出题范围。只会抽取当前年级及已启用科目的题。")
                        .foregroundStyle(.secondary)
                }
                ForEach(report.rows) { row in
                    VStack(alignment: .leading, spacing: 6) {
                        switch row.outcome {
                        case .invalid(let reason):
                            Text("第 \(row.line) 行 · 错误：\(reason)").foregroundStyle(.red)
                        case .duplicate(let card):
                            Text("第 \(row.line) 行 · 重复，已跳过").foregroundStyle(.orange)
                            details(card)
                        case .valid(let card):
                            Text("第 \(row.line) 行 · 有效").foregroundStyle(.green)
                            details(card)
                        }
                    }
                }
            }
            .navigationTitle("导入预览")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }.disabled(saving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("追加并保存 \(report.additions.count) 组", action: save)
                        .disabled(saving || report.blockedReason != nil)
                }
            }
            .interactiveDismissDisabled(saving)
            .alert("未导入", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                Button("好") { error = nil }
            } message: { Text(error ?? "") }
        }
    }

    @ViewBuilder private func details(_ card: Card) -> some View {
        Text("\(card.grade) 年级 · \(card.subject.rawValue)").font(.caption)
        ForEach(card.prompts, id: \.text) { item in Text("\(item.text) → \(item.answer)") }
        Text("提示：\(card.hint)").foregroundStyle(.secondary)
    }

    private func save() {
        guard !saving, model.checkSession(), let saved = model.state?.bank else { return }
        saving = true
        Task {
            defer { saving = false }
            do {
                // Save only the import. Keep unsaved scope/rule edits in the editor.
                let updated = try report.appending(to: saved)
                var status = "已追加并保存 \(report.additions.count) 组新题。"
                do {
                    try await model.send(.updateBank(updated))
                } catch {
                    // A monitoring failure may be reported after SQLite committed.
                    guard model.state?.bank == updated else { throw error }
                    status += error.localizedDescription
                }
                bank.custom = updated.custom
                message = status
                dismiss()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}
