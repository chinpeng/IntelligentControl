import DeviceActivity
import FamilyControls
import SwiftUI
import UserNotifications

struct DeviceSettings: View {
    @EnvironmentObject private var model: AppModel
    let state: ControlState
    let run: (@escaping () async throws -> String) -> Void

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

typealias DeviceSelection = FamilyActivitySelection

struct DevicePicker: View {
    @Binding var selection: DeviceSelection

    var body: some View {
        #if targetEnvironment(simulator)
        Text("模拟器的分类可能为空。个人授权只列本机应用，不会列出实体 iPad 的应用。请在实体 iPad 上核对授权并选择。")
            .font(.footnote).padding(.horizontal)
        #else
        Text("若所有分类都为空，请检查「设置 → 屏幕使用时间」中本应用的访问权限，再重新打开选择器。")
            .font(.footnote).padding(.horizontal)
        #endif
        FamilyActivityPicker(selection: $selection)
    }
}

struct DeviceAppLabel: View {
    let token: AppToken
    var body: some View { Label(token) }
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
