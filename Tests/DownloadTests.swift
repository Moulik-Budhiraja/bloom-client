import Synchronization
import XCTest
@testable import Bloom

@MainActor
final class DownloadTests: XCTestCase {
    private var folder: URL!

    override func setUp() async throws { folder = FileManager.default.temporaryDirectory.appending(path: "bloom-tests-" + UUID().uuidString) }
    override func tearDown() async throws { try? FileManager.default.removeItem(at: folder) }

    private func server(lastPlayed: String? = nil, file: Data = Data(repeating: 7, count: 5000)) throws -> FakeServer {
        try FakeServer { request in
            if request.path.hasSuffix("/Download") { return .data(file) }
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

    func testADownloadedEpisodeGoesOnWithTheOnesAfterIt() async throws {
        let server = try server(file: silence(seconds: 30)), downloads = Downloads(folder: folder), before = Downloads.shared, name = "tests.downloads"
        let nobody = JellyfinClient(base: URL(string: "http://127.0.0.1:9")!, token: "t", userID: "11111111", version: "12.4.0")
        downloads.add([Item(id: "e3"), Item(id: "e1"), Item(id: "e2")], client: client(server, "11111111"))
        let done = await ready(downloads, ["e1", "e2", "e3"])
        XCTAssertTrue(done)
        Downloads.shared = downloads
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        let preferences = Preferences(defaults: defaults), manager = PlaybackManager(preferences: preferences)
        defer { manager.stop(); Downloads.shared = before }
        preferences.muted = true
        manager.use(nobody)
        manager.play(try XCTUnwrap(downloads.entry(for: "e2")?.item))
        let plays = await eventually { self.isOn(manager, "e2") }
        XCTAssertTrue(plays, manager.error ?? "no error")
        XCTAssertEqual(manager.queue.map(\.item.id), ["e1", "e2", "e3"])
        manager.next()
        let goesOn = await eventually { self.isOn(manager, "e3") }
        XCTAssertTrue(goesOn, manager.error ?? "no error")
    }

    private func isOn(_ manager: PlaybackManager, _ id: String) -> Bool { manager.openedID == id && !manager.isPreparing && manager.position > 0.3 && manager.error == nil }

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

    /// While a server starts, a proxy in front of it answers with an error. What's already there must not go with it.
    func testAServerThatIsNotReadyLosesNothing() async throws {
        let body = Data((0 ..< 4_000_000).map { UInt8(truncatingIfNeeded: $0 / 7) }), isStarting = Flag(), wasBroken = Mutex(false)
        let server = try FakeServer { request in
            if isStarting.isSet { return .page(503, "<html>Not ready yet</html>") }
            guard request.path.hasSuffix("/Download") else { return .json(#"{"Id":"e1","Name":"e1","Type":"Movie","MediaSources":[{"Id":"e1","Container":"mkv","Size":4000000}]}"#) }
            let isFirst = wasBroken.withLock { broken in defer { broken = true }; return !broken }
            if isFirst { isStarting.isSet = true }
            return .file(body, breaksAt: isFirst ? 1_500_000 : nil)
        }
        let downloads = Downloads(folder: folder)
        downloads.waits = [0.3, 0.3, 0.3, 0.3, 0.3, 0.3, 0.3, 0.3]
        downloads.account = "one"
        downloads.add([Item(id: "e1")], client: client(server, "11111111"))
        let hasAsked = await eventually { server.requests.filter { !$0.path.hasSuffix("/Download") && !$0.path.contains("Images") }.count > 3 }
        XCTAssertTrue(hasAsked)
        XCTAssertEqual(downloads.entries.first?.bytes, 4_000_000, "the page isn't the file")
        isStarting.isSet = false
        let done = await ready(downloads, ["e1"])
        XCTAssertTrue(done, downloads.entries.first?.failed ?? "")
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(downloads.file(for: "e1"))), body)
        XCTAssertNotNil(server.requests(to: "/Items/e1/Download").last?.range, "only the rest should be asked for")
    }

    /// The same before there's anything, and with a page that comes as if all were well, such as a hotel's sign-in.
    func testAPageIsNotTheFile() async throws {
        for code in [503, 200] {
            let server = try FakeServer { request in
                request.path.hasSuffix("/Download") ? .page(code, "<html>Not the file</html>") : .json(#"{"Id":"e1","Name":"e1","Type":"Movie","MediaSources":[{"Id":"e1","Container":"mkv","Size":4000000}]}"#)
            }
            let downloads = Downloads(folder: folder.appending(path: "\(code)"))
            downloads.waits = [0.05, 0.05]
            downloads.account = "one"
            downloads.add([Item(id: "e1")], client: client(server, "11111111"))
            let hasEnded = await eventually { downloads.entries.first?.failed != nil || downloads.entries.first?.isComplete == true }
            XCTAssertTrue(hasEnded)
            XCTAssertEqual(downloads.entries.first?.isInterrupted, true)
            XCTAssertEqual(downloads.entries.first?.isComplete, false)
            XCTAssertEqual(downloads.entries.first?.bytes, 4_000_000, "the page isn't the file")
            XCTAssertEqual(server.requests(to: "/Items/e1/Download").count, 3, "tried again twice")
        }
    }

    func testAnOriginalWithNoAdvertisedLength() async throws {
        let body = Data(repeating: 7, count: 5000)
        let server = try FakeServer { request in
            if request.path.hasSuffix("/Download") { return .unmeasured(body) }
            return .json(#"{"Id":"e1","Type":"Movie","MediaSources":[{"Id":"e1","Container":"mkv"}]}"#)
        }
        let downloads = Downloads(folder: folder)
        downloads.account = "one"
        downloads.add([Item(id: "e1")], client: client(server, "11111111"))
        let done = await ready(downloads, ["e1"])
        XCTAssertTrue(done)
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(downloads.file(for: "e1"))), body)
        XCTAssertEqual(downloads.entries.first?.bytes, Int64(body.count))
    }

    /// Even a successful response may contain just the beginning or the end of the film.
    func testPartOfAFileIsNotReadyToWatch() async throws {
        let body = Data((0 ..< 5000).map { UInt8(truncatingIfNeeded: $0) })
        for part in [0 ..< 2000, 3000 ..< 5000] {
            let whole = Flag()
            let server = try FakeServer { request in
                if request.path.hasSuffix("/Download") { return .slice(body, whole.isSet ? body.indices : part) }
                // The catalog still has the old file's length, just as long as the part.
                return .json(#"{"Id":"e1","Type":"Movie","MediaSources":[{"Id":"e1","Container":"mkv","Size":2000}]}"#)
            }
            let downloads = Downloads(folder: folder.appending(path: "\(part.lowerBound)"))
            let client = client(server, "11111111")
            downloads.waits = [0.05, 0.05]
            downloads.account = "one"
            downloads.add([Item(id: "e1")], client: client)
            let ended = await eventually { downloads.entries.first?.failed != nil || downloads.entries.first?.isComplete == true || server.requests(to: "/Items/e1/Download").count > 1 }
            XCTAssertTrue(ended)
            XCTAssertEqual(server.requests(to: "/Items/e1/Download").count, 1, "Each partial reply would reset the retry count")
            XCTAssertNil(downloads.file(for: "e1"))
            let entry = try XCTUnwrap(downloads.entries.first)
            XCTAssertNotNil(entry.failed)
            guard !entry.isComplete else { continue }
            downloads.connect(client)
            XCTAssertFalse(downloads.isBusy, "Seeing the same server again must not start an endless retry")
            XCTAssertNotNil(downloads.entries.first?.failed)
            whole.isSet = true
            downloads.retry(entry, client: client)
            let done = await ready(downloads, ["e1"])
            XCTAssertTrue(done)
            XCTAssertEqual(try Data(contentsOf: XCTUnwrap(downloads.file(for: "e1"))), body)
        }
    }

    /// Whatever keeps the rest from coming, what's there of an original waits for it.
    func testWhatIsThereOutlastsEverything() async throws {
        enum Trouble: CaseIterable { case busy, expired, page, gone }
        let body = Data((0 ..< 4_000_000).map { UInt8(truncatingIfNeeded: $0 / 7) })
        for trouble in Trouble.allCases {
            let isOn = Flag(), wasBroken = Mutex(false)
            let server = try FakeServer { request in
                if isOn.isSet {
                    switch trouble {
                    case .busy: return .status(503)
                    case .expired: if request.authorization?.contains("\"new\"") != true { return .status(401) }
                    case .page: return .page(200, "<html>Sign in to the network</html>")
                    // The disk with the films is away, and the server still knows them.
                    case .gone: if request.path.hasSuffix("/File") || request.path.hasSuffix("/Download") { return .status(404) }
                    }
                }
                guard request.path.hasSuffix("/Download") else { return .json(#"{"Id":"e1","Name":"e1","Type":"Movie","MediaSources":[{"Id":"e1","Container":"mkv","Size":4000000}]}"#) }
                let isFirst = wasBroken.withLock { broken in defer { broken = true }; return !broken }
                if isFirst { isOn.isSet = true }
                return .file(body, breaksAt: isFirst ? 1_500_000 : nil)
            }
            let folder = folder.appending(path: "\(trouble)"), downloads = Downloads(folder: folder)
            downloads.waits = [0.2, 0.2]
            downloads.account = "one"
            downloads.add([Item(id: "e1")], client: client(server, "11111111"))
            // Someone taps on "Try again" too early.
            for _ in 0 ..< 2 {
                let hasStopped = await eventually { downloads.entries.first?.failed != nil }
                XCTAssertTrue(hasStopped, "\(trouble)")
                XCTAssertEqual(downloads.entries.first?.isInterrupted, true, "\(trouble)")
                if let entry = downloads.entries.first { downloads.retry(entry, client: client(server, "11111111")) }
                XCTAssertNil(downloads.entries.first?.failed)
            }
            let hasStopped = await eventually { downloads.entries.first?.failed != nil }
            XCTAssertTrue(hasStopped, "\(trouble)")
            XCTAssertEqual(server.requests(to: "/Items/e1/Download").count, 1, "\(trouble)")

            if trouble != .expired { isOn.isSet = false }
            downloads.connect(JellyfinClient(base: server.url, token: "new", userID: "11111111", version: "12.4.0"))
            let saved = try JSONDecoder().decode([Downloads.Entry].self, from: Data(contentsOf: folder.appending(path: "downloads.json")))
            XCTAssertNil(saved.first?.failed, "closed now, it would be fetched a second time")
            let done = await ready(downloads, ["e1"])
            XCTAssertTrue(done, "\(trouble)")
            XCTAssertEqual(try Data(contentsOf: XCTUnwrap(downloads.file(for: "e1"))), body, "\(trouble)")
            XCTAssertNotNil(server.requests(to: "/Items/e1/Download").last?.range, "only the rest should be asked for: \(trouble)")
        }
    }

    /// What's there of an original that broke off is a file of the system's, somewhere else. It takes up room until someone deletes it.
    func testRemovingOneThatBrokeOffFreesItsRoom() async throws {
        let body = Data((0 ..< 4_000_000).map { UInt8(truncatingIfNeeded: $0 / 7) }), isGone = Flag()
        let server = try FakeServer { request in
            if isGone.isSet { return .status(503) }
            guard request.path.hasSuffix("/Download") else { return .json(#"{"Id":"e1","Name":"e1","Type":"Movie","MediaSources":[{"Id":"e1","Container":"mkv","Size":4000000}]}"#) }
            isGone.isSet = true
            return .file(body, breaksAt: 1_500_000)
        }
        let downloads = Downloads(folder: folder)
        downloads.waits = [0.2]
        downloads.account = "one"
        downloads.add([Item(id: "e1")], client: client(server, "11111111"))
        let hasStopped = await eventually { downloads.entries.first?.failed != nil }
        XCTAssertTrue(hasStopped)
        let rest = try XCTUnwrap(FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).first { $0.pathExtension == "rest" })
        let text = try String(decoding: Data(contentsOf: rest), as: UTF8.self), name = try XCTUnwrap(text.firstMatch(of: #/CFNetworkDownload_\w+\.tmp/#)).output
        let file = FileManager.default.temporaryDirectory.appending(path: String(name))
        // Older versions left the bytes in the system's temporary folder.
        try FileManager.default.moveItem(at: rest.deletingPathExtension().appendingPathExtension("part"), to: file)
        XCTAssertGreaterThan(try XCTUnwrap(file.resourceValues(forKeys: [.fileSizeKey]).fileSize), 1_000_000)
        try downloads.remove(XCTUnwrap(downloads.entries.first))
        let isFreed = await eventually { !FileManager.default.fileExists(atPath: file.path) }
        XCTAssertTrue(isFreed)
        XCTAssertFalse(FileManager.default.fileExists(atPath: rest.path))
        XCTAssertTrue(downloads.entries.isEmpty)
    }

    /// The system keeps nothing of a download that filled up the disk. It was fetched again and again, and said that it waits for the server.
    func testAFullDiskIsNotTheServer() async throws {
        let body = Data((0 ..< 4_000_000).map { UInt8(truncatingIfNeeded: $0 / 7) }), hasRoom = Flag()
        let server = try FakeServer { request in
            guard request.path.hasSuffix("/Download") else { return .json(#"{"Id":"e1","Name":"e1","Type":"Movie","MediaSources":[{"Id":"e1","Container":"mkv","Size":4000000}]}"#) }
            return hasRoom.isSet ? .file(body, breaksAt: nil) : .stuck(body, after: 1_500_000)
        }
        let downloads = Downloads(folder: folder)
        downloads.waits = [0.05]
        downloads.account = "one"
        downloads.add([Item(id: "e1")], client: client(server, "11111111"))
        let hasBegun = await eventually { (downloads.progress(for: "e1") ?? 0) > 0 }
        XCTAssertTrue(hasBegun)
        // Exactly what the system says then.
        try downloads.stopped(XCTUnwrap(downloads.entries.first).id, NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC)))
        XCTAssertEqual(downloads.entries.first?.failed, "There isn't enough space for its \(Format.bytes(4_000_000)).")
        XCTAssertNil(downloads.entries.first?.isInterrupted)
        XCTAssertEqual(downloads.overview?.hasFailed, true)
        XCTAssertNil(downloads.overview?.waits)
        // The server is found again, which has nothing to do with it.
        downloads.connect(client(server, "11111111"))
        try await Task.sleep(for: .seconds(0.5))
        XCTAssertEqual(server.requests(to: "/Items/e1/Download").count, 1)
        XCTAssertNotNil(downloads.entries.first?.failed)
        // Someone made room and taps on "Try again".
        hasRoom.isSet = true
        try downloads.retry(XCTUnwrap(downloads.entries.first), client: client(server, "11111111"))
        let done = await ready(downloads, ["e1"])
        XCTAssertTrue(done)
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(downloads.file(for: "e1"))), body)
    }

    /// The server answered with an error in the middle, and nothing was left of it. The bar and the room still counted what had been there.
    func testWhatIsLostDoesNotCount() async throws {
        let body = Data(count: 4_000_000), tries = Mutex(0), isSeen = Flag()
        let part = folder.appending(path: "11111111-e1.mkv.part")
        let server = try FakeServer { request in
            guard request.path.hasSuffix("/Download") else { return .json(#"{"Id":"e1","Name":"e1","Type":"Movie","MediaSources":[{"Id":"e1","Container":"mkv","Size":4000000}]}"#) }
            if tries.withLock({ $0 += 1; return $0 == 1 }) { return .heldFile(body, after: 1_500_000, until: isSeen) }
            // The system lost its copy and there's no saved copy to fall back on.
            try? FileManager.default.removeItem(at: part)
            return .status(500)
        }
        let downloads = Downloads(folder: folder)
        downloads.waits = [0.5, 60]
        downloads.account = "one"
        downloads.add([Item(id: "e1")], client: client(server, "11111111"))
        let hasBegun = await eventually { (downloads.progress(for: "e1") ?? 0) > 0.2 }
        XCTAssertTrue(hasBegun)
        // Only now, because the system doesn't always say how much had come in when a connection breaks.
        isSeen.isSet = true
        let isLost = await eventually { downloads.progress(for: "e1") == 0 }
        XCTAssertTrue(isLost)
        XCTAssertEqual(server.requests(to: "/Items/e1/Download").count, 2)
        XCTAssertNil(downloads.entries.first?.failed)
        downloads.remove(item: "e1")
    }

    /// Each of them would have fitted, so both were begun and neither was finished.
    func testTheRoomIsForAllOfThem() async throws {
        let downloads = Downloads(folder: folder)
        guard let free = downloads.free, free > 1_000_000_000 else { throw XCTSkip("Nobody says how much room there is") }
        let size = free / 10 * 7, server = try FakeServer { request in .json(#"{"Id":"\#(request.path.suffix(2))","Name":"e","Type":"Movie","MediaSources":[{"Id":"e","Container":"mkv","Size":\#(size)}]}"#) }
        downloads.account = "one"
        downloads.hold(true)
        downloads.add([Item(id: "e1"), Item(id: "e2")], client: client(server, "11111111"))
        let areKnown = await eventually { downloads.entries.allSatisfy { !$0.fileName.isEmpty } }
        XCTAssertTrue(areKnown)
        let hasEnded = await eventually { downloads.entries.last?.failed != nil }
        XCTAssertTrue(hasEnded)
        XCTAssertEqual(downloads.entries.map(\.failed), [nil, "There isn't enough space for its \(Format.bytes(size))."])
        // The first was cancelled, so there's room for the other one.
        downloads.remove(item: "e1")
        try downloads.retry(XCTUnwrap(downloads.entries.first), client: client(server, "11111111"))
        let isKnown = await eventually { downloads.entries.first?.fileName.isEmpty == false }
        XCTAssertTrue(isKnown)
        XCTAssertNil(downloads.entries.first?.failed)
        downloads.remove(item: "e2")
    }

    /// Nobody could see or cancel what they had begun, and it took the room from everyone else.
    func testWhoSignedOutNeedsNoRoom() async throws {
        let downloads = Downloads(folder: folder)
        guard let free = downloads.free, free > 1_000_000_000 else { throw XCTSkip("Nobody says how much room there is") }
        let size = free / 10 * 7, server = try FakeServer { request in .json(#"{"Id":"\#(request.path.suffix(2))","Name":"e","Type":"Movie","MediaSources":[{"Id":"e","Container":"mkv","Size":\#(size)}]}"#) }
        let one = client(server, "11111111"), two = client(server, "22222222"), isSignedIn = Flag()
        downloads.knows = { id in id == "one" ? one : isSignedIn.isSet ? two : nil }
        downloads.hold(true)
        downloads.account = "two"
        downloads.add([Item(id: "e2")], client: two)
        let isKnown = await eventually { downloads.entries.first?.fileName.isEmpty == false }
        XCTAssertTrue(isKnown)
        downloads.account = "one"
        for isThere in [true, false] {
            isSignedIn.isSet = isThere
            downloads.add([Item(id: "e1")], client: one)
            let isLookedUp = await eventually { downloads.entries.first?.fileName.isEmpty == false }
            XCTAssertTrue(isLookedUp)
            XCTAssertEqual(downloads.entries.first?.failed != nil, isThere)
            downloads.remove(item: "e1")
        }
    }

    /// Trying again was enough to begin it anyway.
    func testASmallerSizeIsRefusedAgain() async throws {
        let downloads = Downloads(folder: folder)
        guard let free = downloads.free, free > 0 else { throw XCTSkip("Nobody says how much room there is") }
        // It takes more than 100 kB for each second.
        let ticks = free * 100, server = try FakeServer { _ in .json(#"{"Id":"e1","Name":"e1","Type":"Movie","RunTimeTicks":\#(ticks),"MediaSources":[{"Id":"e1","Container":"mkv","Size":\#(free * 20),"RunTimeTicks":\#(ticks),"MediaStreams":[{"Index":0,"Type":"Video","Codec":"h264","Width":1920,"Height":1080,"AverageFrameRate":24}]}]}"#) }
        downloads.account = "one"
        downloads.hold(true)
        downloads.add([Item(id: "e1", type: "Movie")], size: .sd, client: client(server, "11111111"))
        for _ in 0 ..< 2 {
            let isRefused = await eventually { downloads.entries.first?.failed != nil }
            XCTAssertTrue(isRefused)
            let entry = try XCTUnwrap(downloads.entries.first)
            XCTAssertEqual(entry.size, .sd)
            XCTAssertEqual(entry.failed, "There isn't enough space for its \(Format.bytes(entry.bytes)).")
            downloads.retry(entry, client: client(server, "11111111"))
            XCTAssertNil(downloads.entries.first?.failed)
        }
        downloads.remove(item: "e1")
    }

    func testWhatAFullDiskLooksLike() {
        func isFull(_ domain: String, _ code: Int, free: Int64? = 1000, inside: NSError? = nil) -> Bool { Downloads.isFull(NSError(domain: domain, code: code, userInfo: inside.map { [NSUnderlyingErrorKey: $0] } ?? [:]), free: free, missing: 5000) }
        let full = NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC)), cannotWrite = URLError.cannotWriteToFile.rawValue
        XCTAssertTrue(isFull(NSCocoaErrorDomain, CocoaError.fileWriteOutOfSpace.rawValue, free: nil))
        XCTAssertTrue(isFull(NSURLErrorDomain, URLError.unknown.rawValue, inside: full))
        // It only says that it can't write, which can have other reasons.
        XCTAssertEqual([1000, 9000, nil].map { isFull(NSURLErrorDomain, cannotWrite, free: $0) }, [true, false, false])
        for code in [URLError.networkConnectionLost, .timedOut, .cancelled] { XCTAssertFalse(isFull(NSURLErrorDomain, code.rawValue)) }
    }

    /// A whole season waits in the system's line with the sign-in it was added with. After signing in again, each one was refused when its turn came.
    func testWhatHasNotBegunUsesTheNewSignIn() async throws {
        let body = Data((0 ..< 4_000_000).map { UInt8(truncatingIfNeeded: $0 / 7) })
        let server = try FakeServer { request in
            let id = request.path.contains("e1") ? "e1" : "e2"
            guard request.path.hasSuffix("/Download") else { return .json(#"{"Id":"\#(id)","Name":"\#(id)","Type":"Movie","MediaSources":[{"Id":"\#(id)","Container":"mkv","Size":4000000}]}"#) }
            if id == "e1" { return .stuck(body, after: 1_500_000) }
            return request.authorization?.contains("\"new\"") == true ? .file(body, breaksAt: nil) : .after(60, .status(401))
        }
        let downloads = Downloads(folder: folder)
        downloads.account = "one"
        downloads.add([Item(id: "e1"), Item(id: "e2")], client: client(server, "11111111"))
        let hasBegun = await eventually { (downloads.progress(for: "e1") ?? 0) > 0 && server.requests(to: "/Items/e2/Download").count == 1 }
        XCTAssertTrue(hasBegun)
        // The same sign-in at the same address changes nothing.
        downloads.connect(client(server, "11111111"))
        try await Task.sleep(for: .seconds(0.3))
        XCTAssertEqual(server.requests(to: "/Items/e2/Download").count, 1)
        downloads.connect(JellyfinClient(base: server.url, token: "new", userID: "11111111", version: "12.4.0"))
        let done = await ready(downloads, ["e2"])
        XCTAssertTrue(done, downloads.entries.last?.failed ?? "")
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(downloads.file(for: "e2"))), body)
        XCTAssertEqual(server.requests(to: "/Items/e1/Download").count, 1, "what's coming in keeps coming")
        downloads.remove(item: "e1")
    }

    /// What a download asked with first decides whether it has to be moved to a new address or sign-in. One that was moved must not be moved again.
    func testWhatGoesOnHasTheNewSignIn() async throws {
        let body = Data(count: 4_000_000), server = try FakeServer { _ in .file(body, breaksAt: 1_500_000) }, other = JellyfinClient(base: URL(string: "http://elsewhere:8096/jellyfin")!, token: "new", userID: "11111111", version: "12.4.0")
        var rest: Data?
        do { _ = try await URLSession.shared.download(for: client(server, "11111111").request("GET", "/Items/e1/Download")) } catch { rest = (error as NSError).userInfo[NSURLSessionDownloadTaskResumeData] as? Data }
        let url = other.url("/Items/e1/Download"), task = try URLSession.shared.downloadTask(withResumeData: Downloads.moved(XCTUnwrap(rest), to: url, as: other.authorization))
        XCTAssertEqual(task.originalRequest?.url, url)
        XCTAssertEqual(task.originalRequest?.value(forHTTPHeaderField: "X-Emby-Authorization"), other.authorization)
        task.cancel()
    }

    /// The server was ready a while ago, but the original had to wait for a film, or for its turn. By now it can be gone again.
    func testTheServerIsAskedWhenItsTurnComes() async throws {
        let body = Data((0 ..< 4_000_000).map { UInt8(truncatingIfNeeded: $0 / 7) }), isStarting = Flag(), wasBroken = Mutex(false)
        let server = try FakeServer { request in
            if isStarting.isSet { return .status(503) }
            guard request.path.hasSuffix("/Download") else { return .json(#"{"Id":"e1","Name":"e1","Type":"Movie","MediaSources":[{"Id":"e1","Container":"mkv","Size":4000000}]}"#) }
            return .file(body, breaksAt: wasBroken.withLock { broken in defer { broken = true }; return broken } ? nil : 1_500_000)
        }
        let downloads = Downloads(folder: folder)
        downloads.waits = [0.5, 0.2]
        downloads.account = "one"
        downloads.add([Item(id: "e1")], client: client(server, "11111111"))
        let isBroken = await eventually { !server.requests(to: "/Items/e1/Download").isEmpty && !downloads.isLoading }
        XCTAssertTrue(isBroken)
        downloads.hold(true)
        let wasAsked = await eventually { !server.requests(to: "/Items/e1/File").isEmpty }
        XCTAssertTrue(wasAsked)
        XCTAssertEqual(server.requests(to: "/Items/e1/File").first?.range, "bytes=0-0")
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(server.requests(to: "/Items/e1/Download").count, 1)
        isStarting.isSet = true
        downloads.hold(false)
        let hasStopped = await eventually { downloads.entries.first?.isInterrupted == true }
        XCTAssertTrue(hasStopped)
        XCTAssertEqual(server.requests(to: "/Items/e1/Download").count, 1)
        isStarting.isSet = false
        downloads.connect(client(server, "11111111"))
        let done = await ready(downloads, ["e1"])
        XCTAssertTrue(done)
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(downloads.file(for: "e1"))), body)
        XCTAssertNotNil(server.requests(to: "/Items/e1/Download").last?.range, "only the rest should be asked for")
    }

    /// What was nearly done came last, after everything that hadn't even begun.
    func testWhatIsPartlyThereComesFirst() async throws {
        let body = Data((0 ..< 4_000_000).map { UInt8(truncatingIfNeeded: $0 / 7) }), broken = Mutex(Set<String>())
        let server = try FakeServer { request in
            let id = ["e1", "e2", "e3", "e4", "e5"].first { request.path.contains($0) } ?? "e1"
            // Its disk has to wake up first.
            if request.path.hasSuffix("/File") { return .late("{}", seconds: 0.5) }
            guard request.path.hasSuffix("/Download") else { return .json(#"{"Id":"\#(id)","Name":"\#(id)","Type":"Movie","MediaSources":[{"Id":"\#(id)","Container":"mkv","Size":4000000}]}"#) }
            return .file(body, breaksAt: broken.withLock { $0.insert(id).inserted } && ["e1", "e2"].contains(id) ? 1_500_000 : nil)
        }
        func begun() -> [FakeServer.Request] { server.requests.filter { $0.path.hasSuffix("/Download") } }
        let before = Downloads(folder: folder)
        before.waits = [600]
        before.account = "one"
        before.add([Item(id: "e1"), Item(id: "e2")], client: client(server, "11111111"))
        let areBroken = await eventually { begun().count == 2 && !before.isLoading }
        XCTAssertTrue(areBroken)
        // The rest of the season is known and hasn't begun when the app is closed.
        before.hold(true)
        before.add([Item(id: "e3"), Item(id: "e4"), Item(id: "e5")], client: client(server, "11111111"))
        let areKnown = await eventually { before.entries.allSatisfy { !$0.fileName.isEmpty } }
        XCTAssertTrue(areKnown)
        let downloads = Downloads(folder: folder)
        downloads.account = "one"
        // The app does this twice when it starts, and the second time nothing has been heard yet.
        downloads.connect(client(server, "11111111"))
        try await Task.sleep(for: .seconds(0.2))
        downloads.connect(client(server, "11111111"))
        let done = await ready(downloads, ["e1", "e2", "e3", "e4", "e5"])
        XCTAssertTrue(done)
        XCTAssertEqual(Set(begun()[2 ..< 4].map(\.path)), ["/Items/e1/Download", "/Items/e2/Download"])
        XCTAssertTrue(begun()[2 ..< 4].allSatisfy { $0.range != nil })
        XCTAssertEqual(begun().count, 7)
        for id in ["e1", "e5"] { XCTAssertEqual(try Data(contentsOf: XCTUnwrap(downloads.file(for: id))), body) }
    }

    /// The phone leaves home while someone else is signed in, who has the same server.
    func testSomeoneElsesDownloadFollowsTheServer() async throws {
        let body = Data((0 ..< 4_000_000).map { UInt8(truncatingIfNeeded: $0 / 7) }), isGone = Flag()
        func server(breaksAt: Int?) throws -> FakeServer {
            try FakeServer { request in
                if breaksAt != nil, isGone.isSet { return .status(503) }
                guard request.path.hasSuffix("/Download") else { return .json(#"{"Id":"e1","Name":"e1","Type":"Movie","MediaSources":[{"Id":"e1","Container":"mkv","Size":4000000}]}"#) }
                if breaksAt != nil { isGone.isSet = true }
                return .file(body, breaksAt: breaksAt)
            }
        }
        let home = try server(breaksAt: 1_500_000), away = try server(breaksAt: nil), downloads = Downloads(folder: folder)
        var own = client(home, "11111111")
        downloads.knows = { $0 == "one" ? own : nil }
        downloads.waits = [0.2, 0.2]
        downloads.account = "one"
        downloads.add([Item(id: "e1")], client: own)
        let isBroken = await eventually { isGone.isSet && !downloads.isLoading }
        XCTAssertTrue(isBroken)
        downloads.account = "two"
        own = client(away, "11111111")
        downloads.connect(client(away, "22222222"))
        let hasCome = await eventually { !away.requests(to: "/Items/e1/Download").isEmpty && !downloads.isLoading }
        XCTAssertTrue(hasCome)
        downloads.account = "one"
        let done = await ready(downloads, ["e1"])
        XCTAssertTrue(done)
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(downloads.file(for: "e1"))), body)
        XCTAssertNotNil(away.requests(to: "/Items/e1/Download").last?.range, "only the rest should be asked for")
    }

    /// Someone else signs in on another server while an original is still coming.
    func testADownloadKeepsToItsOwnServer() async throws {
        let body = Data((0 ..< 4_000_000).map { UInt8(truncatingIfNeeded: $0 / 7) }), isStarting = Flag(), wasBroken = Mutex(false)
        let own = try FakeServer { request in
            if isStarting.isSet { return .status(503) }
            guard request.path.hasSuffix("/Download") else { return .json(#"{"Id":"e1","Name":"e1","Type":"Movie","MediaSources":[{"Id":"e1","Container":"mkv","Size":4000000}]}"#) }
            let isFirst = wasBroken.withLock { broken in defer { broken = true }; return !broken }
            if isFirst { isStarting.isSet = true }
            return .file(body, breaksAt: isFirst ? 1_500_000 : nil)
        }
        let other = try FakeServer { _ in .status(404) }, downloads = Downloads(folder: folder)
        downloads.waits = [0.2, 0.2]
        downloads.account = "one"
        downloads.add([Item(id: "e1")], client: client(own, "11111111"))
        let isBroken = await eventually { isStarting.isSet }
        XCTAssertTrue(isBroken)
        downloads.account = "two"
        downloads.connect(client(other, "22222222"))
        try await Task.sleep(for: .seconds(1.5))
        XCTAssertTrue(other.requests.isEmpty)
        isStarting.isSet = false
        // It had given up for now. Reaching any server is reason enough to try again.
        downloads.connect(client(other, "22222222"))
        let hasCome = await eventually { !downloads.isLoading && own.requests(to: "/Items/e1/Download").count == 2 }
        XCTAssertTrue(hasCome)
        downloads.account = "one"
        let done = await ready(downloads, ["e1"])
        XCTAssertTrue(done)
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(downloads.file(for: "e1"))), body)
        XCTAssertNotNil(own.requests(to: "/Items/e1/Download").last?.range, "only the rest should be asked for")
    }

    /// The Mac app asks this before it closes.
    func testSomeoneElsesDownloadCountsWhenTheAppCloses() async throws {
        let server = try FakeServer { request in
            guard request.path.hasSuffix("/Download") else { return .json(#"{"Id":"e1","Name":"e1","Type":"Movie","MediaSources":[{"Id":"e1","Container":"mkv","Size":4000000}]}"#) }
            return .stuck(Data(count: 4_000_000), after: 1_500_000)
        }
        let downloads = Downloads(folder: folder)
        downloads.account = "one"
        XCTAssertFalse(downloads.isLoading)
        downloads.add([Item(id: "e1")], client: client(server, "11111111"))
        let hasBegun = await eventually { (downloads.progress(for: "e1") ?? 0) > 0.2 }
        XCTAssertTrue(hasBegun)
        downloads.account = nil
        XCTAssertFalse(downloads.isBusy)
        XCTAssertTrue(downloads.isLoading)
        await downloads.close()
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: folder.path).contains { $0.hasSuffix(".rest") })
    }

    /// The phone leaves home while the server there still takes the subtitles out of the film.
    func testSubtitlesComeFromTheOtherAddress() async throws {
        func server(_ subtitles: FakeServer.Reply) throws -> FakeServer {
            try FakeServer { request in
                if request.path.contains("/Subtitles/") { return subtitles }
                if request.path.contains("/Images/") { return .status(404) }
                return request.path.hasSuffix("/Download") ? .data(Data(repeating: 7, count: 5000)) : .json(#"{"Id":"e1","Name":"e1","Type":"Movie","MediaSources":[{"Id":"e1","Container":"mkv","Size":5000,"MediaStreams":[{"Index":3,"Type":"Subtitle","Codec":"subrip","IsExternal":true,"IsTextSubtitleStream":true}]}]}"#)
            }
        }
        let home = try server(.stuck(Data(count: 5000), after: 10)), away = try server(.data(Data("1\n00:00:01,000 --> 00:00:02,000\nHello\n".utf8))), downloads = Downloads(folder: folder)
        downloads.account = "one"
        downloads.add([Item(id: "e1")], client: client(home, "11111111"))
        let wasAsked = await eventually { home.requests.contains { $0.path.contains("/Subtitles/") } }
        XCTAssertTrue(wasAsked)
        downloads.connect(client(away, "11111111"))
        let isThere = await eventually { downloads.subtitle(3, for: "e1") != nil }
        XCTAssertTrue(isThere)
    }

    /// The server is gone while it's asked for the subtitles.
    func testSubtitlesAreAskedForAgain() async throws {
        let isBusy = Flag()
        isBusy.isSet = true
        let server = try FakeServer { request in
            if request.path.contains("/Subtitles/") { return isBusy.isSet ? .status(503) : .data(Data("1\n00:00:01,000 --> 00:00:02,000\nHello\n".utf8)) }
            if request.path.contains("/Images/") { return .status(404) }
            return request.path.hasSuffix("/Download") ? .data(Data(repeating: 7, count: 5000)) : .json(#"{"Id":"e1","Name":"e1","Type":"Movie","MediaSources":[{"Id":"e1","Container":"mkv","Size":5000,"MediaStreams":[{"Index":3,"Type":"Subtitle","Codec":"subrip","IsExternal":true,"IsTextSubtitleStream":true}]}]}"#)
        }
        let downloads = Downloads(folder: folder)
        downloads.account = "one"
        downloads.add([Item(id: "e1")], client: client(server, "11111111"))
        let done = await ready(downloads, ["e1"])
        XCTAssertTrue(done)
        let wasAsked = await eventually { server.requests.contains { $0.path.contains("/Subtitles/") } }
        XCTAssertTrue(wasAsked)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertNil(downloads.subtitle(3, for: "e1"))
        isBusy.isSet = false
        downloads.connect(client(server, "11111111"))
        let isThere = await eventually { downloads.subtitle(3, for: "e1") != nil }
        XCTAssertTrue(isThere)
        let isOver = await eventually { downloads.entries.first?.lacksExtras == nil }
        XCTAssertTrue(isOver)
    }

    /// The Mac app is closed while an original is on its way.
    func testClosingTheAppKeepsWhatIsThere() async throws {
        let body = Data((0 ..< 4_000_000).map { UInt8(truncatingIfNeeded: $0 / 7) }), wasAsked = Mutex(false)
        let server = try FakeServer { request in
            guard request.path.hasSuffix("/Download") else { return .json(#"{"Id":"e1","Name":"e1","Type":"Movie","MediaSources":[{"Id":"e1","Container":"mkv","Size":4000000}]}"#) }
            return wasAsked.withLock { asked in defer { asked = true }; return asked } ? .file(body, breaksAt: nil) : .stuck(body, after: 1_500_000)
        }
        let first = Downloads(folder: folder)
        first.account = "one"
        first.add([Item(id: "e1")], client: client(server, "11111111"))
        let hasBegun = await eventually { (first.progress(for: "e1") ?? 0) > 0.2 }
        XCTAssertTrue(hasBegun)
        await first.close()
        let second = Downloads(folder: folder)
        second.account = "one"
        // Someone signed in again meanwhile.
        second.connect(JellyfinClient(base: server.url, token: "new", userID: "11111111", version: "12.4.0"))
        let done = await ready(second, ["e1"])
        XCTAssertTrue(done)
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(second.file(for: "e1"))), body)
        let last = try XCTUnwrap(server.requests(to: "/Items/e1/Download").last)
        XCTAssertNotNil(last.range, "only the rest should be asked for")
        XCTAssertEqual(last.authorization?.contains("\"new\""), true, "the old sign-in may not work anymore")
    }

    /// A server that's busy when something is added isn't a reason to give up on it.
    func testAServerThatIsBusyIsAskedAgain() async throws {
        let isBusy = Flag(), body = Data(repeating: 7, count: 5000)
        isBusy.isSet = true
        let server = try FakeServer { request in
            if isBusy.isSet { return .status(503) }
            return request.path.hasSuffix("/Download") ? .data(body) : .json(#"{"Id":"e1","Name":"e1","Type":"Movie","MediaSources":[{"Id":"e1","Container":"mkv","Size":5000}]}"#)
        }
        for isAway in [false, true] {
            let downloads = Downloads(folder: folder.appending(path: "\(isAway)"))
            downloads.waits = [0.2]
            downloads.account = "one"
            downloads.isAway = isAway
            isBusy.isSet = true
            downloads.add([Item(id: "e1")], client: client(server, "11111111"))
            if isAway { try await Task.sleep(for: .seconds(1)) } else { let hasStopped = await eventually { downloads.entries.first?.isInterrupted == true }; XCTAssertTrue(hasStopped) }
            XCTAssertTrue(downloads.hasMore)
            isBusy.isSet = false
            // Nobody has to do anything about it while the app is away.
            if !isAway { downloads.connect(client(server, "11111111")) }
            let done = await ready(downloads, ["e1"])
            XCTAssertTrue(done, "\(isAway)")
        }
    }

    /// A film that's playing gets the connection for itself, and what was on its way goes on afterwards.
    func testADownloadMakesRoomForAFilm() async throws {
        let body = Data((0 ..< 4_000_000).map { UInt8(truncatingIfNeeded: $0 / 7) })
        let server = try FakeServer { request in
            guard request.path.hasSuffix("/Download") else { return .json(#"{"Id":"\#(request.path.suffix(2))","Name":"e","Type":"Movie","MediaSources":[{"Id":"e","Container":"mkv","Size":4000000}]}"#) }
            return .file(body, breaksAt: nil)
        }
        let downloads = Downloads(folder: folder)
        downloads.account = "one"
        downloads.hold(true)
        downloads.add([Item(id: "e1"), Item(id: "e2")], client: client(server, "11111111"))
        try await Task.sleep(for: .seconds(1))
        XCTAssertTrue(server.requests(to: "/Items/e1/Download").isEmpty)
        XCTAssertTrue(downloads.entries.allSatisfy { $0.failed == nil && !$0.isComplete })
        downloads.hold(false)
        let done = await ready(downloads, ["e1", "e2"])
        XCTAssertTrue(done)
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(downloads.file(for: "e2"))), body)
    }

    /// The same for the original of something that's made smaller here, while it's read.
    func testAnOriginalThatIsReadMakesRoomForAFilm() async throws {
        let body = Data((0 ..< 30_000_000).map { UInt8(truncatingIfNeeded: $0 / 7) }), server = try FakeServer { _ in .data(body) }
        let source = FilmSource(server.url.appending(path: "film")), length = body.count
        try source.open()
        source.hold(true)
        let read = Task.detached { () -> Data in var all = Data(); while !source.isAtEnd { all += try source.read(min(1_000_000, length - all.count)) }; return all }
        try await Task.sleep(for: .seconds(0.5))
        let asked = server.requests.count
        XCTAssertLessThan(asked, 3)
        source.hold(false)
        let all = try await read.value
        XCTAssertEqual(all, body)
        XCTAssertEqual(server.requests.count, 8, "every piece once")
        source.stop()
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

    /// A reply about the cancelled size can come back after a new download of the same film was added.
    func testReplacingASmallerDownloadWithTheOriginal() async throws {
        let body = Data(repeating: 7, count: 5000)
        for refuses in [false, true] {
            let gate = DispatchSemaphore(value: 0), first = Mutex(true)
            let server = try FakeServer { request in
                if request.path.hasSuffix("/Download") { return .data(body) }
                guard request.path == "/Items/e1" else { return .status(404) }
                if first.withLock({ value in defer { value = false }; return value }) {
                    gate.wait()
                    if refuses { return .status(403) }
                }
                return .json(#"{"Id":"e1","Type":"Movie","RunTimeTicks":600000000,"MediaSources":[{"Id":"e1","Container":"mkv","MediaStreams":[{"Index":0,"Type":"Video","Width":1920,"Height":1080}]}]}"#)
            }
            let place = folder.appending(path: "\(refuses)"), downloads = Downloads(folder: place)
            let film = Item(id: "e1", type: "Movie"), client = client(server, "11111111")
            downloads.account = "one"
            downloads.pause(.playing, true)
            downloads.add([film], size: .sd, client: client)
            let asked = await eventually { !server.requests(to: "/Items/e1").isEmpty }
            XCTAssertTrue(asked)
            downloads.remove(item: film.id)
            downloads.add([film], client: client)
            gate.signal()
            let answered = await eventually { downloads.entries.first?.failed != nil || downloads.entries.first?.fileName.isEmpty == false }
            XCTAssertTrue(answered)
            let entry = try XCTUnwrap(downloads.entries.first)
            XCTAssertNil(entry.failed)
            XCTAssertNil(entry.size)
            guard entry.failed == nil, entry.size == nil else { continue }
            let done = await ready(downloads, [film.id])
            XCTAssertTrue(done)
            XCTAssertEqual(try Data(contentsOf: XCTUnwrap(downloads.file(for: film.id))), body)
            let reopened = Downloads(folder: place)
            reopened.account = "one"
            XCTAssertEqual(reopened.entry(for: film.id)?.id, entry.id)
        }
    }

    func testCancellingALookupLetsTheNextEpisodeStart() async throws {
        let server = try FakeServer { request in
            if request.path == "/Items/e1" { return .after(60, .status(403)) }
            if request.path.hasSuffix("/Download") { return .data(Data(repeating: 4, count: 5000)) }
            return .json(#"{"Id":"e2","Type":"Episode","MediaSources":[{"Id":"e2","Container":"mkv","Size":5000}]}"#)
        }
        let downloads = Downloads(folder: folder)
        downloads.account = "one"
        downloads.add([Item(id: "e1"), Item(id: "e2")], client: client(server, "11111111"))
        let asked = await eventually { !server.requests(to: "/Items/e1").isEmpty }
        XCTAssertTrue(asked)
        downloads.remove(item: "e1")
        // Well before the first request's 20 second timeout.
        let started = await eventually(within: 8) { !server.requests(to: "/Items/e2").isEmpty }
        XCTAssertTrue(started)
        if started {
            let done = await ready(downloads, ["e2"])
            XCTAssertTrue(done)
        }
    }

    /// The connection can disappear before the server has even said how big the file is.
    func testAPendingLookupFollowsTheServer() async throws {
        let home = try FakeServer { _ in .after(60, .status(403)) }
        // Without a picture Bloom asks for the episode again to see if the server is still there.
        let pixel = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==")!
        let body = Data(repeating: 7, count: 5000)
        let away = try FakeServer { request in
            if request.path.contains("/Images/") { return .data(pixel) }
            if request.path.hasSuffix("/Download") { return .data(body) }
            guard let id = request.path.split(separator: "/").last, id == "e1" || id == "e2" else { return .status(404) }
            return .json(#"{"Id":"\#(id)","Type":"Episode","ImageTags":{"Primary":"still"},"MediaSources":[{"Id":"\#(id)","Container":"mkv","Size":5000}]}"#)
        }
        let downloads = Downloads(folder: folder)
        downloads.account = "one"
        downloads.add([Item(id: "e1"), Item(id: "e2")], client: client(home, "11111111"))
        let asked = await eventually { !home.requests(to: "/Items/e1").isEmpty }
        XCTAssertTrue(asked)
        downloads.connect(client(away, "11111111"))
        let resumed = await eventually(within: 8) { !away.requests(to: "/Items/e1").isEmpty }
        XCTAssertTrue(resumed)
        guard resumed else { return }
        let done = await ready(downloads, ["e1", "e2"])
        XCTAssertTrue(done)
        let pictures = await eventually { downloads.picture(for: "e1") != nil && downloads.picture(for: "e2") != nil }
        XCTAssertTrue(pictures)
        XCTAssertTrue(home.requests(to: "/Items/e2").isEmpty)
        for id in ["e1", "e2"] {
            XCTAssertTrue(home.requests(to: "/Items/\(id)/Download").isEmpty)
            XCTAssertEqual(away.requests(to: "/Items/\(id)").count, 1)
            XCTAssertEqual(away.requests(to: "/Items/\(id)/Download").count, 1)
            XCTAssertEqual(try Data(contentsOf: XCTUnwrap(downloads.file(for: id))), body)
        }
    }

    func testAReplacedDownloadIgnoresAnOldError() async throws {
        let server = try server(), downloads = Downloads(folder: folder)
        let item = Item(id: "e1"), client = client(server, "11111111")
        downloads.account = "one"
        downloads.hold(true)
        downloads.add([item], client: client)
        let lookedUp = await eventually { downloads.entries.first?.fileName.isEmpty == false }
        XCTAssertTrue(lookedUp)
        let old = try XCTUnwrap(downloads.entries.first)
        downloads.remove(old)
        downloads.add([item], client: client)
        downloads.stopped(old.id, NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC)))
        XCTAssertTrue(downloads.isComing(item.id))
        XCTAssertNotEqual(try saved().first?.id, old.id)
        XCTAssertEqual(try saved(), downloads.entries)
        XCTAssertNil(downloads.entries.first?.failed)
        guard downloads.entries.first?.failed == nil else { return }
        downloads.hold(false)
        let done = await ready(downloads, [item.id])
        XCTAssertTrue(done)
        downloads.remove(old)
        XCTAssertNotNil(downloads.file(for: item.id))
    }

    func testOldDownloadsStillMatchTheirBackgroundTransfers() throws {
        let entry = Downloads.Entry(item: Item(id: "e1"), fileName: "film.mkv", account: "one")
        let restored = try JSONDecoder().decode(Downloads.Entry.self, from: JSONEncoder().encode(entry))
        XCTAssertEqual(restored.id, "one|e1")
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
        let done = await ready(downloads, ["e1"])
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
        let done = await ready(downloads, ["e1"])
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
        let done = await ready(downloads, ["e1"])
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
