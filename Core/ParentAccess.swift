import Foundation

// Value-only policy. These fields match the existing Keychain payload; never
// include this type in ControlState or the shared SQLite history.
struct ParentKey: Codable {
    private let pin: String
    private let recovery: String
    private var failures = 0
    private var blockedUntil: Date?
    var confirmed = false
    var recoveryToSave: String? { confirmed ? nil : recovery }

    init(pin: String, repeatPin: String) throws {
        guard pin.utf8.count == 6, pin.allSatisfy({ $0.isASCII && $0.isNumber }), pin == repeatPin else {
            throw ControlError("请两次输入相同的 6 位数字 PIN。")
        }
        self.pin = pin
        recovery = UUID().uuidString
    }

    // The app must persist the result before granting any access, including
    // after a failed attempt. Tests supply an isolated clock and in-memory data.
    mutating func attempt(_ input: String, recoveryMode: Bool = false, now: Date = .now) throws -> Bool {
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
