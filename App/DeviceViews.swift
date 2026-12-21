import DeviceActivity
import FamilyControls
import SwiftUI
import UserNotifications

struct DeviceSettings: View {
    @EnvironmentObject private var model: AppModel
    @State private var selection: FamilyActivitySelection
    @State private var minutes: Int
    @State private var pickApps = false
    let state: ControlState
    let run: (@escaping () async throws -> String) -> Void

    init(state: ControlState, run: @escaping (@escaping () async throws -> String) -> Void) {
        self.state = state
        self.run = run
        var current = FamilyActivitySelection()
        current.applicationTokens = state.apps
        _selection = State(initialValue: current)
        _minutes = State(initialValue: state.minutes)
    }

    var body: some View {
        Section {
            LabeledContent("屏幕使用时间", value: state.authorized ? "已授权" : "未授权")
            if !state.authorized {
                Button("个人设备授权（家庭共用账号选此项）") { authorize(.individual) }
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
            Text("个人授权可在系统设置中撤销。屏幕使用时间密码与本应用的家长 PIN 不同。重新授权后请重新勾选并保存。家长页 5 分钟后自动锁定。")
        }
        Section {
            Button("勾选应用（已选 \(selection.applicationTokens.count) 个）") { pickApps = true }
                .disabled(!state.authorized)
                .familyActivityPicker(isPresented: $pickApps, selection: $selection)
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
        .onChange(of: state.apps) { _, apps in
            // The picker can outlive a revocation while this form stays open.
            pickApps = false
            selection = FamilyActivitySelection()
            selection.applicationTokens = apps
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
}

struct DeviceUsage: View {
    let state: ControlState
    var body: some View {
        if !state.apps.isEmpty, state.authorized {
            TimelineView(.everyMinute) { context in
                let today = DateInterval(start: Calendar.current.startOfDay(for: context.date), end: context.date)
                DeviceActivityReport(.init("selected.today"), filter: DeviceActivityFilter(
                    segment: .daily(during: today), applications: state.apps
                )).id(state.apps)
            }.frame(height: 360)
            Text("今日分应用时长仅由系统显示，不写入答题记录，也不代表本轮剩余时间。")
                .font(.footnote).foregroundStyle(.secondary)
        } else {
            Text("请先授权并勾选应用。")
        }
    }
}
