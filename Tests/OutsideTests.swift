#if os(iOS)
import XCTest
@testable import Bloom

/// Making videos smaller while the app isn't on the screen, with a system that says what a test wants. The real one can't be asked in a simulator.
@MainActor
final class OutsideTests: XCTestCase {
    private final class System: BackgroundTime {
        var asks = 0, laters = 0, isHard = false, given: (@MainActor (any BackgroundPermission) -> Void)?
        func ask(_: String, _: String, _ given: @escaping @MainActor (any BackgroundPermission) -> Void) { asks += 1; self.given = given }
        func askForLater(isHard: Bool) { laters += 1; self.isHard = isHard }
        func forget() { given = nil; laters = 0; isHard = false }
    }

    private final class Permission: BackgroundPermission {
        let isShown: Bool
        init(isShown: Bool = true) { self.isShown = isShown }
        var shares: [Double] = [], titles: [String] = [], subtitles: [String] = [], ended: Bool?, takeBack: (@MainActor () -> Void)?
        func tell(_ title: String, _ subtitle: String, share: Double) { shares.append(share); titles.append(title); subtitles.append(subtitle) }
        func whenEnded(_ work: @escaping @MainActor () -> Void) { takeBack = work }
        func end(isSuccess: Bool) { XCTAssertNil(ended, "It can only be ended once"); ended = isSuccess }
    }

    private var folder: URL!, isInFront = true, server: FakeServer?
    private let isBroken = Flag()

    override func setUp() async throws { folder = FileManager.default.temporaryDirectory.appending(path: "bloom-tests-" + UUID().uuidString) }
    override func tearDown() async throws { try? FileManager.default.removeItem(at: folder) }

