import OSLog
import SwiftUI

private actor LocalControl {
    private var database: Store?

    func run(_ command: Command, create: Bool = false) throws -> ControlState {
        if database == nil { database = try AppRuntime.database(create: create) }
        guard let database else { throw ControlError("未能打开本机数据。") }
        return try database.perform(command, now: AppRuntime.now)
    }

    func checkpoint() throws {
        try database?.checkpoint()
    }
}

@MainActor
final class AppModel: ObservableObject {
    @Published private(set) var state: ControlState?
    @Published private(set) var enrolled: Bool?
    @Published private var session: ParentSession?
    var parentActive: Bool { session?.isActive() == true }
    @Published var showParent = false
    @Published var issue: String?
    @Published var unavailable: String?
    private let local = LocalControl()

    var authorized: Bool { AppRuntime.authorized }

    private var authorizationCommand: Command {
        AppRuntime.authorizationDenied ? .revokeAccess : .refresh(authorized: authorized)
    }

    func checkpoint() async {
        do { try await local.checkpoint() }
        catch { Logger().error("本机数据检查点未完成：\(error.localizedDescription)") }
    }

    func refresh(observedDenial: Bool = false) async {
        do {
            let key = try ParentKey.load()
            if enrolled != (key != nil) { enrolled = key != nil }
            if key?.confirmed != true, session != nil { lock() }
            if let key, !key.needsInitialStore {
                let refreshed = try await local.run(observedDenial ? .revokeAccess : authorizationCommand)
                if state != refreshed { state = refreshed }
            }
            if unavailable != nil { unavailable = nil }
        } catch {
            if unavailable != error.localizedDescription { unavailable = error.localizedDescription }
        }
    }

    func unlock(_ input: String) async throws -> String? {
        guard var key = try ParentKey.load() else { throw ControlError("请先设置 PIN。") }
        try key.verify(input)
        if let code = key.recoveryToSave { return code }
        // Keychain credentials can outlive the App Group container. Never
        // start a session backed by absent or stale control data.
        if state == nil || unavailable != nil { await refresh() }
        guard state != nil, unavailable == nil else {
            throw ControlError("PIN 验证通过，但无法读取管控数据。请核对 App Group 和原安装配置后重试。")
        }
        beginSession()
        return nil
    }

    func confirm(_ recovery: String) async throws {
        guard var key = try ParentKey.load(), key.recoveryToSave == recovery else {
            throw ControlError("请重新验证 PIN。")
        }
        state = try await local.run(authorizationCommand, create: key.needsInitialStore)
        key.confirmed = true
        try key.write()
        enrolled = true
        beginSession()
    }

    private func beginSession() {
        guard showParent else { return }
        session = ParentSession()
    }

    func lock() {
        session = nil
        showParent = false
    }

    @discardableResult
    func checkSession() -> Bool {
        guard let session else { return false }
        if !session.isActive() {
            lock()
            return false
        }
        return true
    }

    func send(_ command: Command) async throws {
        if command.requiresParentSession && !checkSession() {
            throw ControlError("家长会话已过期。")
        }
        if !authorized {
            await refresh()
            guard isBankChange(command) else { throw ControlError("请家长授权屏幕使用时间。") }
            guard checkSession() else { throw ControlError("家长会话已过期。") }
        }
        state = try await local.run(command)
        if let failure = state?.failure { throw ControlError(failure) }
    }

    private func isBankChange(_ command: Command) -> Bool {
        if case .updateBank = command { return true }
        return false
    }
}

struct ControlRoot: View {
    @Environment(\.scenePhase) private var phase
    @ObservedObject var model: AppModel

    var body: some View {
        Home()
            .sheet(isPresented: $model.showParent, onDismiss: model.lock) {
                if model.parentActive, model.state != nil {
                    ParentPanel()
                } else {
                    Login()
                }
            }
            .environmentObject(model)
            .tint(.indigo)
            .task(id: phase) {
                guard phase == .active else { return }
                while !Task.isCancelled {
                    await model.refresh()
                    try? await Task.sleep(for: .seconds(4))
                }
            }
            .task(id: phase) {
                guard phase == .active else { return }
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .seconds(60)) }
                    catch { return }
                    await model.checkpoint()
                }
            }
            .onReceive(Timer.publish(every: 1, on: .main, in: .common).autoconnect()) { _ in
                model.checkSession()
            }
            .onChange(of: phase) { _, value in
                if value == .background { model.lock() }
            }
    }
}

struct Home: View {
    @EnvironmentObject private var model: AppModel
    private var showingQuiz: Bool { model.state?.quiz != nil }

