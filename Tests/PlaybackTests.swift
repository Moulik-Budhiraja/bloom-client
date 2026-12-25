import AVFoundation
import CoreImage
import XCTest
@testable import Bloom

/// Plays silent files from a pretend server.
@MainActor
final class PlaybackTests: XCTestCase {
    private var manager: PlaybackManager!

    /// Items are named by their length in seconds: "song-3" is a three-second file. Ones starting with "broken" have no file.
    private func server(sourceTicks: Int64? = nil) throws -> FakeServer {
        try FakeServer { request in
            let words = request.path.split(separator: "/").map(String.init)
            guard let id = words.first(where: { $0.contains("-") }) else { return request.path == "/GetUtcTime" ? .status(500) : .json("{}") }
            let seconds = Int(id.split(separator: "-").last ?? "") ?? 1
            let kind = id.hasPrefix("song") ? "Audio" : id.hasPrefix("episode") ? "Episode" : "Movie"
            let item = #"{"Id":"\#(id)","Name":"\#(id)","Type":"\#(kind)","RunTimeTicks":\#(seconds * 10_000_000)\#(id.contains("moved") ? #","UserData":{"PlaybackPositionTicks":200000000,"LastPlayedDate":"2026-02-02T00:00:00Z"}"# : "")}"#
            if request.path.hasSuffix("/PlaybackInfo") {
                let converts = (request.json["EnableDirectPlay"] as? Bool) == false
                let ticks = sourceTicks ?? Int64(seconds) * 10_000_000
                return .json(#"{"MediaSources":[{"Id":"\#(id)","Container":"wav","RunTimeTicks":\#(ticks),"SupportsDirectPlay":\#(!converts),"SupportsTranscoding":true,"TranscodingUrl":"/videos/\#(id)/master.m3u8","MediaStreams":[]}],"PlaySessionId":"s"}"#)
            }
            if request.path.contains("/stream") { 
                if id.hasPrefix("broken") { return .status(404) }
                return id.contains("cut") ? .cut(silence(seconds: 120), after: 16000 * seconds) : .data(silence(seconds: seconds))
            }
            if request.path.contains("/master.m3u8") { return .status(500) }
            if words.count <= 4, words.contains("Items") { return id.contains("late") ? .late(item, seconds: 1.5) : .json(item) }
            return .status(404)
        }
    }

    private func start(_ server: FakeServer) {
        let defaults = UserDefaults(suiteName: "tests")!
        defaults.removePersistentDomain(forName: "tests")
        let preferences = Preferences(defaults: defaults)
        preferences.muted = true
        manager = PlaybackManager(preferences: preferences)
        manager.use(JellyfinClient(base: server.url, token: "t", userID: "user", version: "12.4.0"))
    }

    override func tearDown() async throws {
        manager?.stop()
        manager = nil
    }

    private func item(_ id: String) -> Item {
        var item = Item(id: id, name: id, type: id.hasPrefix("song") ? "Audio" : id.hasPrefix("episode") ? "Episode" : "Movie")
        item.runTimeTicks = 10_000_000 * (Int64(id.split(separator: "-").last ?? "") ?? 1)
        return item
    }

    private func ids(_ requests: [FakeServer.Request]) -> [String] { requests.compactMap { $0.json["ItemId"] as? String } }

    func testAnAlbumPlaysThroughAndIsReported() async throws {
        let server = try server()
        start(server)
        manager.play([item("song-2"), item("songb-2")])
        let moved = await eventually { self.manager.index == 1 && self.manager.position > 0.5 }
        XCTAssertTrue(moved)
        let finished = await eventually { self.ids(server.requests(to: "/Sessions/Playing/Stopped")).count >= 2 }
        XCTAssertTrue(finished)
        XCTAssertEqual(ids(server.requests(to: "/Sessions/Playing")), ["song-2", "songb-2"])
        XCTAssertEqual(ids(server.requests(to: "/Sessions/Playing/Stopped")), ["song-2", "songb-2"])
    }

    func testPlayingSomethingElseEndsTheFirst() async throws {
        let server = try server()
        start(server)
        manager.play([item("song-30")])
        _ = await eventually { self.manager.position > 0.5 }
        manager.play([item("songb-30")])
        let changed = await eventually { self.manager.openedID == "songb-30" && self.manager.position > 0.3 && self.manager.position < 5 }
        XCTAssertTrue(changed)
        XCTAssertEqual(ids(server.requests(to: "/Sessions/Playing/Stopped")), ["song-30"])
        XCTAssertEqual(manager.entry?.item.id, "songb-30")
    }

    /// The page can still show what was saved the last time, while the film has been watched on another device since.
    func testAFilmWatchedElsewhereGoesOnFromThere() async throws {
        let server = try server()
        start(server)
        manager.preferences.resumeRewind = 0
        var film = item("movie-moved-30")
        film.userData = UserData(playbackPositionTicks: 50_000_000, lastPlayedDate: "2026-01-01T00:00:00Z")
        manager.play(film)
        let moved = await eventually { self.manager.position > 20.3 }
        XCTAssertTrue(moved)
        XCTAssertLessThan(manager.position, 25)
        // Closed here a moment ago: the server may not have that yet, and the page does.
        manager.stop()
        film.userData?.playbackPositionTicks = 100_000_000
        manager.play(film)
        let again = await eventually { self.manager.position > 10.3 && self.manager.position < 15 }
        XCTAssertTrue(again)
        // A page that's newer than the server's answer is right as well.
        manager.stop()
        var other = item("movie-movedb-30")
        other.userData = UserData(playbackPositionTicks: 50_000_000, lastPlayedDate: "2026-03-03T00:00:00Z")
        manager.play(other)
        let newer = await eventually { self.manager.position > 5.3 && self.manager.position < 9 }
        XCTAssertTrue(newer)
    }

    /// Opening a film ahead of time is nobody's business but ours, and playing it then uses what's open.
    func testAFilmThatIsReadyPlaysWithoutAskingAgain() async throws {
        let server = try server()
        start(server)
        manager.getReady(for: item("movie-30"), opens: true)
        let opened = await eventually { server.requests.contains { $0.path.contains("/stream") } }
        XCTAssertTrue(opened)
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertTrue(server.requests(to: "/Sessions/Playing").isEmpty)
        XCTAssertFalse(manager.isActive)
        XCTAssertFalse(manager.showsPlayer)
        let before = server.requests.count
        manager.play(item("movie-30"))
        let plays = await eventually { self.manager.position > 0.5 }
        XCTAssertTrue(plays)
        XCTAssertEqual(server.requests(to: "/Items/movie-30/PlaybackInfo").count, 1)
        XCTAssertFalse(server.requests.dropFirst(before).contains { $0.path.contains("/stream") })
        XCTAssertEqual(ids(server.requests(to: "/Sessions/Playing")), ["movie-30"])
    }

    /// Going back and forth between titles closes their files, and what the server said about them still holds.
    func testOneFilmIsOpenAndTheOthersStayKnown() async throws {
        let server = try server()
        start(server)
        manager.getReady(for: item("movie-30"), opens: true)
        let first = await eventually { self.manager.isReady(for: self.item("movie-30")).open }
        XCTAssertTrue(first)
        manager.getReady(for: item("movieb-30"), opens: true)
        let second = await eventually { self.manager.isReady(for: self.item("movieb-30")).open }
        XCTAssertTrue(second)
        XCTAssertTrue(manager.isReady(for: item("movie-30")) == (known: true, open: false))
        manager.getReady(for: item("movie-30"), opens: true)
        let again = await eventually { self.manager.isReady(for: self.item("movie-30")).open }
        XCTAssertTrue(again)
        XCTAssertEqual(server.requests(to: "/Items/movie-30/PlaybackInfo").count, 1)
        manager.closeReadiness()
        XCTAssertTrue(manager.isReady(for: item("movie-30")) == (known: true, open: false))
        // Watched further on another device, so the old answer is no good.
        var moved = item("movie-30")
        moved.userData = UserData(playbackPositionTicks: 90_000_000)
        XCTAssertFalse(manager.isReady(for: moved).known)
        manager.dropReadiness()
        XCTAssertFalse(manager.isReady(for: item("movie-30")).known)
    }

    /// Some servers take a second to say everything about a film, which is no reason for it not to play.
    func testDetailsThatTakeLongDoNotHoldUpTheFilm() async throws {
        let slow = Task { () -> Int? in try? await Task.sleep(for: .seconds(2)); return 1 }, began = Date()
        let nothing = await PlaybackManager.value(of: slow, within: 0.2)
        XCTAssertNil(nothing)
        XCTAssertLessThan(Date().timeIntervalSince(began), 1.5)
        let late = await slow.value
        XCTAssertEqual(late, 1)
        let known = await PlaybackManager.value(of: slow, within: 0.2)
        XCTAssertEqual(known, 1)
    }

    /// The server's newer place arrives after the film has started. It counts, unless someone has moved the film meanwhile.
    func testAPlaceThatArrivesLateOnlyCountsWhileNobodyMoved() async throws {
        let server = try server()
        start(server)
        manager.play(item("movie-latemoved-30"))
        let plays = await eventually { self.manager.position > 0.1 }
        XCTAssertLessThan(manager.position, 5)
        XCTAssertTrue(plays)
        let corrected = await eventually { self.manager.position > 10 }
        XCTAssertTrue(corrected)
        manager.stop()
        try await Task.sleep(for: .milliseconds(200))
        manager.play(item("movie-latemovedb-30"))
        let playsAgain = await eventually { self.manager.openedID == "movie-latemovedb-30" && self.manager.position > 0.1 && self.manager.position < 5 }
        XCTAssertTrue(playsAgain)
        manager.seek(to: 3)
        try await Task.sleep(for: .seconds(2))
        XCTAssertGreaterThan(manager.position, 3)
        XCTAssertLessThan(manager.position, 8)
    }

    #if os(iOS)
    /// A film that was opened quietly has to be heard once it plays.
    func testAFilmThatWasReadyPlaysThroughTheSpeaker() async throws {
        let server = try server()
        start(server)
        manager.getReady(for: item("movie-30"), opens: true)
        let opened = await eventually { self.manager.isReady(for: self.item("movie-30")).open }
        XCTAssertTrue(opened)
        try await Task.sleep(for: .milliseconds(500))
        manager.play(item("movie-30"))
        let plays = await eventually { self.manager.position > 0.5 }
        XCTAssertTrue(plays)
        manager.player?.setDiagnosticsEnabled(true)
        let isHeard = await eventually { ["avfoundation", "audiounit"].contains(self.manager.player?.playbackDiagnostics.audio.output) }
        XCTAssertTrue(isHeard)
    }
    #endif

    /// A film as big as a real one: 6 Mbit/s, so its first 12 seconds are 9 MB and all of its 60 are 46 MB.
    private func bigFilm(wait: Double = 0, rate: Double = .infinity, hangsUp: Double? = nil, bitrate: String = #""Bitrate":6144000,"#, answersAfter: Double = 0, breaksAt: Int? = nil) throws -> FakeServer {
        let film = silence(seconds: 60, rate: 384_000)
        return try FakeServer { request in
            if request.path.hasSuffix("/PlaybackInfo") { return .late(#"{"MediaSources":[{"Id":"movie-60","Container":"wav",\#(bitrate)"RunTimeTicks":600000000,"SupportsDirectPlay":true,"MediaStreams":[]}],"PlaySessionId":"s"}"#, seconds: answersAfter) }
            if request.path.contains("/stream") { return breaksAt.map { $0 == 0 ? .status(404) : .cut(film, after: $0) } ?? .read(film, wait: wait, rate: rate, hangsUp: hangsUp) }
            return request.path.hasSuffix("/movie-60") ? .json(#"{"Id":"movie-60","Name":"movie-60","Type":"Movie","RunTimeTicks":600000000}"#) : .status(404)
        }
    }

    private func opened(_ server: FakeServer) -> Int { server.requests.filter { $0.path.contains("/stream") }.count }

    /// Waits until nothing more is read, and says how much that was.
    private func settled(_ server: FakeServer) async throws -> Int {
        var last = -1
        while last != server.bytesRead || last == 0 { last = server.bytesRead; try await Task.sleep(for: .seconds(1.5)) }
        return last
    }

    /// What's held of a film that may never be played is only its beginning. The rest comes once it plays.
    func testAFilmThatIsReadyOnlyFetchesItsFirstSeconds() async throws {
        let server = try bigFilm()
        start(server)
        manager.getReady(for: item("movie-60"), opens: true)
        _ = await eventually { server.bytesRead > 0 }
        // After three seconds it's decided whether the line is slow.
        try await Task.sleep(for: .seconds(4))
        let held = try await settled(server)
        // What's under way in the connection comes on top.
        XCTAssertGreaterThan(held, 8_000_000)
        XCTAssertLessThan(held, 20_000_000)
        manager.play(item("movie-60"))
        let whole = await eventually { server.bytesRead > 40_000_000 && self.manager.position > 0 }
        XCTAssertTrue(whole)
        XCTAssertEqual(opened(server), 1)
    }

    /// On a line that's hardly faster than the film, a few seconds would run out. Nor are they counted for a film whose size nobody knows, and those of a very big one are more than 24 MB.
    func testAFilmThatComesInSlowlyGetsAHeadStart() async throws {
        for (wait, bitrate) in [(4.0, #""Bitrate":6144000,"#), (0, ""), (0, #""Bitrate":20000000,"#)] {
            let server = try bigFilm(wait: wait, bitrate: bitrate)
            start(server)
            manager.getReady(for: item("movie-60"), opens: true)
            _ = await eventually { server.bytesRead > 0 }
            if wait == 0 { try await Task.sleep(for: .seconds(4)) }
            let held = try await settled(server)
            XCTAssertGreaterThan(held, 24_000_000, bitrate)
            XCTAssertLessThan(held, 40_000_000, bitrate)
            manager.dropReadiness()
        }
    }

    /// What a slow line gets before the film plays doesn't hold it back once it does.
    func testPlayingAFilmThatComesInSlowlyFetchesAllOfIt() async throws {
        let server = try bigFilm(wait: 4)
        start(server)
        manager.getReady(for: item("movie-60"), opens: true)
        _ = await eventually { self.manager.isReady(for: self.item("movie-60")).open }
        try await Task.sleep(for: .seconds(1))
        manager.play(item("movie-60"))
        let whole = await eventually { server.bytesRead > 40_000_000 && self.manager.position > 0 }
        XCTAssertTrue(whole, "\(server.bytesRead) bytes")
        XCTAssertLessThan(manager.position, 10)
        XCTAssertEqual(opened(server), 1)
    }

    /// What took long to fetch, or is still coming in, isn't fetched again after a few minutes, and everything else is let go.
    func testOnlyAFilmThatComesInSlowlyStaysOpen() async throws {
        PlaybackManager.readyFor = 10
        defer { PlaybackManager.readyFor = 150 }
        for (wait, rate, stays) in [(0, .infinity, false), (4, .infinity, true), (0, 1_000_000, true)] as [(Double, Double, Bool)] {
            let server = try bigFilm(wait: wait, rate: rate)
            start(server)
            manager.getReady(for: item("movie-60"), opens: true)
            let opened = await eventually { self.manager.isReady(for: self.item("movie-60")).open }
            XCTAssertTrue(opened)
            if stays {
                try await Task.sleep(for: .seconds(13))
                XCTAssertTrue(manager.isReady(for: item("movie-60")).open)
                // Asking again, as the page does, leaves it alone.
                let before = server.requests.count
                manager.getReady(for: item("movie-60"), opens: true)
                try await Task.sleep(for: .seconds(1))
                XCTAssertEqual(server.requests.count, before)
            } else {
                let isClosed = await eventually(within: 30) { !self.manager.isReady(for: self.item("movie-60")).open }
                XCTAssertTrue(isClosed)
            }
            manager.dropReadiness()
            XCTAssertFalse(manager.isReady(for: item("movie-60")).open)
        }
    }

    /// A film that couldn't be opened, or broke off on the way, is no good to anyone and makes room for a new one.
    func testAFilmThatFailedIsOpenedAgain() async throws {
        PlaybackManager.readyFor = 5
        defer { PlaybackManager.readyFor = 150 }
        for breaksAt in [0, 3_000_000] {
            let server = try bigFilm(breaksAt: breaksAt)
            start(server)
            manager.getReady(for: item("movie-60"), opens: true)
            let isOpen = await eventually { self.manager.isReady(for: self.item("movie-60")).open }
            XCTAssertTrue(isOpen)
            let isClosed = await eventually(within: 30) { self.manager.isReady(for: self.item("movie-60")) == (known: true, open: false) }
            XCTAssertTrue(isClosed, "Broke off after \(breaksAt) bytes")
            // As the page does.
            let before = opened(server)
            manager.getReady(for: item("movie-60"), opens: true)
            let again = await eventually { self.opened(server) > before }
            XCTAssertTrue(again, "Broke off after \(breaksAt) bytes")
            manager.dropReadiness()
        }
    }

    /// The page asks again a second after a film is let go, even if the server took its time to answer the first time.
    func testAPageThatStaysOpenHasItsFilmRenewed() async throws {
        PlaybackManager.readyFor = 10
        defer { PlaybackManager.readyFor = 150 }
        let server = try bigFilm(answersAfter: 5), asked = Date()
        start(server)
        manager.getReady(for: item("movie-60"), opens: true)
        let isOpen = await eventually { self.manager.isReady(for: self.item("movie-60")).open }
        XCTAssertTrue(isOpen)
        // Ten seconds after it was asked for, and not after the answer, which would be fifteen.
        let isClosed = await eventually(within: 13 - Date().timeIntervalSince(asked)) { !self.manager.isReady(for: self.item("movie-60")).open }
        XCTAssertTrue(isClosed)
        let before = opened(server)
        manager.getReady(for: item("movie-60"), opens: true)
        let again = await eventually { self.opened(server) > before }
        XCTAssertTrue(again)
    }

    /// The player tries for eleven seconds to get back to a server that went away, and what's held lasts for longer than that.
    func testAFilmPlaysOnWhileTheServerIsAwayForAMoment() async throws {
        let server = try bigFilm(hangsUp: 1)
        start(server)
        manager.getReady(for: item("movie-60"), opens: true)
        let isGone = await eventually { server.hungUp > 0 }
        XCTAssertTrue(isGone)
        server.isAway = true
        let start = Date()
        manager.play(item("movie-60"))
        let plays = await eventually { self.manager.position > 0.1 }
        XCTAssertTrue(plays)
        var last = manager.position, moved = Date(), longest = 0.0
        while Date().timeIntervalSince(start) < 16 {
            // Between the fourth second and the eleventh, when it tries the last two times.
            if Date().timeIntervalSince(start) > 7 { server.isAway = false }
            try await Task.sleep(for: .milliseconds(50))
            longest = max(longest, Date().timeIntervalSince(moved))
            if manager.position > last { last = manager.position; moved = Date() }
        }
        XCTAssertLessThan(longest, 3)
        XCTAssertGreaterThan(server.bytesRead, 20_000_000, "It should have carried on over a new connection")
        XCTAssertNil(manager.error)
    }

    /// Some servers close a connection nobody reads from. The film starts from what's held, and goes to a place that isn't over a new one.
    func testAFilmWhoseConnectionIsGonePlaysAndSeeks() async throws {
        let server = try bigFilm(hangsUp: 1)
        start(server)
        manager.getReady(for: item("movie-60"), opens: true)
        let isGone = await eventually { server.hungUp > 0 }
        XCTAssertTrue(isGone)
        server.isAway = true
        manager.play(item("movie-60"))
        let plays = await eventually { self.manager.position > 0.3 }
        XCTAssertTrue(plays)
        XCTAssertEqual(opened(server), 1)
        server.isAway = false
        manager.seek(to: 45)
        let moved = await eventually { self.manager.position > 45.3 }
        XCTAssertTrue(moved)
        XCTAssertGreaterThan(opened(server), 1)
        XCTAssertNil(manager.error)
    }

    func testAskingForAnotherPlaceOpensTheFilmThere() async throws {
        let server = try server()
        start(server)
        manager.getReady(for: item("movie-30"), opens: true)
        try await Task.sleep(for: .milliseconds(600))
        manager.play(item("movie-30"), from: 12)
        let plays = await eventually { self.manager.position > 12.3 && self.manager.position < 16 }
        XCTAssertTrue(plays)
    }

    func testSomethingElseThanWhatIsReadyPlays() async throws {
        let server = try server()
        start(server)
        manager.getReady(for: item("movie-30"), opens: true)
        try await Task.sleep(for: .milliseconds(400))
        manager.play(item("movieb-30"))
        let plays = await eventually { self.manager.openedID == "movieb-30" && self.manager.position > 0.5 }
        XCTAssertTrue(plays)
        manager.stop()
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(ids(server.requests(to: "/Sessions/Playing")), ["movieb-30"])
        XCTAssertEqual(ids(server.requests(to: "/Sessions/Playing/Stopped")), ["movieb-30"])
    }

    func testABrokenFileThatWasReadyIsStillHandled() async throws {
        let server = try server()
        start(server)
        manager.getReady(for: item("broken-30"), opens: true)
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertNil(manager.error)
        manager.play(item("broken-30"))
        let failed = await eventually { self.manager.error != nil }
        XCTAssertTrue(failed)
    }

    /// The next episode is opened while the credits run, and nothing about it is reported until it plays.
    func testTheNextEpisodeIsReadyDuringTheCredits() async throws {
        let server = try server()
        start(server)
        manager.play([item("episode-1-320"), item("episode-2-320")], from: 285)
        let shown = await eventually { self.manager.showsUpNext }
        XCTAssertTrue(shown)
        let opened = await eventually { server.requests.contains { $0.path.contains("episode-2-320/stream") } }
        XCTAssertTrue(opened)
        XCTAssertEqual(ids(server.requests(to: "/Sessions/Playing")), ["episode-1-320"])
        try await Task.sleep(for: .milliseconds(500))
        manager.next()
        let moved = await eventually { self.manager.openedID == "episode-2-320" && self.manager.position > 0.4 && self.manager.position < 10 }
        XCTAssertTrue(moved)
        XCTAssertEqual(server.requests(to: "/Items/episode-2-320/PlaybackInfo").count, 1)
        XCTAssertEqual(ids(server.requests(to: "/Sessions/Playing")), ["episode-1-320", "episode-2-320"])
        XCTAssertEqual(ids(server.requests(to: "/Sessions/Playing/Stopped")), ["episode-1-320"])
    }

    func testAnotherVersionsLengthIsUsed() async throws {
        let server = try server(sourceTicks: 120_000_000)
        start(server)
        manager.play([item("song-30")])
        _ = await eventually { self.manager.source != nil }
        XCTAssertEqual(manager.duration, 12)
    }

    /// Each failure arrives as several events. Every fallback must be tried once, in order, and then it must stop.
    func testABrokenFileIsConvertedOnceAndThenGivenUp() async throws {
        let server = try server()
        start(server)
        manager.play([item("broken-30")])
        let gaveUp = await eventually(within: 40) { self.manager.error != nil }
        XCTAssertTrue(gaveUp)
        try await Task.sleep(for: .seconds(1))
        let asked = server.requests(to: "/Items/broken-30/PlaybackInfo").map { $0.json["EnableDirectPlay"] as? Bool }
        XCTAssertEqual(asked.filter { $0 == false }.count, 1)
        XCTAssertEqual(asked.last, false)
        XCTAssertLessThanOrEqual(asked.count, 3)
        XCTAssertEqual(manager.isPreparing, false)
    }

    /// A server that goes away looks like the end of the file. The episode isn't finished and the next one mustn't start.
    func testAStreamThatBreaksOffIsNotTheEnd() async throws {
        let server = try server(sourceTicks: 1_200_000_000)
        start(server)
        manager.play([item("episodecut-2"), item("episodeb-2")])
        let stopped = await eventually(within: 60) { self.manager.error != nil }
        XCTAssertTrue(stopped)
        XCTAssertEqual(manager.position, 120, accuracy: 1, "The player should be claiming to be at the end")
        XCTAssertEqual(manager.index, 0)
        XCTAssertEqual(server.requests(to: "/Items/episodecut-2/PlaybackInfo").count, 2)
        manager.stop()
        _ = await eventually { !server.requests(to: "/Sessions/Playing/Stopped").isEmpty }
        let place = try XCTUnwrap(server.requests(to: "/Sessions/Playing/Stopped").last?.json["PositionTicks"] as? Int64)
        XCTAssertLessThan(Double(place) / ticksPerSecond, 5)
    }

    /// Songs often say the wrong length, so an album goes on.
    func testAnAlbumGoesOnAfterAShortSong() async throws {
        let server = try server(sourceTicks: 1_200_000_000)
        start(server)
        manager.play([item("song-2"), item("songb-30")])
        let went = await eventually(within: 20) { self.manager.openedID == "songb-30" && self.manager.position > 0.3 }
        XCTAssertTrue(went)
    }

    /// Playing from the question goes on to the next episode, and doesn't repeat the one that ended.
    func testPlayAnswersStillWatching() async throws {
        let server = try server()
        start(server)
        manager.preferences.stillWatchingAfter = 1
        manager.play([item("episode-1"), item("episodeb-30")])
        let asked = await eventually(within: 20) { self.manager.asksStillWatching }
        XCTAssertTrue(asked)
        XCTAssertEqual(manager.index, 0)
        manager.togglePlay()
        let went = await eventually { self.manager.openedID == "episodeb-30" && !self.manager.asksStillWatching }
        XCTAssertTrue(went)
    }

    /// The server answers "ready" from the wrong place with another seek, so it may be sent only once the place is reached.
    func testWatchingTogetherReportsReadyAtTheRightPlace() async throws {
        let server = try server()
        start(server)
        manager.sync.handle(.init(type: "SyncPlayGroupUpdate", data: Data(#"{"GroupId":"g","Type":"GroupJoined","Data":{"GroupName":"Friday","Participants":["a","b"]}}"#.utf8)))
        XCTAssertTrue(manager.sync.isActive)
        manager.sync.handle(.init(type: "SyncPlayGroupUpdate", data: Data(#"""
        {"GroupId":"g","Type":"PlayQueue","Data":{"Reason":"NewPlaylist","LastUpdate":"2026-01-01T00:00:00Z","Playlist":[{"ItemId":"song-30","PlaylistItemId":"p1"}],"PlayingItemIndex":0,"StartPositionTicks":100000000}}
        """#.utf8)))
        let sent = await eventually(within: 15) { !server.requests(to: "/SyncPlay/Ready").isEmpty }
        XCTAssertTrue(sent)
        try await Task.sleep(for: .seconds(2))
        let ready = server.requests(to: "/SyncPlay/Ready")
        XCTAssertEqual(ready.count, 1)
        XCTAssertEqual(Double(ready.first?.json["PositionTicks"] as? Int64 ?? 0) / ticksPerSecond, 10, accuracy: 0.4)
        XCTAssertTrue(manager.isPaused)
        // An older update that arrives late changes nothing.
        manager.sync.handle(.init(type: "SyncPlayGroupUpdate", data: Data(#"""
        {"GroupId":"g","Type":"PlayQueue","Data":{"Reason":"NewPlaylist","LastUpdate":"2025-01-01T00:00:00Z","Playlist":[{"ItemId":"song-5","PlaylistItemId":"p0"}],"PlayingItemIndex":0,"StartPositionTicks":0}}
        """#.utf8)))
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(manager.entry?.item.id, "song-30")
    }
}

/// Takes pictures out of a video made here, which is red, green, blue and white for ten seconds each.
@MainActor
final class PreviewTests: XCTestCase {
    private static let colors: [(CGFloat, CGFloat, CGFloat)] = [(1, 0, 0), (0, 1, 0), (0, 0, 1), (1, 1, 1)]

    private func film() async throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "film-\(UUID().uuidString).mp4")
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 640, AVVideoHeightKey: 360, AVVideoCompressionPropertiesKey: [AVVideoMaxKeyFrameIntervalKey: 10]])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: 640, kCVPixelBufferHeightKey as String: 360])
        writer.add(input)
        XCTAssertTrue(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        for frame in 0 ..< 400 {
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
            var made: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, try XCTUnwrap(adaptor.pixelBufferPool), &made)
            let buffer = try XCTUnwrap(made), color = Self.colors[frame / 100]
            CIContext().render(CIImage(color: CIColor(red: color.0, green: color.1, blue: color.2)).cropped(to: CGRect(x: 0, y: 0, width: 640, height: 360)), to: buffer)
            adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 10))
        }
        input.markAsFinished()
        await writer.finishWriting()
        return url
    }

    /// Two sheets of four pictures, ten seconds each: red, green, blue and white, then the other way round.
    private final class Sheets: @unchecked Sendable {
        let lock = NSLock()
        var asked: [Int] = []
        var isBroken = false
    }

    private func shelf(_ sheets: Sheets, count: Int = 8) -> TileShelf {
        TileShelf(Trickplay(width: 320, height: 180, tileWidth: 2, tileHeight: 2, thumbnailCount: count, interval: 10000)) { sheet in
            let isBroken = sheets.lock.withLock { sheets.asked.append(sheet); return sheets.isBroken }
            if isBroken { return nil }
            let context = CGContext(data: nil, width: 640, height: 360, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
            for place in 0 ..< 4 {
                let color = [(1.0, 0.0, 0.0), (0, 1, 0), (0, 0, 1), (1, 1, 1)][sheet % 2 == 0 ? place : 3 - place]
                context.setFillColor(red: color.0, green: color.1, blue: color.2, alpha: 1)
                context.fill(CGRect(x: place % 2 * 320, y: place < 2 ? 180 : 0, width: 320, height: 180))
            }
            let data = NSMutableData(), file = CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil)!
            CGImageDestinationAddImage(file, context.makeImage()!, nil)
            CGImageDestinationFinalize(file)
            return data as Data
        }
    }

    func testTheServersPicturesAreThereBeforeAnyoneAsks() async throws {
        let sheets = Sheets(), shelf = shelf(sheets, count: 14)
        XCTAssertNil(shelf.nearest(to: 5))
        shelf.fill(around: 125)
        let isFull = await eventually { shelf.nearest(to: 5) != nil }
        XCTAssertTrue(isFull)
        // The sheet around the place that's playing comes first.
        XCTAssertEqual(sheets.asked, [3, 2, 1, 0])
        let places = [(5.0, [1, 0, 0]), (15, [0, 1, 0]), (25, [0, 0, 1]), (39.9, [1, 1, 1]), (45, [1, 1, 1]), (75, [1, 0, 0])]
        for (time, expected) in places {
            let small = try XCTUnwrap(shelf.nearest(to: time))
            XCTAssertEqual(small.width, 80)
            XCTAssertEqual(color(small), expected, "at \(time)")
        }
        for (time, expected) in places {
            let whole = await shelf.image(at: time)
            XCTAssertEqual(try XCTUnwrap(whole).width, 320)
            XCTAssertEqual(color(try XCTUnwrap(whole)), expected, "at \(time)")
            // The good one is there at once from now on.
            XCTAssertEqual(shelf.nearest(to: time)?.width, 320)
        }
        XCTAssertEqual(sheets.asked.count, 4)
    }

    func testASheetIsAskedForOnce() async throws {
        let sheets = Sheets(), shelf = shelf(sheets)
        let asked = (0 ..< 4).map { place in Task { await shelf.image(at: Double(place) * 10 + 5) } }
        for task in asked { let image = await task.value; XCTAssertNotNil(image) }
        XCTAssertEqual(sheets.asked, [0])
    }

    func testASheetThatDidNotComeIsNotAskedForAgainAtOnce() async throws {
        let sheets = Sheets(), shelf = shelf(sheets)
        sheets.isBroken = true
        for _ in 0 ..< 5 { let image = await shelf.image(at: 5); XCTAssertNil(image) }
        XCTAssertEqual(sheets.asked, [0])
        sheets.isBroken = false
        try await Task.sleep(for: .seconds(3.1))
        let image = await shelf.image(at: 5)
        XCTAssertNotNil(image)
    }

    func testMovingAlongTheLineCountsFromWhereItIs() {
        func time(_ from: Double, _ moved: CGFloat) -> Double { Timeline.time(from: from, moved: moved, width: 500, duration: 1000) }
        XCTAssertEqual(time(300, 0), 300)
        XCTAssertEqual(time(300, 50), 400)
        XCTAssertEqual(time(300, -50), 200)
        XCTAssertEqual(time(950, 100), 1000)
        XCTAssertEqual(time(50, -100), 0)
        // Turning back after going past the end works at once.
        XCTAssertEqual(time(time(950, 100), -50), 900)
        XCTAssertEqual(Timeline.time(from: 300, moved: 50, width: 0, duration: 1000), 300)
    }

    private func color(_ image: CGImage) -> [Int] {
        var pixel = [UInt8](repeating: 0, count: 4)
        let context = CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return pixel.prefix(3).map { $0 > 128 ? 1 : 0 }
    }

    func testPicturesComeFromTheRightPlaces() async throws {
        let url = try await film()
        defer { try? FileManager.default.removeItem(at: url) }
        let shelf = FrameShelf(file: .init(url: url, headers: nil, duration: 40, mayFetch: true))
        let aspect = await shelf.open()
        XCTAssertEqual(try XCTUnwrap(aspect), 16 / 9, accuracy: 0.01)
        XCTAssertNil(shelf.nearest(to: 5))
        for (time, expected) in [(35.0, [1, 1, 1]), (5, [1, 0, 0]), (25, [0, 0, 1]), (15, [0, 1, 0]), (39.9, [1, 1, 1])] {
            let image = await shelf.image(at: time)
            XCTAssertEqual(color(try XCTUnwrap(image, "at \(time)")), expected, "at \(time)")
        }
        XCTAssertNotNil(shelf.nearest(to: 5.5))
    }

    /// Moving along the line asks for many places and gives up on most of them. The last one has to come through.
    func testOnlyTheLastPlaceIsWaitedFor() async throws {
        let url = try await film()
        defer { try? FileManager.default.removeItem(at: url) }
        let shelf = FrameShelf(file: .init(url: url, headers: nil, duration: 40, mayFetch: true))
        var asked: [Task<CGImage?, Never>] = []
        for time in stride(from: 1.0, through: 33, by: 2) { asked.last?.cancel(); asked.append(Task { await shelf.image(at: time) }) }
        let last = await asked.last!.value
        XCTAssertEqual(color(try XCTUnwrap(last)), [1, 1, 1])
    }

    func testAFileThatCannotBeReadHasNoPictures() async throws {
        let server = try FakeServer { _ in .status(404) }
        let shelf = FrameShelf(file: .init(url: server.url.appending(path: "Videos/x/stream.mkv"), headers: "Authorization: x", duration: 40, mayFetch: true))
        let aspect = await shelf.open()
        XCTAssertNil(aspect)
    }

    func testPicturesAreSpreadOut() {
        XCTAssertEqual(FrameShelf.spread(7), [0.5, 0.25, 0.75, 0.125, 0.625, 0.375, 0.875])
        XCTAssertEqual(Set(FrameShelf.spread(48)).count, 48)
    }
}
