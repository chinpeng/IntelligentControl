import SwiftUI

struct BankEditor: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State var bank: Bank
    @State private var original = Prompt(text: "", answer: "")
    @State private var variant = Prompt(text: "", answer: "")
    @State private var hint = ""
    @State private var subject = Subject.chinese
    @State private var error: String?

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
                }.disabled(!draft.playable || bank.custom.count >= 200)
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
        .navigationTitle("题库与规则")
        .toolbar {
            Button("保存") {
                Task {
                    do {
                        try await model.send(.updateBank(bank))
                        dismiss()
                    } catch { self.error = error.localizedDescription }
                }
            }
        }
    }
}
