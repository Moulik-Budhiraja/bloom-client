import Synchronization
import XCTest
@testable import Bloom

@MainActor
final class DownloadTests: XCTestCase {
    private var folder: URL!

    override func setUp() async throws { folder = FileManager.default.temporaryDirectory.appending(path: "bloom-tests-" + UUID().uuidString) }
    override func tearDown() async throws { try? FileManager.default.removeItem(at: folder) }

    private func server(lastPlayed: String? = nil) throws -> FakeServer {
        try FakeServer { request in
            if request.path.hasSuffix("/Download") { return .data(Data(repeating: 7, count: 5000)) }
            if request.path.hasPrefix("/Sessions") { return .json("") }
            if request.path.contains("/Images/") { return .status(404) }
            guard let id = request.path.split(separator: "/").last else { return .status(404) }
            let number = id.last?.wholeNumberValue ?? 0
            let played = lastPlayed.map { #","LastPlayedDate":"\#($0)""# } ?? ""
            return .json(#"{"Id":"\#(id)","Name":"\#(id)","Type":"Episode","SeriesId":"show","ParentIndexNumber":1,"IndexNumber":\#(number),"RunTimeTicks":600000000,"MediaSources":[{"Id":"\#(id)","Container":"mkv","Size":5000}],"UserData":{"PlaybackPositionTicks":0\#(played)}}"#)
        }
    }

    private func client(_ server: FakeServer, _ user: String) -> JellyfinClient { JellyfinClient(base: server.url, token: "t", userID: user, version: "12.4.0") }

    private func ready(_ downloads: Downloads, _ ids: [String]) async -> Bool { await eventually { ids.allSatisfy { downloads.file(for: $0) != nil } } }

    /// Two servers can give the same file the same id.
    func testEachAccountHasItsOwnDownloads() async throws {
        let server = try server(), downloads = Downloads(folder: folder)
        downloads.account = "one"
        downloads.add([Item(id: "e1")], client: client(server, "11111111"))
        let first = await ready(downloads, ["e1"])
        XCTAssertTrue(first)
        downloads.account = "two"
        XCTAssertNil(downloads.entry(for: "e1"))
        XCTAssertEqual(downloads.totalBytes, 0)
        downloads.add([Item(id: "e1")], client: client(server, "22222222"))
        let second = await ready(downloads, ["e1"])
        XCTAssertTrue(second)
        downloads.remove(item: "e1")
        downloads.account = "one"
        XCTAssertNotNil(downloads.file(for: "e1"), "removing one account's copy must leave the other's")
        // And they're still there the next time the app opens.
        let reopened = Downloads(folder: folder)
        reopened.account = "one"
        XCTAssertEqual(reopened.entries.map(\.item.id), ["e1"])
        XCTAssertEqual(reopened.totalBytes, 5000)
    }

    func testOfflineEpisodesFollowEachOther() async throws {
        let server = try server(), downloads = Downloads(folder: folder)
        downloads.account = "one"
        downloads.add([Item(id: "e3"), Item(id: "e1"), Item(id: "e2")], client: client(server, "11111111"))
        let done = await ready(downloads, ["e1", "e2", "e3"])
        XCTAssertTrue(done)
        let item = try XCTUnwrap(downloads.entry(for: "e2")?.item)
        XCTAssertEqual(downloads.companions(of: item).map(\.id), ["e1", "e2", "e3"])
        XCTAssertTrue(downloads.companions(of: Item(id: "other", type: "Episode")).isEmpty)
    }

    func testThePlaceIsSentOnceTheServerIsBack() async throws {
        let server = try server(lastPlayed: "2020-01-01T00:00:00Z"), downloads = Downloads(folder: folder), client = client(server, "11111111")
        downloads.account = "one"
        downloads.add([Item(id: "e1")], client: client)
        _ = await ready(downloads, ["e1"])
        downloads.keepPlace(25, of: "e1", isFinished: false)
        await downloads.sendPlaces(to: client)
        XCTAssertEqual(server.requests(to: "/Sessions/Playing/Stopped").map { $0.json["PositionTicks"] as? Int64 }, [250_000_000])
        XCTAssertNil(downloads.entry(for: "e1")?.place)
        await downloads.sendPlaces(to: client)
        XCTAssertEqual(server.requests(to: "/Sessions/Playing/Stopped").count, 1)
    }

    func testAPlaceFromElsewhereWinsWhenItIsNewer() async throws {
        let server = try server(lastPlayed: "2099-01-01T00:00:00Z"), downloads = Downloads(folder: folder), client = client(server, "11111111")
        downloads.account = "one"
        downloads.add([Item(id: "e1")], client: client)
        _ = await ready(downloads, ["e1"])
        downloads.keepPlace(25, of: "e1", isFinished: false)
        await downloads.sendPlaces(to: client)
        XCTAssertTrue(server.requests(to: "/Sessions/Playing/Stopped").isEmpty)
        XCTAssertNil(downloads.entry(for: "e1")?.place)
    }

    /// Settings saved by an older version keep their values when new ones are added.
    func testOldSettingsSurviveNewOnes() throws {
        let saved = try JSONDecoder().decode(Settings.self, from: Data(#"{"skipForward":45,"somethingRemoved":true}"#.utf8))
        XCTAssertEqual(saved.skipForward, 45)
        XCTAssertEqual(saved.skipBack, Settings().skipBack)
    }

    /// A connection that breaks in the middle goes on by itself, from where it was.
    func testABrokenDownloadGoesOn() async throws {
        let body = Data((0 ..< 4_000_000).map { UInt8(truncatingIfNeeded: $0 / 7) }), wasBroken = Mutex(false)
        let server = try FakeServer { request in
            guard request.path.hasSuffix("/Download") else { return .json(#"{"Id":"e1","Name":"e1","Type":"Movie","MediaSources":[{"Id":"e1","Container":"mkv","Size":4000000}]}"#) }
            let isFirst = wasBroken.withLock { broken in defer { broken = true }; return !broken }
            return .file(body, breaksAt: isFirst ? 1_500_000 : nil)
        }
        let downloads = Downloads(folder: folder)
        downloads.waits = [0.5, 0.5]
        downloads.account = "one"
        downloads.add([Item(id: "e1")], client: client(server, "11111111"))
        let done = await ready(downloads, ["e1"])
        XCTAssertTrue(done)
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(downloads.file(for: "e1"))), body)
        XCTAssertNotNil(server.requests(to: "/Items/e1/Download").last?.range, "only the rest should be asked for")
    }

    /// Leaving home takes the address there away, or a quicker one turns up. The file goes on over the new one, from where it was.
    func testADownloadGoesOnOverAnotherAddress() async throws {
        let body = Data((0 ..< 4_000_000).map { UInt8(truncatingIfNeeded: $0 / 7) })
        func server(stuck: Bool) throws -> FakeServer {
            try FakeServer { request in
                guard request.path.hasSuffix("/Download") else { return .json(#"{"Id":"e1","Name":"e1","Type":"Movie","MediaSources":[{"Id":"e1","Container":"mkv","Size":4000000}]}"#) }
                return stuck ? .stuck(body, after: 1_500_000) : .file(body, breaksAt: nil)
            }
        }
        let home = try server(stuck: true), away = try server(stuck: false), downloads = Downloads(folder: folder)
        downloads.account = "one"
        downloads.add([Item(id: "e1")], client: client(home, "11111111"))
        // How far it got isn't always told when nothing more comes. What the other address is asked for shows it.
        let hasBegun = await eventually { home.requests(to: "/Items/e1/Download").count == 1 }
        XCTAssertTrue(hasBegun)
        try await Task.sleep(for: .milliseconds(500))
        // The other address can have a path of its own.
        let other = JellyfinClient(base: away.url.appending(path: "jellyfin"), token: "t", userID: "11111111", version: "12.4.0")
        downloads.connect(other)
        downloads.connect(other)
        let done = await ready(downloads, ["e1"])
        XCTAssertTrue(done)
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(downloads.file(for: "e1"))), body)
        XCTAssertEqual(away.requests(to: "/jellyfin/Items/e1/Download").count, 1)
        XCTAssertNotNil(away.requests(to: "/jellyfin/Items/e1/Download").last?.range, "only the rest should be asked for")
        XCTAssertEqual(home.requests(to: "/Items/e1/Download").count, 1)
    }

    /// The connection can be gone before the new address is known.
    func testABrokenDownloadGoesOnOverAnotherAddress() async throws {
        let body = Data((0 ..< 4_000_000).map { UInt8(truncatingIfNeeded: $0 / 7) })
        func server(breaksAt: Int?) throws -> FakeServer {
            try FakeServer { request in
                guard request.path.hasSuffix("/Download") else { return .json(#"{"Id":"e1","Name":"e1","Type":"Movie","MediaSources":[{"Id":"e1","Container":"mkv","Size":4000000}]}"#) }
                return .file(body, breaksAt: breaksAt)
            }
        }
        let home = try server(breaksAt: 1_500_000), away = try server(breaksAt: nil), downloads = Downloads(folder: folder)
        downloads.waits = [1.5]
        downloads.account = "one"
        downloads.add([Item(id: "e1")], client: client(home, "11111111"))
        // How far it got isn't always told when it breaks off this fast. What the other address is asked for shows it.
        let isBroken = await eventually { home.requests(to: "/Items/e1/Download").count == 1 }
        XCTAssertTrue(isBroken)
        try await Task.sleep(for: .milliseconds(500))
        downloads.connect(client(away, "11111111"))
        let done = await ready(downloads, ["e1"])
        XCTAssertTrue(done)
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(downloads.file(for: "e1"))), body)
        XCTAssertNotNil(away.requests(to: "/Items/e1/Download").last?.range)
        XCTAssertEqual(home.requests(to: "/Items/e1/Download").count, 1)
    }

    /// What was added without a connection starts once there is one.
    func testDownloadsWaitForTheServer() async throws {
        let downloads = Downloads(folder: folder), nowhere = JellyfinClient(base: URL(string: "http://127.0.0.1:9")!, token: "t", userID: "11111111", version: "12.4.0")
        downloads.account = "one"
        downloads.add([Item(id: "e1"), Item(id: "e2")], client: nowhere)
        let failed = await eventually { downloads.entries.count == 2 && downloads.entries.allSatisfy { $0.failed != nil } }
        XCTAssertTrue(failed)
        let server = try server()
        downloads.connect(client(server, "11111111"))
        let done = await ready(downloads, ["e1", "e2"])
        XCTAssertTrue(done)
    }

    /// Removing one that hasn't been looked up yet leaves everything else alone.
    func testRemovingBeforeItStarts() async throws {
        let server = try server(), downloads = Downloads(folder: folder)
        downloads.account = "one"
        downloads.add([Item(id: "e1")], client: client(server, "11111111"))
        _ = await ready(downloads, ["e1"])
        downloads.add([Item(id: "e2")], client: client(server, "11111111"))
        downloads.remove(item: "e2")
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertNotNil(downloads.file(for: "e1"))
        XCTAssertNil(downloads.entry(for: "e2"))
    }

    func testTheWholeLineTakenTogether() async throws {
        let server = try server(), downloads = Downloads(folder: folder)
        downloads.account = "one"
        XCTAssertNil(downloads.overview)
        downloads.add([Item(id: "e1"), Item(id: "e2")], client: client(server, "11111111"))
        XCTAssertEqual(downloads.overview?.count, 2)
        XCTAssertEqual(downloads.overview?.isOver, false)
        _ = await ready(downloads, ["e1", "e2"])
        XCTAssertEqual(downloads.overview?.done, 2)
        XCTAssertEqual(downloads.overview?.isOver, true)
        XCTAssertEqual(downloads.overview?.share, 1)
        // The next one starts a new line.
        downloads.add([Item(id: "e3")], client: client(server, "11111111"))
        XCTAssertEqual(downloads.overview?.count, 1)
        _ = await ready(downloads, ["e3"])
    }

    func testNamesForSeveral() {
        func episode(_ show: String) -> Item { var item = Item(id: UUID().uuidString, type: "Episode"); item.seriesName = show; return item }
        func movie(_ name: String) -> Item { var item = Item(id: name, type: "Movie"); item.name = name; return item }
        XCTAssertEqual(Downloads.name([episode("Andor")]), "Andor")
        XCTAssertEqual(Downloads.name([episode("Andor"), episode("Andor")]), "Andor")
        XCTAssertEqual(Downloads.name([episode("Andor"), episode("Severance")]), "2 downloads")
        XCTAssertEqual(Downloads.name([movie("Dune")]), "Dune")
        XCTAssertEqual(Downloads.name([movie("Dune"), movie("Her")]), "2 movies")
    }

    func testPace() throws {
        var pace = Downloads.Pace()
        let start = Date()
        XCTAssertNil(pace.perSecond)
        for second in 0 ... 40 { pace.add(1000, at: start + Double(second)) }
        XCTAssertEqual(try XCTUnwrap(pace.perSecond), 1000, accuracy: 1)
        XCTAssertNotNil(pace.perSecond(at: start + 43))
        XCTAssertNil(pace.perSecond(at: start + 60), "It stands still")
    }

    func testSpeedInWords() {
        XCTAssertEqual(Format.speed(0), "1 KB/s")
        XCTAssertEqual(Format.speed(840_000), "840 KB/s")
        XCTAssertEqual(Format.speed(999_700), "1.0 MB/s")
        XCTAssertEqual(Format.speed(4_560_000), "4.6 MB/s")
        XCTAssertEqual(Format.speed(112_400_000), "112 MB/s")
    }

    /// A big file takes a while to get to the first percent, and isn't waiting meanwhile.
    func testTheFirstBitOfADownloadShows() async throws {
        let body = Data(count: 80_000_000)
        let server = try FakeServer { request in
            guard request.path.hasSuffix("/Download") else { return .json(#"{"Id":"e1","Name":"e1","Type":"Movie","MediaSources":[{"Id":"e1","Container":"mkv","Size":80000000}]}"#) }
            return .stuck(body, after: 300_000)
        }
        let downloads = Downloads(folder: folder)
        downloads.account = "one"
        downloads.add([Item(id: "e1")], client: client(server, "11111111"))
        let shows = await eventually { (downloads.progress(for: "e1") ?? 0) > 0 }
        XCTAssertTrue(shows)
        downloads.remove(item: "e1")
    }

    /// Each one on its own, and gone once it's here.
    func testTheSpeedOfADownload() async throws {
        let server = try server(), downloads = Downloads(folder: folder)
        downloads.account = "one"
        downloads.add([Item(id: "e1")], client: client(server, "11111111"))
        let done = await ready(downloads, ["e1"])
        XCTAssertTrue(done)
        XCTAssertNil(try downloads.speed(of: XCTUnwrap(downloads.entry(for: "e1"))))
    }

    #if os(iOS)
    /// The bar runs by itself, so it's only corrected when it's wrong.
    func testTheLockScreenIsToldOnlyWhatItNeeds() {
        let now = Date()
        func overview(_ share: Double, _ left: Double?, done: Int = 0) -> Downloads.Overview { .init(title: "Dune", done: done, count: 2, failed: 0, share: share, left: left, isOver: false, isVideo: true) }
        let first = DownloadActivity.state(overview(0.5, 100), now: now)
        XCTAssertEqual(try XCTUnwrap(first.began).timeIntervalSince(now), -100, accuracy: 0.01)
        XCTAssertEqual(try XCTUnwrap(first.ends).timeIntervalSince(now), 100, accuracy: 0.01)
        XCTAssertFalse(DownloadActivity.isWorthSending(DownloadActivity.state(overview(0.55, 90), now: now + 10), after: first, now: now + 10))
        XCTAssertTrue(DownloadActivity.isWorthSending(DownloadActivity.state(overview(0.52, 180), now: now + 10), after: first, now: now + 10))
        XCTAssertTrue(DownloadActivity.isWorthSending(DownloadActivity.state(overview(0.55, 90, done: 1), now: now + 10), after: first, now: now + 10))
        XCTAssertNil(DownloadActivity.state(overview(0.1, nil), now: now).ends)
    }
    #endif
}
