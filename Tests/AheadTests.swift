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
}
