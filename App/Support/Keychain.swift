import Foundation
import Security

/// Access tokens and app passcodes, kept in the login keychain.
enum Keychain {
    #if DEBUG
    private static let service = "dev.moulik.Bloom.debug"
    #else
    private static let service = "dev.moulik.Bloom"
    #endif

    private static func query(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
    }

    static func read(_ account: String) -> String? {
        var query = query(account)
        query[kSecReturnData as String] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    @discardableResult
    static func write(_ value: String?, _ account: String) -> Bool {
        guard let value else { return SecItemDelete(query(account) as CFDictionary) == errSecSuccess }
        let data = [kSecValueData as String: Data(value.utf8)]
        let status = SecItemUpdate(query(account) as CFDictionary, data as CFDictionary)
        guard status == errSecItemNotFound else { return status == errSecSuccess }
        return SecItemAdd(query(account).merging(data) { $1 } as CFDictionary, nil) == errSecSuccess
    }
}
