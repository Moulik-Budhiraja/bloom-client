import Foundation
import Security

/// Access tokens and app passcodes, kept in the login keychain.
enum Keychain {
    #if DEBUG
    /// Every run of the tests has a place of its own, emptied at the end. macOS asks before a build may read what another one left there,
    /// and the tests would stand still until someone answers.
    static let service: String = {
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil else { return "dev.moulik.Bloom.debug" }
        atexit { while SecItemDelete([kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: Keychain.service] as CFDictionary) == errSecSuccess {} }
        return "dev.moulik.Bloom.debug.test." + UUID().uuidString
    }()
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
