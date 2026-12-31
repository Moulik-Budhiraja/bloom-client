import XCTest
@testable import Bloom

final class KeychainTests: XCTestCase {
    #if os(macOS)
    /// macOS asks for the login keychain's password when a build it doesn't recognise uses it, on the screen of whoever is working there.
    func testTheLoginKeychainIsLeftAlone() {
        XCTAssertTrue(Keychain.write("secret", "kept"))
        defer { Keychain.write(nil, "kept") }
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: Keychain.service, kSecReturnAttributes as String: true]
        XCTAssertEqual(SecItemCopyMatching(query as CFDictionary, nil), errSecItemNotFound)
    }
    #endif

    func testEveryRunHasAPlaceOfItsOwn() {
        XCTAssertTrue(Keychain.service.hasPrefix("dev.moulik.Bloom.debug.test."), "The tests share \(Keychain.service) with other builds")
    }

    func testWhatIsWrittenComesBackUntilItsTakenAway() {
        XCTAssertNil(Keychain.read("kept"))
        for value in ["first", "second"] {
            XCTAssertTrue(Keychain.write(value, "kept"))
            XCTAssertEqual(Keychain.read("kept"), value)
        }
        XCTAssertNil(Keychain.read("other"))
        XCTAssertTrue(Keychain.write(nil, "kept"))
        XCTAssertNil(Keychain.read("kept"))
    }
}
