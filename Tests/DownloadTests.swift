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
}
