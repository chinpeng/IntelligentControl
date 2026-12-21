import Foundation
#if !os(iOS)
// Host-side tests use identifiers, never real Screen Time data.
typealias AppToken = String
#endif

protocol Monitoring {
    func start(id: String, apps: Set<AppToken>, minutes: Int, exemptionEnd: Date?) throws
    func isRegistered(_ id: String) -> Bool
    var shielded: Set<AppToken> { get }
    func shield(_ apps: Set<AppToken>)
    func retire(except id: String?)
}

struct ControlError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

enum Command {
    case refresh(authorized: Bool)
    case revokeAccess
    case configure(Set<AppToken>, Int)
    case threshold(String), boundary(String)
    case answer(UUID, String), nextVariant, retry
    case parentPass, exempt(Int)
    case updateBank(Bank)
}

enum Phase: String {
    case needsSetup = "needs_setup", idle = "idle_allowed", pending = "quiz_required"
    case exemption = "unrestricted_once", suspended
}

struct ControlState: Codable, Equatable {
    var apps = Set<AppToken>()
    var minutes = 5
    var activity: String?
    var registeredAt: Date?
    var exemptionEnd: Date?
    var authorized = false
    var failure: String?
    var bank = Bank()
    var mix = Mix()
    var quiz: Challenge?
    var stats = Stats()

    var phase: Phase {
        if !authorized || failure != nil { return .suspended }
        if apps.isEmpty { return .needsSetup }
        if exemptionEnd != nil { return .exemption }
        return quiz == nil ? .idle : .pending
    }

    var blockedApps: Set<AppToken> {
        if failure != nil || (quiz != nil && exemptionEnd == nil) { return apps }
        return []
    }

    // Called under the shared store lock. An accepted answer is persisted even if
    // registration fails; retrying cannot increment the child's score twice.
    mutating func apply(_ command: Command, now: Date, monitor: Monitoring) throws -> [Record] {
        // Run before any early return, including a temporary loss of authorization.
        try quiz?.reissueLegacyQuestion(mix: &mix)
        var records: [Record] = []
        var rearm = false
        var release = false
        var override = false
        var newEnd: Date?
        let changedDay = registeredAt.map { !Calendar.current.isDate($0, inSameDayAs: now) } ?? false

        switch command {
        case .revokeAccess:
            // Only a definite denial invalidates the selection. Keep the debt
            // and preferences, but never reuse a token or callback from it.
            authorized = false
            apps.removeAll()
            activity = nil
            registeredAt = nil
            exemptionEnd = nil
            failure = nil
            return []
        case .refresh(let allowed):
            authorized = allowed
            guard allowed else { return [] }
            if failure == nil, !apps.isEmpty, quiz == nil, exemptionEnd == nil,
               !monitor.shielded.isDisjoint(with: apps) {
                // The callback may have been terminated after shielding, before COMMIT.
                quiz = Challenge(count: bank.count)
                records.append(.threshold)
            } else if failure == nil, !apps.isEmpty, quiz == nil || exemptionEnd != nil {
                rearm = activity.map { !monitor.isRegistered($0) } ?? true
            }
        case .threshold(let id):
            guard activity == id, !apps.isEmpty, exemptionEnd == nil, quiz == nil else { return [] }
            // A late threshold can arrive before today's intervalDidStart.
            // Let the common rollover path register today instead of charging yesterday.
            if changedDay { break }
            quiz = Challenge(count: bank.count)
            records.append(.threshold)
        case .boundary(let id):
            guard activity == id else { return [] }
        case .configure(let selected, let threshold):
            guard selected.count <= 50, (1...1439).contains(threshold) else {
                throw ControlError("最多勾选 50 个应用，每轮 1–1439 分钟。")
            }
            guard authorized else { throw ControlError("请先授权屏幕使用时间。") }
            rearm = apps != selected || threshold != minutes || failure != nil
            if rearm && exemptionEnd == nil {
                // An old usage event cannot describe a changed scope, even if
                // registration of its replacement fails. Keep a live expiry timer.
                activity = nil
                registeredAt = nil
            }
            apps = selected
            minutes = threshold
            if apps.isEmpty {
                activity = nil
                exemptionEnd = nil
                failure = nil
                registeredAt = nil
            }
        case .updateBank(let updated):
            guard updated.isValid else { throw ControlError("题库设置无效，请检查题目、变式和答案。") }
            if bank != updated {
                bank = updated
                mix = Mix()
                quiz?.replaceQuestion()
            }
        case .answer(let id, let input):
            guard phase == .pending, var current = quiz else { return [] }
            records = try current.submit(id: id, input: input, bank: bank, mix: &mix)
            quiz = current
            release = current.completed
            rearm = release
        case .nextVariant:
            guard phase == .pending else { return [] }
            if quiz?.feedback != nil {
                quiz?.feedback = nil
                records.append(.variant)
            }
        case .retry:
            guard authorized, !apps.isEmpty else { return [] }
            release = quiz?.completed == true && exemptionEnd == nil
            rearm = failure != nil || release
        case .parentPass:
            guard authorized, !apps.isEmpty, quiz?.completed == false, exemptionEnd == nil else { return [] }
            override = true
            release = true
            rearm = true
        case .exempt(let length):
            guard authorized, !apps.isEmpty, exemptionEnd == nil, (15...1439).contains(length) else {
                throw ControlError("请先授权、勾选应用，并选择 15–1439 分钟。")
            }
            // DeviceActivitySchedule uses whole seconds. Never truncate the end
            // earlier than the persisted deadline and miss the only end callback.
            newEnd = Date(timeIntervalSince1970: ceil(now.timeIntervalSince1970) + Double(length) * 60)
            rearm = true
        }

        if let end = exemptionEnd, end <= now {
            exemptionEnd = nil
            activity = nil
            rearm = true
            records.append(.expired)
        }
        if changedDay, exemptionEnd == nil, quiz == nil, failure == nil {
            rearm = true
        }
        if rearm, authorized, !apps.isEmpty {
            let end = newEnd ?? exemptionEnd
            let id = (end == nil ? "round." : "once.") + UUID().uuidString
            do {
                try monitor.start(id: id, apps: apps, minutes: minutes, exemptionEnd: end)
                activity = id
                registeredAt = now
                exemptionEnd = end
                failure = nil
                if end == nil {
                    records.append(.registered)
                    release = release || quiz?.completed == true
                } else if newEnd != nil {
                    records.append(.exemption)
                }
            } catch {
                failure = "未能注册监控，请重试：\(error.localizedDescription)"
                release = false
                records.append(.registrationFailed)
            }
        }
        if release && authorized && failure == nil {
            quiz = nil
            if override { records.append(.parentPass) }
        }
        if quiz != nil, quiz?.question == nil, quiz?.completed == false {
            quiz?.prepare(bank: bank, mix: &mix)
        }
        stats.add(records)
        return records
    }
}
