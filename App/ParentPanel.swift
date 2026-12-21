import SwiftUI

struct Login: View {
    @EnvironmentObject private var model: AppModel
    @State private var pin = ""
    @State private var repeatPin = ""
    @State private var recoveryInput = ""
    @State private var recoveryMode = false
    @State private var code: String?
    @State private var message: String?
    @State private var busy = false

    var body: some View {
        NavigationStack {
            Form {
                if let code {
                    Section("请离线抄下恢复码，勿交给孩子") {
                        Text(code).font(.title3.monospaced()).textSelection(.enabled)
                        Text("确认后不再显示。忘记 PIN 时凭此重设，不清除管控记录。")
                        Button("已妥善保存") { perform { try await model.confirm(code) } }
                    }
                } else {
                    if recoveryMode {
                        SecureField("完整恢复码（含连字符）", text: $recoveryInput)
                    }
                    SecureField("6 位家长 PIN", text: $pin).keyboardType(.numberPad)
                    if model.enrolled == false || recoveryMode {
                        SecureField("再次输入新 PIN", text: $repeatPin).keyboardType(.numberPad)
                        Button("保存新 PIN") {
                            perform {
                                if recoveryMode {
                                    code = try ParentKey.resetPIN(pin, repeatPin: repeatPin, recoveryCode: recoveryInput).recoveryToSave
                                } else {
                                    code = try ParentKey.enroll(pin, repeatPin: repeatPin, replacing: false).recoveryToSave
                                }
                            }
                        }
                    } else {
                        Button("进入家长页") { perform { code = try await model.unlock(pin) } }
                    }
                    if model.enrolled == true {
                        Button(recoveryMode ? "返回登录" : "忘记 PIN？") {
                            recoveryMode.toggle()
                            clear()
                        }
                    }
                }
                if let message { Text(message).foregroundStyle(.red) }
            }
            .disabled(busy)
            .navigationTitle("家长验证")
            .toolbar { Button("取消") { model.lock() } }
        }
    }

    private func clear() {
        pin = ""
        repeatPin = ""
        recoveryInput = ""
        message = nil
    }

    private func perform(_ action: @escaping () async throws -> Void) {
        busy = true
        Task {
            defer { busy = false }
            do {
                try await action()
                clear()
            } catch {
                clear()
                message = error.localizedDescription
            }
        }
    }
}

struct ParentPanel: View {
    @EnvironmentObject private var model: AppModel
    @State private var duration = 15
    @State private var message: String?
    @State private var busy = false

    var body: some View {
        NavigationStack {
            Form {
                if let state = model.state {
                    DeviceSettings(state: state, run: run)
                    AppScope(state: state, run: run)
                        // Invalidate even an unsaved selection when access is lost.
                        .id(state.authorized)
                    Section {
                        NavigationLink("题库和出题规则") { BankEditor(bank: state.bank) }
                        NavigationLink("答题记录与系统时长") { Reports() }
                    }
                    Section {
                        Button("跳过本轮答题并重新计时") {
                            run {
                                try await model.send(.parentPass)
                                model.lock()
                                return ""
                            }
                        }
                        .disabled(!state.authorized || state.apps.isEmpty || state.quiz?.completed != false || state.exemptionEnd != nil)
                        Stepper("豁免 \(duration) 分钟", value: $duration, in: 15...1439)
                        Button("开始一次性豁免") {
                            run {
                                try await model.send(.exempt(duration))
                                model.lock()
                                return ""
                            }
                        }
                        .disabled(!state.authorized || state.apps.isEmpty || state.exemptionEnd != nil)
                    } footer: {
                        Text("豁免期间暂时解除屏蔽，到期仍需完成此前未答完的题目。")
                    }
                    Section("真机核对") {
                        LabeledContent("管控状态", value: state.phase.rawValue)
                        LabeledContent("注册编号", value: state.activity.map { String($0.suffix(8)) } ?? "无")
                        LabeledContent("累计阈值回调", value: "\(state.stats[.threshold]) 次")
                        LabeledContent("注册失败", value: "\(state.stats[.registrationFailed]) 次")
                    }
                }
            }
            .disabled(busy)
            .navigationTitle("家长设置")
            .toolbar { Button("锁定并退出") { model.lock() } }
            .alert("家长设置", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
                Button("好") { message = nil }
            } message: { Text(message ?? "") }
        }
    }

    private func run(_ action: @escaping () async throws -> String) {
        busy = true
        Task {
            defer { busy = false }
            do { message = try await action() }
            catch { message = error.localizedDescription }
        }
    }
}

