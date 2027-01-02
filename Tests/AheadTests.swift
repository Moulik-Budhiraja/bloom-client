import Network
import os
import XCTest
@testable import Bloom

/// What's fetched and opened before anyone asks for it.
@MainActor final class AheadTests: XCTestCase {
    /// The tests after these use the same loader, which doesn't ask for anything again while the app is away.
    override func tearDown() async throws { ImageLoader.shared.away(false) }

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

    // MARK: Pictures while the connection is gone

    /// What the server does at the moment.
    private final class Line: @unchecked Sendable {
        enum State { case up, down, starting, silent }
        private let lock = NSLock()
        private var now: State
        init(_ state: State) { now = state }
        var state: State { get { lock.withLock { now } } set { lock.withLock { now = newValue } } }
    }

    /// "none" is a picture the server doesn't have, "broken" one it can't make, and at "breaks" the connection always fails.
    private func gallery(_ state: Line.State) throws -> (Line, FakeServer, ImageLoader) {
        let line = Line(state), data = picture()
        let server = try FakeServer { request in
            if line.state == .down || request.path.contains("breaks") { return .cut(data, after: 10) }
            if line.state == .starting { return .status(503) }
            if line.state == .silent { return .stuck(data, after: 10) }
            return request.path.contains("none") ? .status(404) : request.path.contains("broken") ? .status(500) : .data(data)
        }
        return (line, server, ImageLoader(configuration: configuration))
    }

