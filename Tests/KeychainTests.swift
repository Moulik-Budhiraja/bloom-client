import XCTest
@testable import Bloom

final class KeychainTests: XCTestCase {
    /// macOS asks on the screen before this build may read what another one left, and the tests would stand still until someone answers.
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