    var body: some View {
        NavigationStack {
            ZStack {
                LinearGradient(colors: [.indigo.opacity(0.12), .teal.opacity(0.08)],
                               startPoint: .topLeading, endPoint: .bottomTrailing).ignoresSafeArea()
                ScrollView {
                    VStack(spacing: 24) {
                        if !showingQuiz {
                            Image(systemName: "book.closed.fill").font(.system(size: 54)).foregroundStyle(.indigo)
                        }
                        content
                        if let issue = model.issue { Text(issue).foregroundStyle(.red) }
                    }
                    .frame(maxWidth: 560)
                    .padding(32)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 28))
                    .padding()
                    .padding(.top, showingQuiz ? 0 : 48)
                    .frame(maxWidth: .infinity)
                }
            }
            .multilineTextAlignment(.center)
            .navigationTitle("答题时光")
            .toolbar {
                Button("家长入口", systemImage: "lock.shield") { model.showParent = true }
                    .labelStyle(.titleAndIcon)
                    .disabled(model.enrolled == nil)
            }
        }
    }

    @ViewBuilder private var content: some View {
        if let error = model.unavailable {
            Text("暂时无法读取管控状态").font(.title)
            Text(error)
        } else if let state = model.state {
            if !state.authorized {
                Text("屏幕使用时间未授权").font(.title)
                Text("无法保证管控生效，请家长重新授权并核对应用清单。")
            } else if let failure = state.failure {
                Text(state.quiz?.completed == true ? "已答对，等待重新计时" : "监控暂不可用").font(.title)
                Text(failure)
                Button("重试注册") { submit(.retry) }.buttonStyle(.borderedProminent)
            } else if state.apps.isEmpty {
                Text("还未勾选应用").font(.title)
                Text("请家长从右上角进入，选择要一起计时的应用。")
                if state.quiz != nil { Text("原有练习已保留，重新勾选并保存后继续。") }
            } else if let end = state.exemptionEnd {
                Text("家长已临时放行").font(.title)
                Text("结束时间：\(end.formatted(date: .abbreviated, time: .shortened))")
            } else if let quiz = state.quiz {
                if let feedback = quiz.feedback {
                    Text("换个问法再试试").font(.title)
                    Text(feedback).font(.title2)
                    Button("继续做变式题") { submit(.nextVariant) }.buttonStyle(.borderedProminent)
                } else if let question = quiz.question {
                    Text("第 \(quiz.solved + 1) / \(quiz.count) 题 · \(question.card.subject.rawValue)")
                        .foregroundStyle(.secondary)
                    Exercise(question: question, submit: submit).id(question.id)
                } else {
                    Text("暂时没有合适的题").font(.title)
                    Text("请家长补充题目、启用其他科目，或临时放行。")
                }
            } else {
                Text("本轮可以使用").font(.title)
                Text("家长勾选的 \(state.apps.count) 个应用合计使用 \(state.minutes) 分钟后，请回到这里答题。")
            }
        } else if model.enrolled != nil {
            Text("请家长完成首次设置").font(.title)
            Text("设好家长 PIN，保存恢复码，再授权并勾选应用。")
            Button("开始设置") { model.showParent = true }.buttonStyle(.borderedProminent)
        } else {
            ProgressView()
        }
    }

    private func submit(_ command: Command) {
        model.issue = nil
        Task {
            do { try await model.send(command) }
            catch {
                // Registration failures already have a persistent retry panel.
                if error.localizedDescription != model.state?.failure {
                    model.issue = error.localizedDescription
                }
            }
        }
    }
}

private struct Exercise: View {
    let question: Question
    let submit: (Command) -> Void
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var answer = ""

    private func submitAnswer() {
        guard !Prompt.normalize(answer).isEmpty else { return }
        submit(.answer(question.id, answer))
    }

    var body: some View {
        Text(question.prompt.text).font(.largeTitle.bold())
        if question.options.isEmpty {
            // Keep submit beside the focused field above the landscape keyboard.
            let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout()) : AnyLayout(HStackLayout())
            layout {
                TextField("在这里填写", text: $answer)
                    .font(.title2).textFieldStyle(.roundedBorder)
                    .keyboardType(question.card.numeric ? .numberPad : .default)
                    .autocorrectionDisabled().textInputAutocapitalization(.never)
                    .submitLabel(.done).onSubmit(submitAnswer)
                Button("提交答案", action: submitAnswer)
                    .buttonStyle(.borderedProminent).controlSize(.large)
                    .disabled(Prompt.normalize(answer).isEmpty)
            }
        } else {
            ForEach(question.options, id: \.self) { option in
                Button { submit(.answer(question.id, option)) } label: {
                    Text(option).font(.title2).frame(maxWidth: .infinity)
                }.buttonStyle(.bordered)
            }
        }
    }
}
