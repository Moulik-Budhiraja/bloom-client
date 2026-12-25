import Foundation
import Security

/// The pictures on the Lock Screen. The app's extension draws them, but it can't fetch any and has no folder in common with the app.
/// So the app leaves them in the extension's own part of the keychain, which it may write to as well.
enum DownloadPictures {
    static func query(_ name: String? = nil) -> [String: Any] {
        var query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "pictures"]
        if let name { query[kSecAttrAccount as String] = name }
        return query
    }

    static func read(_ name: String) -> Data? {
        var result: CFTypeRef?
        let found = SecItemCopyMatching(query(name).merging([kSecReturnData as String: true]) { $1 } as CFDictionary, &result)
        return found == errSecSuccess ? result as? Data : nil
    }
}
