import DeviceActivity
import FamilyControls
import SwiftUI
import UserNotifications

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
                                    guard var key = try ParentKey.load() else { throw ControlError("未设置家长 PIN。") }
                                    try key.verify(recoveryInput, recoveryMode: true)
                                }
                                code = try ParentKey.enroll(pin, repeatPin: repeatPin, replacing: recoveryMode).recoveryToSave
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
    @State private var selection = FamilyActivitySelection()
    @State private var minutes: Int
    @State private var duration = 15
    @State private var pickApps = false
    @State private var message: String?
    @State private var busy = false

    init(state: ControlState) {
        var current = FamilyActivitySelection()
        current.applicationTokens = state.apps
        _selection = State(initialValue: current)
        _minutes = State(initialValue: state.minutes)
    }

    var body: some View {
        NavigationStack {
            Form {
                if let state = model.state {
                    Section {
                        LabeledContent("屏幕使用时间", value: state.authorized ? "已授权" : "未授权")
                        if !state.authorized {
                            Button("个人设备授权") { authorize(.individual) }
                            Button("家庭共享 · 儿童授权") { authorize(.child) }
                        }
                        if #unavailable(iOS 26.5) {
                            Button("允许答题通知") {
                                run {
                                    let allowed = try await UNUserNotificationCenter.current()
                                        .requestAuthorization(options: [.alert, .sound])
                                    return allowed ? "通知已允许。" : "请在系统设置允许通知，或从主屏幕打开。"
                                }
                            }
                        }
                        if let failure = state.failure { Text(failure).foregroundStyle(.red) }
                    } footer: {
                        Text("5 分钟后自动锁定。请按设备实际账户授权。撤销后重新授权时，请重新勾选并保存。")
                    }
                    Section {
                        Button("勾选应用（已选 \(selection.applicationTokens.count) 个）") { pickApps = true }
                            .disabled(!state.authorized)
                        ForEach(Array(selection.applicationTokens), id: \.self) { token in Label(token) }
                        Stepper("每轮合计 \(minutes) 分钟", value: $minutes, in: 1...1439)
                        Button("保存清单与阈值") {
                            run {
                                guard selection.categoryTokens.isEmpty && selection.webDomainTokens.isEmpty else {
                                    throw ControlError("请逐个勾选应用，不要勾选整个类别或网站。")
                                }
                                try await model.send(.configure(selection.applicationTokens, minutes))
                                return "已保存。"
                            }
                        }
                        .disabled(!state.authorized)
                    } header: {
                        Text("应用范围")
                    } footer: {
                        Text("默认 5 分钟。最多 50 个，不要选择「答题时光」本身。清空保存后不监控；更改清单或时间重开一轮，待答题保留。")
                    }
                    Section {
                        NavigationLink("题库和出题规则") { BankEditor(bank: state.bank) }
                        NavigationLink("答题记录与系统时长") { Reports(state: state) }
                    }
                    Section {
                        Button("跳过本轮答题并重新计时") {
                            run {
                                try await model.send(.parentPass)
                                model.lock()
                                return ""
                            }
                        }
                        .disabled(!state.authorized || state.quiz == nil || state.exemptionEnd != nil)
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
            .familyActivityPicker(isPresented: $pickApps, selection: $selection)
            .alert("家长设置", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
                Button("好") { message = nil }
            } message: { Text(message ?? "") }
        }
    }

    private func authorize(_ member: FamilyControlsMember) {
        run {
            guard model.checkSession() else { return "" }
            try await AuthorizationCenter.shared.requestAuthorization(for: member)
            await model.refresh()
            return model.authorized ? "授权成功，请核对并保存清单。" : "未获授权。"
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
    let state: ControlState
    var body: some View {
        let stats = state.stats
        Form {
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
                if !state.apps.isEmpty, state.authorized {
                    DeviceActivityReport(.init("selected.today"), filter: DeviceActivityFilter(
                        segment: .daily(during: DateInterval(start: Calendar.current.startOfDay(for: .now), end: .now)),
                        applications: state.apps
                    )).frame(height: 360)
                } else {
                    Text("请先授权并勾选应用。")
                }
            }
        }.navigationTitle("学习与使用")
    }
}