    /// A server with a film that never gets anywhere: it's busy, or what it sends isn't a film.
    private func makeServer() throws -> FakeServer {
        try FakeServer { [isBroken] request in
            if request.path.contains("/other/stream") { return .status(503) }
            if request.path.contains("/slow/stream") { return .after(60, .status(503)) }
            if request.path.contains("/stream") { return isBroken.isSet ? .data(Data(repeating: 1, count: 300_000)) : .status(503) }
            if request.path.contains("/Images/") { return .status(404) }
            let id = ["other", "slow"].first(where: request.path.hasSuffix) ?? "film"
            return .json(#"{"Id":"\#(id)","Name":"\#(id)","Type":"Movie","RunTimeTicks":400000000,"MediaSources":[{"Id":"\#(id)","Container":"mkv","Size":900000000,"RunTimeTicks":400000000,"MediaStreams":[{"Index":0,"Type":"Video","Codec":"h264","Width":1280,"Height":720,"AverageFrameRate":24}]}]}"#)
        }
    }

    private func start(_ ids: [String] = ["film"]) async throws -> (Downloads, ConvertingOutside, System) {
        let downloads = Downloads(folder: folder), system = System(), outside = ConvertingOutside(downloads, time: system) { [weak self] in self?.isInFront ?? false }
        downloads.account = "one"
        downloads.waits = [0.05, 0.1]
        outside.second = 0.05
        downloads.onChange = { outside.update() }
        let server = try makeServer()
        self.server = server
        downloads.add(ids.map { Item(id: $0, type: "Movie") }, size: .sd, client: JellyfinClient(base: server.url, token: "t", userID: "11111111", version: "12.4.0"))
        let isGoing = await eventually { downloads.entries.allSatisfy { !$0.fileName.isEmpty } }
        XCTAssertTrue(isGoing)
        return (downloads, outside, system)
    }

    private func leave(_ outside: ConvertingOutside) { isInFront = false; outside.left() }
    private func comeBack(_ outside: ConvertingOutside) { isInFront = true; outside.returned() }

    /// The one thing that went wrong most: a short break in the connection gave the permission back, and the Lock Screen said that it had failed.
    func testABrokenConnectionKeepsThePermission() async throws {
        let (downloads, outside, system) = try await start()
        XCTAssertEqual(system.asks, 1, "asked while someone looks")
        let permission = Permission()
        system.given?(permission)
        leave(outside)
        XCTAssertTrue(downloads.pauses.isEmpty)
        // Longer than all the waits together.
        try await Task.sleep(for: .seconds(1.5))
        XCTAssertNil(permission.ended)
        XCTAssertTrue(outside.isAllowed)
        XCTAssertNil(downloads.entries.first?.failed)
        XCTAssertEqual(system.asks, 1)
        XCTAssertFalse(permission.subtitles.contains("Open Bloom to continue"))
        downloads.remove(item: "film")
        XCTAssertEqual(permission.ended, true)
        XCTAssertFalse(outside.isAllowed)
    }

    /// Someone else signs in while a video is being made smaller. It goes on, but the permission for it was gone.
    func testSomeoneElseSignsInMeanwhile() async throws {
        let (downloads, outside, system) = try await start(["slow"]), permission = Permission()
        try XCTUnwrap(system.given)(permission)
        let isAtIt = await eventually { [server] in server?.requests.contains { $0.path.contains("/slow/stream") } == true }
        XCTAssertTrue(isAtIt)
        downloads.account = "two"
        outside.update()
        XCTAssertNil(permission.ended)
        leave(outside)
        XCTAssertTrue(downloads.pauses.isEmpty)
        try await Task.sleep(for: .seconds(0.3))
        XCTAssertNil(permission.ended)
        XCTAssertEqual(permission.titles.last, "slow")
        downloads.account = "one"
        downloads.remove(item: "slow")
        XCTAssertEqual(permission.ended, true)
    }

    func testTheSystemTakesItBack() async throws {
        let (downloads, outside, system) = try await start(), permission = Permission()
        system.given?(permission)
        leave(outside)
        permission.takeBack?()
        XCTAssertEqual(permission.ended, true, "it only waits, and hasn't failed")
        XCTAssertEqual(permission.subtitles.last, "Open Bloom to continue")
        XCTAssertEqual(downloads.pauses, [.away])
        XCTAssertNil(downloads.entries.first?.failed)
        XCTAssertGreaterThan(system.laters, 0, "the system is asked for another chance")
        XCTAssertEqual(system.asks, 1, "it can't be asked from outside the screen")

        comeBack(outside)
        XCTAssertTrue(downloads.pauses.isEmpty)
        XCTAssertEqual(system.asks, 2)
        downloads.remove(item: "film")
    }

    /// Someone starts a download and locks the phone right away.
    func testPermissionThatComesAfterLeaving() async throws {
        let (downloads, outside, system) = try await start(), given = try XCTUnwrap(system.given), permission = Permission()
        leave(outside)
        XCTAssertEqual(downloads.pauses, [.away])
        given(permission)
        XCTAssertTrue(downloads.pauses.isEmpty)
        XCTAssertNil(permission.ended)
        downloads.remove(item: "film")
        XCTAssertEqual(permission.ended, true)
    }

    /// The system closed the app in the middle, and hours later starts it only for this.
    func testAnotherChanceLater() async throws {
        let (downloads, outside, system) = try await start(), permission = Permission(isShown: false)
        leave(outside)
        XCTAssertEqual(downloads.pauses, [.away])
        var reconnects = 0
        outside.reconnect = { reconnects += 1 }
        outside.woken(permission)
        let goesOn = await eventually { downloads.pauses.isEmpty }
        XCTAssertTrue(goesOn)
        XCTAssertEqual(reconnects, 1, "the server can be somewhere else by now")
        XCTAssertNil(permission.ended)
        permission.takeBack?()
        XCTAssertEqual(permission.ended, true)
        XCTAssertEqual(downloads.pauses, [.away])
        XCTAssertEqual(system.asks, 1)
        downloads.remove(item: "film")
    }

    /// Someone picks up the phone in the middle of that. What the system gave for the night ends then, and the other kind goes on when the app is left again.
    func testSomeoneComesBackInTheMiddle() async throws {
        let (downloads, outside, system) = try await start(), night = Permission(isShown: false)
        leave(outside)
        outside.woken(night)
        let goesOn = await eventually { downloads.pauses.isEmpty }
        XCTAssertTrue(goesOn)
        comeBack(outside)
        XCTAssertEqual(night.ended, true)
        XCTAssertEqual(system.asks, 2)
        let permission = Permission()
        system.given?(permission)
        leave(outside)
        XCTAssertTrue(downloads.pauses.isEmpty)
        XCTAssertNil(permission.ended)
        downloads.remove(item: "film")
    }

    /// The system can take it back while the server is still being looked for, and give the next one.
    func testTwoChancesInARow() async throws {
        let (downloads, outside, _) = try await start(), first = Permission(isShown: false), second = Permission(isShown: false)
        leave(outside)
        var searches: [CheckedContinuation<Void, Never>] = []
        outside.reconnect = { await withCheckedContinuation { searches.append($0) } }
        outside.woken(first)
        let isLooking = await eventually { searches.count == 1 }
        XCTAssertTrue(isLooking)
        first.takeBack?()
        XCTAssertEqual(first.ended, true)
        outside.woken(second)
        let looksAgain = await eventually { searches.count == 2 }
        XCTAssertTrue(looksAgain)
        searches[0].resume()
        try await Task.sleep(for: .seconds(0.2))
        XCTAssertNil(second.ended)
        XCTAssertEqual(downloads.pauses, [.away])
        searches[1].resume()
        let goesOn = await eventually { downloads.pauses.isEmpty }
        XCTAssertTrue(goesOn)
        XCTAssertNil(second.ended)
        downloads.remove(item: "film")
    }

    /// The server was gone for so long that it gave up. Making a video smaller is still hard work, which the system ends after a minute without power.
    func testWhatBrokeOffWaitsForPower() async throws {
        let (downloads, outside, system) = try await start()
        let hasStopped = await eventually(within: 30) { downloads.entries.first?.isInterrupted == true }
        XCTAssertTrue(hasStopped)
        leave(outside)
        XCTAssertGreaterThan(system.laters, 0)
        XCTAssertTrue(system.isHard)
        // The app was started for this, and nobody is signed in yet.
        downloads.account = nil
        outside.woken(Permission(isShown: false))
        XCTAssertTrue(system.isHard)
        downloads.account = "one"
        downloads.remove(item: "film")
    }

    /// A film in picture in picture holds it up, and it goes on once that's over.
    func testAFilmThatPlaysOutsideTheApp() async throws {
        let (downloads, outside, system) = try await start(), permission = Permission()
        system.given?(permission)
        downloads.pause(.playing, true)
        outside.update()
        XCTAssertEqual(permission.ended, true, "on the screen it's asked for again afterwards")
        downloads.pause(.playing, false)
        XCTAssertEqual(system.asks, 2)
        let next = Permission()
        system.given?(next)
        leave(outside)
        downloads.pause(.playing, true)
        outside.update()
        XCTAssertNil(next.ended, "outside of it nobody could ask")
        // However long it plays, there's time for the rest afterwards.
        outside.patience = 5
        try await Task.sleep(for: .seconds(0.6))
        XCTAssertNil(next.ended)
        downloads.pause(.playing, false)
        XCTAssertTrue(downloads.pauses.isEmpty)
        try await Task.sleep(for: .seconds(0.1))
        XCTAssertNil(next.ended)
        downloads.remove(item: "film")
    }

    /// The system ends what doesn't move and calls it a failure, so it moves a little while the server is gone. If that takes long, it's given back.
    func testAServerThatIsGoneForLong() async throws {
        let (downloads, outside, system) = try await start(), permission = Permission()
        system.given?(permission)
        leave(outside)
        XCTAssertGreaterThan(system.laters, 0, "the system can close the app without a word, so there has to be another chance already")
        XCTAssertTrue(system.isHard, "it would be ended after a minute without power")
        try await Task.sleep(for: .seconds(1))
        XCTAssertNil(permission.ended)
        XCTAssertGreaterThan(permission.shares.count, 10)
        XCTAssertEqual(permission.shares, permission.shares.sorted())
        XCTAssertGreaterThan(try XCTUnwrap(permission.shares.last), try XCTUnwrap(permission.shares.first))
        XCTAssertLessThan(try XCTUnwrap(permission.shares.last), 0.001, "nobody should see it")
        outside.patience = 5
        let hasEnded = await eventually { permission.ended != nil }
        XCTAssertTrue(hasEnded)
        XCTAssertEqual(permission.ended, true)
        XCTAssertEqual(permission.subtitles.last, "Open Bloom to continue")
        XCTAssertEqual(downloads.pauses, [.away])
        XCTAssertNil(downloads.entries.first?.failed)
        downloads.remove(item: "film")
    }

    /// Someone paused a film and locked the phone. It's still open in the player, but doesn't keep anything from going on.
    func testAPausedFilmIsNotInTheWay() async throws {
        let (downloads, outside, _) = try await start(), permission = Permission()
        var plays = false
        outside.film = { (true, plays) }
        downloads.pause(.playing, true)
        leave(outside)
        XCTAssertEqual(downloads.pauses, [.playing, .away])
        outside.woken(permission)
        let goesOn = await eventually { downloads.pauses.isEmpty }
        XCTAssertTrue(goesOn)
        XCTAssertNil(permission.ended)
        // Played again in the small window, it comes first.
        plays = true
        let waits = await eventually { downloads.pauses == [.playing] }
        XCTAssertTrue(waits)
        XCTAssertNil(permission.ended)
        plays = false
        comeBack(outside)
        XCTAssertEqual(downloads.pauses, [.playing], "it's still open on the screen")
        downloads.remove(item: "film")
    }

    /// One that can't be made doesn't stop the others, and doesn't make those a failure.
    func testOneThatCannotBeMadeIsLeftOut() async throws {
        let (downloads, outside, system) = try await start(["film", "other"]), permission = Permission()
        system.given?(permission)
        leave(outside)
        isBroken.isSet = true
        // The other one is only begun once the first is out of the way.
        let isNext = await eventually(within: 40) { [server] in server?.requests.contains { $0.path.contains("/other/stream") } == true }
        XCTAssertTrue(isNext)
        try await Task.sleep(for: .seconds(0.5))
        XCTAssertTrue(downloads.hasToConvert)
        XCTAssertEqual(downloads.converts?.item.id, "other", "the card says what it waits for")
        XCTAssertNil(downloads.entries.first { $0.item.id == "film" }?.failed, "nobody looks, so it isn't a failure yet")
        XCTAssertNil(permission.ended)
        XCTAssertTrue(downloads.pauses.isEmpty)
        permission.takeBack?()
        XCTAssertEqual(permission.ended, true)
        comeBack(outside)
        let isTried = await eventually(within: 40) { downloads.entries.first { $0.item.id == "film" }?.failed != nil }
        XCTAssertTrue(isTried, "on the screen it has another chance, and there it's a failure")
        for id in ["film", "other"] { downloads.remove(item: id) }
    }

    /// The phone runs out of space, or it's not known whether the film or the system is to blame. Nothing happens until the app is open.
    func testWhatIsTriedAgainOnTheScreen() async throws {
        let (downloads, outside, system) = try await start(), permission = Permission()
        system.given?(permission)
        leave(outside)
        isBroken.isSet = true
        let hasEnded = await eventually(within: 40) { permission.ended != nil }
        XCTAssertTrue(hasEnded)
        XCTAssertEqual(permission.ended, true)
        XCTAssertEqual(permission.subtitles.last, "Open Bloom to continue")
        XCTAssertEqual(downloads.overview?.waits, .app)
        XCTAssertNil(downloads.entries.first?.failed)
        downloads.remove(item: "film")
    }

    /// One that failed earlier is still in the list, and another one is cancelled. The card said that the first had failed just now.
    func testACancelledOneSaysNothingAboutOthers() async throws {
        isBroken.isSet = true
        let (downloads, _, system) = try await start(), client = try XCTUnwrap(downloads.client)
        let hasFailed = await eventually(within: 30) { downloads.entries.first?.failed != nil }
        XCTAssertTrue(hasFailed)
        XCTAssertEqual(downloads.conversions?.hasFailed, true)
        downloads.add([Item(id: "other", type: "Movie")], size: .sd, client: client)
        let isGoing = await eventually { downloads.entries.last?.fileName.isEmpty == false }
        XCTAssertTrue(isGoing)
        let permission = Permission()
        try XCTUnwrap(system.given)(permission)
        downloads.remove(item: "other")
        XCTAssertEqual(permission.ended, true)
        XCTAssertEqual(Set(permission.titles), ["other"])
        XCTAssertFalse(permission.subtitles.contains("Couldn't be downloaded"))
        downloads.remove(item: "film")
    }

    /// Only what really can't be done is a failure.
    func testAFilmThatCannotBeMade() async throws {
        let (_, _, system) = try await start(), permission = Permission()
        system.given?(permission)
        isBroken.isSet = true
        let hasEnded = await eventually(within: 30) { permission.ended != nil }
        XCTAssertTrue(hasEnded)
        XCTAssertEqual(permission.ended, false)
        XCTAssertEqual(permission.subtitles.last, "Couldn't be downloaded")
    }
}
#endif
