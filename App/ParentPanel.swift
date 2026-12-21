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
                        // Also discard an unsaved draft if the saved list was empty.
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
