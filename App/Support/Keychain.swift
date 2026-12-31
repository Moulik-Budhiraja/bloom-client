import Foundation
import os
import Security

/// Access tokens and app passcodes, kept in the login keychain.
enum Keychain {
    #if DEBUG
    static let service: String = {
        guard isTesting else { return "dev.moulik.Bloom.debug" }
        #if os(iOS)
        // Every run of the tests has a place of its own, emptied at the end.
        atexit { while SecItemDelete([kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: Keychain.service] as CFDictionary) == errSecSuccess {} }
        #endif
        return "dev.moulik.Bloom.debug.test." + UUID().uuidString
    }()
    private static let isTesting = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    #if os(macOS)
    /// The tests never touch the login keychain. macOS asks for its password when a build it doesn't recognise does, on the screen of whoever is working there.
    private static let memory = OSAllocatedUnfairLock(initialState: [String: String]())
    #endif
    #else
    private static let service = "dev.moulik.Bloom"
    #endif

    private static func query(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
    }

    static func read(_ account: String) -> String? { find(account).value }

    /// What's kept, or whether it can't be read just now because the phone is locked.
    static func find(_ account: String) -> (value: String?, isLocked: Bool) {
        #if DEBUG && os(macOS)
        if isTesting { return (memory.withLock { $0[account] }, false) }
        #endif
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
        #if DEBUG && os(macOS)
        if isTesting { return memory.withLock { kept in defer { kept[account] = value }; return value != nil || kept[account] != nil } }
        #endif
        guard let value else { return SecItemDelete(query(account) as CFDictionary) == errSecSuccess }
        let data = [kSecValueData as String: Data(value.utf8)]
        let status = SecItemUpdate(query(account) as CFDictionary, data as CFDictionary)
        guard status == errSecItemNotFound else { return status == errSecSuccess }
        return SecItemAdd(query(account).merging(data) { $1 } as CFDictionary, nil) == errSecSuccess
    }
}
