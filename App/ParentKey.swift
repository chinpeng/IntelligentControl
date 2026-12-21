import Foundation
import Security

@MainActor
extension ParentKey {
    private static func keychainError(_ status: OSStatus) -> ControlError {
        switch status {
        case errSecMissingEntitlement:
            return ControlError("当前构建缺少钥匙串权限，请用 Xcode 正常运行应用，或检查签名配置。")
        case errSecInteractionNotAllowed:
            return ControlError("钥匙串暂不可用，请解锁 iPad 后重试。")
        default:
            return ControlError("无法访问家长密钥（\(status)），请重试。")
        }
    }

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
        guard status == errSecSuccess else { throw keychainError(status) }
        guard let bytes = data as? Data else { throw ControlError("无法读取已保存的家长密钥。") }
        return try JSONDecoder().decode(ParentKey.self, from: bytes)
    }

    static func enroll(_ pin: String, repeatPin: String, replacing: Bool) throws -> ParentKey {
        guard !replacing else { throw ControlError("更换 PIN 需要验证恢复码。") }
        let key = try ParentKey(pin: pin, repeatPin: repeatPin)
        try key.save(insert: true)
        return key
    }

    static func resetPIN(_ pin: String, repeatPin: String, recoveryCode: String) throws -> ParentKey {
        guard let key = try load() else { throw ControlError("未设置家长 PIN。") }
        return try key.resetPIN(pin, repeatPin: repeatPin, recoveryCode: recoveryCode) {
            try $0.save(insert: false)
        }
    }

    mutating func verify(_ input: String) throws {
        let accepted = try attempt(input)
        try save(insert: false)
        guard accepted else { throw ControlError("PIN 不正确。") }
    }

    func write() throws {
        // Database setup can suspend between reading and confirming the code.
        // Never restore a superseded credential or overwrite newer failed attempts.
        guard var current = try Self.load(), isConfirmation(of: current) else {
            throw ControlError("家长密钥已变更，请重新验证 PIN。")
        }
        current.confirmed = true
        try current.save(insert: false)
    }

    private func save(insert: Bool) throws {
        var values: [String: Any] = [kSecValueData as String: try JSONEncoder().encode(self)]
        let result: OSStatus
        if insert {
            values[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            result = SecItemAdd(Self.query.merging(values) { _, new in new } as CFDictionary, nil)
        } else {
            result = SecItemUpdate(Self.query as CFDictionary, values as CFDictionary)
        }
        guard result == errSecSuccess else { throw Self.keychainError(result) }
    }
}