    private let disk = URLCache(memoryCapacity: 10 << 20, diskCapacity: 0)
    private var configuration: URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpMaximumConnectionsPerHost = 10
        configuration.urlCache = disk
        configuration.requestCachePolicy = .returnCacheDataElseLoad
        return configuration
    }

    /// Someone who looks at a picture for as long as it takes.
    @MainActor private final class Viewer {
        private(set) var image: CGImage?
        private(set) var isDone = false
        private(set) var wasTold = 0
        private var task: Task<Void, Never>?
        init(_ url: URL, _ loader: ImageLoader) {
            task = Task { [weak self] in
                let image = await loader.image(url) { [weak self] in self?.wasTold += 1 }
                self?.image = image
                self?.isDone = true
            }
        }
        func leave() { task?.cancel() }
    }

    func testPicturesComeOnceTheConnectionIsBack() async throws {
        for state in [Line.State.down, .starting] {
            let (line, server, loader) = try gallery(state)
            let viewers = (0 ..< 16).map { Viewer(server.url.appending(path: "cover\($0)"), loader) }
            let told = await eventually { viewers.allSatisfy { $0.wasTold > 0 } }
            XCTAssertTrue(told)
            XCTAssertFalse(viewers.contains(where: \.isDone))
            line.state = .up
            let before = server.requests.count
            let done = await eventually { viewers.allSatisfy { $0.image != nil } }
            XCTAssertTrue(done)
            // Once a few had come the others were asked for just once more.
            XCTAssertLessThanOrEqual(server.requests.count, before + 16)
        }
    }

    func testAServerThatStaysAwayIsAskedLessAndLess() async throws {
        let (_, server, loader) = try gallery(.down)
        let viewers = (0 ..< 16).map { Viewer(server.url.appending(path: "cover\($0)"), loader) }
        let tried = await eventually { server.requests.count > 16 }
        XCTAssertTrue(tried)
        // After 1 and 3 seconds, a few at a time. The next tries are after 7 and 15.
        try await Task.sleep(for: .seconds(4))
        XCTAssertLessThanOrEqual(server.requests.count, 16 + 3 * 3)
        XCTAssertFalse(viewers.contains(where: \.isDone))
        for viewer in viewers { viewer.leave() }
    }

    func testPicturesAreAskedForAtOnceWhenTheNetworkIsBack() async throws {
        let (line, server, loader) = try gallery(.down)
        let viewers = (0 ..< 6).map { Viewer(server.url.appending(path: "cover\($0)"), loader) }
        // After the second try the next one is 4 seconds away.
        let tried = await eventually { server.requests.count >= 6 + 2 * 3 }
        XCTAssertTrue(tried)
        line.state = .up
        await loader.again()
        let done = await eventually(within: 3) { viewers.allSatisfy { $0.image != nil } }
        XCTAssertTrue(done)
    }

    /// Every try takes up its place for a minute then, and there are twelve of those.
    func testComingBackAgainAndAgainLeavesRoomWhenNothingAnswers() async throws {
        let (line, server, loader) = try gallery(.down)
        let viewers = (0 ..< 16).map { Viewer(server.url.appending(path: "cover\($0)"), loader) }
        // After the second try the next one is 4 seconds away.
        let tried = await eventually { server.requests.count >= 16 + 2 * 3 }
        XCTAssertTrue(tried)
        let before = await settled { server.requests.count }
        line.state = .silent
        await loader.again()
        let few = await eventually { server.requests.count >= before + 3 }
        XCTAssertTrue(few)
        // The next ones would come a second later.
        try await Task.sleep(for: .seconds(1.5))
        XCTAssertEqual(server.requests.count, before + 3)
        for _ in 0 ..< 4 { await loader.again() }
        let more = await eventually { server.requests.count >= before + 6 }
        XCTAssertTrue(more)
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(server.requests.count, before + 6)
        for viewer in viewers { viewer.leave() }
    }

    /// After a long time without a connection the covers next to a new one would stay empty until the next try, minutes later.
    func testAPictureThatComesBringsTheOthers() async throws {
        let (line, server, loader) = try gallery(.down)
        let viewers = (0 ..< 8).map { Viewer(server.url.appending(path: "cover\($0)"), loader) }
        let tried = await eventually { server.requests.count >= 8 + 2 * 3 }
        XCTAssertTrue(tried)
        line.state = .up
        let new = await loader.image(server.url.appending(path: "new"))
        XCTAssertNotNil(new)
        let done = await eventually(within: 3) { viewers.allSatisfy { $0.image != nil } }
        XCTAssertTrue(done)
    }

    /// Covers that are on the disk come without a connection too.
    func testPicturesFromTheDiskSayNothingAboutTheConnection() async throws {
        let (line, server, first) = try gallery(.up)
        let kept = (0 ..< 30).map { server.url.appending(path: "kept\($0)") }
        await first.fetch(kept, .now)
        let fetched = await eventually { server.requests.count == 30 }
        XCTAssertTrue(fetched)
        let stored = await eventually { kept.allSatisfy { self.disk.cachedResponse(for: URLRequest(url: $0)) != nil } }
        XCTAssertTrue(stored)
        line.state = .down
        let loader = ImageLoader(configuration: configuration)
        let viewers = (0 ..< 8).map { Viewer(server.url.appending(path: "cover\($0)"), loader) }
        let told = await eventually { viewers.allSatisfy { $0.wasTold > 0 } }
        XCTAssertTrue(told)
        let start = Date()
        for url in kept where start.timeIntervalSinceNow > -10 { await loader.fetch([url], .now); try await Task.sleep(for: .milliseconds(150)) }
        // Nobody asked the server for them again, and the others were tried after 1 and 3 seconds as usual, or after 7 too on a slow machine.
        XCTAssertEqual(names(server).filter { $0.hasPrefix("kept") }.count, 30)
        XCTAssertLessThanOrEqual(server.requests.count, 30 + 8 + 3 * 3)
        XCTAssertFalse(viewers.contains(where: \.isDone))
        for viewer in viewers { viewer.leave() }
    }

    /// Titles that aren't in the library have their pictures from the internet. That one of the two answers says nothing about the other.
    func testTheServerAndTheInternetAreWaitedForOnTheirOwn() async throws {
        let (line, server, loader) = try gallery(.starting), (_, internet, _) = try gallery(.up)
        let cover = Viewer(server.url.appending(path: "cover"), loader), others = (0 ..< 3).map { Viewer(server.url.appending(path: "other\($0)"), loader) }
        let start = Date()
        var posters = 0
        while start.timeIntervalSinceNow > -5 {
            let poster = await loader.image(internet.url.appending(path: "poster\(posters)"))
            XCTAssertNotNil(poster)
            posters += 1
            try await Task.sleep(for: .milliseconds(100))
        }
        // After 1 and 3 seconds as usual, three at a time. The next try is after 7.
        XCTAssertGreaterThan(posters, 2)
        XCTAssertLessThanOrEqual(server.requests.count, 4 + 2 * 3)
        XCTAssertFalse(cover.isDone)
        line.state = .up
        let done = await eventually { ([cover] + others).allSatisfy { $0.image != nil } }
        XCTAssertTrue(done)
    }

    /// Some servers are behind one that takes five requests at once and then ten a second. It turns the others down right away.
    func testAServerThatOnlyTakesSoManyRequestsGivesAllPictures() async throws {
        let data = picture(), room = OSAllocatedUnfairLock(initialState: (left: 5.0, at: Date(), taken: 0))
        let server = try FakeServer { _ in
            room.withLock {
                $0 = (min(5, $0.left - $0.at.timeIntervalSinceNow * 10), Date(), $0.taken)
                guard $0.left >= 1 else { return .status(429) }
                $0.left -= 1
                $0.taken += 1
                return .after(0.04 * Double(1 + $0.taken % 5), .data(data))
            }
        }
        let loader = ImageLoader(configuration: configuration)
        let viewers = (0 ..< 60).map { Viewer(server.url.appending(path: "cover\($0)"), loader) }
        let done = await eventually(within: 60) { viewers.allSatisfy(\.isDone) }
        XCTAssertTrue(done)
        XCTAssertTrue(viewers.allSatisfy { $0.image != nil })
        // Those that are left once a second, and a few more to see whether they can come.
        XCTAssertLessThanOrEqual(server.requests.count, 600)
    }

    /// The covers of a page further back failed before the art of the page in front was asked for.
    func testWhatFailedBeforeLetsNewPicturesGoFirst() async throws {
        let line = Line(.down), data = picture(), isFirst = OSAllocatedUnfairLock(initialState: true)
        let server = try FakeServer { _ in
            if line.state == .down { return .cut(data, after: 10) }
            // The first that comes has all the others asked for, and they take a while.
            return isFirst.withLock { first in defer { first = false }; return first } ? .data(data) : .after(1, .data(data))
        }
        let loader = ImageLoader(configuration: configuration)
        let viewers = (0 ..< 40).map { Viewer(server.url.appending(path: "cover\($0)"), loader) }
        let told = await eventually { viewers.allSatisfy { $0.wasTold > 0 } }
        XCTAssertTrue(told)
        line.state = .up
        let before = server.requests.count
        await loader.again()
        let came = await eventually { viewers.contains { $0.image != nil } }
        XCTAssertTrue(came)
        await loader.fetch([server.url.appending(path: "art")], .now)
        let done = await eventually { viewers.allSatisfy { $0.image != nil } }
        XCTAssertTrue(done)
        // Twelve were on their way already, or twice as many on a slow machine.
        XCTAssertLessThan(try XCTUnwrap(names(server).firstIndex(of: "art")) - before, 30)
    }

    func testNothingIsAskedForWhileTheAppIsAway() async throws {
        let (line, server, loader) = try gallery(.down)
        let viewer = Viewer(server.url.appending(path: "cover"), loader)
        let told = await eventually { viewer.wasTold >= 1 }
        XCTAssertTrue(told)
        loader.away(true)
        let before = await settled { server.requests.count }
        await loader.again()
        try await Task.sleep(for: .seconds(4))
        XCTAssertEqual(server.requests.count, before)
        line.state = .up
        loader.away(false)
        let done = await eventually { viewer.image != nil }
        XCTAssertTrue(done)
    }

    func testOnlyTheConnectionIsWaitedFor() async throws {
        let (_, server, loader) = try gallery(.up)
        let none = Viewer(server.url.appending(path: "none"), loader), broken = Viewer(server.url.appending(path: "broken"), loader)
        let lost = Viewer(FileManager.default.temporaryDirectory.appending(path: UUID().uuidString), loader)
        let done = await eventually { none.isDone && broken.isDone && lost.isDone }
        XCTAssertTrue(done)
        XCTAssertNil(none.image ?? broken.image ?? lost.image)
        XCTAssertEqual(none.wasTold + broken.wasTold + lost.wasTold, 0)
        XCTAssertEqual(server.requests.count, 2)
    }

    /// The Lock Screen, preview pictures and what's fetched ahead don't ask to be told, and are answered right away.
    func testWhoeverCantWaitIsAnswered() async throws {
        let (_, server, loader) = try gallery(.down)
        let url = server.url.appending(path: "cover"), viewer = Viewer(url, loader)
        let told = await eventually { viewer.wasTold >= 1 }
        XCTAssertTrue(told)
        let start = ContinuousClock.now
        let image = await loader.image(url)
        XCTAssertNil(image)
        XCTAssertLessThan(start.duration(to: .now), .seconds(5))
        XCTAssertFalse(viewer.isDone)
        await loader.fetch([server.url.appending(path: "ahead")], .later)
        let isAsked = await eventually { names(server).contains("ahead") }
        XCTAssertTrue(isAsked)
        try await Task.sleep(for: .seconds(2))
        XCTAssertEqual(names(server).filter { $0 == "ahead" }.count, 1)
        viewer.leave()
    }

    func testAPictureNobodyLooksAtAnyMoreIsDropped() async throws {
        let (line, server, loader) = try gallery(.down)
        let gone = Viewer(server.url.appending(path: "gone"), loader), stays = Viewer(server.url.appending(path: "stays"), loader)
        // One that was also to be fetched ahead of time isn't kept for that.
        await loader.fetch([server.url.appending(path: "gone")], .later)
        let told = await eventually { gone.wasTold > 0 && stays.wasTold > 0 }
        XCTAssertTrue(told)
        gone.leave()
        let left = await eventually { gone.isDone }
        XCTAssertTrue(left)
        let before = await settled { names(server).filter { $0 == "gone" }.count }
        line.state = .up
        let done = await eventually { stays.image != nil }
        XCTAssertTrue(done)
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(names(server).filter { $0 == "gone" }.count, before)
    }

    func testPicturesThatWaitLeaveTheirPlacesToOthers() async throws {
        let (line, server, loader) = try gallery(.down)
        let viewers = (0 ..< 30).map { Viewer(server.url.appending(path: "breaks\($0)"), loader) }
        let told = await eventually { viewers.allSatisfy { $0.wasTold > 0 } }
        XCTAssertTrue(told)
        line.state = .up
        let start = ContinuousClock.now
        let image = await loader.image(server.url.appending(path: "other"))
        XCTAssertNotNil(image)
        XCTAssertLessThan(start.duration(to: .now), .seconds(5))
        for viewer in viewers { viewer.leave() }
    }

    /// Only a few are tried at a time, and it mustn't always be the same ones.
    func testPicturesThatAlwaysBreakDontStandInForTheOthers() async throws {
        let (line, server, loader) = try gallery(.down)
        let bad = (0 ..< 3).map { Viewer(server.url.appending(path: "breaks\($0)"), loader) }
        let known = await eventually { bad.allSatisfy { $0.wasTold > 0 } }
        XCTAssertTrue(known)
        let good = (0 ..< 5).map { Viewer(server.url.appending(path: "cover\($0)"), loader) }
        let told = await eventually { good.allSatisfy { $0.wasTold > 0 } }
        XCTAssertTrue(told)
        line.state = .up
        let done = await eventually { good.allSatisfy { $0.image != nil } }
        XCTAssertTrue(done)
        for viewer in bad { viewer.leave() }
    }

    /// The connection is fine as long as everything else comes, so nothing says that it's back.
    func testAPictureThatBreaksWhileTheOthersComeIsGivenUp() async throws {
        let (_, server, loader) = try gallery(.up)
        let viewer = Viewer(server.url.appending(path: "breaks"), loader)
        for number in 0 ..< 100 where !viewer.isDone {
            let image = await loader.image(server.url.appending(path: "cover\(number)"))
            XCTAssertNotNil(image)
            try await Task.sleep(for: .milliseconds(200))
        }
        XCTAssertTrue(viewer.isDone)
        XCTAssertNil(viewer.image)
        XCTAssertGreaterThan(viewer.wasTold, 0)
        XCTAssertLessThanOrEqual(names(server).filter { $0 == "breaks" }.count, 10)
    }

    /// A title the server has no picture of gets one from elsewhere. That takes the connection to the server and another one.
    /// The first few that come have to bring the others, although the server only looked them up.
    func testAllPicturesFromElsewhereComeBackAndNotOnlyAFew() async throws {
        let line = Line(.down), data = picture(), id = UUID().uuidString
        let elsewhere = try FakeServer { _ in .data(data) }
        let list = #"{"Images":[{"Type":"Primary","Url":"\#(elsewhere.url.absoluteString)/found.png"}]}"#
        let server = try FakeServer { request in line.state == .down ? .cut(data, after: 10) : request.path.hasSuffix("RemoteImages") ? .json(list) : .data(data) }
        let client = JellyfinClient(base: server.url, token: "t", version: "10.8.10"), loader = ImageLoader(configuration: configuration)
        MissingArtwork.use(client)
        defer { MissingArtwork.use(nil) }
        // Ordinary ones wait behind them.
        let viewers = (0 ..< 10).map { Viewer(client.missingImageURL([("\($0)" + id, .primary)], width: 400), loader) } + (0 ..< 6).map { Viewer(server.url.appending(path: "cover\($0)"), loader) }
        let told = await eventually { viewers.allSatisfy { $0.wasTold > 0 } }
        XCTAssertTrue(told)
        line.state = .up
        let done = await eventually(within: 6) { viewers.allSatisfy { $0.image != nil } }
        XCTAssertTrue(done, "\(viewers.filter { $0.image != nil }.count) of 16")
    }

    func testPicturesFromElsewhereComeOnceTheConnectionIsBackToo() async throws {
        let data = picture()
        for refusal in [FakeServer.Reply.cut(data, after: 10), .status(429), .status(522)] { try await expectPictureFromElsewhere(after: refusal, data) }
    }

    private func expectPictureFromElsewhere(after refusal: FakeServer.Reply, _ data: Data) async throws {
        let line = Line(.down), other = Line(.down), id = UUID().uuidString
        let elsewhere = try FakeServer { _ in other.state == .up ? .data(data) : refusal }
        let list = #"{"Images":[{"Type":"Primary","Url":"\#(elsewhere.url.absoluteString)/found.png"}]}"#
        let server = try FakeServer { request in
            if request.path.contains("none") { return .status(404) }
            return line.state == .up ? .json(list) : refusal
        }
        let client = JellyfinClient(base: server.url, token: "t", version: "10.8.10"), loader = ImageLoader(configuration: configuration)
        MissingArtwork.use(client)
        defer { MissingArtwork.use(nil) }
        let viewer = Viewer(client.missingImageURL([(id, .primary)], width: 400), loader)
        let told = await eventually { viewer.wasTold > 0 }
        XCTAssertTrue(told)
        line.state = .up
        let found = await eventually { !elsewhere.requests.isEmpty }
        XCTAssertTrue(found)
        XCTAssertFalse(viewer.isDone)
        other.state = .up
        let done = await eventually { viewer.image != nil }
        XCTAssertTrue(done)
        let none = Viewer(client.missingImageURL([("none" + id, .primary)], width: 400), loader)
        let answered = await eventually { none.isDone }
        XCTAssertTrue(answered)
        XCTAssertEqual(none.wasTold, 0)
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

    #if os(macOS)
    func testBrowsingKeepsMetadataWithoutOpeningAnyVideo() async throws {
        let server = try signedIn()
        defer { signOut() }
        let ahead = model.prefetcher
        ahead.offer([film(1), film(2), film(3)])
        let known = await eventually { self.model.playback.isReady(for: self.film(3)).known }
        XCTAssertTrue(known)
        ahead.point(at: film(4), true)
        try await Task.sleep(for: .milliseconds(450))
        ahead.point(at: film(4), false)
        ahead.opening(film(4))
        ahead.open(film(4))
        try await Task.sleep(for: .milliseconds(450))
        ahead.close(film(4))
        try await Task.sleep(for: .seconds(1.5))
        XCTAssertNotNil(asked(server, "movie-4/PlaybackInfo"))
        XCTAssertNil(asked(server, "/stream"))
        XCTAssertFalse((1...4).contains { model.playback.isReady(for: film($0)).open })
    }

    func testHiddenWindowCancelsAHoverAndReleasesIdleVideo() async throws {
        let server = try signedIn()
        defer { signOut() }
        let ahead = model.prefetcher
        ahead.hoverPlay(film(1), true)
        let opened = await eventually { self.asked(server, "movie-1/stream") != nil }
        XCTAssertTrue(opened)
        ahead.hoverPlay(film(2), true)
        ahead.away(true)
        defer { ahead.away(false); ImageLoader.shared.away(false) }
        ahead.hoverPlay(film(3), true)
        try await Task.sleep(for: .milliseconds(350))
        XCTAssertFalse(model.playback.isReady(for: film(1)).open)
        XCTAssertNil(asked(server, "movie-2/stream"))
        XCTAssertNil(asked(server, "movie-3/stream"))
    }

    func testReleasingIdleVideoLeavesPlaybackRunning() async throws {
        let server = try signedIn()
        defer { signOut() }
        model.playback.play(film(1))
        let playing = await eventually { self.model.playback.position > 0.3 }
        XCTAssertTrue(playing)
        let position = model.playback.position
        model.prefetcher.releaseIdleVideo()
        let continued = await eventually(within: 3) { self.model.playback.position > position + 0.3 }
        XCTAssertTrue(continued)
        XCTAssertEqual(server.requests.filter { $0.path.contains("movie-1/stream") }.count, 1)
    }

    func testPassingAcrossContinueWatchingDoesNotStartPlayers() async throws {
        let server = try signedIn()
        defer { signOut() }
        for number in 1...4 {
            model.prefetcher.point(at: film(number), true, plays: true)
            try await Task.sleep(for: .milliseconds(100))
            model.prefetcher.point(at: film(number), false, plays: true)
        }
        try await Task.sleep(for: .milliseconds(350))
        XCTAssertNil(asked(server, "/stream"))
        model.prefetcher.press(film(4))
        let opens = await eventually { self.asked(server, "movie-4/stream") != nil }
        XCTAssertTrue(opens)
    }
    #endif

    func testAFilmUnderThePointerIsOpenedAndLetGo() async throws {
        let server = try signedIn()
        defer { signOut() }
        model.prefetcher.point(at: film(1), true, plays: true)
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
        #if os(macOS)
        let known = await eventually { self.model.playback.isReady(for: self.film(3)).known }
        XCTAssertTrue(known)
        model.prefetcher.hoverPlay(film(1), true)
        #endif
        let opened = await eventually { isOpen(1) && self.model.playback.isReady(for: self.film(3)).known }
        XCTAssertTrue(opened)
        XCTAssertFalse(isOpen(2))
        XCTAssertNil(asked(server, "movie-2/stream"))
        XCTAssertNil(asked(server, "Sessions/Playing"))
        model.prefetcher.open(film(4))
        #if os(macOS)
        model.prefetcher.hoverPlay(film(4), true)
        #endif
        let other = await eventually { isOpen(4) }
        XCTAssertTrue(other)
        XCTAssertFalse(isOpen(1))
        model.prefetcher.close(film(4))
        #if os(macOS)
        model.prefetcher.hoverPlay(film(1), true)
        #endif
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
        model.prefetcher.point(at: film(1), true, plays: true)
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

    /// After the network changed the address in use may be one that never answers, which would hold up everything else.
    func testPicturesWaitUntilTheServersAddressIsKnown() async throws {
        let home = Line(.up), away = Line(.down), data = picture(), id = UUID().uuidString, user = user
        func server(_ line: Line) throws -> FakeServer {
            try FakeServer { request in
                if line.state == .down || request.path.contains("cover") { return .cut(data, after: 10) }
                return .json(request.path == "/System/Info/Public" ? #"{"Id":"\#(id)","Version":"12.4.0"}"# : #"{"Id":"\#(user)","Name":"Test","Items":[]}"#)
            }
        }
        let first = try server(home), second = try server(away)
        func covers() -> Int { names(first).filter { $0 == "cover" }.count }
        let defaults = UserDefaults(suiteName: "tests.ahead")!
        defaults.removePersistentDomain(forName: "tests.ahead")
        model = AppModel(defaults: defaults)
        // So that it doesn't find a real Seerr on this computer.
        model.requests.port = 9
        defer { signOut() }
        let result = try JSONDecoder.jellyfin.decode(AuthResult.self, from: Data(#"{"AccessToken":"t","User":{"Id":"\#(user)","Name":"Test"}}"#.utf8))
        model.accounts.add(result, info: try JSONDecoder.jellyfin.decode(PublicInfo.self, from: Data(#"{"Id":"\#(id)","Version":"12.4.0"}"#.utf8)), url: first.url, others: [second.url])
        // The app looks at the network as it starts too.
        let started = await eventually { !self.names(first).filter { $0 == "Users/Me" }.isEmpty }
        XCTAssertTrue(started)
        // The app these tests run in has a model of its own, which asks again at once when the network really changes. What's seen then says nothing about this one.
        let changes = OSAllocatedUnfairLock(initialState: 0), network = NWPathMonitor()
        network.pathUpdateHandler = { _ in changes.withLock { $0 += 1 } }
        network.start(queue: .main)
        defer { network.cancel() }
        try await Task.sleep(for: .seconds(2))
        var known = changes.withLock { $0 }
        let viewer = Viewer(first.url.appending(path: "cover"), .shared)
        defer { viewer.leave() }
        // After the second try the next one is 4 seconds away.
        let tried = await eventually { covers() >= 3 }
        XCTAssertTrue(tried)
        let before = first.requests.count
        model.prefetcher.away(true)
        model.prefetcher.away(false)
        model.returned()
        let asked = await eventually(within: 3.5) { covers() >= 4 }
        XCTAssertTrue(asked)
        let since = names(first).dropFirst(before)
        if known == changes.withLock({ $0 }) { XCTAssertLessThan(try XCTUnwrap(since.firstIndex(of: "System/Info/Public")), try XCTUnwrap(since.firstIndex(of: "cover"))) }
        known = changes.withLock { $0 }
        // Twice more, and then the server is only reached at its other address.
        let again = await eventually { covers() >= 6 }
        XCTAssertTrue(again)
        let count = covers()
        home.state = .down
        away.state = .up
        model.prefetcher.away(true)
        model.prefetcher.away(false)
        model.returned()
        let moved = await eventually { self.model.client?.base == second.url }
        XCTAssertTrue(moved)
        try await Task.sleep(for: .milliseconds(200))
        if known == changes.withLock({ $0 }) { XCTAssertEqual(covers(), count) }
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
