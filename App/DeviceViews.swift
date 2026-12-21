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
            DeviceActivityReport(.init("selected.today"), filter: DeviceActivityFilter(
                segment: .daily(during: DateInterval(start: Calendar.current.startOfDay(for: .now), end: .now)),
                applications: state.apps
            )).frame(height: 360)
        } else {
            Text("请先授权并勾选应用。")
        }
    }
}
