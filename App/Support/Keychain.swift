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

    static func read(_ account: String) -> String? { find(account).value }

    /// What's kept, or whether it can't be read just now because the phone is locked.
    static func find(_ account: String) -> (value: String?, isLocked: Bool) {
        var query = query(account)
        query[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        return ((status == errSecSuccess ? result as? Data : nil).map { String(decoding: $0, as: UTF8.self) }, status == errSecInteractionNotAllowed)
    }

    #if os(iOS)
    /// Downloads go on while the phone is locked, and need the sign-in for it. Everything else stays locked with the phone.
    static func keepReadable(_ account: String) { SecItemUpdate(query(account) as CFDictionary, [kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock] as CFDictionary) }
    #endif

    @discardableResult
    static func write(_ value: String?, _ account: String) -> Bool {
        guard let value else { return SecItemDelete(query(account) as CFDictionary) == errSecSuccess }
        let data = [kSecValueData as String: Data(value.utf8)]
        let status = SecItemUpdate(query(account) as CFDictionary, data as CFDictionary)
        guard status == errSecItemNotFound else { return status == errSecSuccess }
        return SecItemAdd(query(account).merging(data) { $1 } as CFDictionary, nil) == errSecSuccess
    }
}