// The picker edits a private copy, then the parent reviews the draft before saving.
// Only the explicit clear action can replace a saved scope with an empty one.
private struct AppScope: View {
    @EnvironmentObject private var model: AppModel
    @State private var apps: Set<AppToken>
    @State private var minutes: Int
    @State private var picking = false
    @State private var clearing = false
    let state: ControlState
    let run: (@escaping () async throws -> String) -> Void

    init(state: ControlState, run: @escaping (@escaping () async throws -> String) -> Void) {
        self.state = state
        self.run = run
        _apps = State(initialValue: state.apps)
        _minutes = State(initialValue: state.minutes)
    }

    var body: some View {
        Section {
            Button("勾选应用（已选 \(apps.count) 个）") { picking = true }
                .disabled(!state.authorized)
                .sheet(isPresented: $picking) {
                    AppPicker(apps: apps) { apps = $0 }
                }
            if apps != state.apps {
                Text("清单未保存 · 已保存 \(state.apps.count) 个应用").foregroundStyle(.secondary)
            }
            ForEach(Array(apps), id: \.self) { token in DeviceAppLabel(token: token) }
            Stepper("每轮合计 \(minutes) 分钟", value: $minutes, in: 1...1439)
            Button("保存清单与阈值") {
                if apps.isEmpty && !state.apps.isEmpty { clearing = true }
                else { save() }
            }
            .disabled(!state.authorized || (apps.isEmpty && state.apps.isEmpty))
            .alert("清空已保存的清单并停止监控？", isPresented: $clearing) {
                Button("清空并停止监控", role: .destructive) { save() }
                Button("取消", role: .cancel) {}
            }
        } header: {
            Text("应用范围")
        } footer: {
            Text("展开分类后逐个勾选应用，最多 50 个，不要选择「答题时光」本身。默认 5 分钟。更改清单或时间后重新计时，待答题保留。")
        }
        .onChange(of: state.apps) { _, saved in
            picking = false
            apps = saved
        }
    }

    private func save() {
        let command = Command.configure(apps, minutes)
        run {
            try await model.send(command)
            return "已保存。"
        }
    }
}

private struct AppPicker: View {
    @Environment(\.dismiss) private var dismiss
    @State private var selection: DeviceSelection
    let accept: (Set<AppToken>) -> Void

    init(apps: Set<AppToken>, accept: @escaping (Set<AppToken>) -> Void) {
        self.accept = accept
        var initial = DeviceSelection(includeEntireCategory: false)
        initial.applicationTokens = apps
        _selection = State(initialValue: initial)
    }

    private var issue: String? {
        if !selection.categoryTokens.isEmpty || !selection.webDomainTokens.isEmpty {
            return "请取消整类和网站的勾选，展开分类后逐个选择应用。"
        }
        if selection.applicationTokens.isEmpty {
            return "没有选中应用。请展开分类，勾选具体的应用。"
        }
        return selection.applicationTokens.count > 50 ? "最多选择 50 个应用。" : nil
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 8) {
                Text("应用 \(selection.applicationTokens.count) 个 · 分类 \(selection.categoryTokens.count) 个 · 网站 \(selection.webDomainTokens.count) 个")
                    .font(.headline)
                if let issue { Text(issue).foregroundStyle(.secondary).padding(.horizontal) }
                DevicePicker(selection: $selection)
            }
            .navigationTitle("勾选应用")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") {
                        guard issue == nil else { return }
                        accept(selection.applicationTokens)
                        dismiss()
                    }.disabled(issue != nil)
                }
                ToolbarItem(placement: .bottomBar) {
                    Button("清空草稿", role: .destructive) {
                        accept([])
                        dismiss()
                    }
                }
            }
        }
    }
}

private struct Reports: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        if let state = model.state { report(state) }
    }

    private func report(_ state: ControlState) -> some View {
        let stats = state.stats
        return Form {
            Section("本机累计 · 按题统计") {
                LabeledContent("首答正确", value: "\(stats[.firstRight]) / \(stats.firstAttempts)")
                LabeledContent("首答正确率", value: stats.firstAttempts == 0 ? "—" :
                    (Double(stats[.firstRight]) / Double(stats.firstAttempts)).formatted(.percent.precision(.fractionLength(1))))
                LabeledContent("提示后掌握", value: "\(stats[.afterHint])")
                LabeledContent("无提示重试答对", value: "\(stats[.afterRetry])")
                LabeledContent("答错", value: "\(stats[.firstWrong] + stats[.wrongAgain])")
                LabeledContent("提示 / 变式", value: "\(stats[.hint]) / \(stats[.variant])")
                LabeledContent("单选作答", value: "\(stats[.choice])")
                LabeledContent("家长跳过 / 豁免", value: "\(stats[.parentPass]) / \(stats[.exemption])")
            }
            Section("今天 · 系统报告（勾选的应用）") {
                DeviceUsage(state: state)
            }
        }.navigationTitle("学习与使用")
    }
}
