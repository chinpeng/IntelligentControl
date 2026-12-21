import Foundation
import Security

struct ParentKey: Codable {
    private var pin: String
    private var recovery: String
    private var failures = 0
    private var blockedUntil: Date?
    var confirmed = false
    var recoveryToSave: String? { confirmed ? nil : recovery }

    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: Bundle.main.bundleIdentifier! + ".parent",
         kSecAttrAccount as String: "guardian"]
    }

    static func load() throws -> ParentKey? {
        var request = query
        request[kSecReturnData as String] = true
        var data: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &data)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let bytes = data as? Data else {
            throw ControlError("钥匙串暂不可用，请解锁 iPad 后重试。")
        }
        return try JSONDecoder().decode(ParentKey.self, from: bytes)
    }

    static func enroll(_ pin: String, repeatPin: String, replacing: Bool) throws -> ParentKey {
        guard pin.utf8.count == 6, pin.allSatisfy({ $0.isASCII && $0.isNumber }), pin == repeatPin else {
            throw ControlError("请两次输入相同的 6 位数字 PIN。")
        }
        let key = ParentKey(pin: pin, recovery: UUID().uuidString)
        try key.write(insert: !replacing)
        return key
    }

    mutating func verify(_ input: String, recoveryMode: Bool = false) throws {
        if let until = blockedUntil, until > .now {
            throw ControlError("尝试过多，稍后再试。")
        }
        let expected = recoveryMode ? recovery : pin
        guard input.uppercased() == expected else {
            failures += 1
            if failures >= 5 {
                failures = 0
                blockedUntil = Date.now.addingTimeInterval(60)
            }
            try write()
            throw ControlError("PIN 或恢复码不正确。")
        }
        failures = 0
        blockedUntil = nil
        try write()
    }

    func write(insert: Bool = false) throws {
        var values: [String: Any] = [kSecValueData as String: try JSONEncoder().encode(self)]
        let result: OSStatus
        if insert {
            values[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            result = SecItemAdd(Self.query.merging(values) { _, new in new } as CFDictionary, nil)
        } else {
            result = SecItemUpdate(Self.query as CFDictionary, values as CFDictionary)
        }
        guard result == errSecSuccess else { throw ControlError("家长密钥未保存，请重试。") }
    }
}
