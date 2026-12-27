import XCTest
@testable import Bloom

@MainActor final class SettingsSyncTests: XCTestCase {
    private final class Shelf: @unchecked Sendable {
        let lock = NSLock()
        private var text = "{}"
        private var away = false
        func disconnect(_ value: Bool) { lock.withLock { away = value } }
        func answer(_ request: FakeServer.Request) -> FakeServer.Reply {
            lock.withLock {
                guard !away else { return .status(503) }
                guard request.path == "/DisplayPreferences/bloomsettings", request.query["client"] == "Bloom",
                      request.query["userId"] == "user" else { return .status(400) }
                if request.method == "POST" {
                    guard let value = (request.json["CustomPrefs"] as? [String: String])?["bloom"] else { return .status(400) }
                    text = value
                    return .status(204)
                }
                let data = try! JSONEncoder().encode(["CustomPrefs": ["bloom": text]])
                return .json(String(decoding: data, as: UTF8.self))
            }
        }
    }

    private func disk() -> UserDefaults {
        let name = "tests.sync." + UUID().uuidString
        let defaults = UserDefaults(suiteName: name)!
        addTeardownBlock { UserDefaults(suiteName: name)?.removePersistentDomain(forName: name) }
        return defaults
    }

    private func settled(_ prefs: Preferences) async {
        let finished = await eventually(within: 5) { !prefs.isRefreshing }
        XCTAssertTrue(finished)
    }

    func testAnOverrideSurvivesRestartAndFollowsTheLatestValueWhenRemoved() async throws {
        let shelf = Shelf(), server = try FakeServer { shelf.answer($0) }
        let client = JellyfinClient(base: server.url, token: "t", userID: "user")
        let disk = disk(), phone = Preferences(defaults: disk), mac = Preferences(defaults: self.disk())
        let size = Setting.field(\.subtitleSize)
        mac.use(client, account: "one/user")
        mac.subtitleSize = 130
        await settled(mac)
        phone.use(client, account: "one/user")
        await settled(phone)
        XCTAssertEqual(phone.subtitleSize, 130)
        let before = server.requests.count
        phone.setScope(.local, for: size)
        phone.subtitleSize = 80
        phone.externalPlayer = "/Applications/Player.app"
        phone.volume = 12
        phone.speed = 2
        phone.muted = true
        XCTAssertEqual(server.requests.count, before)
        mac.subtitleSize = 110
        mac.playNext = false
        await settled(mac)
        let again = Preferences(defaults: disk)
        again.use(client, account: "one/user")
        await settled(again)
        XCTAssertTrue(again.isLocal(size))
        XCTAssertEqual(again.subtitleSize, 80)
        XCTAssertFalse(again.playNext)
        XCTAssertEqual(again.volume, 12)
        again.setScope(.shared, for: size)
        XCTAssertEqual(again.subtitleSize, 110)
        await settled(again)
        again.setScope(.local, for: size)
        again.subtitleSize = 90
        again.setScope(.publish, for: size)
        await settled(again)
        mac.refresh()
        await settled(mac)
        XCTAssertEqual(mac.subtitleSize, 90)
        XCTAssertFalse(again.isLocal(size))
        XCTAssertFalse(server.requests.contains { String(decoding: $0.body, as: UTF8.self).contains("Player.app") })
    }

    func testOfflineEditsMergeWithOtherDevicesAfterRelaunch() async throws {
        let shelf = Shelf(), server = try FakeServer { shelf.answer($0) }
        let client = JellyfinClient(base: server.url, token: "t", userID: "user", version: "12.1.0")
        let disk = disk(), phone = Preferences(defaults: disk), mac = Preferences(defaults: self.disk())
        shelf.disconnect(true)
        phone.use(client, account: "one/user")
        phone.segmentActions["Intro"] = .skip
        phone.hiddenLibraries = ["one/user/tv"]
        phone.homeSections = [.latest, .continueWatching]
        await settled(phone)
        shelf.disconnect(false)
        mac.use(client, account: "one/user")
        mac.segmentActions["Outro"] = .ignore
        mac.hiddenLibraries = ["one/user/music"]
        await settled(mac)
        let again = Preferences(defaults: disk)
        again.use(client, account: "one/user")
        await settled(again)
        mac.refresh()
        await settled(mac)
        XCTAssertEqual(mac.segmentActions["Intro"], .skip)
        XCTAssertEqual(again.segmentActions["Outro"], .ignore)
        XCTAssertEqual(mac.homeSections, [.latest, .continueWatching])
        XCTAssertEqual(mac.hiddenLibraries.sorted(), ["one/user/music", "one/user/tv"])
        XCTAssertEqual(mac.settings, again.settings)
    }

