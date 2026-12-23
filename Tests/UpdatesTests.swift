#if os(iOS)
import XCTest
@testable import Bloom

@MainActor
final class UpdatesTests: XCTestCase {
    func testOnlyANewerVersionThatCanBeInstalledIsOffered() async throws {
        let link = "itms-services://?action=download-manifest&url=https%3A%2F%2Fexample.com%2Fmanifest.plist%3Fkey%3Da"
        for (version, url, current, offered) in [("0.10.0", link, "0.9.0", true), ("0.9.0", link, "0.9.0", false), ("0.8.0", link, "0.9.0", false), ("1.0.0", "https://example.com", "0.9.0", false)] {
            let body = #"{"version":"\#(version)","installUrl":"\#(url)","files":[]}"#
            let server = try FakeServer { _ in .json(body) }
            let updates = Updates(feed: server.url.absoluteString, current: current)
            let found = await updates.check()
            XCTAssertEqual(found?.version, offered ? version : nil, version)
            XCTAssertEqual(updates.ready != nil, offered)
        }
    }

    func testAVersionIsMentionedOnce() async throws {
        let server = try FakeServer { _ in .json(#"{"version":"2.0.0","installUrl":"itms-services://?action=download-manifest&url=x"}"#) }
        let updates = Updates(feed: server.url.absoluteString, current: "1.0.0")
        let first = await updates.check(), tomorrow = await updates.check(now: .now + 86_400)
        XCTAssertNotNil(first)
        XCTAssertNil(tomorrow)
        XCTAssertNotNil(updates.ready)
    }

    func testABuildWithoutAFeedNeverLooks() async {
        let found = await Updates(feed: "", current: "0.1.0").check()
        XCTAssertNil(found)
    }
}
#endif
