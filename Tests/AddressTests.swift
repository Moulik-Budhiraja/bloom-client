import os
import SwiftUI
import XCTest
@testable import Bloom

/// Pictures when the server is reached at another of its addresses.
@MainActor final class AddressTests: XCTestCase {
    override func tearDown() { ImageLoader.use([]); ImageLoader.pagePatience = .seconds(4); MissingArtwork.use(nil) }

    private func picture(_ width: Int = 40) -> Data {
        let context = CGContext(data: nil, width: width, height: 20, bitsPerComponent: 8, bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: 20))
        let data = NSMutableData()
        let destination = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!, nil)
        CGImageDestinationFinalize(destination)
        return data as Data
    }

    private func gallery(_ width: Int = 40) throws -> FakeServer { let data = picture(width); return try FakeServer { _ in .data(data) } }

    /// The same, once it's let go of.
    private func gallery(by hold: FakeServer.Hold) throws -> FakeServer { let data = picture(); return try FakeServer { _ in .held(.data(data), by: hold) } }

    /// Takes every request and never finishes an answer.
    private func silence() throws -> FakeServer { let data = picture(); return try FakeServer { _ in .stuck(data, after: 10) } }

    private let disk = URLCache(memoryCapacity: 4 << 20, diskCapacity: 0)
    private func loader() -> ImageLoader {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = disk
        configuration.requestCachePolicy = .returnCacheDataElseLoad
        // More than the loader asks for at once.
        configuration.httpMaximumConnectionsPerHost = 20
        return ImageLoader(configuration: configuration)
    }

    private func poster(_ base: URL, _ id: String, tag: String? = "tag") -> URL { JellyfinClient(base: base).imageURL(id, .primary, tag: tag, width: 400, fill: false) }

    /// The file may still be on its way there when the picture is in.
    private func isSaved(_ url: URL) async -> Bool { await eventually { self.disk.cachedResponse(for: URLRequest(url: url)) != nil } }

    /// Gives up after ten seconds, so that a test fails instead of waiting for good.
    private func soon(_ picture: Task<CGImage?, Never>) async -> CGImage? {
        let limit = Task { try await Task.sleep(for: .seconds(10)); picture.cancel() }
        defer { limit.cancel() }
        return await picture.value
    }

    /// Its own for every test, because pictures in memory are shared by all of them.
    private let film = UUID().uuidString

    /// How often someone who waits was told that a picture couldn't be reached.
    private var told = 0
    private func look(_ loader: ImageLoader, _ url: URL, _ urgency: ImageLoader.Urgency = .now) -> Task<CGImage?, Never> { Task { await loader.image(url, urgency) { [weak self] in self?.told += 1 } } }

    // MARK: Which pictures are the same

    func testOnlyAPictureWithATagIsTheSameAtEveryAddress() throws {
        let home = URL(string: "http://nas:8096")!, away = URL(string: "https://films.example.org/jellyfin/")!, user = User(id: "me", primaryImageTag: "face")
        let clients = [home, away].map { JellyfinClient(base: $0, version: "10.10.7") }, older = [home, away].map { JellyfinClient(base: $0, version: "10.8.10") }
        ImageLoader.use([away, home])
        func assertSame(_ url: (JellyfinClient) -> URL, _ clients: [JellyfinClient], line: UInt = #line) {
            XCTAssertEqual(ImageLoader.places(url(clients[0])), [url(clients[1]), url(clients[0])], line: line)
            XCTAssertTrue(ImageLoader.isSame(url(clients[0]), url(clients[1])), line: line)
        }
        assertSame({ $0.imageURL("film", .primary, tag: "a tag+", width: 400, fill: false) }, clients)
        assertSame({ $0.imageURL("film", .backdrop, tag: "tag", width: 3840, index: 0, fill: false) }, clients)
        assertSame({ $0.url("/Items/film/Images/Chapter/3", ["tag": "tag", "maxWidth": "480"]) }, clients)
        assertSame({ $0.missingImageURL([("film", .primary), ("show", .backdrop)], width: 400) }, clients)
        assertSame({ $0.userImageURL(user)! }, clients)
        assertSame({ $0.userImageURL(user)! }, older)
        // These can change while their URL stays as it is.
        XCTAssertEqual(ImageLoader.places(poster(home, "film", tag: nil)), [])
        XCTAssertEqual(ImageLoader.places(clients[0].url("/Videos/film/Trickplay/320/0.jpg", ["mediaSourceId": "stage="])), [])
        XCTAssertFalse(ImageLoader.isSame(poster(home, "film", tag: nil), poster(away, "film", tag: nil)))
        XCTAssertFalse(ImageLoader.isSame(poster(home, "film"), poster(away, "film", tag: "new")))
        XCTAssertFalse(ImageLoader.isSame(poster(home, "film"), poster(away, "other")))
        // Anything else that has a picture.
        XCTAssertEqual(ImageLoader.places(URL(string: "https://image.tmdb.org/t/p/w500/a.jpg?tag=1")!), [])
        XCTAssertEqual(ImageLoader.places(URL(fileURLWithPath: "/tmp/page.png")), [])
    }

    func testAnEmptyTagDoesNotIdentifyAPictureAtAnotherAddress() throws {
        let home = URL(string: "http://nas:8096")!, away = URL(string: "https://films.example.org/jellyfin")!
        ImageLoader.use([home, away])
        let user = User(id: "me", primaryImageTag: "")
        func pictures(_ base: URL) throws -> [URL] {
            let client = JellyfinClient(base: base, version: "10.10.7")
            let older = JellyfinClient(base: base, version: "10.8.10")
            return [
                poster(base, film, tag: ""),
                client.imageURL(film, .logo, tag: ""),
                try XCTUnwrap(client.userImageURL(user)),
                try XCTUnwrap(older.userImageURL(user)),
                client.url("/UserImage", ["missing": "", "userId": "me"]),
                client.url("/UserImage", ["userId": "me&tag=x&missing=y"]),
                client.url("/UserImage", ["notmissing": "x"])
            ]
        }
        for (first, second) in zip(try pictures(home), try pictures(away)) {
            XCTAssertTrue(ImageLoader.isSame(first, first))
            XCTAssertEqual(ImageLoader.places(first), [])
            XCTAssertEqual(ImageLoader.places(second), [])
            XCTAssertFalse(ImageLoader.isSame(first, second))
            XCTAssertFalse(ImageLoader.isSame(second, first))
        }
        XCTAssertTrue(ImageLoader.isSame(poster(home, film, tag: "x"), poster(away, film, tag: "x")))
    }

    func testSwitchingAddressFetchesThePictureAgainWhenItsTagIsEmpty() async throws {
        let home = try gallery(40), away = try gallery(60), loader = loader()
        ImageLoader.use([home.url, away.url])
        let original = poster(home.url, film, tag: ""), other = poster(away.url, film, tag: "")
        let first = await loader.image(original)
        XCTAssertEqual(first?.width, 40)
        let saved = await isSaved(original)
        XCTAssertTrue(saved)
        ImageLoader.use([away.url, home.url])
        XCTAssertNil(ImageLoader.cached(other))
        ImageLoader.forget()
        let next = await loader.image(other)
        XCTAssertEqual(next?.width, 60)
        XCTAssertEqual(home.requests.count, 1)
        XCTAssertEqual(away.requests.count, 1)
    }

    func testAddressesThatLookAlikeAreToldApart() {
        let plain = URL(string: "http://nas")!, port = URL(string: "http://nas:8096")!, folder = URL(string: "http://nas/films")!, longer = URL(string: "http://nas.example.org")!
        ImageLoader.use([plain, folder])
        XCTAssertEqual(ImageLoader.places(poster(folder, "film")), [poster(plain, "film"), poster(folder, "film")])
        XCTAssertEqual(ImageLoader.places(poster(plain, "film")), [poster(plain, "film"), poster(folder, "film")])
        XCTAssertEqual(ImageLoader.places(poster(port, "film")), [])
        XCTAssertEqual(ImageLoader.places(poster(longer, "film")), [])
    }

    // MARK: What's on the device

    func testAPictureIsOnlyFetchedAtTheFirstAddress() async throws {
        let home = try gallery(), away = try gallery(), loader = loader()
        ImageLoader.use([home.url, away.url])
        let first = await loader.image(poster(home.url, film))
        XCTAssertEqual(first?.width, 40)
        ImageLoader.use([away.url, home.url])
        XCTAssertTrue(ImageLoader.cached(poster(away.url, film)) === first)
        let isKept = await isSaved(poster(home.url, film))
        XCTAssertTrue(isKept)
        // No longer in memory, so it comes from the disk.
        ImageLoader.forget()
        let again = await loader.image(poster(away.url, film))
        XCTAssertEqual(again?.width, 40)
        await loader.fetch([poster(away.url, film)], .later)
        ImageLoader.forget()
        await loader.fetch([poster(away.url, film)], .later)
        let isHere = await loader.has(poster(away.url, film))
        XCTAssertTrue(isHere)
        let file = await loader.data(poster(away.url, film))
        XCTAssertEqual(file, picture())
        XCTAssertEqual(home.requests.count, 1)
        XCTAssertEqual(away.requests.count, 0)
    }

    func testANewPictureIsFetchedAndFoundOnTheWayBackToo() async throws {
        let home = try gallery(), away = try gallery(), loader = loader()
        ImageLoader.use([home.url, away.url])
        _ = await loader.image(poster(home.url, film))
        ImageLoader.use([away.url, home.url])
        // The server has another picture for the same film now.
        let new = await loader.image(poster(away.url, film, tag: "new"))
        XCTAssertNotNil(new)
        XCTAssertEqual(away.requests.count, 1)
        let isKept = await isSaved(poster(away.url, film, tag: "new"))
        XCTAssertTrue(isKept)
        ImageLoader.use([home.url, away.url])
        ImageLoader.forget()
        let back = await loader.image(poster(home.url, film, tag: "new"))
        XCTAssertNotNil(back)
        XCTAssertEqual(home.requests.count, 1)
    }

    func testAPictureWithoutATagIsFetchedAtEachAddress() async throws {
        let home = try gallery(40), away = try gallery(60), loader = loader()
        ImageLoader.use([home.url, away.url])
        let old = await loader.image(poster(home.url, film, tag: nil))
        ImageLoader.use([away.url, home.url])
        let new = await loader.image(poster(away.url, film, tag: nil))
        XCTAssertEqual(old?.width, 40)
        XCTAssertEqual(new?.width, 60)
    }

    func testPicturesOfACopyOfTheServerAreNeverMistakenForItsOwn() async throws {
        // It has the same IDs and even the same tag, but not the same picture.
        let own = try gallery(40), copy = try gallery(60), loader = loader()
        ImageLoader.use([copy.url, own.url])
        _ = await loader.image(poster(copy.url, film))
        // It turned out to be another server, and was taken off the account.
        ImageLoader.use([own.url])
        XCTAssertNil(ImageLoader.cached(poster(own.url, film)))
        let picture = await loader.image(poster(own.url, film))
        XCTAssertEqual(picture?.width, 40)
        let isKept = await isSaved(poster(own.url, film))
        XCTAssertTrue(isKept)
        // Another account's server is as much of a stranger, also from the disk.
        ImageLoader.use([own.url, URL(string: "http://192.0.2.1:8096")!])
        ImageLoader.forget()
        XCTAssertNil(ImageLoader.cached(poster(copy.url, film)))
        let other = await loader.image(poster(copy.url, film))
        XCTAssertEqual(other?.width, 60)
        let still = await loader.image(poster(own.url, film))
        XCTAssertEqual(still?.width, 40)
        XCTAssertEqual(own.requests.count, 1)
    }

    func testACoverSavedAtTheOldAddressIsThereOnTheFirstFrame() async throws {
        let home = try gallery(), away = try gallery()
        ImageLoader.use([home.url, away.url])
        let first = await ImageLoader.shared.image(poster(home.url, film))
        XCTAssertNotNil(first)
        ImageLoader.forget()
        ImageLoader.use([away.url, home.url])
        XCTAssertNil(ImageLoader.cached(poster(away.url, film)))
        // The file may still be on its way to the disk.
        let isThere = await eventually { ImageLoader.warm(self.poster(away.url, self.film)); return ImageLoader.cached(self.poster(away.url, self.film)) != nil }
        XCTAssertTrue(isThere)
        XCTAssertEqual(away.requests.count, 0)
    }

    /// Memory can let go of a picture while it's being looked for. That used to be a crash.
    func testMemoryRunsShortWhileAPictureIsLookedFor() async throws {
        let home = try gallery(), away = URL(string: "http://192.0.2.1:8096")!, loader = loader()
        ImageLoader.use([home.url, away])
        let old = poster(home.url, film), new = poster(away, film)
        _ = await loader.image(old)
        let isKept = await isSaved(old)
        XCTAssertTrue(isKept)
        for _ in 0 ..< 1000 {
            _ = await loader.image(old)
            // Every round goes on until it's gone, so one of the looks runs into it.
            let looking = DispatchSemaphore(value: 0)
            Thread.detachNewThread { looking.wait(); ImageLoader.forget() }
            looking.signal()
            while ImageLoader.cached(new) != nil {}
        }
        XCTAssertEqual(home.requests.count, 1)
    }

    // MARK: What's under way

    func testWhatsUnderWayMovesToTheNewAddress() async throws {
        let hold = FakeServer.Hold(), home = try silence(), away = try gallery(by: hold), loader = loader(), names = (0 ..< 20).map { "\(film)\($0)" }
        ImageLoader.use([home.url, away.url])
        // Twelve are asked for at once, and the others wait in line.
        let waiting = names.map { look(loader, poster(home.url, $0)) }
        let isAsked = await eventually { home.requests.count == 12 }
        XCTAssertTrue(isAsked)
        // Fill all twelve places with visible pictures before asking for one in advance.
        let ahead = poster(home.url, film + "ahead")
        await loader.fetch([ahead], .later)
        let start = Date()
        ImageLoader.use([away.url, home.url])
        await loader.follow()
        // The same twelve go first there. After a failure they'd come behind the others.
        let isMoved = await eventually { away.requests.count == 12 }
        XCTAssertTrue(isMoved)
        XCTAssertFalse(away.requests.contains { $0.path == ahead.path })
        XCTAssertEqual(Set(away.requests.map(\.path)), Set(home.requests.map(\.path)))
        hold.release()
        for one in waiting { let image = await one.value; XCTAssertNotNil(image) }
        XCTAssertLessThan(Date().timeIntervalSince(start), 10, "Not once the old address has timed out")
        XCTAssertEqual(told, 0)
        let isDone = await eventually { away.requests.count == 21 }
        XCTAssertTrue(isDone)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(Set(away.requests.map(\.path)).count, 21, "Every one of them once")
        XCTAssertEqual(away.requests.count, 21)
        XCTAssertTrue(away.requests.contains { $0.path == ahead.path })
        XCTAssertEqual(home.requests.count, 12)
    }

    func testTheAppsOwnLoaderIsToldWhenTheAddressChanges() async throws {
        let data = picture(), home = try silence(), away = try FakeServer { _ in .unsaved(data) }
        ImageLoader.use([home.url, away.url])
        let waiting = Task { await soon(look(.shared, poster(home.url, film))) }
        let isAsked = await eventually { home.requests.count == 1 }
        XCTAssertTrue(isAsked)
        ImageLoader.use([away.url, home.url])
        let image = await waiting.value
        XCTAssertNotNil(image)
        XCTAssertEqual(away.requests.count, 1)
    }

    /// Nobody waits for it, and it still goes on.
    func testAPictureThatsFetchedAheadMovesToo() async throws {
        let home = try silence(), away = try gallery(), loader = loader()
        ImageLoader.use([home.url, away.url])
        await loader.fetch([poster(home.url, film)], .later)
        let isAsked = await eventually { home.requests.count == 1 }
        XCTAssertTrue(isAsked)
        ImageLoader.use([away.url, home.url])
        await loader.follow()
        let isMoved = await eventually(within: 10) { away.requests.count == 1 }
        XCTAssertTrue(isMoved)
    }

    /// Someone leaves home while all the covers of a library are still in line.
    func testOnAMobileConnectionOnlyWhatSomeoneWaitsForMoves() async throws {
        let home = try silence(), away = try gallery(), defaults = UserDefaults(suiteName: "tests.leaving")!
        defaults.removePersistentDomain(forName: "tests.leaving")
        let model = AppModel(defaults: defaults), ahead = Prefetcher(model)
        // So that it doesn't find a real Seerr on this computer.
        model.requests.port = 9
        ImageLoader.use([home.url, away.url])
        // A few are asked for at a time.
        await ImageLoader.shared.fetch((0 ..< 8).map { poster(home.url, "\(film)\($0)") }, .later)
        let isUnderWay = await eventually { !home.requests.isEmpty }
        XCTAssertTrue(isUnderWay)
        let onScreen = poster(home.url, film), waiting = look(.shared, onScreen)
        let isAsked = await eventually { home.requests.contains { $0.path == onScreen.path } }
        XCTAssertTrue(isAsked)
        ahead.isMetered = true
        // The new address is only looked for after a second of quiet.
        _ = await settled { home.requests.count }
        ImageLoader.use([away.url, home.url])
        let image = await soon(waiting)
        XCTAssertNotNil(image)
        let count = await settled { away.requests.count }
        XCTAssertEqual(count, 1)
    }

    /// The old address may have used up the time that it has to itself.
    func testAPagesBigPictureHasItsTimeAgainAfterTheMove() async throws {
        let patience = Duration.seconds(1), data = picture(), hold = FakeServer.Hold(), below = film + "below", asked = OSAllocatedUnfairLock<ContinuousClock.Instant?>(initialState: nil)
        ImageLoader.pagePatience = patience
        let home = try silence(), loader = loader(), away = try FakeServer { request in
            guard request.path.contains(below) else { return .held(.data(data), by: hold) }
            asked.withLock { $0 = ContinuousClock.now }
            return .data(data)
        }
        ImageLoader.use([home.url, away.url])
        let top = look(loader, poster(home.url, film), .page)
        let isAsked = await eventually { home.requests.count == 1 }
        XCTAssertTrue(isAsked)
        try await Task.sleep(for: patience)
        let moved = ContinuousClock.now
        ImageLoader.use([away.url, home.url])
        await loader.follow()
        // The big one never comes meanwhile, and this one mustn't wait for good either.
        let cover = await soon(look(loader, poster(away.url, below), .soon))
        XCTAssertNotNil(cover)
        let came = try XCTUnwrap(asked.withLock { $0 })
        XCTAssertGreaterThanOrEqual(moved.duration(to: came), patience)
        hold.release()
        let image = await soon(top)
        XCTAssertNotNil(image)
    }

    func testAPictureThatMovedToACopyIsNotTheServersOwn() async throws {
        let own = try silence(), copy = try gallery(60), loader = loader()
        ImageLoader.use([own.url, copy.url])
        let waiting = Task { await loader.image(poster(own.url, film)) }
        let isAsked = await eventually { own.requests.count == 1 }
        XCTAssertTrue(isAsked)
        ImageLoader.use([copy.url, own.url])
        await loader.follow()
        let picture = await waiting.value
        XCTAssertEqual(picture?.width, 60)
        XCTAssertNotNil(ImageLoader.cached(poster(own.url, film)))
        // Only now it turns out to be another server.
        ImageLoader.use([own.url])
        XCTAssertNil(ImageLoader.cached(poster(own.url, film)))
    }

    /// The server didn't answer for a while and a copy of it did, until that turned out to be another server.
    func testAPictureThatCouldntBeReachedAtACopyIsAskedForAtTheServersOwnAddress() async throws {
        let data = picture(), isDown = OSAllocatedUnfairLock(initialState: true), copy = try FakeServer { _ in .status(503) }, loader = loader()
        let own = try FakeServer { _ in isDown.withLock { $0 } ? .stuck(data, after: 10) : .data(data) }
        ImageLoader.use([own.url, copy.url])
        // Nothing is asked for again by itself meanwhile.
        loader.returning()
        let waiting = look(loader, poster(own.url, film))
        let isAsked = await eventually { own.requests.count == 1 }
        XCTAssertTrue(isAsked)
        ImageLoader.use([copy.url, own.url])
        await loader.follow()
        let isKnown = await eventually { self.told == 1 }
        XCTAssertTrue(isKnown)
        isDown.withLock { $0 = false }
        ImageLoader.use([own.url])
        await loader.follow()
        let image = await soon(waiting)
        XCTAssertNotNil(image)
        XCTAssertEqual(own.requests.count, 2)
        XCTAssertEqual(copy.requests.count, 1)
    }

    /// It would be shown as the server's own otherwise.
    func testAPictureUnderWayAtACopyIsAskedForAtTheServersOwnAddress() async throws {
        let data = picture(), isDown = OSAllocatedUnfairLock(initialState: true), copy = try silence()
        let own = try FakeServer { _ in isDown.withLock { $0 } ? .stuck(data, after: 10) : .unsaved(data) }
        ImageLoader.use([own.url, copy.url])
        let waiting = look(.shared, poster(own.url, film))
        let isAsked = await eventually { own.requests.count == 1 }
        XCTAssertTrue(isAsked)
        ImageLoader.use([copy.url, own.url])
        let isMoved = await eventually { copy.requests.count == 1 }
        XCTAssertTrue(isMoved)
        isDown.withLock { $0 = false }
        // The app's own loader is told of the one address that's left too.
        ImageLoader.use([own.url])
        let image = await soon(waiting)
        XCTAssertNotNil(image)
        XCTAssertEqual(own.requests.count, 2)
        XCTAssertEqual(told, 0)
    }

    /// The server's own address can be the beginning of the copy's. Whichever the picture was asked for at first, only the server's own is left.
    func testACopyBelowTheServersOwnAddressIsLeft() async throws {
        for isOwnFirst in [true, false] {
            let data = picture(), isDown = OSAllocatedUnfairLock(initialState: true), loader = loader(), name = "\(film)\(isOwnFirst)"
            let server = try FakeServer { _ in isDown.withLock { $0 } ? .status(503) : .data(data) }
            let own = server.url, copy = own.appending(path: "copy"), first = isOwnFirst ? own : copy, second = isOwnFirst ? copy : own
            told = 0
            ImageLoader.use([first, second])
            loader.returning()
            let waiting = look(loader, poster(first, name))
            let isKnown = await eventually { self.told == 1 }
            XCTAssertTrue(isKnown)
            ImageLoader.use([second, first])
            await loader.follow()
            let isKnownThere = await eventually { self.told == 2 }
            XCTAssertTrue(isKnownThere)
            isDown.withLock { $0 = false }
            ImageLoader.use([own])
            await loader.follow()
            await loader.again()
            let image = await soon(waiting)
            XCTAssertNotNil(image)
            XCTAssertEqual(server.requests.map { $0.path.hasPrefix("/copy/") }, [!isOwnFirst, isOwnFirst, false])
        }
    }

    func testTheSamePictureIsNotAskedForTwiceWhenThePageAsksAnew() async throws {
        let hold = FakeServer.Hold(), home = try silence(), away = try gallery(by: hold), loader = loader(), names = (0 ..< 5).map { "\(film)\($0)" }
        ImageLoader.use([home.url, away.url])
        let old = names.map { name in Task { await loader.image(poster(home.url, name)) } }
        let isAsked = await eventually { home.requests.count == 5 }
        XCTAssertTrue(isAsked)
        ImageLoader.use([away.url, home.url])
        await loader.follow()
        // They're on their way from the new address already when the page asks with its new URLs and gives up on the old ones.
        let isMoved = await eventually { !away.requests.isEmpty }
        XCTAssertTrue(isMoved)
        let new = names.map { name in Task { await loader.image(poster(away.url, name)) } }
        for one in old { one.cancel() }
        let asked = await settled { away.requests.count }
        XCTAssertEqual(asked, 5)
        hold.release()
        for one in new { let image = await one.value; XCTAssertNotNil(image) }
        XCTAssertEqual(away.requests.count, 5)
    }

    func testADownloadThatFailsAtTheOldAddressIsAskedForAtTheNewOne() async throws {
        let data = picture(), hold = FakeServer.Hold(), home = try FakeServer { _ in .held(.cut(data, after: 10), by: hold) }, away = try gallery(), loader = loader()
        ImageLoader.use([home.url, away.url])
        let waiting = look(loader, poster(home.url, film))
        let isAsked = await eventually { home.requests.count == 1 }
        XCTAssertTrue(isAsked)
        // Nobody tells the loader this time. The download just ends early.
        ImageLoader.use([away.url, home.url])
        hold.release()
        let image = await waiting.value
        XCTAssertNotNil(image)
        XCTAssertEqual(away.requests.count, 1)
        XCTAssertEqual(told, 0)
    }

    func testMovingThereAndBackIsNoFailure() async throws {
        let hold = FakeServer.Hold(), home = try gallery(by: hold), away = try silence(), loader = loader()
        ImageLoader.use([home.url, away.url])
        let waiting = look(loader, poster(home.url, film))
        let isAsked = await eventually { home.requests.count == 1 }
        XCTAssertTrue(isAsked)
        ImageLoader.use([away.url, home.url])
        await loader.follow()
        // What was cut short may only be noticed after this.
        ImageLoader.use([home.url, away.url])
        await loader.follow()
        let isBack = await eventually { home.requests.count == 2 }
        XCTAssertTrue(isBack)
        hold.release()
        let image = await waiting.value
        XCTAssertNotNil(image)
        XCTAssertEqual(told, 0)
    }

    func testPicturesNobodyWantsAnymoreAreNotAskedForAgain() async throws {
        let home = try silence(), away = try gallery(), loader = loader()
        ImageLoader.use([home.url, away.url])
        let gone = (0 ..< 12).map { number in Task { await loader.image(poster(home.url, "\(film)\(number)")) } }
        let isAsked = await eventually { home.requests.count == 12 }
        XCTAssertTrue(isAsked)
        ImageLoader.use([away.url, home.url])
        for one in gone { one.cancel() }
        for one in gone { let nothing = await one.value; XCTAssertNil(nothing) }
        await loader.follow()
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(away.requests.count, 0)
        // They had every place there is, and those are free again.
        let image = await soon(look(loader, poster(away.url, film + "other")))
        XCTAssertNotNil(image)
        XCTAssertEqual(away.requests.count, 1)
    }

    func testTheCardsOfAnotherAccountLeaveTheLine() async throws {
        ImageLoader.pagePatience = .seconds(600)
        let hold = FakeServer.Hold(), page = try gallery(by: hold), home = try gallery(), away = try gallery(), loader = loader()
        ImageLoader.use([home.url, away.url])
        // Nothing further down gets its turn before this one is in.
        let top = Task { await loader.image(poster(page.url, film), .page) }
        let isAsked = await eventually { page.requests.count == 1 }
        XCTAssertTrue(isAsked)
        let old = Task { await loader.image(poster(home.url, film), .soon) }
        try await Task.sleep(for: .milliseconds(100))
        ImageLoader.use([away.url, home.url])
        let new = Task { await loader.image(poster(away.url, film), .soon) }
        try await Task.sleep(for: .milliseconds(100))
        ImageLoader.use([URL(string: "http://192.0.2.1:8096")!, URL(string: "http://192.0.2.2:8096")!])
        for one in [old, new] { one.cancel() }
        // One that stayed in the line gets its turn after a while, so that the test ends.
        let limit = Task { try await Task.sleep(for: .seconds(5)); hold.release() }
        for one in [old, new] { let nothing = await one.value; XCTAssertNil(nothing) }
        limit.cancel()
        hold.release()
        let image = await top.value
        XCTAssertNotNil(image)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(home.requests.count + away.requests.count, 0)
    }

    func testDownloadsOfAnotherServerAreLeftAlone() async throws {
        let hold = FakeServer.Hold(), other = try gallery(by: hold), home = try gallery(), away = try gallery(), loader = loader()
        ImageLoader.use([home.url, away.url])
        let waiting = Task { await loader.image(poster(other.url, film)) }
        let isAsked = await eventually { other.requests.count == 1 }
        XCTAssertTrue(isAsked)
        ImageLoader.use([away.url, home.url])
        await loader.follow()
        hold.release()
        let image = await waiting.value
        XCTAssertNotNil(image)
        XCTAssertEqual(other.requests.count, 1)
        XCTAssertEqual(home.requests.count + away.requests.count, 0)
    }

    /// A row that comes into view after the move asks with the new URLs for what's in line under the old ones.
    func testACoverInLineMovesUpUnderItsNewURL() async throws {
        ImageLoader.pagePatience = .seconds(600)
        let hold = FakeServer.Hold(), page = try gallery(by: hold), home = try gallery(), away = try gallery(), loader = loader()
        ImageLoader.use([home.url, away.url])
        // Nothing further down gets its turn before this one is in.
        let top = Task { await loader.image(poster(page.url, film), .page) }
        let isAsked = await eventually { page.requests.count == 1 }
        XCTAssertTrue(isAsked)
        let cover = Task { await loader.image(poster(home.url, film), .soon) }
        try await Task.sleep(for: .milliseconds(100))
        ImageLoader.use([away.url, home.url])
        // On a busy Mac it may only get into the line now.
        for _ in 0 ..< 200 where away.requests.isEmpty { await loader.move([poster(away.url, film)], .now); try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertEqual(away.requests.count, 1)
        hold.release()
        for one in [top, cover] { let image = await one.value; XCTAssertNotNil(image) }
        XCTAssertEqual(home.requests.count, 0)
    }

    // MARK: What couldn't be reached

    /// While the app comes back nothing is tried again by itself, so it's the move that asks for them here. Everyone was told once, for the old address.
    func testWhatCouldntBeReachedIsAskedForAtTheNewAddressAtOnce() async throws {
        let data = picture(), pictures = try gallery(), found = #"{"Images":[{"Type":"Primary","Url":"\#(pictures.url.absoluteString)/found.png"}]}"#
        let home = try FakeServer { _ in .cut(data, after: 10) }, away = try FakeServer { $0.path.hasSuffix("RemoteImages") ? .json(found) : .data(data) }, loader = loader()
        MissingArtwork.use(JellyfinClient(base: home.url))
        ImageLoader.use([home.url, away.url])
        loader.away(true)
        // The server has none of the last one.
        let urls = (0 ..< 8).map { poster(home.url, "\(film)\($0)") } + [JellyfinClient(base: home.url).missingImageURL([(film, .primary)], width: 400)]
        let waiting = urls.map { look(loader, $0) }
        let isKnown = await eventually { self.told == 9 }
        XCTAssertTrue(isKnown)
        loader.returning()
        MissingArtwork.use(JellyfinClient(base: away.url))
        ImageLoader.use([away.url, home.url])
        await loader.follow()
        let isAsked = await eventually { away.requests.count == 9 }
        XCTAssertTrue(isAsked)
        for one in waiting { let image = await one.value; XCTAssertNotNil(image) }
        XCTAssertEqual(told, 9)
        XCTAssertEqual(home.requests.count, 9)
    }

    func testWhatCouldntBeReachedWaitsForSomeoneToSeeIt() async throws {
        let data = picture(), home = try FakeServer { _ in .cut(data, after: 10) }, away = try gallery(), loader = loader()
        ImageLoader.use([home.url, away.url])
        loader.away(true)
        let waiting = look(loader, poster(home.url, film))
        let isKnown = await eventually { self.told == 1 }
        XCTAssertTrue(isKnown)
        ImageLoader.use([away.url, home.url])
        await loader.follow()
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(away.requests.count, 0)
        loader.away(false)
        let image = await waiting.value
        XCTAssertNotNil(image)
        XCTAssertEqual(told, 1)
        XCTAssertEqual(home.requests.count, 1)
    }

    /// The new address is what it waits for then.
    func testWhatFailsAtTheNewAddressIsAskedForThereAgain() async throws {
        let (home, away, loader, waiting) = try await failedAtBoth()
        await loader.again(except: home.url)
        let image = await soon(waiting)
        XCTAssertNotNil(image)
        XCTAssertEqual(away.requests.count, 2)
        XCTAssertEqual(home.requests.count, 1)
    }

    /// Someone takes the old address off the account, or it turns out to be another server's.
    func testAPictureThatMovedDoesntGoBackToAnAddressThatsGone() async throws {
        let (home, away, loader, waiting) = try await failedAtBoth()
        ImageLoader.use([away.url])
        await loader.again()
        let image = await soon(waiting)
        XCTAssertNotNil(image)
        XCTAssertEqual(away.requests.count, 2)
        XCTAssertEqual(home.requests.count, 1)
    }

    /// The old address and the new one, and someone who waits for a picture that has moved. The new address turned it down once and gives it the next time, which only comes when the loader is told to ask again.
    private func failedAtBoth() async throws -> (FakeServer, FakeServer, ImageLoader, Task<CGImage?, Never>) {
        let data = picture(), isBusy = OSAllocatedUnfairLock(initialState: true), home = try silence(), loader = loader()
        let away = try FakeServer { _ in isBusy.withLock { let was = $0; $0 = false; return was } ? .status(503) : .data(data) }
        ImageLoader.use([home.url, away.url])
        loader.returning()
        let waiting = look(loader, poster(home.url, film))
        let isAsked = await eventually { home.requests.count == 1 }
        XCTAssertTrue(isAsked)
        ImageLoader.use([away.url, home.url])
        await loader.follow()
        let isKnown = await eventually { self.told == 1 }
        XCTAssertTrue(isKnown)
        XCTAssertEqual(away.requests.count, 1)
        return (home, away, loader, waiting)
    }

    /// What failed at the old address isn't behind the others for that. Three go at a time, so it would have to wait for the new ones.
    func testWhatFailedAtTheOldAddressKeepsItsPlaceInTheLine() async throws {
        ImageLoader.pagePatience = .seconds(600)
        let data = picture(), first = FakeServer.Hold(), hold = FakeServer.Hold(), home = try FakeServer { _ in .cut(data, after: 10) }, away = try gallery(by: hold), page = try gallery(by: first), loader = loader()
        ImageLoader.use([home.url, away.url])
        loader.returning()
        let old = look(loader, poster(home.url, film), .soon)
        let isKnown = await eventually { self.told == 1 }
        XCTAssertTrue(isKnown)
        // Nothing further down gets its turn before this one is in.
        let top = look(loader, poster(page.url, film), .page)
        let isAsked = await eventually { page.requests.count == 1 }
        XCTAssertTrue(isAsked)
        ImageLoader.use([away.url, home.url])
        await loader.follow()
        let new = (0 ..< 3).map { look(loader, poster(away.url, "\(film)\($0)"), .soon) }
        try await Task.sleep(for: .milliseconds(100))
        first.release()
        let isFull = await eventually { away.requests.count == 3 }
        XCTAssertTrue(isFull)
        XCTAssertTrue(away.requests.contains { $0.path == self.poster(away.url, self.film).path })
        hold.release()
        for one in [old, top] + new { let image = await soon(one); XCTAssertNotNil(image) }
    }

    // MARK: Pictures the server has none of

    func testAPictureThatWasLookedUpIsNotLookedUpAgain() async throws {
        let data = picture(), pictures = try FakeServer { _ in .data(data) }, found = #"{"Images":[{"Type":"Primary","Url":"\#(pictures.url.absoluteString)/found.png"}]}"#
        let home = try FakeServer { _ in .json(found) }, away = try FakeServer { _ in .json(found) }, loader = loader()
        MissingArtwork.use(JellyfinClient(base: home.url))
        ImageLoader.use([home.url, away.url])
        let wanted: (URL) -> URL = { [film] in JellyfinClient(base: $0).missingImageURL([(film, .primary)], width: 400) }
        let first = await loader.image(wanted(home.url))
        XCTAssertNotNil(first)
        MissingArtwork.use(JellyfinClient(base: away.url))
        ImageLoader.use([away.url, home.url])
        XCTAssertNotNil(ImageLoader.cached(wanted(away.url)))
        ImageLoader.forget()
        let again = await loader.image(wanted(away.url))
        XCTAssertNotNil(again)
        XCTAssertEqual(home.requests.count, 1)
        XCTAssertEqual(away.requests.count, 0)
    }

    func testALookupTheOldAddressNeverAnswersIsGivenUp() async throws {
        let data = picture(), pictures = try FakeServer { _ in .data(data) }, found = #"{"Images":[{"Type":"Primary","Url":"\#(pictures.url.absoluteString)/found.png"}]}"#
        let home = try FakeServer { _ in .late(found, seconds: 60) }, away = try FakeServer { _ in .json(found) }, loader = loader()
        MissingArtwork.use(JellyfinClient(base: home.url))
        ImageLoader.use([home.url, away.url])
        let wanted: (URL) -> URL = { [film] in JellyfinClient(base: $0).missingImageURL([(film, .primary)], width: 400) }
        let waiting = Task { await loader.image(wanted(home.url)) }
        let isAsked = await eventually { home.requests.count == 1 }
        XCTAssertTrue(isAsked)
        MissingArtwork.use(JellyfinClient(base: away.url))
        ImageLoader.use([away.url, home.url])
        await loader.follow()
        let start = Date(), image = await waiting.value
        XCTAssertNotNil(image)
        XCTAssertLessThan(Date().timeIntervalSince(start), 5)
        XCTAssertEqual(away.requests.count, 1)
    }

    func testALookupThatIsGivenUpLeavesTheNextOneToOthers() async throws {
        let data = picture(), pictures = try FakeServer { _ in .data(data) }, found = #"{"Images":[{"Type":"Backdrop","Url":"\#(pictures.url.absoluteString)/found.png"}]}"#
        let home = try FakeServer { _ in .late(found, seconds: 60) }, away = try FakeServer { _ in .json(found) }, loader = loader()
        // Every address is looked through on the disk, so with this many a lookup takes long enough to run into.
        let more = (1 ... 500).map { URL(string: "http://192.0.2.1:\($0)")! }
        for round in 0 ..< 5 {
            MissingArtwork.use(JellyfinClient(base: home.url))
            ImageLoader.use([home.url, away.url] + more)
            let episode = "\(film)\(round)", show = episode + "show"
            let waiting = Task { await loader.image(JellyfinClient(base: home.url).missingImageURL([(episode, .primary), (show, .backdrop)], width: 400)) }
            let isAsked = await eventually { home.requests.count == round + 1 }
            XCTAssertTrue(isAsked)
            let client = JellyfinClient(base: away.url)
            MissingArtwork.use(client)
            ImageLoader.use([away.url, home.url] + more)
            await loader.follow()
            try await Task.sleep(for: .milliseconds(3))
            // Another title of the same show, on the page that's asked for at the new address.
            let other = await loader.image(client.missingImageURL([(show, .backdrop)], width: 400))
            XCTAssertNotNil(other)
            let image = await waiting.value
            XCTAssertNotNil(image)
        }
    }

    // MARK: Which addresses are one server

    func testTheLoaderKnowsTheAddressesOfTheAccountInUse() throws {
        let defaults = UserDefaults(suiteName: "tests.pictures")!
        defaults.removePersistentDomain(forName: "tests.pictures")
        let home = URL(string: "http://192.0.2.1:8096")!, away = URL(string: "http://192.0.2.2:8096")!, other = URL(string: "http://192.0.2.3:8096")!, third = URL(string: "http://192.0.2.4:8096/")!
        func signIn(_ accounts: Accounts, _ server: String, _ user: String, _ url: URL, _ others: [URL]) throws {
            let result = try JSONDecoder.jellyfin.decode(AuthResult.self, from: Data(#"{"AccessToken":"t","User":{"Id":"\#(user)","Name":"Test"}}"#.utf8))
            accounts.add(result, info: try JSONDecoder.jellyfin.decode(PublicInfo.self, from: Data(#"{"Id":"\#(server)","Version":"12.1.0"}"#.utf8)), url: url, others: others)
        }
        let accounts = Accounts(defaults: defaults), server = UUID().uuidString
        try signIn(accounts, server, "one", home, [away])
        XCTAssertEqual(ImageLoader.addresses, [home, away].map(\.absoluteString))
        // One is added and another removed in the settings.
        var changed = try XCTUnwrap(accounts.current)
        changed.otherURLs = [away, third]
        accounts.update(changed)
        XCTAssertEqual(ImageLoader.addresses, ["http://192.0.2.1:8096", "http://192.0.2.2:8096", "http://192.0.2.4:8096"])
        changed.otherURLs = [third]
        accounts.update(changed)
        XCTAssertFalse(ImageLoader.isSame(poster(home, "film"), poster(away, "film")))
        // Someone else on the same server, who only knows it by one address.
        try signIn(accounts, server, "two", away, [])
        XCTAssertEqual(ImageLoader.addresses, [away.absoluteString])
        // A server that has the same ID, but isn't one of this account's addresses.
        XCTAssertFalse(ImageLoader.isSame(poster(away, "film"), poster(other, "film")))
        accounts.showSignIn()
        XCTAssertEqual(ImageLoader.addresses, [])
        for account in accounts.all { accounts.signOut(account) }
    }

    func testMovingToAnotherAddressTellsTheLoaderAndACopyIsLeftOut() async throws {
        let id = UUID().uuidString, info = #"{"Id":"\#(id)","Version":"12.1.0"}"#
        // Once one address takes the sign-in, the others have a quarter of a second. So that one waits until the copy's answer has long been heard.
        let hold = FakeServer.Hold()
        let away = try FakeServer { $0.path == "/System/Info/Public" ? .json(info) : $0.path == "/Users/Me" ? .held(.json("{}"), by: hold) : .json("{}") }
        let copy = try FakeServer {
            if $0.path == "/System/Info/Public" { return .json(info) }
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.5) { hold.release() }
            return .status(401)
        }
        let defaults = UserDefaults(suiteName: "tests.moving")!
        defaults.removePersistentDomain(forName: "tests.moving")
        let home = URL(string: "http://192.0.2.1:8096")!, accounts = Accounts(defaults: defaults)
        let result = try JSONDecoder.jellyfin.decode(AuthResult.self, from: Data(#"{"AccessToken":"t","User":{"Id":"u","Name":"Test"}}"#.utf8))
        accounts.add(result, info: try JSONDecoder.jellyfin.decode(PublicInfo.self, from: Data(info.utf8)), url: home, others: [away.url, copy.url])
        await accounts.refresh()
        XCTAssertEqual(accounts.current?.serverURL, away.url)
        XCTAssertEqual(ImageLoader.addresses, [away.url, home].map(\.absoluteString))
        accounts.signOut(accounts.current!)
    }

    // MARK: On the screen

    @Observable final class Wanted { var url: URL?; init(_ url: URL?) { self.url = url } }
    private struct Frame: View { let wanted: Wanted; var body: some View { Picture(url: wanted.url).frame(width: 60, height: 60) } }

    /// The colour in the middle of what a view shows right now.
    private func colour(_ view: PlatformView) -> [UInt8] {
        #if os(macOS)
        view.layoutSubtreeIfNeeded()
        let layer = view.layer!
        #else
        view.layoutIfNeeded()
        let layer = view.layer
        #endif
        var pixel = [UInt8](repeating: 0, count: 4)
        let context = CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.translateBy(x: -30, y: -30)
        layer.render(in: context)
        return pixel
    }

    func testAPictureOnTheScreenStaysThereWhenTheAddressChanges() async throws {
        let data = picture(), home = try FakeServer { _ in .unsaved(data) }, away = try silence(), wanted = Wanted(poster(home.url, film))
        ImageLoader.use([home.url, away.url])
        #if os(macOS)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 60, height: 60), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let view = NSHostingView(rootView: Frame(wanted: wanted))
        view.wantsLayer = true
        window.contentView = view
        defer { window.close() }
        #else
        let window = UIWindow(windowScene: try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first))
        window.frame = CGRect(x: 0, y: 0, width: 60, height: 60)
        let host = UIHostingController(rootView: Frame(wanted: wanted)), view = host.view!
        host.safeAreaRegions = []
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true }
        #endif
        let isIn = await eventually { self.colour(view)[0] > 200 }
        XCTAssertTrue(isIn)
        try await Task.sleep(for: .milliseconds(400))
        // Every frame is looked at, because it could be gone for only one.
        var darkest: UInt8 = 255
        let observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, true, .max) { _, _ in MainActor.assumeIsolated { darkest = min(darkest, self.colour(view)[0]) } }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
        defer { CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes) }
        // Memory ran short and it isn't on the disk, so only the view itself still has it.
        ImageLoader.forget()
        await ImageLoader.shared.follow()
        ImageLoader.use([away.url, home.url])
        wanted.url = poster(away.url, film)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertGreaterThan(darkest, 200)
        XCTAssertEqual(away.requests.count, 0)
        // Another picture is another matter.
        wanted.url = poster(away.url, film, tag: "new")
        let isGone = await eventually { self.colour(view)[0] < 50 }
        XCTAssertTrue(isGone)
    }

    #if os(iOS)
    func testACardAndAPagesArtStayWhenTheAddressChanges() async throws {
        let home = try gallery(), away = try silence()
        let defaults = UserDefaults(suiteName: "tests.card")!
        defaults.removePersistentDomain(forName: "tests.card")
        let model = AppModel(defaults: defaults), metrics = Metrics(width: 390, height: 844), card = Card(item: Item(id: film, name: "Film", type: "Movie"))
        // So that it doesn't find a real Seerr on this computer.
        model.requests.port = 9
        ImageLoader.use([home.url, away.url])
        let cell = CardCell(frame: CGRect(x: 0, y: 0, width: 120, height: 240)), size = CardSize(card, width: 120, model, metrics)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene), controller = UIViewController()
        window.rootViewController = controller
        window.isHidden = false
        defer { window.isHidden = true; window.rootViewController = nil }
        controller.view.addSubview(cell)
        cell.isInView = true
        func shown(_ layer: CALayer) -> [CGImage] {
            let own = layer.contents.flatMap { CFGetTypeID($0 as CFTypeRef) == CGImage.typeID ? ($0 as! CGImage) : nil }
            return [own].compactMap { $0 }.filter { $0.width == 40 } + (layer.sublayers ?? []).flatMap(shown)
        }
        var face = CardFace(card, model, metrics)
        face.url = poster(home.url, film)
        face.hash = "L6PZfSi_.AyE_3t7t7R**0o#DgR4"
        cell.show(face, size, isOnArt: false)
        let isIn = await eventually { shown(cell.layer).count == 1 }
        XCTAssertTrue(isIn)
        let art = ArtModel(), drawing = ArtDrawing(screen: CGSize(width: 390, height: 844), art: CGSize(width: 390, height: 500), isTall: true)
        art.show(poster(home.url, film), first: nil, hash: nil, drawing: drawing, isCovered: false, isSettled: true) { _ in }
        let isDrawn = await eventually { art.art != nil && !art.steps.isEmpty }
        XCTAssertTrue(isDrawn)
        try await Task.sleep(for: .milliseconds(300))
        let before = shown(cell.layer).first, page = art.art

        ImageLoader.forget()
        ImageLoader.use([away.url, home.url])
        face.url = poster(away.url, film)
        cell.show(face, size, isOnArt: false)
        XCTAssertTrue(shown(cell.layer).first === before)
        art.show(poster(away.url, film), first: nil, hash: nil, drawing: drawing, isCovered: false, isSettled: true) { _ in }
        XCTAssertTrue(art.art === page)
        XCTAssertFalse(art.steps.isEmpty)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(away.requests.count, 0)
        XCTAssertTrue(shown(cell.layer).first === before)
    }

    func testArtThatFailedAtTheOldAddressIsTriedAtTheNewOne() async throws {
        let home = try FakeServer { _ in .status(500) }, away = try gallery(), art = ArtModel(), drawing = ArtDrawing(screen: CGSize(width: 390, height: 844), art: CGSize(width: 390, height: 500), isTall: true)
        ImageLoader.use([home.url, away.url])
        var failed: URL?
        art.show(poster(home.url, film), first: nil, hash: nil, drawing: drawing, isCovered: false, isSettled: true) { failed = $0 }
        let hasFailed = await eventually { failed != nil }
        XCTAssertTrue(hasFailed)
        ImageLoader.use([away.url, home.url])
        art.show(poster(away.url, film), first: nil, hash: nil, drawing: drawing, isCovered: false, isSettled: true) { failed = $0 }
        let isIn = await eventually { art.art != nil }
        XCTAssertTrue(isIn)
    }

    /// Without a connection only the whole picture is waited for. The small one has to be asked for again, or the page stays blurred until the whole one is in.
    func testAPageOpenedWithoutAConnectionStartsWithItsSmallPictureAfterTheMove() async throws {
        let data = picture(), hold = FakeServer.Hold(), small = film + "small", drawing = ArtDrawing(screen: CGSize(width: 390, height: 844), art: CGSize(width: 390, height: 500), isTall: true)
        let home = try FakeServer { _ in .cut(data, after: 10) }, away = try FakeServer { $0.path.contains(small) ? .data(data) : .held(.data(data), by: hold) }, art = ArtModel()
        func show(_ base: URL) { art.show(poster(base, film), first: poster(base, small), hash: nil, drawing: drawing, isCovered: false, isSettled: true) { _ in } }
        ImageLoader.use([home.url, away.url])
        show(home.url)
        // It's asked for a second time, so the page knows by now that it waits for the connection.
        let isWaiting = await eventually { home.requests.filter { !$0.path.contains(small) }.count >= 2 }
        XCTAssertTrue(isWaiting)
        ImageLoader.use([away.url, home.url])
        show(away.url)
        let isSoft = await eventually(within: 10) { art.art != nil }
        XCTAssertTrue(isSoft)
        hold.release()
    }
    #endif
}