    func testMigrationAndAccountSwitching() throws {
        let defaults = disk()
        var old = Settings()
        old.skipBack = 15
        old.hiddenLibraries = ["first/user/movies", "second/user/music"]
        defaults.set(try JSONEncoder().encode(old), forKey: "settings")
        let prefs = Preferences(defaults: defaults)
        prefs.use(nil, account: "first/user")
        XCTAssertEqual(prefs.skipBack, 15)
        XCTAssertEqual(prefs.hiddenLibraries, ["first/user/movies"])
        prefs.setScope(.local, for: .field(\.skipBack))
        prefs.skipBack = 30
        prefs.use(nil, account: "second/user")
        XCTAssertEqual(prefs.skipBack, 10)
        XCTAssertFalse(prefs.isLocal(.field(\.skipBack)))
        XCTAssertEqual(prefs.hiddenLibraries, ["second/user/music"])
        prefs.use(nil, account: "first/user")
        XCTAssertEqual(prefs.skipBack, 30)
        prefs.setScope(.shared, for: .field(\.skipBack))
        XCTAssertEqual(prefs.skipBack, 15)
    }

    func testWebAndTVValuesAndUnrecognizedKeys() throws {
        let json = #"""
        {"playNext":{"value":"false","updated":11},"homeBitrate":{"value":"5000000","updated":42},
        "segmentActions.Intro":{"value":"\"skip\"","updated":18},"tv.subtitles":{"value":"\"off\"","updated":5},
        "cardSize":{"value":"-2","updated":4},"externalPlayer":{"value":"\"other\"","updated":1},
        "homeSections":{"value":"[\"latest\",\"latest\"]","updated":3}}
        """#
        var remote = try JSONDecoder().decode([String: AccountSettingsCache.Entry].self, from: Data(json.utf8))
        var cache = AccountSettingsCache()
        cache.publish("15", for: "skipForward")
        XCTAssertTrue(cache.merge(&remote, account: "one/user"))
        let settings = cache.resolved(over: Settings(), account: "one/user")
        XCTAssertFalse(settings.playNext)
        XCTAssertEqual(settings.homeBitrate, 5_000_000)
        XCTAssertEqual(settings.segmentActions["Intro"], .skip)
        XCTAssertEqual(settings.cardSize, 100)
        XCTAssertEqual(settings.homeSections, Settings().homeSections)
        XCTAssertTrue(settings.externalPlayer.isEmpty)
        XCTAssertEqual(remote["tv.subtitles"]?.updated, 5)
        XCTAssertNil(cache.shared["tv.subtitles"])
        XCTAssertEqual(remote["skipForward"]?.value, "15")
    }

    func testOldResponseCannotChangeAnotherAccount() async throws {
        let server = try FakeServer { _ in
            .late(#"{"CustomPrefs":{"bloom":"{\"playNext\":{\"value\":\"false\",\"updated\":11}}"}}"#, seconds: 0.15)
        }
        let prefs = Preferences(defaults: disk())
        prefs.use(JellyfinClient(base: server.url, userID: "user"), account: "one/user")
        let requested = await eventually { !server.requests.isEmpty }
        XCTAssertTrue(requested)
        prefs.use(nil, account: "two/user")
        prefs.skipBack = 15
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertTrue(prefs.playNext)
        XCTAssertEqual(prefs.skipBack, 15)
        XCTAssertFalse(server.requests.contains { $0.method == "POST" })
    }

    func testAResetWinsOverAnOlderDeviceAndAnUnknownChoiceIsPreserved() {
        var mine = AccountSettingsCache(), other: [String: AccountSettingsCache.Entry] = [
            "skipBack": .init(value: "30", updated: 1),
            "renderer": .init(value: #""future""#, updated: 20),
        ]
        mine.shared["renderer"] = .init(value: #""metal""#, updated: 2)
        mine.publish("10", for: "skipBack")
        XCTAssertTrue(mine.merge(&other, account: "user"))
        XCTAssertEqual(other["skipBack"]?.value, "10")
        XCTAssertEqual(other["renderer"]?.value, #""future""#)
        XCTAssertFalse(mine.merge(&other, account: "user"))
    }

    func testEveryBloomChoiceHasOneScope() {
        let fields = Setting.all.map(\.name)
        XCTAssertEqual(Set(fields).count, fields.count)
        let names = Set(Mirror(reflecting: Settings()).children.compactMap(\.label))
        let excluded: Set<String> = ["externalPlayer", "lastTab", "lastLibrary", "speed", "volume", "muted", "hiddenLibraries", "segmentActions"]
        XCTAssertEqual(Set(fields.filter { !$0.hasPrefix("segmentActions.") }), names.subtracting(excluded))
        for field in Setting.all { XCTAssertNotNil(field.read(Settings()), field.name) }
    }
}
