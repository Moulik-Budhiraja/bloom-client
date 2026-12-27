import SwiftUI
import XCTest
@testable import Bloom

/// What the app does when a song ends, and with a long list of them. Silent files from a pretend server.
@MainActor final class SongChangeTests: XCTestCase {
    private var model: AppModel!
    /// A new one each time, because pages are kept on the disk for each user.
    private let user = UUID().uuidString
    private var host: AnyObject?
    private var server: FakeServer?

    private func signedIn(hears: Bool = true) throws -> FakeServer {
        let server = try FakeServer { request in
            let words = request.path.split(separator: "/").map(String.init)
            if request.path.hasSuffix("/Playing/Stopped"), !hears { return .status(500) }
            if request.path == "/Items", request.query["parentId"]?.hasPrefix("music_") == true, let start = request.query["startIndex"].flatMap({ Int($0) }) {
                let songs = (start ..< start + 100).map { #"{"Id":"song_\#($0)","Name":"\#($0)","Type":"Audio"}"# }.joined(separator: ",")
                return .json(#"{"Items":[\#(songs)],"TotalRecordCount":2500}"#)
            }
            guard let id = words.first(where: { $0.contains("_") }) else { return .json(#"{"Items":[]}"#) }
            if request.path.hasSuffix("/PlaybackInfo") { return .json(#"{"MediaSources":[{"Id":"\#(id)","Container":"wav","RunTimeTicks":300000000,"SupportsDirectPlay":true,"MediaStreams":[]}],"PlaySessionId":"s"}"#) }
            if request.path.contains("/stream") { return .data(silence(seconds: 30)) }
            return request.path.hasSuffix(id) ? .json(#"{"Id":"\#(id)","Name":"\#(id)","Type":"\#(id.hasPrefix("song") ? "Audio" : id.hasPrefix("book") ? "AudioBook" : "MusicArtist")","AlbumId":"album_1","ParentId":"disc_1"}"#) : .json(#"{"Items":[]}"#)
        }
        self.server = server
        let defaults = UserDefaults(suiteName: "tests.songs")!
        defaults.removePersistentDomain(forName: "tests.songs")
        model = AppModel(defaults: defaults)
        // Nothing answers there, so no Seerr that runs on this computer is found.
        model.requests.port = 9
        model.preferences.muted = true
        let result = try JSONDecoder.jellyfin.decode(AuthResult.self, from: Data(#"{"AccessToken":"t","User":{"Id":"\#(user)","Name":"Test"}}"#.utf8))
        model.accounts.add(result, info: try JSONDecoder.jellyfin.decode(PublicInfo.self, from: Data(#"{"Id":"songs","Version":"12.4.0"}"#.utf8)), url: server.url, others: [])
        model.playback.use(model.client)
        PageStore.shared.clear()
        return server
    }

    private func signOut() {
        #if os(macOS)
        (host as? NSWindow)?.contentView = nil
        #else
        (host as? UIWindow)?.isHidden = true
        #endif
        host = nil
        model.playback.stop()
        model.accounts.signOut(model.accounts.current!)
        model = nil
        server = nil
    }

    private func item(_ id: String) -> Item { Item(id: id, name: id, type: id.hasPrefix("song") ? "Audio" : id.hasPrefix("book") ? "AudioBook" : id.hasPrefix("film") ? "Movie" : "MusicArtist") }

    /// What Jellyfin sends a moment after it has counted something: the song, and the album it's in.
    private func say(_ ids: String..., favorite: String? = nil, place: Int = 0) {
        let list = ids.map { #"{"ItemId":"\#($0)","PlayCount":3,"Played":true,"IsFavorite":\#($0 == favorite),"PlaybackPositionTicks":\#(place)}"# }
        model.handle(.init(type: "UserDataChanged", data: Data(#"{"UserDataList":[\#(list.joined(separator: ","))]}"#.utf8)))
    }

    /// One more play, until it has settled.
    private func count() async -> Bool { let before = model.plays; say("song_1", "album_1"); return await eventually { self.model.plays > before } }

    private func reloads(_ what: String, _ act: () -> Void) async {
        let before = model.revision
        act()
        let isNew = await eventually { self.model.revision > before }
        XCTAssertTrue(isNew, what)
    }

    private func plays(_ id: String) async -> Bool { await eventually { self.model.playback.openedID == id && self.model.playback.item?.parentId != nil && self.model.playback.position > 0.1 } }

    func testASongThatEndsLeavesOpenPagesAlone() async throws {
        let server = try signedIn()
        defer { signOut() }
        model.playback.play([item("song_1"), item("song_2")])
        let first = await plays("song_1")
        XCTAssertTrue(first)
        let before = model.revision
        say("song_1", "album_1")
        model.playback.next()
        let second = await plays("song_2")
        XCTAssertTrue(second)
        let counts = model.plays
        say("song_1", "disc_1")
        say("song_2", "album_1")
        // By the time that has settled, a page that's to load again would long have done so.
        let counted = await eventually { self.model.plays > counts }
        XCTAssertTrue(counted)
        XCTAssertEqual(server.requests(to: "/Sessions/Playing/Stopped").count, 1)
        XCTAssertEqual(model.revision, before)
        XCTAssertFalse(server.requests.contains { $0.path == "/UserViews" })
        XCTAssertEqual(model.data(item("song_2"))?.playCount, 3)
    }

    /// The end of one song, the start of the next and what the server says about both come within a moment.
    func testOneChangeOfSongCountsOnce() async throws {
        let server = try signedIn()
        defer { signOut() }
        model.playback.play([item("song_1"), item("song_2")])
        let first = await plays("song_1")
        XCTAssertTrue(first)
        let before = model.plays
        model.playback.next()
        let heard = await eventually { server.requests(to: "/Sessions/Playing/Stopped").count == 1 }
        XCTAssertTrue(heard)
        say("song_1", "album_1")
        say("song_2", "album_1")
        let counted = await eventually { self.model.plays > before }
        XCTAssertTrue(counted)
        try await Task.sleep(for: .seconds(1.5))
        XCTAssertEqual(model.plays, before + 1)
    }

    func testOtherNewsFromTheServerIsShownAsBefore() async throws {
        let server = try signedIn()
        defer { signOut() }
        model.playback.play([item("song_1"), item("song_2")])
        let first = await plays("song_1")
        XCTAssertTrue(first)
        await reloads("something watched on another device") { say("film_1") }
        await reloads("along with a song") { say("song_1", "film_1") }
        await reloads("a favorite") { say("song_1", "album_1", favorite: "song_1") }
        await reloads("not a favorite any more") { say("song_1", "album_1") }
        await reloads("a favorite album") { say("song_1", "album_1", favorite: "album_1") }
        await reloads("a place to go on from") { say("song_1", place: 50_000_000) }
        await reloads("a new title") { model.handle(.init(type: "LibraryChanged", data: Data("{}".utf8))) }
        XCTAssertTrue(server.requests.contains { $0.path == "/UserViews" })
        // The album still is a favorite, which is no news.
        let before = model.revision, counts = model.plays
        say("song_1", "album_1", favorite: "album_1")
        let counted = await eventually { self.model.plays > counts }
        XCTAssertTrue(counted)
        XCTAssertEqual(model.revision, before)
    }

    /// Lists of favorites only load again once the server says so.
    func testAFavoriteMadeHereIsShownAsBefore() async throws {
        _ = try signedIn()
        defer { signOut() }
        model.playback.play([item("song_1"), item("song_2"), item("song_3")])
        let first = await plays("song_1")
        XCTAssertTrue(first)
        model.setFavorite(true, item("song_2"))
        model.playback.next()
        let second = await plays("song_2")
        XCTAssertTrue(second)
        await reloads("a song that plays before the server says so") { say("song_2", favorite: "song_2") }
        model.setFavorite(true, item("film_1"))
        await reloads("a film") { say("film_1", favorite: "film_1") }
        await reloads("that film, watched on another device") { say("film_1", favorite: "film_1") }
        // One that's been a favorite since before it's played is no news.
        await reloads("a song that isn't playing") { say("song_3", favorite: "song_3") }
        model.playback.next()
        let third = await plays("song_3")
        XCTAssertTrue(third)
        let before = model.revision, counts = model.plays
        say("song_3", "album_1", favorite: "song_3")
        let counted = await eventually { self.model.plays > counts }
        XCTAssertTrue(counted)
        XCTAssertEqual(model.revision, before)
    }

    /// It has a place to go on from, which the home page shows.
    func testAnAudiobookThatStopsIsShownAsBefore() async throws {
        let server = try signedIn()
        defer { signOut() }
        model.playback.play([item("book_1")])
        let started = await plays("book_1")
        XCTAssertTrue(started)
        let before = model.revision
        model.playback.stop()
        let reloaded = await eventually { self.model.revision > before }
        XCTAssertTrue(reloaded)
        XCTAssertEqual(server.requests(to: "/Sessions/Playing/Stopped").count, 1)
    }

    /// Loading everything again is how the app finds out that the server has gone.
    func testASongTheServerDidNotHearOfIsLookedInto() async throws {
        _ = try signedIn(hears: false)
        defer { signOut() }
        model.playback.play([item("song_1")])
        let started = await plays("song_1")
        XCTAssertTrue(started)
        let before = model.revision
        model.playback.stop()
        let reloaded = await eventually { self.model.revision > before }
        XCTAssertTrue(reloaded)
    }

    // MARK: Pages that go by plays

    @MainActor @Observable final class Place { var isActive = false }
    private struct Frame<Content: View>: View {
        let place: Place
        let content: Content
        var body: some View { content.environment(\.isActivePage, place.isActive) }
    }

    /// Puts a page in a window that nobody sees.
    private func show(_ page: some View, height: Double = 700) -> Place {
        let place = Place(), root = Frame(place: place, content: page.environment(model))
        #if os(macOS)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: height), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: root)
        window.contentView?.layoutSubtreeIfNeeded()
        #else
        let window = UIWindow(windowScene: UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first!)
        window.frame.size.height = height
        window.rootViewController = UIHostingController(rootView: root)
        window.isHidden = false
        #endif
        host = window
        return place
    }

    func testAnArtistsMostPlayedCatchesUpWhenSomeoneLooks() async throws {
        let server = try signedIn()
        defer { signOut() }
        model.playback.play([item("song_1")])
        let started = await plays("song_1")
        XCTAssertTrue(started)
        let place = show(ArtistPage(initial: item("artist_1")))
        let key = PageRequest.artist(item("artist_1"), user: user).key
        func loads() -> Int { server.requests.filter { $0.query["artistIds"] == "artist_1" }.count }
        /// Not only asked for, but there.
        func isThere(after count: Int) async -> Bool { await eventually { loads() == count && PageStore.shared.isFresh(key, within: 60) } }
        let shown = await isThere(after: 1)
        XCTAssertTrue(shown)
        // Behind another page it waits.
        let hidden = await count()
        XCTAssertTrue(hidden)
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(loads(), 1)
        place.isActive = true
        let caughtUp = await isThere(after: 2)
        XCTAssertTrue(caughtUp)
        // In front it follows along.
        let next = await count()
        XCTAssertTrue(next)
        let followed = await isThere(after: 3)
        XCTAssertTrue(followed)
        // Away and back without another song, there's nothing new.
        place.isActive = false
        try await Task.sleep(for: .milliseconds(300))
        place.isActive = true
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(loads(), 3)
    }

    /// The songs of a library that's too long to be loaded as a whole, in a window so high that some of the second hundred show too.
    func testALibraryLoadsAgainWhenItsOrderGoesByPlays() async throws {
        let server = try signedIn()
        defer { signOut() }
        model.playback.play([item("song_1")])
        let started = await plays("song_1")
        XCTAssertTrue(started)
        let account = try XCTUnwrap(model.accounts.current?.id)
        for (id, sort, more) in [("music_1", SortKey.playCount, 1), ("music_2", .name, 0)] {
            var library = item(id)
            library.collectionType = "music"
            model.preferences.lastTab[account + "/" + id] = "Songs"
            model.preferences.setLibraryOptions(LibraryOptions(sort: sort), id, account: account)
            func loads() -> [Int] { ["0", "100"].map { start in server.requests.filter { $0.query["parentId"] == id && $0.query["startIndex"] == start }.count } }
            show(LibraryPage(library: library), height: 12000).isActive = true
            let shown = await eventually { !loads().contains(0) }
            XCTAssertTrue(shown)
            try await Task.sleep(for: .milliseconds(500))
            let opened = loads()
            let next = await count()
            XCTAssertTrue(next)
            try await Task.sleep(for: .milliseconds(500))
            let again = await eventually { loads() == opened.map { $0 + more } }
            XCTAssertTrue(again, "\(sort): \(opened), then \(loads())")
        }
    }

    // MARK: Shuffle

    private func shuffle(_ songs: [Item]) async -> PlaybackManager {
        let playback = model.playback
        playback.play(songs, shuffled: true)
        let isThere = await eventually(within: 60) { playback.queue.count == songs.count && playback.entry != nil }
        XCTAssertTrue(isThere)
        return playback
    }

    func testShufflingALongListTakesNoTime() async throws {
        _ = try signedIn()
        defer { signOut() }
        let songs = (0 ..< 5000).map { item("song_\($0)") }
        // The main thread's own time, which doesn't count what else this computer is doing.
        let before = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        _ = await shuffle(songs)
        XCTAssertLessThan(Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - before) / 1e9, 2)
    }

    func testTheOrderComesBackAfterShuffling() async throws {
        _ = try signedIn()
        defer { signOut() }
        let songs = (0 ..< 40).map { item("song_\($0)") }
        let playback = await shuffle(songs)
        XCTAssertNotEqual(playback.queue.map(\.item.id), songs.map(\.id))
        let playing = playback.entry?.item.id
        playback.toggleShuffle()
        XCTAssertEqual(playback.queue.map(\.item.id), songs.map(\.id))
        XCTAssertEqual(playback.entry?.item.id, playing)
    }

    func testASongThatIsInTheListTwiceComesBackTwice() async throws {
        _ = try signedIn()
        defer { signOut() }
        let songs = ["song_1", "song_2", "song_1", "song_3"].map(item)
        let playback = await shuffle(songs)
        let shuffled = Set(playback.queue.map(\.id)), playing = playback.entry?.id
        playback.toggleShuffle()
        XCTAssertEqual(playback.queue.map(\.item.id), songs.map(\.id))
        XCTAssertEqual(Set(playback.queue.map(\.id)), shuffled)
        XCTAssertEqual(playback.entry?.id, playing)
    }
}
