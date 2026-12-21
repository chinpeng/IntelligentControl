import Foundation
import Security

extension ParentKey {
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
        let key = try ParentKey(pin: pin, repeatPin: repeatPin)
        try key.write(insert: !replacing)
        return key
    }

    mutating func verify(_ input: String, recoveryMode: Bool = false) throws {
        let accepted = try attempt(input, recoveryMode: recoveryMode)
        try write()
        guard accepted else { throw ControlError("PIN 或恢复码不正确。") }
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
