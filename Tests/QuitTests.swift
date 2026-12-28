import Synchronization
import XCTest
@testable import Bloom

/// What's on its way when the app is quit goes on from there the next time.
@MainActor
final class QuitTests: XCTestCase {
    private var folder: URL!
    nonisolated private static let bytes = Data((0 ..< 4_000_100).map { UInt8(truncatingIfNeeded: $0 / 7) })
    /// Each has other bytes, so that a part of the wrong one would show.
    nonisolated private static func film(_ id: String = "e1") -> Data { let start = 7 * (Int(id.dropFirst()) ?? 0); return Data(bytes[start ..< start + 4_000_000]) }
    /// What a server says of a film and what it sends, for /Items/{id} and /Items/{id}/Download.
    nonisolated private static func answer(_ request: FakeServer.Request, _ download: ((String) -> FakeServer.Reply)? = nil) -> FakeServer.Reply {
        let words = request.path.split(separator: "/").map(String.init)
        guard let id = words.first(where: { $0.hasPrefix("e") }) else { return .status(404) }
        return words.last == "Download" ? download?(id) ?? .file(film(id), breaksAt: nil) : .json(#"{"Id":"\#(id)","Name":"\#(id)","Type":"Movie","MediaSources":[{"Id":"\#(id)","Container":"mkv","Size":4000000}]}"#)
    }

    override func setUp() async throws { folder = FileManager.default.temporaryDirectory.appending(path: "bloom-tests-" + UUID().uuidString) }
    override func tearDown() async throws { try? FileManager.default.removeItem(at: folder) }

    /// The first files anyone asks for stop after 3.2 of their 4 MB, with the connection still there. Whatever is asked for later comes whole.
    private func server(stopping first: Int = 1, rest: @escaping @Sendable (FakeServer.Request) -> FakeServer.Reply? = { _ in nil }) throws -> FakeServer {
        let count = Mutex(0)
        return try FakeServer { request in
            Self.answer(request) { id in
                if count.withLock({ $0 += 1; return $0 }) <= first, request.range == nil { return .stuck(Self.film(id), after: 3_200_000) }
                return rest(request) ?? .file(Self.film(id), breaksAt: nil)
            }
        }
    }

    private func client(_ server: FakeServer, token: String = "t") -> JellyfinClient { JellyfinClient(base: server.url, token: token, userID: "11111111", version: "12.4.0") }

    /// The app opens, with what the last start left in the folder.
    private func open(_ server: FakeServer? = nil) -> Downloads {
        let downloads = Downloads(folder: folder)
        downloads.waits = [0.3, 0.3]
        downloads.account = "one"
        if let server { downloads.connect(client(server)) }
        return downloads
    }

    /// Starts them and waits until all that the server sends of the first two has arrived.
    private func begin(_ ids: [String], _ server: FakeServer) async -> Downloads {
        let downloads = open()
        downloads.add(ids.map { Item(id: $0) }, client: client(server))
        let hasBegun = await eventually { downloads.tasks.count == min(2, ids.count) && downloads.tasks.values.allSatisfy { $0.countOfBytesReceived == 3_200_000 } && downloads.entries.allSatisfy { !$0.fileName.isEmpty } }
        XCTAssertTrue(hasBegun)
        return downloads
    }

    private func comes(_ downloads: Downloads, _ ids: [String] = ["e1"]) async throws {
        let done = await eventually { ids.allSatisfy { downloads.file(for: $0) != nil } }
        XCTAssertTrue(done, downloads.entries.compactMap(\.failed).joined(separator: ", "))
        for id in ids { XCTAssertEqual(try Data(contentsOf: XCTUnwrap(downloads.file(for: id))), Self.film(id)) }
    }

    /// Which part of a file was asked for, each time.
    private func asked(_ server: FakeServer, _ id: String = "e1") -> [String] { server.requests(to: "/Items/\(id)/Download").map { $0.range ?? "all" } }
    private func files(_ end: String) -> [URL] { ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []).filter { $0.path.hasSuffix(end) } }
    private var kept: Int { files(".rest").count }
    /// Where the system has its copy, by what's written down about it.
    private func systemsCopy() throws -> URL {
        let rest = try PropertyListSerialization.propertyList(from: Data(contentsOf: XCTUnwrap(files(".rest").first)), format: nil) as? [String: Any]
        let name = try XCTUnwrap((rest?["$objects"] as? [Any])?.compactMap { $0 as? String }.first { $0.hasPrefix("CFNetworkDownload_") })
        return FileManager.default.temporaryDirectory.appending(path: name)
    }
    private func isThere(_ file: URL) -> Bool { FileManager.default.fileExists(atPath: file.path) }
    /// The connection breaks, and it's tried again after so many seconds.
    private func breaks(_ downloads: Downloads, waits: [Double]) async {
        downloads.waits = waits
        downloads.tasks.values.forEach { $0.cancel { _ in } }
        let hasStopped = await eventually { kept == 1 }
        XCTAssertTrue(hasStopped)
    }

