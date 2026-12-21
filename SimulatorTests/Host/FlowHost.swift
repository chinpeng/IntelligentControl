#if !targetEnvironment(simulator)
#error("FlowHost is for the iPad simulator only.")
#endif
import SwiftUI

// This target has its own sandbox and Keychain service. It does not link the
// production entry point, App Group, device views or Screen Time adapters.
typealias AppToken = String

private final class SimulatedMonitor: Monitoring {
    struct Snapshot: Codable {
        var registrations = Set<String>()
        var shielded = Set<String>()
        var releases = 0
    }

    private static let file = AppRuntime.folder.appendingPathComponent("monitor.json")
    static func read() throws -> Snapshot {
        try JSONDecoder().decode(Snapshot.self, from: Data(contentsOf: file))
    }

    private(set) var snapshot: Snapshot {
        didSet {
            // A broken fixture must fail the test, not report an empty shield.
            try! JSONEncoder().encode(snapshot).write(to: Self.file, options: .atomic)
        }
    }

    init(create: Bool) throws {
        snapshot = create ? Snapshot() : try Self.read()
    }

    var shielded: Set<String> { snapshot.shielded }

    func start(id: String, apps: Set<String>, minutes: Int, exemptionEnd: Date?) throws {
        precondition(!apps.isEmpty && apps.isSubset(of: ["A", "B", "C"]) && (1...1439).contains(minutes))
        if AppRuntime.failRegistration { throw ControlError("模拟注册故障") }
        snapshot.registrations.insert(id)
    }

    func isRegistered(_ id: String) -> Bool { snapshot.registrations.contains(id) }

    func shield(_ apps: Set<String>) {
        if apps.isEmpty && !shielded.isEmpty { snapshot.releases += 1 }
        snapshot.shielded = apps
    }

    func retire(except id: String?) {
        snapshot.registrations = snapshot.registrations.filter { $0 == id }
    }
}

enum AppRuntime {
    private static let env = ProcessInfo.processInfo.environment
    static let run = UUID(uuidString: env["FLOW_RUN"] ?? "")
    static let folder = URL.applicationSupportDirectory.appendingPathComponent(run!.uuidString)
    static let authorizationDenied = env["FLOW_AUTH"] == "denied"
    static let authorized = !authorizationDenied && env["FLOW_AUTH"] != "unknown"
    static let failRegistration = env["FLOW_FAIL"] == "1"
    static let now = Date(timeIntervalSince1970: 1_800_000_000 + (Double(env["FLOW_TIME"] ?? "") ?? 0))

    static func database(create: Bool) throws -> Store {
        let fresh = env["FLOW_EVENT"] == "first"
        if fresh { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        let monitor = try SimulatedMonitor(create: fresh)
        let store = try Store(directory: folder, monitor: monitor, create: fresh)
        if fresh {
            var bank = Bank()
            bank.grade = 3
            bank.subjects = [.math]
            bank.recall = 50
            bank.choiceLimit = 50
            bank.count = 2
            _ = try store.perform(.refresh(authorized: true), now: now)
            _ = try store.perform(.updateBank(bank), now: now)
            _ = try store.perform(.configure(["A", "B"], 5), now: now)
        }
        if fresh || env["FLOW_EVENT"] == "threshold" {
            guard monitor.snapshot.registrations.count == 1,
                  let id = monitor.snapshot.registrations.first, id.hasPrefix("round.") else {
                throw ControlError("缺少有效的模拟计时注册。")
            }
            let callback = try Store(directory: folder, monitor: monitor, create: false)
            _ = try callback.perform(.threshold(id), now: now)
        }
        return store
    }
}

struct DeviceSettings: View {
    let state: ControlState
    let run: (@escaping () async throws -> String) -> Void
    var body: some View {
        Text("模拟监控 · 不会屏蔽任何应用")
    }
}

struct DeviceSelection {
    let includeEntireCategory: Bool
    var applicationTokens: Set<String> = []
    var categoryTokens: Set<String> = []
    var webDomainTokens: Set<String> = []
}

struct DeviceAppLabel: View {
    let token: AppToken
    var body: some View { Text("模拟应用 \(token)") }
}

struct DevicePicker: View {
    @Binding var selection: DeviceSelection

    var body: some View {
        List {
            Section("模拟选择 · 不会读取或屏蔽真实应用") {
                ForEach(["A", "B", "C"], id: \.self) { app in
                    item("模拟应用 \(app)", token: app, tokens: $selection.applicationTokens)
                }
                item("模拟分类", token: "category", tokens: $selection.categoryTokens)
                item("模拟网站", token: "web", tokens: $selection.webDomainTokens)
            }
        }
    }

    private func item(_ name: String, token: String, tokens: Binding<Set<String>>) -> some View {
        Button {
            if !tokens.wrappedValue.insert(token).inserted { tokens.wrappedValue.remove(token) }
        } label: {
            Label(name, systemImage: tokens.wrappedValue.contains(token) ? "checkmark.circle.fill" : "circle")
        }
    }
}

struct DeviceUsage: View {
    let state: ControlState
    var body: some View { Text("模拟测试不读取系统时长") }
}

@main
struct FlowHost: App {
    @StateObject private var model = AppModel()

    init() {
        guard AppRuntime.run != nil else { return }
        if try! ParentKey.load() == nil {
            var key = try! ParentKey.enroll("246810", repeatPin: "246810", replacing: false)
            key.confirmed = true
            try! key.write()
        }
    }

    var body: some Scene {
        WindowGroup {
            if AppRuntime.run != nil {
                ControlRoot(model: model)
                    .overlay(alignment: .bottomLeading) {
                        if let state = model.state {
                            Text(probe(state)).font(.caption).allowsHitTesting(false)
                        }
                    }
            } else {
                Text("仅限自动化测试 · 不连接屏幕使用时间")
            }
        }
    }

    // Read actual side effects independently of the UI's expected blockedApps.
    private func probe(_ state: ControlState) -> String {
        guard let monitor = try? SimulatedMonitor.read() else { return "模拟监控不可读" }
        let scope = monitor.shielded.sorted().joined()
        let expected = Set([state.activity].compactMap { $0 })
        guard monitor.registrations == expected else { return "模拟注册记录与数据库不一致" }
        let active = state.activity != nil
        return "模拟 \(state.phase.rawValue) · 屏蔽 \(scope.isEmpty ? "无" : scope) · 解除 \(monitor.releases) · 登记 \(active ? "有效" : "无")"
    }
}
