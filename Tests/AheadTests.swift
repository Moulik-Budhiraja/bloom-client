import XCTest
@testable import Bloom

/// What's fetched and opened before anyone asks for it.
@MainActor final class AheadTests: XCTestCase {
    // MARK: Pictures

    private func picture() -> Data {
        let context = CGContext(data: nil, width: 40, height: 20, bitsPerComponent: 8, bytesPerRow: 160, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        let data = NSMutableData()
        let destination = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!, nil)
        CGImageDestinationFinalize(destination)
        return data as Data
    }

    private func gallery() throws -> (FakeServer, ImageLoader) {
        let data = picture()
        let server = try FakeServer { request in
            Thread.sleep(forTimeInterval: 0.03)
            return request.path.contains("none") ? .status(404) : .data(data)
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpMaximumConnectionsPerHost = 10
        return (server, ImageLoader(configuration: configuration))
    }

    private func names(_ server: FakeServer) -> [String] { server.requests.map { String($0.path.dropFirst()) } }

    func testWhatsOnTheScreenGoesFirst() async throws {
        let (server, loader) = try gallery()
        await loader.fetch((0 ..< 12).map { server.url.appending(path: "later\($0)") }, .later)
        await loader.fetch([server.url.appending(path: "soon")], .soon)
        let image = await loader.image(server.url.appending(path: "now"))
        XCTAssertEqual(image?.width, 40)
        // Three were on their way already.
        XCTAssertLessThanOrEqual(try XCTUnwrap(names(server).firstIndex(of: "now")), 3)
        let done = await eventually { server.requests.count == 14 }
        XCTAssertTrue(done)
        XCTAssertLessThan(try XCTUnwrap(names(server).firstIndex(of: "soon")), try XCTUnwrap(names(server).firstIndex(of: "later5")))
    }

    func testAPictureNobodyWaitsForLeavesTheLine() async throws {
        let (server, loader) = try gallery()
        await loader.fetch((0 ..< 6).map { server.url.appending(path: "later\($0)") }, .later)
        let gone = Task { await loader.image(server.url.appending(path: "gone"), .later) }
        try await Task.sleep(for: .milliseconds(20))
        gone.cancel()
        let image = await gone.value
        XCTAssertNil(image)
        let done = await eventually { server.requests.count == 6 }
        XCTAssertTrue(done)
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertFalse(names(server).contains("gone"))
    }

    func testNothingIsFetchedAheadWhileAVideoPlays() async throws {
        let (server, loader) = try gallery()
        await loader.rest(true)
        await loader.fetch([server.url.appending(path: "later")], .later)
        let image = await loader.image(server.url.appending(path: "now"))
        XCTAssertNotNil(image)
        XCTAssertEqual(names(server), ["now"])
        await loader.rest(false)
        let done = await eventually { server.requests.count == 2 }
        XCTAssertTrue(done)
    }

    func testAMissingPictureIsAnswered() async throws {
        let (server, loader) = try gallery()
        let image = await loader.image(server.url.appending(path: "none"))
        XCTAssertNil(image)
    }

    // MARK: Pages

    func testPagesNotOpenedForLongestAreForgotten() {
        let store = PageStore()
        for number in 0 ..< 160 { store.set(number, "page\(number)") }
        XCTAssertEqual(store.value("page0"), 0)
        store.set(160, "page160")
        XCTAssertTrue(store.has("page0"))
        XCTAssertFalse(store.has("page1"))
        XCTAssertTrue(store.has("page160"))
    }

    func testAnOldPageStillShowsButIsFetchedAgain() async {
        PageStore.shared.set("old", "test page")
        XCTAssertTrue(PageStore.shared.isFresh("test page", within: 60))
        PageStore.shared.expire()
        XCTAssertFalse(PageStore.shared.isFresh("test page", within: 60))
        let page = Loaded<String>("test page")
        XCTAssertEqual(page.value, "old")
        var fetches = 0
        await page.load("test page", unlessYoungerThan: 60) { fetches += 1; return "new" }
        await page.load("test page", unlessYoungerThan: 60) { fetches += 1; return "newer" }
        XCTAssertEqual(page.value, "new")
        XCTAssertEqual(fetches, 1)
    }

    func testAListThatStaysIsReplacedTheNextTime() async {
        // It's kept on the disk too, over the next run.
        let key = "test list " + UUID().uuidString
        let page = Loaded<String>(key)
        await page.load(key, stays: true) { "first" }
        XCTAssertEqual(page.value, "first")
        await page.load(key, stays: true) { "second" }
        XCTAssertEqual(page.value, "first")
        XCTAssertEqual(Loaded<String>(key).value, "second")
    }

    func testALibrarysListIsKnownByEverythingThatChangesIt() {
        let client = JellyfinClient(base: URL(string: "http://localhost")!, userID: "me", version: "10.8.10")
        let films = Item(id: "films", name: "Films", type: "CollectionFolder"), shows = Item(id: "shows", name: "Shows", type: "CollectionFolder")
        let usual = LibraryQuery(library: films, options: .usual(for: films))
        XCTAssertEqual(usual.key(client), LibraryQuery(library: films, options: LibraryOptions(sort: .name, descending: false)).key(client))
        XCTAssertNotEqual(usual.key(client), LibraryQuery(library: films, options: LibraryOptions(sort: .name, descending: true)).key(client))
        XCTAssertNotEqual(usual.key(client), LibraryQuery(library: shows, options: .usual(for: shows)).key(client))
        XCTAssertNotEqual(usual.key(client), LibraryQuery(library: films, options: .usual(for: films), fixed: ["genres": "Drama"]).key(client))
    }

    func testTitlesThatStartWithItComeFirst() {
        let titles = [Item(id: "1", name: "The Darjeeling Limited", type: "Movie"), Item(id: "2", name: "Amélie", type: "Movie"), Item(id: "3", name: "Radar", type: "Movie"),
                      Item(id: "4", name: "Dark City", type: "Movie"), Item(id: "5", name: "Dark", type: "Series")]
        let found = SearchPage.matches("dar", in: titles)
        XCTAssertEqual(found.map(\.title), ["Movies", "Shows"])
        XCTAssertEqual(found[0].items.map(\.id), ["4", "1", "3"])
        XCTAssertEqual(SearchPage.matches("ame", in: titles).first?.items.map(\.id), ["2"])
        XCTAssertTrue(SearchPage.matches("zz", in: titles).isEmpty)
    }

    // MARK: What's pointed at

    private var model: AppModel!
    /// A new one each time, because pages are kept on the disk for each user.
    private let user = UUID().uuidString

    private func signedIn() throws -> FakeServer {
        let server = try FakeServer { request in
            let words = request.path.split(separator: "/").map(String.init)
            guard let id = words.first(where: { $0.hasPrefix("movie-") }) else { return .json(#"{"Items":[]}"#) }
            if request.path.hasSuffix("/PlaybackInfo") { return .json(#"{"MediaSources":[{"Id":"\#(id)","Container":"wav","RunTimeTicks":300000000,"SupportsDirectPlay":true,"MediaStreams":[]}],"PlaySessionId":"s"}"#) }
            if request.path.contains("/stream") { return .data(silence(seconds: 30)) }
            return request.path.hasSuffix(id) ? .json(#"{"Id":"\#(id)","Name":"\#(id)","Type":"Movie"}"#) : .json(#"{"Items":[]}"#)
        }
        let defaults = UserDefaults(suiteName: "tests.ahead")!
        defaults.removePersistentDomain(forName: "tests.ahead")
        model = AppModel(defaults: defaults)
        model.preferences.muted = true
        let result = try JSONDecoder.jellyfin.decode(AuthResult.self, from: Data(#"{"AccessToken":"t","User":{"Id":"\#(user)","Name":"Test"}}"#.utf8))
        model.accounts.add(result, info: try JSONDecoder.jellyfin.decode(PublicInfo.self, from: Data(#"{"Id":"ahead","Version":"12.4.0"}"#.utf8)), url: server.url, others: [])
        model.playback.use(model.client)
        PageStore.shared.clear()
        return server
    }

    private func signOut() {
        model.playback.stop()
        model.accounts.signOut(model.accounts.current!)
        model = nil
    }

    private func film(_ number: Int) -> Item { Item(id: "movie-\(number)", name: "movie-\(number)", type: "Movie") }
    private func asked(_ server: FakeServer, _ part: String) -> Int? { server.requests.firstIndex { $0.path.contains(part) } }

    func testAFilmUnderThePointerIsOpenedAndLetGo() async throws {
        let server = try signedIn()
        defer { signOut() }
        model.prefetcher.point(at: film(1), true)
        let opened = await eventually(within: 20) { self.asked(server, "movie-1/stream") != nil }
        XCTAssertTrue(opened)
        XCTAssertTrue(PageStore.shared.has(PageRequest.detail("movie-1", user: user).key))
        XCTAssertNil(asked(server, "Sessions/Playing"))
        // Seconds after the pointer has gone it's closed. What the server said about it is kept.
        model.prefetcher.point(at: film(1), false)
        try await Task.sleep(for: .seconds(4.4))
        model.playback.play(film(1))
        let plays = await eventually { self.model.playback.position > 0.3 }
        XCTAssertTrue(plays)
        XCTAssertEqual(server.requests.filter { $0.path.contains("movie-1/stream") }.count, 2)
        XCTAssertEqual(server.requests.filter { $0.path.hasSuffix("PlaybackInfo") }.count, 1)
    }

    /// The home page keeps what someone was watching open, until another title is more likely, and goes back to it after that.
    func testWhatTheHomePageOffersIsReady() async throws {
        let server = try signedIn()
        defer { signOut() }
        model.prefetcher.offer([film(1), film(2), film(3)])
        func isOpen(_ number: Int) -> Bool { model.playback.isReady(for: film(number)).open }
        let opened = await eventually { isOpen(1) && self.model.playback.isReady(for: self.film(3)).known }
        XCTAssertTrue(opened)
        XCTAssertFalse(isOpen(2))
        XCTAssertNil(asked(server, "movie-2/stream"))
        XCTAssertNil(asked(server, "Sessions/Playing"))
        model.prefetcher.open(film(4))
        let other = await eventually { isOpen(4) }
        XCTAssertTrue(other)
        XCTAssertFalse(isOpen(1))
        model.prefetcher.close(film(4))
        let back = await eventually { isOpen(1) }
        XCTAssertTrue(back)
        model.prefetcher.offer([])
        let closed = await eventually { !isOpen(1) }
        XCTAssertTrue(closed)
        XCTAssertTrue(model.playback.isReady(for: film(1)).known)
    }

    func testOnAMobileConnectionNothingIsOpenedFromTheHomePage() async throws {
        let server = try signedIn()
        defer { signOut() }
        // The app's own look at the network comes first.
        try await Task.sleep(for: .milliseconds(300))
        model.prefetcher.isMetered = true
        model.prefetcher.offer([film(1)])
        let known = await eventually { self.asked(server, "movie-1/PlaybackInfo") != nil }
        XCTAssertTrue(known)
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertNil(asked(server, "movie-1/stream"))
    }

    func testTheHomePageOffersFilmsAndEpisodesOnly() {
        var data = HomeData()
        data.resume = (1 ... 5).map(film)
        data.next = [Item(id: "e", name: "e", type: "Episode"), Item(id: "b", name: "b", type: "Book")]
        XCTAssertEqual(HomePage.likely(data).map(\.id), ["movie-1", "movie-2", "movie-3", "e"])
    }

    func testTheHomePageIsReadWhileTheAppStarts() async {
        let account = UUID().uuidString
        var home = HomeData()
        home.resume = [film(1)]
        await DiskCache.shared.write(home, "home/" + account)
        await DiskCache.shared.write([Item(id: "films", name: "Films", type: "CollectionFolder")], "views/" + account)
        var libraries: [Item] = []
        HeadStart.begin(account: account) { libraries = $0 }
        HeadStart.land(within: 5)
        XCTAssertEqual(libraries.map(\.id), ["films"])
        XCTAssertEqual(Loaded<HomeData>("home/" + account).value, home)
        // Nobody has been here before, so the page fills the usual way.
        libraries = []
        HeadStart.begin(account: UUID().uuidString) { libraries = $0 }
        HeadStart.land(within: 5)
        XCTAssertTrue(libraries.isEmpty)
    }

    /// The network is looked at again a second after the app starts, which on a slow machine is just when a film is opened ahead.
    func testAFilmStaysOpenWhenTheServerIsStillTheSame() async throws {
        let server = try signedIn()
        defer { signOut() }
        model.prefetcher.point(at: film(1), true)
        let isKnown = await eventually(within: 20) { self.asked(server, "movie-1/PlaybackInfo") != nil }
        XCTAssertTrue(isKnown)
        for _ in 0 ..< 10 { model.playback.use(model.client); try await Task.sleep(for: .milliseconds(100)) }
        let opened = await eventually(within: 20) { self.asked(server, "movie-1/stream") != nil }
        XCTAssertTrue(opened)
        model.playback.play(film(1))
        let plays = await eventually { self.model.playback.position > 0.3 }
        XCTAssertTrue(plays)
        XCTAssertEqual(server.requests.filter { $0.path.hasSuffix("PlaybackInfo") }.count, 1)
    }

    func testWorkUnderWayCanOutlastTheModel() async throws {
        var owner: AppModel? = AppModel(defaults: UserDefaults(suiteName: "tests.gone")!)
        weak var gone = owner
        let prefetcher = owner!.prefetcher
        prefetcher.open(film(1))
        prefetcher.point(at: film(2), true)
        prefetcher.shown(film(3))
        owner = nil
        let isGone = await eventually { gone == nil }
        XCTAssertTrue(isGone)
        try await Task.sleep(for: .milliseconds(500))
        prefetcher.close(film(1))
        prefetcher.away(true)
        prefetcher.preparePlaces(Metrics())
        // Letting go of what was ready happens four seconds after leaving.
        try await Task.sleep(for: .seconds(4.2))
    }

    func testPassingOverAFilmFetchesNothing() async throws {
        let server = try signedIn()
        defer { signOut() }
        for number in 1 ... 5 {
            model.prefetcher.point(at: film(number), true)
            try await Task.sleep(for: .milliseconds(10))
            model.prefetcher.point(at: film(number), false)
        }
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertNil(asked(server, "movie-"))
    }

    func testWhatsOnTheScreenIsLookedUpBeforeTheRest() async throws {
        let server = try signedIn()
        defer { signOut() }
        model.prefetcher.further((10 ..< 20).map(film), .poster, width: 400, pages: true)
        model.prefetcher.shown(film(1))
        model.prefetcher.shown(film(2))
        model.prefetcher.hidden(film(2))
        // The page itself: its pictures are asked for on their own.
        func page(_ number: Int) -> Int? { server.requests.firstIndex { $0.path.hasSuffix("Items/movie-\(number)") } }
        let done = await eventually { (10 ..< 20).allSatisfy { page($0) != nil } }
        XCTAssertTrue(done)
        let first = try XCTUnwrap(page(1)), other = try XCTUnwrap(page(12))
        XCTAssertLessThan(first, other)
        XCTAssertNil(asked(server, "PlaybackInfo"))
    }
}
