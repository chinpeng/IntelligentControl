import Foundation

// Value-only policy. These fields match the existing Keychain payload; never
// include this type in ControlState or the shared SQLite history.
struct ParentKey: Codable {
    private let pin: String
    private let recovery: String
    private var failures = 0
    private var blockedUntil: Date?
    // Older Keychain items have no marker. A reset must not make an existing
    // installation look like initial setup while the new code awaits confirmation.
    private var requiresExistingStore: Bool?
    var confirmed = false
    var needsInitialStore: Bool { !confirmed && requiresExistingStore != true }
    var recoveryToSave: String? { confirmed ? nil : recovery }

    func isConfirmation(of pending: ParentKey) -> Bool {
        confirmed && pending.recoveryToSave == recovery
    }

    private static func validPIN(_ value: String) -> Bool {
        value.utf8.count == 6 && value.allSatisfy { $0.isASCII && $0.isNumber }
    }

    init(pin: String, repeatPin: String) throws {
        guard Self.validPIN(pin), pin == repeatPin else {
            throw ControlError("请两次输入相同的 6 位数字 PIN。")
        }
        self.pin = pin
        recovery = UUID().uuidString
    }

    // The app must persist the result before granting any access, including
    // after a failed attempt. Tests supply an isolated clock and in-memory data.
    mutating func attempt(_ input: String, recoveryMode: Bool = false, now: Date = .now) throws -> Bool {
        guard Self.validPIN(pin), !recovery.isEmpty, (0..<5).contains(failures) else {
            throw ControlError("已保存的家长密钥不完整。")
        }
        if let until = blockedUntil, until > now {
            throw ControlError("尝试过多，稍后再试。")
        }
        guard input.uppercased() == (recoveryMode ? recovery : pin) else {
            failures += 1
            if failures >= 5 {
                failures = 0
                blockedUntil = now.addingTimeInterval(60)
            }
            return false
        }
        failures = 0
        blockedUntil = nil
        return true
    }

    // On failure, save the shared attempt counter. On success, install the
    // new PIN and recovery code in one write, with no intermediate unlock.
    func resetPIN(_ newPIN: String, repeatPin: String, recoveryCode: String,
                  now: Date = .now, persist: (ParentKey) throws -> Void) throws -> ParentKey {
        var current = self
        guard try current.attempt(recoveryCode, recoveryMode: true, now: now) else {
            try persist(current)
            throw ControlError("恢复码不正确。")
        }
        var replacement = try ParentKey(pin: newPIN, repeatPin: repeatPin)
        guard newPIN != pin else { throw ControlError("请选择与原 PIN 不同的新 PIN。") }
        replacement.requiresExistingStore = !needsInitialStore
        try persist(replacement)
        return replacement
    }
}

struct ParentSession {
    private let expires: ContinuousClock.Instant

    init(start: ContinuousClock.Instant = .now) {
        expires = start.advanced(by: .seconds(300))
    }

    func isActive(at now: ContinuousClock.Instant = .now) -> Bool {
        now < expires
    }
}

extension Command {
    var requiresParentSession: Bool {
        switch self {
        case .answer, .nextVariant, .retry: return false
        default: return true
        }
    }
}