    func testNothingIsFetchedTwice() async throws {
        let server = try server()
        await begin(["e1"], server).close()
        XCTAssertEqual(kept, 1)
        let copy = try systemsCopy(), next = open(server)
        XCTAssertEqual(try XCTUnwrap(next.progress(for: "e1")), 0.8, accuracy: 0.001, "it shows at once how much is there")
        try await comes(next)
        XCTAssertEqual(asked(server), ["all", "bytes=3200000-"])
        XCTAssertEqual(files(".rest") + files(".part"), [])
        XCTAssertFalse(isThere(copy))
    }

    /// Playback still has the connection when the app quits.
    func testQuittingWhilePlaybackHoldsTheDownload() async throws {
        let server = try server(), downloads = await begin(["e1"], server)
        let task = try XCTUnwrap(downloads.tasks.values.first)
        downloads.hold(true)
        let suspended = await eventually { task.state == .suspended }
        XCTAssertTrue(suspended)
        XCTAssertEqual(task.countOfBytesReceived, 3_200_000)

        let closing = Task { await downloads.close() }
        guard await eventually(within: 10, { !downloads.isLoading }) else {
            closing.cancel()
            return XCTFail("The suspended download never stopped")
        }
        await closing.value
        XCTAssertEqual(asked(server), ["all"])
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(files(".part").first)).count, 3_200_000)
        let copy = try systemsCopy(), next = open(server)
        XCTAssertEqual(try XCTUnwrap(next.progress(for: "e1")), 0.8, accuracy: 0.001)
        try await comes(next)
        XCTAssertEqual(asked(server), ["all", "bytes=3200000-"])
        XCTAssertEqual(files(".rest") + files(".part"), [])
        XCTAssertFalse(isThere(copy))
    }

    /// The second quit has to keep the newer offset even if the progress bar hasn't caught up yet.
    func testQuittingAgainKeepsTheNewBytes() async throws {
        let server = try server { request in
            request.range == "bytes=3200000-" ? .stuck(Self.film(), after: 3_600_000) : nil
        }
        await begin(["e1"], server).close()
        let second = open(server)
        let more = await eventually {
            guard let task = second.tasks.values.first else { return false }
            return task.countOfBytesReceived == 3_600_000 || task.countOfBytesReceived == 400_000
        }
        XCTAssertTrue(more)
        await second.close()
        let third = open(server)
        XCTAssertEqual(try XCTUnwrap(third.progress(for: "e1")), 0.9, accuracy: 0.0001)
        XCTAssertEqual(third.entries.first?.isResumed, true)
        try await comes(third)
        XCTAssertEqual(asked(server), ["all", "bytes=3200000-", "bytes=3600000-"])
        XCTAssertEqual(files(".rest") + files(".part"), [])
    }

    /// Two are on their way at a time, and the others wait for them. None of those starts while the app goes away.
    func testSeveralAtOnce() async throws {
        let server = try server(stopping: 2), ids = (1 ... 5).map { "e\($0)" }
        await begin(ids, server).close()
        XCTAssertEqual(kept, 2)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(ids.map { asked(server, $0) }, [["all"], ["all"], [], [], []])
        try await comes(open(server), ids)
        XCTAssertEqual(ids.map { asked(server, $0) }, [["all", "bytes=3200000-"], ["all", "bytes=3200000-"], ["all"], ["all"], ["all"]])
    }

    /// Someone can quit again before the server has said a word.
    func testQuittingRightAfterAStart() async throws {
        let server = try server()
        await begin(["e1"], server).close()
        for wait in [0, 5] {
            let next = open(server)
            try await Task.sleep(for: .milliseconds(wait))
            await next.close()
        }
        try await comes(open(server))
        XCTAssertEqual(asked(server).filter { $0 == "all" }.count, 1, "only the rest should be asked for")
    }

    /// A request for the first byte can still be waiting when the app quits again.
    func testQuittingWhileTheServerChecksTheFile() async throws {
        let home = try server(), busy = try FakeServer { request in
            request.path.hasSuffix("/File") ? .after(10, .status(503)) : Self.answer(request)
        }
        await begin(["e1"], home).close()
        let copy = try systemsCopy(), next = open(busy)
        let askedForFile = await eventually { !busy.requests(to: "/Items/e1/File").isEmpty }
        XCTAssertTrue(askedForFile)
        XCTAssertFalse(isThere(copy))
        XCTAssertEqual(try XCTUnwrap(next.overview?.share), 0.8, accuracy: 0.001)
        await next.close()
        XCTAssertEqual(asked(busy), [])
        XCTAssertEqual(files(".part").count, 1)
        try await comes(open(home))
        XCTAssertEqual(asked(home), ["all", "bytes=3200000-"])
    }

    /// One that broke off waits a moment before it's tried again, and doesn't start while the app goes away.
    func testQuittingBetweenTwoTries() async throws {
        let count = Mutex(0), server = try FakeServer { request in
            Self.answer(request) { .file(Self.film($0), breaksAt: count.withLock { $0 += 1; return $0 } == 1 ? 3_200_000 : nil) }
        }
        let downloads = open()
        downloads.add([Item(id: "e1")], client: client(server))
        let hasBroken = await eventually { kept == 1 }
        XCTAssertTrue(hasBroken)
        await downloads.close()
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertEqual(kept, 1)
        XCTAssertEqual(asked(server), ["all"])
        try await comes(open(server))
        XCTAssertEqual(asked(server).count, 2)
        XCTAssertNotEqual(asked(server).last, "all")
    }

    /// The server hasn't said yet what it's called. It's looked up again the next time.
    func testQuittingBeforeItsNameIsKnown() async throws {
        let server = try FakeServer { request in
            request.path.hasSuffix("/Download") ? .file(Self.film(), breaksAt: nil) : .late(#"{"Id":"e1","Name":"e1","Type":"Movie","MediaSources":[{"Id":"e1","Container":"mkv","Size":4000000}]}"#, seconds: 0.3)
        }
        let downloads = open()
        downloads.add([Item(id: "e1")], client: client(server))
        await downloads.close()
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertEqual(asked(server), [])
        try await comes(open(server))
        XCTAssertEqual(asked(server), ["all"])
    }

    /// The last of it can arrive in that very moment. Nobody has heard of it yet, and it still isn't lost.
    func testQuittingAsItEnds() async throws {
        for (bytes, wait) in [(3_500_000, 0), (4_000_000, 0), (4_000_000, 2), (4_000_000, 20)] {
            let server = try FakeServer { Self.answer($0) }
            let downloads = open()
            downloads.add([Item(id: "e1")], client: client(server))
            let end = Date() + 10
            while downloads.tasks.isEmpty, Date() < end { await Task.yield() }
            // The news comes on the main thread, which hears nothing meanwhile.
            let task = try XCTUnwrap(downloads.tasks.values.first)
            while task.countOfBytesReceived < bytes, Date() < end { usleep(50) }
            usleep(UInt32(wait * 1000))
            await downloads.close()
            let next = open(server)
            try await comes(next)
            XCTAssertEqual(asked(server).filter { $0 == "all" }.count, 1, "nothing should be fetched twice")
            next.remove(item: "e1")
        }
    }

    /// The catalog still has the old length when a longer replacement stops exactly there.
    func testStoppingAtTheOldSizeKeepsThePartialFile() async throws {
        let old = Downloads.Entry(item: Item(id: "e1"), fileName: "11111111-e1.mkv", bytes: 3_200_000, account: "one", isResumed: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try JSONEncoder().encode([old]).write(to: folder.appending(path: "downloads.json"))
        let server = try server(), downloads = open()
        downloads.waits = []
        // Deliver the cancellation without any progress callbacks that would update the catalog size.
        let task = URLSession.shared.downloadTask(with: client(server).request("GET", "/Items/e1/Download"))
        downloads.tasks[old.id] = task
        task.resume()
        let stoppedAtOldSize = await eventually { task.countOfBytesReceived == old.bytes }
        XCTAssertTrue(stoppedAtOldSize)
        XCTAssertEqual(JellyfinClient.status(of: task.response), 200)
        XCTAssertEqual(task.response?.expectedContentLength, 4_000_000)
        let data = await task.cancelByProducingResumeData()
        let error = NSError(domain: NSURLErrorDomain, code: URLError.cancelled.rawValue, userInfo: [NSURLSessionDownloadTaskResumeData: try XCTUnwrap(data)])
        downloads.stopped(old.id, error)
        XCTAssertNil(downloads.file(for: "e1"))
        XCTAssertEqual(downloads.entries.first?.isComplete, false)
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(files(".part").first)).count, Int(old.bytes))
        try await comes(open(server))
        XCTAssertEqual(asked(server), ["all", "bytes=3200000-"])
    }

    func testOnlyTheLastByteOfASuccessfulResponseCanFinishAFile() {
        func whole(_ code: Int, _ headers: [String: String], received: Int64) -> Bool {
            let response = HTTPURLResponse(url: URL(string: "http://127.0.0.1/film")!, statusCode: code, httpVersion: nil, headerFields: headers)
            return Downloads.isWhole(400, response: response, received: received)
        }
        XCTAssertTrue(whole(200, ["Content-Length": "400"], received: 400))
        XCTAssertFalse(whole(200, ["Content-Length": "500"], received: 400))
        XCTAssertFalse(whole(200, ["Content-Length": "400"], received: 399))
        XCTAssertFalse(whole(200, [:], received: 400))
        XCTAssertFalse(whole(503, ["Content-Length": "400"], received: 400))
        let tail = ["Content-Length": "80", "Content-Range": "bytes 320-399/400"]
        XCTAssertTrue(whole(206, tail, received: 80))
        XCTAssertTrue(whole(206, tail, received: 400))
        XCTAssertFalse(whole(206, tail, received: 79))
        XCTAssertTrue(whole(206, ["Content-Length": "80", "Content-Range": "bytes 0320-0399/0400"], received: 80))
        XCTAssertFalse(whole(206, ["Content-Length": "80", "Content-Range": "bytes 321-399/400"], received: 80))
        XCTAssertFalse(whole(206, ["Content-Range": "bytes 320-399/400"], received: 80))
        XCTAssertFalse(whole(206, ["Content-Length": "80", "Content-Range": "bytes 320-398/400"], received: 80))
        XCTAssertFalse(whole(206, ["Content-Length": "80", "Content-Range": "bytes 320-399/*"], received: 80))
        XCTAssertFalse(whole(206, ["Content-Length": "80", "Content-Range": "bytes 320-399/500"], received: 80))
        XCTAssertFalse(whole(206, ["Content-Length": "80"], received: 80))
    }

    /// The server has no use for what there was. The film begins again, although nobody asked for it.
    func testItBeginsAgainWhenTheRestIsRefused() async throws {
        for status in [404, 416] {
            let server = try server { $0.range == nil ? nil : .status(status) }
            await begin(["e1"], server).close()
            let next = open(server)
            try await comes(next)
            XCTAssertEqual(asked(server), ["all", "bytes=3200000-", "all"])
            next.remove(item: "e1")
        }
    }

    /// One that isn't there at all fails, and isn't asked for again and again.
    func testAFilmTheServerDoesntHaveFails() async throws {
        let server = try FakeServer { Self.answer($0) { _ in .status(404) } }, downloads = open()
        downloads.add([Item(id: "e1")], client: client(server))
        let hasFailed = await eventually { downloads.entries.first?.failed != nil }
        XCTAssertTrue(hasFailed)
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertNil(downloads.entries.first?.isInterrupted)
        XCTAssertEqual(asked(server), ["all"])
    }

    /// A server that starts answers with a page about it, and so does a proxy in front of it. That can be longer than what was there of the film, and it says nothing about how far that is.
    func testAServerThatRestartsLosesNothing() async throws {
        let isUp = Mutex(false), page = String(repeating: "x", count: 3_500_000)
        let server = try server { _ in isUp.withLock { $0 } ? nil : .page(503, page) }, downloads = await begin(["e1"], server)
        await breaks(downloads, waits: [0.1, 0.1])
        let copy = try systemsCopy(), hasEnded = await eventually { downloads.entries.first?.failed != nil }
        XCTAssertTrue(hasEnded)
        XCTAssertEqual(downloads.entries.first?.isInterrupted, true)
        XCTAssertEqual(downloads.entries.first?.bytes, 4_000_000)
        XCTAssertEqual(asked(server), ["all", "bytes=3200000-", "bytes=3200000-"])
        XCTAssertFalse(isThere(copy))
        isUp.withLock { $0 = true }
        downloads.connect(client(server))
        try await comes(downloads)
        XCTAssertEqual(asked(server).last, "bytes=3200000-")
        XCTAssertEqual(files(".rest") + files(".part"), [])
        XCTAssertFalse(isThere(copy))
    }

    /// Someone signs out while a film comes in. It isn't asked for with the old sign-in again and again, and waits for the new one.
    func testItWaitsForANewSignIn() async throws {
        let server = try server { $0.authorization?.contains("Token=\"new\"") == true ? nil : .status(401) }, downloads = await begin(["e1"], server)
        await breaks(downloads, waits: [0.1, 0.1])
        let hasEnded = await eventually { downloads.entries.first?.failed != nil }
        XCTAssertTrue(hasEnded)
        XCTAssertEqual(downloads.entries.first?.isInterrupted, true)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(asked(server), ["all", "bytes=3200000-"])
        downloads.connect(client(server, token: "new"))
        try await comes(downloads)
        XCTAssertEqual(asked(server), ["all", "bytes=3200000-", "bytes=3200000-"])
    }

    /// Whoever signs out and in again gets a new sign-in, and the server knows nothing of the old one anymore.
    func testItGoesOnWithANewSignIn() async throws {
        for canSendParts in [true, false] {
            let server = try server { request in
                request.authorization?.contains("Token=\"new\"") != true ? .status(401) : request.range != nil && !canSendParts ? .status(416) : nil
            }
            await begin(["e1"], server).close()
            let next = open()
            next.connect(client(server, token: "new"))
            try await comes(next)
            XCTAssertEqual(asked(server), ["all", "bytes=3200000-"] + (canSendParts ? [] : ["all"]))
            next.remove(item: "e1")
        }
    }

    /// Someone else signs in first, and the server is somewhere else by the time it goes on.
    func testItWaitsForItsOwnAccount() async throws {
        let home = try server(), away = try server()
        await begin(["e1"], home).close()
        let other = Downloads(folder: folder)
        other.account = "two"
        other.connect(client(home))
        try await Task.sleep(for: .milliseconds(200))
        await other.close()
        try await comes(open(away))
        XCTAssertEqual(asked(home), ["all"])
        XCTAssertEqual(asked(away), ["bytes=3200000-"])
    }

    /// Another account's originals go on with their own sign-in, even if the file must start over.
    func testNobodyElseBeginsItAgain() async throws {
        let server = try server(), downloads = await begin(["e1"], server)
        await breaks(downloads, waits: [1])
        try FileManager.default.removeItem(at: XCTUnwrap(files(".part").first))
        downloads.account = "two"
        downloads.connect(client(server, token: "other"))
        let finished = await eventually { asked(server).count == 2 && !downloads.isLoading }
        XCTAssertTrue(finished)
        XCTAssertEqual(asked(server), ["all", "all"])
        let own = client(server).authorization
        XCTAssertTrue(server.requests.filter { $0.path.hasSuffix("/File") || $0.path.hasSuffix("/Download") }.allSatisfy { $0.authorization == own })
        XCTAssertNil(downloads.file(for: "e1"))
        downloads.account = "one"
        try await comes(downloads)
    }

    /// Someone looks into another account and comes back. Until the first server has answered, the other one isn't asked for its films.
    func testAnotherServerIsNotAskedForIt() async throws {
        let home = try server(), other = try server { _ in .status(404) }, downloads = await begin(["e1"], home)
        await breaks(downloads, waits: [1])
        downloads.account = "two"
        downloads.connect(client(other))
        downloads.account = "one"
        try await comes(downloads)
        XCTAssertEqual(asked(home), ["all", "bytes=3200000-"])
        XCTAssertEqual(asked(other), [])
    }

    /// The Mac clears its temporary files whenever it starts.
    func testARestartOfTheMacLosesNothing() async throws {
        let server = try server()
        await begin(["e1"], server).close()
        try? FileManager.default.removeItem(at: systemsCopy())
        try await comes(open(server))
        XCTAssertEqual(asked(server), ["all", "bytes=3200000-"])
        XCTAssertEqual(files(".part"), [])
    }

    /// More can have arrived than was written down, if the app ended without a word. With less there's nothing to go on from.
    func testWhatIsThereMustFit() async throws {
        for size in [4_000_000, 3_199_999, 0, nil] {
            let server = try server()
            await begin(["e1"], server).close()
            let part = try XCTUnwrap(files(".part").first)
            if let size {
                let file = try FileHandle(forWritingTo: part)
                try file.truncate(atOffset: UInt64(size))
                try file.close()
            } else { try FileManager.default.removeItem(at: part) }
            let next = open(server)
            try await comes(next)
            XCTAssertEqual(asked(server).last, size == 4_000_000 ? "bytes=3200000-" : "all")
            XCTAssertEqual(kept, 0)
            next.remove(item: "e1")
        }
    }

    /// Whoever doesn't want it anymore gets the space back, also while the rest comes in.
    func testNothingStaysOfOneThatIsRemoved() async throws {
        for goesOn in [false, true] {
            let server = try server { _ in .stuck(Self.film(), after: 3_600_000) }
            await begin(["e1"], server).close()
            let copy = try systemsCopy(), next = open(goesOn ? server : nil)
            if goesOn {
                let isBack = await eventually { (next.progress(for: "e1") ?? 0) > 0.85 }
                XCTAssertTrue(isBack)
                XCTAssertTrue(isThere(copy))
            }
            XCTAssertEqual(files(".part").count, 1)
            next.remove(item: "e1")
            XCTAssertEqual(files(".part") + files(".rest"), [])
            let isGone = await eventually { !isThere(copy) }
            XCTAssertTrue(isGone)
        }
    }

    #if os(macOS)
    // MARK: The app itself

    /// A film that's playing and another that's being downloaded. Telling the server where the film was takes it so many seconds.
    private func playing(answersAfter seconds: Double) async throws -> (AppDelegate, FakeServer) {
        let server = try FakeServer { request in
            if request.path.hasSuffix("/Download") { return .stuck(Self.film(), after: 3_200_000) }
            if request.path == "/Sessions/Playing/Stopped" { return .late("{}", seconds: seconds) }
            if request.path.hasSuffix("/PlaybackInfo") { return .json(#"{"MediaSources":[{"Id":"song","Container":"wav","RunTimeTicks":300000000,"SupportsDirectPlay":true,"MediaStreams":[]}],"PlaySessionId":"s"}"#) }
            if request.path.contains("/stream") { return .data(silence(seconds: 30)) }
            let id = request.path.split(separator: "/").last ?? ""
            return id == "e1" ? .json(#"{"Id":"e1","Name":"e1","Type":"Movie","MediaSources":[{"Id":"e1","Container":"mkv","Size":4000000}]}"#) : id == "song" ? .json(#"{"Id":"song","Name":"song","Type":"Audio","RunTimeTicks":300000000}"#) : .json("{}")
        }
        let defaults = UserDefaults(suiteName: "tests.quit")!
        defaults.removePersistentDomain(forName: "tests.quit")
        let delegate = AppDelegate(), model = AppModel(defaults: defaults)
        model.requests.port = 9
        model.playback.preferences.muted = true
        model.playback.use(client(server))
        var song = Item(id: "song", name: "song", type: "Audio")
        song.runTimeTicks = 300_000_000
        model.playback.play([song])
        delegate.model = model
        delegate.downloads = await begin(["e1"], server)
        let plays = await eventually { !server.requests(to: "/Sessions/Playing").isEmpty }
        XCTAssertTrue(plays)
        return (delegate, server)
    }

    func testAFilmThatPlaysAndADownloadAreBothSeenTo() async throws {
        let (delegate, server) = try await playing(answersAfter: 0)
        await delegate.finish()
        XCTAssertEqual(server.requests(to: "/Sessions/Playing/Stopped").count, 1)
        XCTAssertEqual(kept, 1)
        delegate.model?.playback.stop()
    }

    func testAServerThatDoesntAnswerHoldsNothingUp() async throws {
        let (delegate, server) = try await playing(answersAfter: 20), start = Date()
        await delegate.finish()
        XCTAssertLessThan(Date().timeIntervalSince(start), 10)
        XCTAssertEqual(server.requests(to: "/Sessions/Playing/Stopped").count, 1)
        XCTAssertEqual(kept, 1)
        delegate.model?.playback.stop()
    }

    func testADownloadThatNeverStopsHoldsNothingUp() async throws {
        let server = try server(), delegate = AppDelegate()
        delegate.downloads = await begin(["e1"], server)
        // Nobody hears from this one.
        delegate.downloads.tasks["another"] = URLSession.shared.downloadTask(with: server.url)
        let start = Date()
        await delegate.finish()
        XCTAssertLessThan(Date().timeIntervalSince(start), 10)
        XCTAssertEqual(kept, 1)
    }

    /// The app waits for a download although nothing plays, and with nothing to finish it ends at once.
    func testWhatTheAppWaitsFor() async throws {
        let server = try server(), delegate = AppDelegate()
        var replies = 0
        delegate.reply = { replies += 1 }
        delegate.downloads = await begin(["e1"], server)
        XCTAssertEqual(delegate.applicationShouldTerminate(.shared), .terminateLater)
        XCTAssertEqual(replies, 0)
        let hasReplied = await eventually { replies == 1 }
        XCTAssertTrue(hasReplied)
        XCTAssertEqual(kept, 1)
        XCTAssertEqual(delegate.applicationShouldTerminate(.shared), .terminateNow)
    }
    #endif
}
