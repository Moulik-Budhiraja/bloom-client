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

    private func ready(_ downloads: Downloads, _ ids: [String], within seconds: Double = 10) async -> Bool { await eventually(within: seconds) { ids.allSatisfy { downloads.file(for: $0) != nil } } }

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

    /// A film that comes in 400 pieces, one every few milliseconds. The system tells of every 64 KB or so.
    private func slowServer(_ body: Data, saysLength: Bool = true, stopsAfter: Int? = nil) throws -> FakeServer {
        try FakeServer { request in
            guard request.path.hasSuffix("/Download") else { return .json(#"{"Id":"e1","Name":"e1","Type":"Movie","MediaSources":[{"Id":"e1","Container":"mkv","Size":\#(body.count)}]}"#) }
            return .pieces(body, of: body.count / 400, every: stopsAfter == nil ? 0.004 : 0.03, saysLength: saysLength, stopsAfter: stopsAfter)
        }
    }

    /// Everything that's told goes through the whole list, so it isn't told for every piece. The first bit and the end always are.
    func testPiecesAreToldAFewTimesASecond() async throws {
        let body = Data((0 ..< 16_000_000).map { UInt8(truncatingIfNeeded: $0 / 7) }), server = try slowServer(body), downloads = Downloads(folder: folder)
        downloads.account = "one"
        var told = 0, steps: [Double] = []
        downloads.onChange = {
            told += 1
            if let share = downloads.progress(for: "e1"), share > 0, share != steps.last { steps.append(share) }
        }
        let start = Date()
        downloads.add([Item(id: "e1")], client: client(server, "11111111"))
        let done = await ready(downloads, ["e1"], within: 30)
        XCTAssertTrue(done)
        XCTAssertLessThan(Double(told), 15 + 5 * Date().timeIntervalSince(start), "400 pieces came in")
        XCTAssertLessThan(try XCTUnwrap(steps.first), 0.2, "the first bit shows at once")
        XCTAssertEqual(steps.last, 1, "the end is told")
        XCTAssertGreaterThan(steps.count, 3)
        XCTAssertEqual(steps, steps.sorted())
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(downloads.file(for: "e1"))), body)
        // What came in last would have been shown by now.
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertNil(downloads.progress(for: "e1"))
        XCTAssertFalse(downloads.isComing("e1"))
    }

    /// What's missing at the end can be less than what's worth showing.
    func testTheEndIsToldHoweverLittleIsMissing() async throws {
        // The last 2 KB come once the rest shows. The system tells of every 64 KB or so, which is less than half a percent of this.
        let body = Data(count: 40_000_000), downloads = Downloads(folder: folder)
        let server = try FakeServer { request in
            guard request.path.hasSuffix("/Download") else { return .json(#"{"Id":"e1","Name":"e1","Type":"Movie","MediaSources":[{"Id":"e1","Container":"mkv","Size":40000000}]}"#) }
            return .pieces(body, of: 39_998_000, every: 1)
        }
        downloads.account = "one"
        var steps: [Double] = []
        downloads.onChange = { if let share = downloads.progress(for: "e1"), share != steps.last { steps.append(share) } }
        downloads.add([Item(id: "e1")], client: client(server, "11111111"))
        let done = await ready(downloads, ["e1"])
        XCTAssertTrue(done)
        XCTAssertEqual(steps.last, 1)
    }

    /// Some servers don't say how long a file is. What's known about the title does.
    func testADownloadOfUnknownLengthMoves() async throws {
        let body = Data(count: 16_000_000), server = try slowServer(body, saysLength: false), downloads = Downloads(folder: folder)
        downloads.account = "one"
        var steps: [Double] = []
        downloads.onChange = { if let share = downloads.progress(for: "e1"), share > 0, share != steps.last { steps.append(share) } }
        downloads.add([Item(id: "e1")], client: client(server, "11111111"))
        let done = await ready(downloads, ["e1"], within: 30)
        XCTAssertTrue(done)
        XCTAssertLessThan(try XCTUnwrap(steps.first), 0.2)
        XCTAssertGreaterThan(steps.count, 3)
        XCTAssertEqual(downloads.totalBytes, 16_000_000)
    }

    /// The pace and what's left go by every piece, also by those that weren't told.
    func testEveryPieceCounts() async throws {
        let body = Data(count: 32_000_000), server = try slowServer(body, stopsAfter: 200), downloads = Downloads(folder: folder)
        downloads.account = "one"
        let start = Date()
        downloads.add([Item(id: "e1")], client: client(server, "11111111"))
        func speed() -> (bytes: Double, left: Double?)? { downloads.entry(for: "e1").flatMap { downloads.speed(of: $0) } }
        // Half of it is still to come once the server stops.
        let isHalf = await eventually(within: 30) { speed().flatMap { now in now.left.map { abs($0 * now.bytes - 16_000_000) < 1 } } ?? false }
        XCTAssertTrue(isHalf)
        XCTAssertGreaterThan(try XCTUnwrap(speed()).bytes, 0.5 * 16_000_000 / Date().timeIntervalSince(start))
        let shows = await eventually(within: 1) { abs((downloads.progress(for: "e1") ?? 0) - 0.5) < 0.006 }
        XCTAssertTrue(shows, "nothing more comes in, and what did is shown")
        downloads.remove(item: "e1")
    }

    /// The card on the Lock Screen looks at how it goes only when it's told.
    func testTheCardHearsHowItGoes() async throws {
        let server = try slowServer(Data(count: 16_000_000), stopsAfter: 200), downloads = Downloads(folder: folder)
        downloads.account = "one"
        var card: Downloads.Overview?
        downloads.onChange = { card = downloads.overview }
        downloads.add([Item(id: "e1")], client: client(server, "11111111"))
        let hasBegun = await eventually(within: 30) { (card?.share ?? 0) > 0 }
        XCTAssertTrue(hasBegun)
        let hasPace = await eventually(within: 30) { card?.speed != nil && card?.left != nil }
        XCTAssertTrue(hasPace)
        // The server stops halfway, and nothing is told after that.
        let isHalf = await eventually(within: 30) { abs((card?.share ?? 0) - 0.5) < 0.006 }
        XCTAssertTrue(isHalf)
        downloads.remove(item: "e1")
        XCTAssertNil(card)
    }

    func testRemovingWhileItComesIn() async throws {
        let body = Data(count: 16_000_000), server = try slowServer(body), downloads = Downloads(folder: folder)
        downloads.account = "one"
        for _ in 0 ..< 2 {
            downloads.add([Item(id: "e1")], client: client(server, "11111111"))
            let hasBegun = await eventually { (downloads.progress(for: "e1") ?? 0) > 0 }
            XCTAssertTrue(hasBegun)
            XCTAssertTrue(downloads.isComing("e1"))
            downloads.remove(item: "e1")
            try await Task.sleep(for: .milliseconds(200))
            XCTAssertFalse(downloads.isComing("e1"))
            XCTAssertNil(downloads.overview)
            XCTAssertEqual(try saved(), [])
        }
        downloads.add([Item(id: "e1")], client: client(server, "11111111"))
        let done = await ready(downloads, ["e1"], within: 30)
        XCTAssertTrue(done)
        XCTAssertEqual(downloads.totalBytes, 16_000_000)
    }

    /// All cards on the screen ask, so they aren't asked again because of anything else.
    func testCardsAskAgainOnlyWhenOneStartsOrEnds() async throws {
        let server = try server(), downloads = Downloads(folder: folder), client = client(server, "11111111")
        downloads.add([Item(id: "e0")], client: client)
        downloads.account = "one"
        XCTAssertTrue(downloads.isComing("e0"), "one from before there were accounts is everyone's")
        downloads.remove(item: "e0")
        XCTAssertFalse(downloads.isComing("e0"))
        downloads.add([Item(id: "e1"), Item(id: "e2")], client: client)
        XCTAssertTrue(downloads.isComing("e2"))
        downloads.account = "two"
        XCTAssertFalse(downloads.isComing("e2"))
        downloads.account = "one"
        let done = await ready(downloads, ["e1", "e2"])
        XCTAssertTrue(done)
        XCTAssertFalse(downloads.isComing("e2"))

        let asked = Mutex(0)
        withObservationTracking { _ = downloads.isComing("e2") } onChange: { asked.withLock { $0 += 1 } }
        downloads.keepPlace(25, of: "e1", isFinished: false)
        XCTAssertEqual(asked.withLock { $0 }, 0)
        downloads.add([Item(id: "e3")], client: client)
        XCTAssertEqual(asked.withLock { $0 }, 1)
        XCTAssertTrue(downloads.isComing("e3"))
        downloads.remove(item: "e3")
    }

    /// Nor because of how far another one is.
    func testCardsAreLeftAloneWhileOneComesIn() async throws {
        let server = try server(), slow = try slowServer(Data(count: 16_000_000), stopsAfter: 399), downloads = Downloads(folder: folder)
        downloads.account = "one"
        downloads.add([Item(id: "e2")], client: client(server, "11111111"))
        let isReady = await ready(downloads, ["e2"])
        XCTAssertTrue(isReady)
        downloads.add([Item(id: "e1")], client: client(slow, "11111111"))
        let hasBegun = await eventually { (downloads.progress(for: "e1") ?? 0) > 0 }
        XCTAssertTrue(hasBegun)

        let asked = Mutex(0), before = downloads.progress(for: "e1") ?? 0
        withObservationTracking { XCTAssertFalse(downloads.isComing("e2")) } onChange: { asked.withLock { $0 += 1 } }
        downloads.keepPlace(25, of: "e2", isFinished: false)
        let goesOn = await eventually { (downloads.progress(for: "e1") ?? 0) > before + 0.1 }
        XCTAssertTrue(goesOn)
        XCTAssertEqual(asked.withLock { $0 }, 0)
        downloads.remove(item: "e1")
        XCTAssertEqual(asked.withLock { $0 }, 1)
    }

    // MARK: The list in the file

    /// What the app would find if it were opened now.
    private func saved() throws -> [Downloads.Entry] { try JSONDecoder().decode([Downloads.Entry].self, from: Data(contentsOf: folder.appending(path: "downloads.json"))) }

    /// Only what's different is put into JSON again, and nothing may be missed.
    func testTheFileHoldsEveryChange() async throws {
        let server = try server(lastPlayed: "2020-01-01T00:00:00Z"), downloads = Downloads(folder: folder), one = client(server, "11111111")
        func check(_ line: UInt = #line) throws {
            var all: [String: Downloads.Entry] = [:]
            for account in ["one", "two"] { downloads.account = account; for entry in downloads.entries { all[entry.id] = entry } }
            downloads.account = "one"
            let saved = try saved()
            XCTAssertEqual(Dictionary(uniqueKeysWithValues: saved.map { ($0.id, $0) }), all, line: line)
        }
        downloads.account = "two"
        downloads.add([Item(id: "e1"), Item(id: "e2")], client: client(server, "22222222"))
        try check()
        downloads.account = "two"
        _ = await ready(downloads, ["e1", "e2"])
        downloads.account = "one"
        downloads.add([Item(id: "e1"), Item(id: "e2"), Item(id: "e3")], client: one)
        _ = await ready(downloads, ["e1", "e2", "e3"])
        let hasAll = await eventually { downloads.entries.allSatisfy { $0.lacksExtras != true } }
        XCTAssertTrue(hasAll)
        try check()
        for second in 1 ... 3 {
            let encoded = downloads.encoded
            downloads.keepPlace(Double(second), of: "e\(second)", isFinished: second == 2)
            XCTAssertEqual(downloads.encoded, encoded + 1, "the other four are as they were")
            try check()
            XCTAssertEqual(try saved().filter { $0.place != nil }.count, second)
        }
        await downloads.sendPlaces(to: one)
        try check()
        XCTAssertTrue(try saved().allSatisfy { $0.place == nil })
        downloads.remove(item: "e2")
        try check()
        XCTAssertEqual(try saved().count, 4)
        // The same title again, in the state it was in at first.
        downloads.add([Item(id: "e2")], client: one)
        try check()
        _ = await ready(downloads, ["e2"])
        try check()
    }

    /// Older versions write the list in one go. Each reads what the other wrote.
    func testTheFileStaysAsItWas() throws {
        let old: [Downloads.Entry] = (1 ... 3).map { number in
            var item = Item(id: "e\(number)", name: "Épisode \"\(number)\" / 你好", type: "Episode"), entry: Downloads.Entry
            item.communityRating = 7.3
            item.people = [Person(id: "p", name: "Ada", type: "Actor")]
            entry = Downloads.Entry(item: item, fileName: "11111111-e\(number).mkv", bytes: 5_000_000_000, isComplete: true, account: "one", subtitles: [2: "a.srt", 11: "b.srt"], batch: .now)
            entry.size = number == 3 ? .hd : nil
            return entry
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: "downloads.json")
        try JSONEncoder().encode(old).write(to: file)
        let downloads = Downloads(folder: folder)
        downloads.account = "one"
        XCTAssertEqual(downloads.entries, old)
        func check() throws { XCTAssertEqual(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? NSArray, try JSONSerialization.jsonObject(with: JSONEncoder().encode(downloads.entries)) as? NSArray) }
        downloads.keepPlace(12.5, of: "e2", isFinished: false)
        try check()
        XCTAssertNotNil(try saved()[1].place)
        for entry in old { downloads.remove(entry); try check() }
        XCTAssertEqual(try saved(), [])
    }

    /// With a full disk the old list stays, and the next time there's room everything is in it.
    func testWhatCouldNotBeWrittenIsMadeUpFor() async throws {
        let server = try server(), downloads = Downloads(folder: folder)
        downloads.account = "one"
        downloads.add([Item(id: "e1"), Item(id: "e2")], client: client(server, "11111111"))
        _ = await ready(downloads, ["e1", "e2"])
        _ = await eventually { downloads.entries.allSatisfy { $0.lacksExtras != true } }
        let file = folder.appending(path: "downloads.json")
        // Nothing can be put in the place of a folder that holds something.
        try FileManager.default.removeItem(at: file)
        try FileManager.default.createDirectory(at: file.appending(path: "full"), withIntermediateDirectories: true)
        downloads.keepPlace(25, of: "e1", isFinished: false)
        XCTAssertThrowsError(try saved())
        try FileManager.default.removeItem(at: file)
        downloads.keepPlace(30, of: "e2", isFinished: false)
        XCTAssertEqual(try saved(), downloads.entries)
        XCTAssertEqual(try saved().compactMap { $0.place?.seconds }, [25, 30])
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
