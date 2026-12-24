import XCTest
@testable import Bloom

/// What was searched for, what was taken out of the home page, and what was added lately.
@MainActor final class RememberedTests: XCTestCase {
    /// Stands in for the part of Jellyfin that keeps things with an account.
    private final class Shelf: @unchecked Sendable {
        private let lock = NSLock()
        private var text: String?
        var isAway = false
        func answer(_ request: FakeServer.Request) -> FakeServer.Reply {
            lock.withLock {
                if isAway { return .status(500) }
                if request.method == "POST" { text = (request.json["CustomPrefs"] as? [String: String])?["bloom"]; return .status(204) }
                let prefs: [String: Any?] = ["chromecastVersion": "stable", "tvhome": nil, "bloom": text]
                return .json(String(decoding: try! JSONSerialization.data(withJSONObject: ["Client": "Bloom", "CustomPrefs": prefs.mapValues { $0 ?? NSNull() }]), as: UTF8.self))
            }
        }
        var memory: Memory? { lock.withLock { text.flatMap { try? JSONDecoder().decode(Memory.self, from: Data($0.utf8)) } } }
    }

    private func defaults(_ name: String = #function) -> UserDefaults {
        let name = "tests.remembered." + name, defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    private let dune = Item(id: "dune", name: "Dune", type: "Movie")

    func testTheNewestIsFirstAndNothingIsThereTwice() {
        var memory = Memory()
        memory.add(.init(words: "alien"))
        memory.add(.init(dune))
        memory.add(.init(words: "Alien"))
        XCTAssertEqual(memory.recent.map(\.id), ["words/alien", "dune"])
        memory.add(.init(Item(id: "aliens", name: "Aliens", type: "Movie")), replacing: "alien")
        XCTAssertEqual(memory.recent.map(\.id), ["aliens", "dune"])
        for number in 0 ..< 40 { memory.add(.init(words: "\(number)")) }
        XCTAssertEqual(memory.recent.count, Memory.mostRecent)
        XCTAssertEqual(memory.recent.first?.words, "39")
    }

    func testAnEpisodeIsBackOnceItsShowIsWatched() {
        var memory = Memory()
        var third = Item(id: "e3", type: "Episode"), first = Item(id: "e1", type: "Episode")
        third.seriesId = "show"
        first.seriesId = "show"
        memory.hide(third)
        memory.unhide(dune)
        XCTAssertEqual(memory.hidden.map(\.item), ["e3"])
        memory.unhide(first)
        XCTAssertTrue(memory.hidden.isEmpty)
    }

    func testTwoDevicesAddToTheSameList() async throws {
        let shelf = Shelf(), server = try FakeServer { shelf.answer($0) }
        let client = JellyfinClient(base: server.url, token: "t", userID: "u", version: "12.1.0")
        let mac = Remembered(defaults: defaults("mac")), phone = Remembered(defaults: defaults("phone"))
        mac.use(client, account: "a")
        phone.use(client, account: "a")
        mac.change { $0.add(.init(self.dune)) }
        let sent = await eventually { shelf.memory?.recent.count == 1 }
        XCTAssertTrue(sent)
        phone.change { $0.add(.init(words: "alien")) }
        let both = await eventually { shelf.memory?.recent.map(\.id) == ["words/alien", "dune"] && phone.memory == shelf.memory }
        XCTAssertTrue(both)
        mac.refresh()
        let same = await eventually { mac.memory == shelf.memory }
        XCTAssertTrue(same)
    }

    func testWhatChangedWithoutTheServerIsSentLater() async throws {
        let shelf = Shelf(), server = try FakeServer { shelf.answer($0) }, kept = defaults()
        shelf.isAway = true
        let one = Remembered(defaults: kept)
        one.use(JellyfinClient(base: server.url, token: "t", userID: "u", version: "10.8.10"), account: "a")
        one.change { $0.add(.init(self.dune)) }
        XCTAssertEqual(one.memory.recent.map(\.id), ["dune"])
        // The next start of the app shows it before the server has said anything, and another account doesn't.
        let again = Remembered(defaults: kept)
        again.use(nil, account: "a")
        XCTAssertEqual(again.memory.recent.map(\.id), ["dune"])
        again.use(nil, account: "b")
        XCTAssertTrue(again.memory.recent.isEmpty)
        _ = await eventually { !server.requests.isEmpty }
        try await Task.sleep(for: .milliseconds(200))
        shelf.isAway = false
        one.refresh()
        let sent = await eventually { shelf.memory?.recent.map(\.id) == ["dune"] }
        XCTAssertTrue(sent)
    }

    // MARK: Taking things out of the home page

    private func signedIn(_ server: FakeServer, version: String, _ name: String = #function) throws -> AppModel {
        let model = AppModel(defaults: defaults(name))
        let result = try JSONDecoder.jellyfin.decode(AuthResult.self, from: Data(#"{"AccessToken":"t","User":{"Id":"u","Name":"Test"}}"#.utf8))
        model.accounts.add(result, info: try JSONDecoder.jellyfin.decode(PublicInfo.self, from: Data(#"{"Id":"remembered","Version":"\#(version)"}"#.utf8)), url: server.url)
        addTeardownBlock { @MainActor in if let account = model.accounts.current { model.accounts.signOut(account) } }
        return model
    }

    func testRemovingClearsTheResumePointAndCanBeUndone() async throws {
        for version in ["12.1.0", "10.8.10"] {
            let shelf = Shelf()
            let server = try FakeServer { request in request.path.hasPrefix("/DisplayPreferences") ? shelf.answer(request) : request.path.hasSuffix("/Resume") ? .json(#"{"Items":[]}"#) : .json("{}") }
            let model = try signedIn(server, version: version, "undo" + version)
            var episode = Item(id: "e3", name: "Three", type: "Episode")
            episode.seriesId = "show"
            episode.userData = UserData(playbackPositionTicks: 500, playedPercentage: 20)
            XCTAssertTrue(model.isShown(episode, in: .watching))
            model.withdraw(episode, from: .watching)
            // At once, and not only to turn up again as the next one to watch.
            XCTAssertFalse(model.isShown(episode, in: .watching))
            XCTAssertFalse(model.isShown(episode, in: .next))
            XCTAssertNil(model.progress(episode))
            XCTAssertFalse(model.isPlayed(episode))
            @Sendable func positions() -> [Int] {
                server.requests.compactMap { request in
                    if version == "10.8.10" { return request.method == "DELETE" && request.path == "/Users/u/PlayingItems/e3" ? request.query["positionTicks"].flatMap(Int.init) : nil }
                    return request.path == "/UserItems/e3/UserData" ? request.json["PlaybackPositionTicks"] as? Int : nil
                }
            }
            let cleared = await eventually { positions() == [0] }
            XCTAssertTrue(cleared, version)
            XCTAssertFalse(server.requests.contains { $0.path.contains("PlayedItems") }, "Watched marks aren't touched")
            let undo = try XCTUnwrap(model.notice?.answers.first)
            XCTAssertEqual(undo.title, "Undo")
            undo.run()
            XCTAssertTrue(model.isShown(episode, in: .watching))
            XCTAssertTrue(model.isShown(episode, in: .next))
            let restored = await eventually { positions() == [0, 500] }
            XCTAssertTrue(restored, version)
        }
    }

    func testItComesBackWhenTheServerRefuses() async throws {
        let server = try FakeServer { _ in .status(500) }
        let model = try signedIn(server, version: "12.1.0")
        var film = dune
        film.userData = UserData(playbackPositionTicks: 500)
        model.withdraw(film, from: .watching)
        XCTAssertFalse(model.isShown(film, in: .watching))
        let back = await eventually { model.isShown(film, in: .watching) }
        XCTAssertTrue(back)
        XCTAssertEqual(model.notice?.text, "The server didn't save that.")
    }

    func testWhatsLeftOutIsForgottenOnceTheServersListGoesWithoutIt() async throws {
        let server = try FakeServer { _ in .json("{}") }
        let model = try signedIn(server, version: "12.1.0")
        model.withdraw(dune, from: .watching)
        model.settle(.watching, [dune])
        XCTAssertFalse(model.isShown(dune, in: .watching))
        model.settle(.watching, [])
        XCTAssertTrue(model.isShown(dune, in: .watching), "Watching it on another device puts it back")
    }

    // MARK: Recently added

    func testRecentlyAddedHasWhatWasWatchedToo() async throws {
        let server = try FakeServer { request in
            if request.path == "/Items" { return .json(#"{"Items":[{"Id":"a","UserData":{"Played":true}},{"Id":"b"}]}"#) }
            return request.query["isPlayed"] == "true" ? .json(#"[{"Id":"new","DateCreated":"2026-12-20"},{"Id":"both","DateCreated":"2026-12-01"}]"#)
                : .json(#"[{"Id":"filled","DateCreated":"2024-01-01","DateLastMediaAdded":"2026-12-24"},{"Id":"both","DateCreated":"2026-12-01"},{"Id":"old","DateCreated":"2025-01-01"}]"#)
        }
        let client = JellyfinClient(base: server.url, token: "t", userID: "u", version: "12.1.0")
        for (kind, type, sort) in [("movies", "Movie", "DateCreated,SortName"), ("tvshows", "Series", "DateLastContentAdded,SortName")] {
            var library = Item(id: kind, type: "CollectionFolder")
            library.collectionType = kind
            let found = try await client.latest(in: library)
            XCTAssertEqual(found.map(\.id), ["a", "b"])
            let query = try XCTUnwrap(server.requests.last?.query)
            XCTAssertEqual(query["includeItemTypes"], type)
            XCTAssertEqual(query["sortBy"], sort)
            XCTAssertEqual(query["sortOrder"], "Descending")
            XCTAssertNil(query["isPlayed"])
        }
        let mixed = try await client.latest(in: Item(id: "mixed", type: "CollectionFolder"))
        XCTAssertEqual(mixed.map(\.id), ["filled", "new", "both", "old"])
    }

    func testASeasonGoesByTheNameOfItsShow() {
        var season = Item(id: "s1", name: "Season 1", type: "Season")
        XCTAssertEqual(Card(item: season).name, "Season 1")
        season.seriesName = "Agent Carter"
        season.userData = UserData(unplayedItemCount: 8)
        XCTAssertEqual(Card(item: season).name, "Agent Carter")
        XCTAssertEqual(Card(item: season).second, "Season 1")
        XCTAssertEqual(HomePage.latestLine(season), "Season 1 · 8 unwatched")
        var episode = Item(id: "e1", name: "Valediction", type: "Episode")
        episode.seriesName = "Agent Carter"; episode.parentIndexNumber = 1; episode.indexNumber = 8
        XCTAssertEqual(HomePage.latestLine(episode), "Agent Carter · S1 E8")
    }
}
