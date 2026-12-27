import MediaPlayer
import XCTest
@testable import Bloom

/// The song after the one that's playing is ready before it's needed. Silent files from a pretend server.
@MainActor
final class NextSongTests: XCTestCase {
    private var manager: PlaybackManager!

    /// Songs are named by their length in seconds, and by how the server treats them:
    /// "slow" ones stop coming after twenty seconds' worth, and "dropped" ones do too but go on when they're asked for again,
    /// "converted" ones are only sent converted, "broken" ones only play that way, and "unsure" ones aren't found the first time they're asked about.
    private func start(_ songs: String..., from place: Int = 0, on server: FakeServer) {
        let defaults = UserDefaults(suiteName: "next-song")!
        defaults.removePersistentDomain(forName: "next-song")
        let preferences = Preferences(defaults: defaults)
        preferences.muted = true
        manager = PlaybackManager(preferences: preferences)
        manager.use(client(server))
        manager.play(songs.map(item), at: place)
    }

    private func client(_ server: FakeServer, path: String = "") -> JellyfinClient { JellyfinClient(base: server.url.appending(path: path), token: "t", userID: "user", version: "12.4.0") }

    private func server() throws -> FakeServer {
        let asked = Asked()
        return try FakeServer { request in
            let words = request.path.split(separator: "/").map(String.init)
            guard let id = words.first(where: { $0.contains("-") }) else { return .json("{}") }
            let seconds = Int(id.split(separator: "-").last ?? "") ?? 1, file = silence(seconds: seconds)
            if request.path.hasSuffix("/PlaybackInfo") {
                if id.hasPrefix("unsure"), asked.isFirst(id) { return .status(500) }
                let isDirect = !id.hasPrefix("converted") && request.json["EnableDirectPlay"] as? Bool != false
                return .json(#"{"MediaSources":[{"Id":"\#(id)","Container":"wav","Bitrate":128000,"RunTimeTicks":\#(seconds * 10_000_000),"SupportsDirectPlay":\#(isDirect),"SupportsTranscoding":true,"TranscodingUrl":"/audio/\#(id)/converted.wav","MediaStreams":[]}],"PlaySessionId":"s"}"#)
            }
            if request.path.hasSuffix("/converted.wav") { return .data(file) }
            if request.path.contains("/stream"), id.hasPrefix("dropped"), request.range.map({ $0.hasPrefix("bytes=0-") }) ?? true { return .file(file, breaksAt: 16000 * 20) }
            if request.path.contains("/stream") { return id.hasPrefix("broken") ? .status(404) : id.hasPrefix("slow") ? .stuck(file, after: 16000 * 20) : .data(file) }
            if words.count <= 4, words.contains("Items") { return .json(#"{"Id":"\#(id)","Name":"\#(id)","Type":"\#(id.contains("film") ? "Movie" : "Audio")","RunTimeTicks":\#(seconds * 10_000_000)}"#) }
            return .status(404)
        }
    }

    private final class Asked: @unchecked Sendable {
        private let lock = NSLock()
        private var ids = Set<String>()
        func isFirst(_ id: String) -> Bool { lock.withLock { ids.insert(id).inserted } }
    }

    override func tearDown() async throws {
        manager?.stop()
        manager = nil
    }

    private func item(_ id: String) -> Item {
        var item = Item(id: id, name: id, type: id.contains("film") ? "Movie" : "Audio")
        item.runTimeTicks = 10_000_000 * (Int64(id.split(separator: "-").last ?? "") ?? 1)
        return item
    }

    private func isOpen(_ id: String) -> Bool { manager.isReady(for: item(id)).open }
    private func isKnown(_ id: String) -> Bool { manager.isReady(for: item(id)).known }
    private func plays(_ id: String) -> Bool { manager.openedID == id && manager.position > 0.2 && !manager.isPreparing }
    private func ids(_ server: FakeServer, _ path: String) -> [String] { server.requests(to: path).compactMap { $0.json["ItemId"] as? String } }
    private func files(_ server: FakeServer, _ id: String) -> Int { server.requests.filter { $0.path.contains("\(id)/stream") || $0.path.contains("\(id)/converted") }.count }

    func testTheNextSongIsOpenBeforeThisOneEnds() async throws {
        let server = try server()
        start("a-5", "b-30", on: server)
        let opened = await eventually { self.isOpen("b-30") && self.files(server, "b-30") > 0 }
        XCTAssertTrue(opened)
        XCTAssertEqual(manager.openedID, "a-5")
        XCTAssertEqual(ids(server, "/Sessions/Playing"), ["a-5"])
        let before = files(server, "b-30")
        let moved = await eventually(within: 20) { self.plays("b-30") && self.ids(server, "/Sessions/Playing").count == 2 }
        XCTAssertTrue(moved)
        XCTAssertLessThan(manager.position, 20)
        XCTAssertEqual(MPNowPlayingInfoCenter.default().nowPlayingInfo?[MPMediaItemPropertyTitle] as? String, "b-30")
        // What was open is what plays: nothing was asked for twice.
        XCTAssertEqual(server.requests(to: "/Items/b-30/PlaybackInfo").count, 1)
        XCTAssertEqual(server.requests(to: "/Items/b-30").count, 1)
        XCTAssertEqual(files(server, "b-30"), before)
        XCTAssertEqual(ids(server, "/Sessions/Playing"), ["a-5", "b-30"])
        XCTAssertEqual(ids(server, "/Sessions/Playing/Stopped"), ["a-5"])
    }

    /// On a line that can hardly keep up, a second song would take what the first one needs. The server's answer about it is small.
    func testASongThatIsStillComingInHasTheLineForItself() async throws {
        let server = try server()
        start("slow-120", "b-30", on: server)
        let known = await eventually { self.isKnown("b-30") && self.manager.bufferedEnd > 19 }
        XCTAssertTrue(known)
        try await Task.sleep(for: .seconds(1))
        XCTAssertFalse(isOpen("b-30"))
        XCTAssertEqual(files(server, "b-30"), 0)
        manager.next()
        let moved = await eventually { self.plays("b-30") }
        XCTAssertTrue(moved)
        XCTAssertEqual(server.requests(to: "/Items/b-30/PlaybackInfo").count, 1)
    }

    /// Next is pressed in the middle of songs, which come in a minute at a time.
    func testAMinuteInHandIsEnoughToOpenTheNext() async throws {
        let server = try server()
        start("a-600", "b-600", on: server)
        let opened = await eventually { self.isOpen("b-600") }
        XCTAssertTrue(opened)
        XCTAssertLessThan(manager.bufferedEnd, 120)
        manager.next()
        let moved = await eventually { self.plays("b-600") && self.ids(server, "/Sessions/Playing").count == 2 }
        XCTAssertTrue(moved)
        XCTAssertEqual(server.requests(to: "/Items/b-600/PlaybackInfo").count, 1)
        XCTAssertEqual(ids(server, "/Sessions/Playing"), ["a-600", "b-600"])
    }

    func testTheOneThatNowComesNextTakesItsPlace() async throws {
        let server = try server()
        start("a-60", "b-60", "c-60", on: server)
        func turns(to id: String?) async -> Bool { await eventually { ["a-60", "b-60", "c-60", "d-60"].allSatisfy { self.isKnown($0) == ($0 == id) } && (id.map(self.isOpen) ?? true) } }
        let first = await turns(to: "b-60")
        XCTAssertTrue(first)
        manager.playNext([item("d-60")])
        let inserted = await turns(to: "d-60")
        XCTAssertTrue(inserted)
        manager.remove(manager.queue[1])
        let removed = await turns(to: "b-60")
        XCTAssertTrue(removed)
        manager.move(from: [2], to: 1)
        let sorted = await turns(to: "c-60")
        XCTAssertTrue(sorted)
        manager.setRepeat(.one)
        let again = await turns(to: nil)
        XCTAssertTrue(again)
        manager.setRepeat(.none)
        let once = await turns(to: "c-60")
        XCTAssertTrue(once)
        manager.setSleepTimer(.endOfItem)
        let sleeps = await turns(to: nil)
        XCTAssertTrue(sleeps)
        manager.setSleepTimer(nil)
        let wakes = await turns(to: "c-60")
        XCTAssertTrue(wakes)
        manager.clearUpcoming()
        let cleared = await turns(to: nil)
        XCTAssertTrue(cleared)
        // A list of one starts again by itself, as before.
        manager.setRepeat(.all)
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertFalse(isKnown("a-60"))
        XCTAssertEqual(ids(server, "/Sessions/Playing"), ["a-60"])
    }

    func testShufflingLooksAtTheNewOrder() async throws {
        let server = try server()
        start("a-60", "b-60", "c-60", "d-60", "e-60", on: server)
        let opened = await eventually { self.isOpen("b-60") }
        XCTAssertTrue(opened)
        for _ in 0 ..< 4 {
            manager.toggleShuffle()
            let next = try XCTUnwrap(manager.nextEntry?.item.id)
            let turned = await eventually { self.manager.queue.allSatisfy { self.isKnown($0.item.id) == ($0.item.id == next) } && self.isOpen(next) }
            XCTAssertTrue(turned)
        }
    }

    func testTheFirstSongIsReadyWhenTheListStartsAgain() async throws {
        let server = try server()
        start("a-60", "b-60", from: 1, on: server)
        let started = await eventually { self.plays("b-60") }
        XCTAssertTrue(started)
        XCTAssertFalse(isKnown("a-60"))
        manager.setRepeat(.all)
        let opened = await eventually { self.isOpen("a-60") }
        XCTAssertTrue(opened)
        manager.next()
        let moved = await eventually { self.plays("a-60") }
        XCTAssertTrue(moved)
        XCTAssertEqual(server.requests(to: "/Items/a-60/PlaybackInfo").count, 1)
    }

    func testASongPlayedOutOfOrder() async throws {
        let server = try server()
        start("a-60", "b-60", "c-60", "d-60", on: server)
        let opened = await eventually { self.isOpen("b-60") }
        XCTAssertTrue(opened)
        manager.jump(to: manager.queue[2])
        let moved = await eventually { self.plays("c-60") && self.isOpen("d-60") && self.ids(server, "/Sessions/Playing").count == 2 }
        XCTAssertTrue(moved)
        XCTAssertFalse(isKnown("b-60"))
        XCTAssertEqual(ids(server, "/Sessions/Playing"), ["a-60", "c-60"])
        XCTAssertEqual(ids(server, "/Sessions/Playing/Stopped"), ["a-60"])
    }

    /// A long one may play for an hour before the next has its turn, and the server hangs up when nobody reads for a while.
    func testItWaitsForAsLongAsItTakes() async throws {
        PlaybackManager.knownFor = 0.5
        defer { PlaybackManager.knownFor = 900 }
        let server = try server()
        start("a-600", "dropped-120", on: server)
        let opened = await eventually { self.isOpen("dropped-120") && self.files(server, "dropped-120") > 0 && self.manager.position > 2 }
        XCTAssertTrue(opened)
        XCTAssertEqual(files(server, "dropped-120"), 1)
        manager.next()
        // More than what was there comes in, from where it broke off.
        let moved = await eventually(within: 20) { self.plays("dropped-120") && self.manager.bufferedEnd > 40 && self.ids(server, "/Sessions/Playing").count == 2 }
        XCTAssertTrue(moved)
        XCTAssertLessThan(manager.position, 15)
        XCTAssertEqual(server.requests(to: "/Items/dropped-120/PlaybackInfo").count, 1)
        XCTAssertEqual(ids(server, "/Sessions/Playing"), ["a-600", "dropped-120"])
    }

    /// Turning the sound down, or looking at a film meanwhile, has nothing to do with the next song.
    func testItStaysReadyThroughOtherThings() async throws {
        let server = try server()
        start("a-60", "b-60", on: server)
        manager.preferences.rememberSpeed = true
        let opened = await eventually { self.isOpen("b-60") }
        XCTAssertTrue(opened)
        // Which also turns the sound on.
        manager.setVolume(35)
        manager.setMuted(true)
        manager.setSpeed(1.5)
        manager.preferences.lastLibrary["account"] = "films"
        manager.preferences.lastTab["account/music"] = "Artists"
        manager.closeReadiness()
        manager.dropReadiness()
        XCTAssertTrue(isOpen("b-60"))
        manager.next()
        let moved = await eventually { self.plays("b-60") }
        XCTAssertTrue(moved)
        XCTAssertEqual(server.requests(to: "/Items/b-60/PlaybackInfo").count, 1)
        XCTAssertEqual(manager.volume, 35)
        XCTAssertTrue(manager.isMuted)
        XCTAssertEqual(manager.speed, 1.5)
    }

    /// The server starts converting when a file is asked for, and shouldn't for a song that may never play.
    func testAConvertedSongIsOnlyLookedUp() async throws {
        let server = try server()
        start("a-20", "converted-20", on: server)
        let known = await eventually { self.isKnown("converted-20") && self.manager.position > 1 }
        XCTAssertTrue(known)
        XCTAssertFalse(isOpen("converted-20"))
        XCTAssertEqual(files(server, "converted-20"), 0)
        manager.next()
        let moved = await eventually { self.plays("converted-20") }
        XCTAssertTrue(moved)
        XCTAssertEqual(server.requests(to: "/Items/converted-20/PlaybackInfo").count, 1)
    }

    /// One song that can only be played converted doesn't mean that the next one has to be.
    func testTheNextIsAskedForAsItIs() async throws {
        let server = try server()
        start("broken-5", "b-30", on: server)
        let moved = await eventually(within: 25) { self.plays("b-30") }
        XCTAssertTrue(moved)
        XCTAssertGreaterThan(files(server, "broken-5"), 1)
        XCTAssertFalse(server.requests(to: "/Items/b-30/PlaybackInfo").contains { $0.json["EnableDirectPlay"] as? Bool == false })
        XCTAssertFalse(server.requests.contains { $0.path.contains("b-30/converted") })
    }

    func testASongTheServerDidNotKnowAtFirstStillPlays() async throws {
        let server = try server()
        start("slow-120", "unsure-30", on: server)
        let asked = await eventually { server.requests(to: "/Items/unsure-30/PlaybackInfo").count == 1 && self.plays("slow-120") }
        XCTAssertTrue(asked)
        // It isn't asked again and again meanwhile.
        try await Task.sleep(for: .seconds(1))
        XCTAssertEqual(server.requests(to: "/Items/unsure-30/PlaybackInfo").count, 1)
        manager.next()
        let moved = await eventually { self.plays("unsure-30") }
        XCTAssertTrue(moved)
        XCTAssertNil(manager.error)
    }

    func testVideosBetweenSongsWaitTheirTurn() async throws {
        let server = try server()
        start("a-30", "film-30", on: server)
        let started = await eventually { self.manager.position > 1 }
        XCTAssertTrue(started)
        XCTAssertFalse(isKnown("film-30"))
        XCTAssertFalse(server.requests.contains { $0.path.contains("film-30") })
    }

    /// Its connection is still on the old network, even when the server's address stays the same.
    func testANetworkThatChangedMeansAskingAgain() async throws {
        let server = try server()
        start("a-60", "b-60", on: server)
        let opened = await eventually { self.isOpen("b-60") && self.files(server, "b-60") > 0 }
        XCTAssertTrue(opened)
        let before = files(server, "b-60")
        manager.use(client(server))
        XCTAssertFalse(isKnown("b-60"))
        let again = await eventually { self.isOpen("b-60") && self.files(server, "b-60") > before }
        XCTAssertTrue(again)
        XCTAssertEqual(manager.openedID, "a-60")
        manager.next()
        let moved = await eventually { self.plays("b-60") }
        XCTAssertTrue(moved)
        XCTAssertEqual(server.requests(to: "/Items/b-60/PlaybackInfo").count, 2)
    }

    func testAnotherAddressIsAskedInstead() async throws {
        let server = try server(), other = try self.server()
        start("a-60", "b-60", on: server)
        let opened = await eventually { self.isOpen("b-60") }
        XCTAssertTrue(opened)
        manager.use(client(other))
        let again = await eventually { self.isOpen("b-60") && self.files(other, "b-60") > 0 }
        XCTAssertTrue(again)
        XCTAssertEqual(manager.openedID, "a-60")
        // Signing out ends all of it.
        manager.use(nil)
        XCTAssertFalse(manager.isActive)
        XCTAssertFalse(isKnown("b-60"))
    }

    #if os(iOS)
    /// It waits without the speaker, and has to be heard once it plays.
    func testTheNextSongPlaysThroughTheSpeaker() async throws {
        let server = try server()
        start("a-60", "b-60", on: server)
        let opened = await eventually { self.isOpen("b-60") }
        XCTAssertTrue(opened)
        manager.next()
        let moved = await eventually { self.plays("b-60") }
        XCTAssertTrue(moved)
        XCTAssertEqual(server.requests(to: "/Items/b-60/PlaybackInfo").count, 1)
        manager.player?.setDiagnosticsEnabled(true)
        let isHeard = await eventually { ["avfoundation", "audiounit"].contains(self.manager.player?.playbackDiagnostics.audio.output) }
        XCTAssertTrue(isHeard)
    }
    #endif

    func testVeryShortSongsAndTheEndOfALongOne() async throws {
        let server = try server()
        start("a-1", "b-2", "c-1", "d-300", "e-30", on: server)
        let through = await eventually(within: 25) { self.plays("d-300") && self.ids(server, "/Sessions/Playing").count == 4 }
        XCTAssertTrue(through)
        XCTAssertEqual(ids(server, "/Sessions/Playing"), ["a-1", "b-2", "c-1", "d-300"])
        manager.seek(to: 300)
        let moved = await eventually { self.plays("e-30") && self.ids(server, "/Sessions/Playing/Stopped").count == 4 }
        XCTAssertTrue(moved)
        XCTAssertEqual(server.requests(to: "/Items/e-30/PlaybackInfo").count, 1)
        XCTAssertEqual(ids(server, "/Sessions/Playing/Stopped"), ["a-1", "b-2", "c-1", "d-300"])
    }
}
