import AVFoundation
import MediaPlayer
import Synchronization
import XCTest
#if os(macOS)
import IOKit.pwr_mgt
#else
import SwiftUI
#endif
@testable import Bloom

/// The server is found at another address while something is still being looked up, as after leaving home.
@MainActor
final class MovingTests: XCTestCase {
    private var manager: PlaybackManager!

    /// What an address doesn't answer from now on, by the end of its path. Everything, once it's gone.
    private final class Silence: Sendable {
        private let paths: Mutex<[String]>
        init(_ paths: String...) { self.paths = Mutex(paths) }
        func set(_ new: String...) { paths.withLock { $0 = new } }
        func covers(_ path: String) -> Bool { paths.withLock { $0.contains { path.hasSuffix($0) } } }
    }

    /// The server at one of its addresses. It names its sessions and live streams after the address, to tell who gave the answer.
    /// - Parameter refusing: what it hangs up on, for as long as the test says so.
    /// - Parameter instead: what it says in place of a proper answer, by the end of the path.
    /// - Parameter held: what it only says once the test lets it, by the end of the path.
    private func address(_ name: String, _ silence: Silence = Silence(), refusing: Silence = Silence(), instead: [String: FakeServer.Reply] = [:], held: [String: FakeServer.Hold] = [:]) throws -> FakeServer {
        try FakeServer { request in
            let path = request.path
            if silence.covers(path) { return .late("{}", seconds: 60) }
            if refusing.covers(path) { return .gone }
            let reply = instead.first { path.hasSuffix($0.key) }?.value ?? Self.answer(request, name)
            return held.first { path.hasSuffix($0.key) }.map { .held(reply, by: $0.value) } ?? reply
        }
    }

    private nonisolated static func answer(_ request: FakeServer.Request, _ name: String) -> FakeServer.Reply {
        let path = request.path, words = path.split(separator: "/").map(String.init)
        func item(_ id: String, _ number: Int = 1) -> String {
            let kind = ["song": "Audio", "episode": "Episode", "channel": "TvChannel", "album": "MusicAlbum"][id.prefix { $0 != "-" }.description] ?? "Movie"
            return #"{"Id":"\#(id)","Name":"\#(id)","Type":"\#(kind)","SeriesId":"show","ParentIndexNumber":1,"IndexNumber":\#(number),"RunTimeTicks":300000000,"Chapters":[{"StartPositionTicks":0,"Name":"One"}]}"#
        }
        if path == "/System/Info/Public" { return .json(#"{"Id":"server","Version":"12.4.0"}"#) }
        if path == "/Shows/show/Episodes" { return .json(#"{"Items":[\#((1 ... 3).map { item("episode-\($0)", $0) }.joined(separator: ","))]}"#) }
        if path == "/Items" { return .json(#"{"Items":[\#((1 ... 30).map { item("song-\($0)", $0) }.joined(separator: ","))]}"#) }
        if path == "/LiveTv/Channels" { return .json(#"{"Items":[\#((1 ... 3).map { item("channel-\($0)", $0) }.joined(separator: ","))]}"#) }
        if path.hasPrefix("/MediaSegments") { return .json(#"{"Items":[{"Id":"credits","Type":"Outro","StartTicks":200000000,"EndTicks":290000000}]}"#) }
        if path.hasSuffix(".srt") { return .data(Data("1\n00:00:00,000 --> 00:00:30,000\nHello\n".utf8)) }
        if path.hasSuffix("/Intros") { return .json(#"{"Items":[\#(item("intro-1"))]}"#) }
        guard let id = words.first(where: { $0.contains("-") }) else { return .json("{}") }
        if path.hasSuffix("/PlaybackInfo") {
            let subtitles = ["eng", "spa"].enumerated().map { #"{"Index":\#($0 + 1),"Type":"Subtitle","Codec":"subrip","Language":"\#($1)","IsExternal":true,"DeliveryMethod":"External","DeliveryUrl":"/Videos/\#(id)/\#($1).srt"}"# }.joined(separator: ",")
            let live = id.hasPrefix("channel") ? #","RequiresClosing":true,"LiveStreamId":"live-\#(name)""# : ""
            return .json(#"{"MediaSources":[{"Id":"\#(request.json["MediaSourceId"] as? String ?? id)","Container":"wav","RunTimeTicks":300000000,"SupportsDirectPlay":true,"MediaStreams":[\#(subtitles)]\#(live)}],"PlaySessionId":"\#(name)"}"#)
        }
        if path.contains("/stream") { return .data(silence30) }
        return words.count <= 4 && words.contains("Items") ? .json(item(id)) : .status(404)
    }

    private func client(_ server: FakeServer, token: String = "t") -> JellyfinClient { JellyfinClient(base: server.url, token: token, userID: "user", version: "12.4.0") }

    /// An address where every connection is refused at once.
    private let nobody = JellyfinClient(base: URL(string: "http://127.0.0.1:9")!, token: "t", userID: "user", version: "12.4.0")

    private func start(at server: FakeServer) { start(at: client(server)) }
    private func start(at client: JellyfinClient) {
        let defaults = UserDefaults(suiteName: "tests.moving")!
        defaults.removePersistentDomain(forName: "tests.moving")
        let preferences = Preferences(defaults: defaults)
        preferences.muted = true
        manager = PlaybackManager(preferences: preferences)
        manager.use(client)
    }

    override func tearDown() async throws {
        manager?.stop()
        manager = nil
        // One of them leaves the app, and pictures would wait for it to come back in every test after this.
        ImageLoader.shared.away(false)
    }

    private func item(_ id: String, _ type: String = "Movie") -> Item {
        var item = Item(id: id, name: id, type: type)
        item.runTimeTicks = 300_000_000
        if type == "Episode" { item.seriesId = "show"; item.parentIndexNumber = 1 }
        return item
    }

    private func asked(_ server: FakeServer, _ end: String) -> [FakeServer.Request] { server.requests.filter { $0.path.hasSuffix(end) } }
    /// Until an address has been asked for something, so that the server moves at just that moment.
    private func wait(for server: FakeServer, _ end: String, _ line: UInt = #line) async {
        let came = await eventually { !self.asked(server, end).isEmpty }
        XCTAssertTrue(came, "nobody asked for \(end)", line: line)
    }
    /// Where a film was asked for, each time.
    private func places(_ server: FakeServer) -> [Double] { asked(server, "/PlaybackInfo").map { Double($0.json["StartTimeTicks"] as? Int64 ?? 0) / ticksPerSecond } }
    private func plays(_ id: String, from start: Double = 0, within seconds: Double = 20, _ line: UInt = #line) async {
        let plays = await eventually(within: seconds) { self.manager.openedID == id && !self.manager.isPreparing && self.manager.position > start + 0.3 }
        XCTAssertTrue(plays, "\(id) doesn't play: \(manager.error ?? "no error")", line: line)
        XCTAssertNil(manager.error, line: line)
    }
    private var shownSubtitles: String? { manager.player?.subtitleTracks.first(where: \.isSelected)?.language }
    private func sessions(_ server: FakeServer) -> [String] { server.requests(to: "/Sessions/Playing").compactMap { $0.json["PlaySessionId"] as? String } }
    /// What was reported as started, which arrives a moment after the film does.
    private func reports(_ server: FakeServer, _ expected: [String], _ line: UInt = #line) async {
        _ = await eventually { self.sessions(server).count >= expected.count }
        XCTAssertEqual(sessions(server), expected, line: line)
    }
    private func fails(_ line: UInt = #line) async {
        let failed = await eventually { self.manager.error != nil }
        XCTAssertTrue(failed, line: line)
    }
    /// What Control Center and the media keys are told. Only the Mac has to be told whether something is paused.
    private func isShown(paused: Bool, _ line: UInt = #line) {
        #if os(macOS)
        XCTAssertEqual(MPNowPlayingInfoCenter.default().playbackState, paused ? .paused : .playing, line: line)
        #endif
    }
    /// Whether the system was asked to keep the screen on.
    private var keepsScreenOn: Bool {
        #if os(macOS)
        var found: Unmanaged<CFDictionary>?
        guard IOPMCopyAssertionsByProcess(&found) == kIOReturnSuccess, let all = found?.takeRetainedValue() as? [Int: [[String: Any]]] else { return false }
        return all[Int(getpid())]?.contains { $0[kIOPMAssertionTypeKey] as? String == kIOPMAssertPreventUserIdleDisplaySleep && $0[kIOPMAssertionNameKey] as? String == "Playing media" } ?? false
        #else
        return UIApplication.shared.isIdleTimerDisabled
        #endif
    }
    /// As if the lid had been closed for a night, or not at all.
    private func sleeps(_ isLong: Bool = true) { manager.startsOverWithin = isLong ? (0, 0, -1) : (60, 10, 60) }
    /// The whole app, signed in at home and with the other address known.
    private func startApp(home: FakeServer, away: FakeServer) throws -> AppModel {
        let defaults = UserDefaults(suiteName: "tests.moving")!
        defaults.removePersistentDomain(forName: "tests.moving")
        let result = try JSONDecoder.jellyfin.decode(AuthResult.self, from: Data(#"{"AccessToken":"t","User":{"Id":"\#(UUID().uuidString)","Name":"Test"}}"#.utf8))
        let info = try JSONDecoder.jellyfin.decode(PublicInfo.self, from: Data(#"{"Id":"server","Version":"12.4.0"}"#.utf8))
        Accounts(defaults: defaults).add(result, info: info, url: home.url, others: [away.url])
        let model = AppModel(defaults: defaults)
        model.requests.port = 9
        addTeardownBlock { @MainActor in if let account = model.accounts.current { model.accounts.signOut(account) } }
        // A change of this device's own network would have it look once more.
        model.network.cancel()
        model.preferences.muted = true
        manager = model.playback
        manager.use(model.client)
        return model
    }
    /// Until what was on has paused for the one that's looked up, and the app has heard of it.
    private func pausesForTheNext(_ line: UInt = #line) async {
        let pauses = await eventually { self.manager.player?.isPaused == true }
        XCTAssertTrue(pauses, line: line)
        try? await settle()
    }
    private func join() { groupSays("SyncPlayGroupUpdate", #""Type":"GroupJoined","Data":{"GroupName":"Friday","Participants":["a","b"]}"#) }
    private func groupPicks(_ id: String, from place: Int = 0) {
        groupSays("SyncPlayGroupUpdate", #""Type":"PlayQueue","Data":{"Reason":"NewPlaylist","LastUpdate":"2026-01-01T00:00:00Z","Playlist":[{"ItemId":"\#(id)","PlaylistItemId":"p"}],"PlayingItemIndex":0,"StartPositionTicks":\#(place * 10_000_000)}"#)
    }
    private func groupPlays(from place: Int) { groupSays("SyncPlayCommand", #""PositionTicks":\#(place * 10_000_000),"Command":"Unpause""#) }
    private func groupSays(_ type: String, _ what: String) { manager.sync.handle(.init(type: type, data: Data(#"{"GroupId":"g",\#(what)}"#.utf8))) }
    /// Time for something that shouldn't happen.
    private func settle() async throws { try await Task.sleep(for: .milliseconds(500)) }

    // MARK: What was being looked up

    func testAFilmGoesOnAtTheNewAddress() async throws {
        let home = try address("home", Silence("")), away = try address("away")
        start(at: home)
        manager.play(item("movie-1"))
        await wait(for: home, "/PlaybackInfo")
        manager.use(client(away))
        await plays("movie-1")
        // The app says so twice when the network changes.
        XCTAssertEqual(asked(away, "/PlaybackInfo").count, 1)
        XCTAssertEqual(asked(away, "/stream.wav").count, 1)
        await reports(away, ["away"])
        XCTAssertTrue(sessions(home).isEmpty)
        XCTAssertEqual(manager.chapters.count, 1, "the details come from the new address too")
    }

    /// The list of episodes was on its way, once asked for by this and once ahead of time.
    func testAnEpisodeKeepsTheRestOfItsShow() async throws {
        for isKnown in [false, true] {
            let home = try address("home", Silence("")), away = try address("away")
            start(at: home)
            let episode = item("episode-2", "Episode")
            if isKnown { manager.getReady(for: episode, opens: false) }
            manager.play(episode)
            await wait(for: home, "/Episodes")
            manager.use(client(away))
            await plays("episode-2")
            XCTAssertEqual(manager.queue.map(\.item.id), ["episode-1", "episode-2", "episode-3"])
            XCTAssertEqual(manager.index, 1)
            manager.stop()
        }
    }

    /// The old address gives an error, and does so before the new one has answered.
    func testAListThatFailsAtTheOldAddressComesFromTheNewOne() async throws {
        for (picked, path) in [(item("episode-2", "Episode"), "/Episodes"), (item("channel-2", "TvChannel"), "/Channels")] {
            let failure = FakeServer.Hold(), answer = FakeServer.Hold()
            let home = try address("home", instead: [path: .json("nonsense")], held: [path: failure]), away = try address("away", held: [path: answer])
            start(at: home)
            manager.play(picked)
            await wait(for: home, path)
            manager.use(client(away))
            await wait(for: away, path)
            failure.release()
            try await settle()
            answer.release()
            await plays(picked.id)
            let widened = await eventually { self.manager.queue.count == 3 }
            XCTAssertTrue(widened)
            XCTAssertEqual(manager.queue.count, 3)
            XCTAssertEqual(manager.index, 1)
            manager.stop()
        }
    }

    func testAnEpisodeWhoseListFailsPlaysAlone() async throws {
        for isKnown in [false, true] {
            let home = try address("home", instead: ["/Episodes": .json("nonsense")])
            start(at: home)
            let episode = item("episode-2", "Episode")
            if isKnown { manager.getReady(for: episode, opens: false) }
            manager.play(episode)
            await plays("episode-2")
            XCTAssertEqual(manager.queue.map(\.item.id), ["episode-2"])
            XCTAssertEqual(asked(home, "/Episodes").count, 1)
            manager.stop()
        }
    }

    func testTheSkipButtonsComeFromTheNewAddress() async throws {
        let path = "/MediaSegments/movie-1", failure = FakeServer.Hold(), answer = FakeServer.Hold()
        let home = try address("home", instead: [path: .json("nonsense")], held: [path: failure]), away = try address("away", held: [path: answer])
        start(at: home)
        manager.play(item("movie-1"))
        await wait(for: home, path)
        manager.use(client(away))
        await wait(for: away, path)
        failure.release()
        try await settle()
        answer.release()
        let found = await eventually { self.manager.segments.map(\.type) == ["Outro"] }
        XCTAssertTrue(found)
    }

    func testAShuffledAlbumKeepsItsOrder() async throws {
        let home = try address("home", Silence("/PlaybackInfo", "/song-1", "/stream.wav")), away = try address("away")
        start(at: home)
        manager.play(item("album-1", "MusicAlbum"), shuffled: true)
        await wait(for: home, "/PlaybackInfo")
        let order = manager.queue.map(\.id), first = try XCTUnwrap(manager.queue.first?.item.id)
        XCTAssertEqual(order.count, 30)
        manager.use(client(away))
        await plays(first)
        XCTAssertEqual(manager.queue.map(\.id), order)
        XCTAssertEqual(manager.index, 0)
        XCTAssertTrue(manager.isShuffled)
        XCTAssertTrue(asked(away, "/Items").isEmpty)
    }

    func testTheNextEpisodeGoesOnAtTheNewAddress() async throws {
        let silence = Silence(), home = try address("home", silence), away = try address("away")
        start(at: home)
        manager.play(item("episode-1", "Episode"))
        await plays("episode-1")
        silence.set("")
        manager.next()
        await wait(for: home, "/episode-2/PlaybackInfo")
        manager.use(client(away))
        await plays("episode-2")
        XCTAssertEqual(manager.index, 1)
        XCTAssertEqual(manager.queue.count, 3)
        await reports(home, ["home"])
        await reports(away, ["away"])
    }

    /// The version, tracks, place and quality someone picked are asked for again just as they were.
    func testWhatWasPickedStays() async throws {
        let silence = Silence(""), home = try address("home", silence), away = try address("away")
        start(at: home)
        manager.play(item("movie-1"), from: 12, source: "other", audio: 2, subtitle: 3)
        await wait(for: home, "/PlaybackInfo")
        manager.use(client(away))
        await plays("movie-1", from: 12)
        XCTAssertEqual(manager.source?.id, "other")
        let before = try XCTUnwrap(asked(home, "/PlaybackInfo").first?.json), after = try XCTUnwrap(asked(away, "/PlaybackInfo").first?.json)
        XCTAssertEqual(before["MediaSourceId"] as? String, "other")
        XCTAssertEqual(before as NSDictionary, after as NSDictionary)

        // And back home, while another quality is on its way.
        silence.set()
        let gone = try address("gone", Silence(""))
        manager.use(client(gone))
        manager.setBitrate(4_000_000)
        await wait(for: gone, "/PlaybackInfo")
        manager.use(client(home))
        let changed = await eventually { self.manager.source != nil && !self.manager.isPreparing && self.asked(home, "/PlaybackInfo").count == 2 }
        XCTAssertTrue(changed)
        let quality = try XCTUnwrap(asked(home, "/PlaybackInfo").last?.json)
        XCTAssertEqual(quality as NSDictionary, try XCTUnwrap(asked(gone, "/PlaybackInfo").first?.json) as NSDictionary)
        XCTAssertEqual(quality["MaxStreamingBitrate"] as? Int, 4_000_000)
        XCTAssertGreaterThan(manager.position, 12)
    }

    /// The new address is the one at home, so it's asked for what was set for being there.
    func testTheQualityIsTheOneForTheNewPlace() async throws {
        for isKnown in [false, true] {
            let home = try address("home")
            // An address kept for examples, where nobody ever answers.
            start(at: JellyfinClient(base: URL(string: "http://192.0.2.1")!, token: "t", userID: "user", version: "12.4.0"))
            manager.preferences.homeBitrate = 60_000_000
            manager.preferences.awayBitrate = 3_000_000
            if isKnown { manager.getReady(for: item("movie-1"), opens: false) }
            manager.play(item("movie-1"))
            try await settle()
            manager.use(client(home))
            await plays("movie-1")
            XCTAssertEqual(asked(home, "/PlaybackInfo").map { $0.json["MaxStreamingBitrate"] as? Int }, [60_000_000])
            manager.stop()
        }
    }

    func testTheTrailersBeforeAFilmComeFromTheNewAddress() async throws {
        let home = try address("home", Silence("")), away = try address("away")
        start(at: home)
        manager.preferences.cinemaMode = true
        manager.play(item("movie-1"))
        await wait(for: home, "/Intros")
        manager.use(client(away))
        await plays("intro-1")
        XCTAssertEqual(manager.queue.map(\.item.id), ["intro-1", "movie-1"])
    }

    /// Cancel the wait in the same turn that supplies the answer. Neither side can run between the two.
    func testCancellingAsTheAnswerArrivesReturnsTheUnusedChannelOnce() async throws {
        let home = try address("home")
        start(at: home)
        @MainActor final class Wait {
            var task: Task<String, Error>?
            var unused: [String] = []
        }
        let wait = Wait()
        let task = Task {
            try await self.manager.ask({ _ in
                wait.task?.cancel()
                return "live-home"
            }, unused: { client, id in
                XCTAssertEqual(client.base, home.url)
                wait.unused.append(id)
            })
        }
        wait.task = task
        do {
            _ = try await task.value
            XCTFail("A cancelled wait took the channel")
        } catch is CancellationError {}
        XCTAssertEqual(wait.unused, ["live-home"])
    }

    func testAnAnswerTakenByThePlayerKeepsItsChannel() async throws {
        let home = try address("home")
        start(at: home)
        let (client, id) = try await manager.askAtAddress({ _ in "live-home" }, unused: { _, _ in
            XCTFail("The player is using the channel")
        })
        XCTAssertEqual(client.base, home.url)
        XCTAssertEqual(id, "live-home")
    }

    /// Asking how to play a channel opens it, and an open one keeps a tuner busy.
    func testAChannelOpenedTwiceIsClosedOnce() async throws {
        let late = FakeServer.Hold(), home = try address("home", held: ["/PlaybackInfo": late]), away = try address("away")
        start(at: home)
        manager.play(item("channel-1", "TvChannel"))
        await wait(for: home, "/PlaybackInfo")
        manager.use(client(away))
        await plays("channel-1")
        late.release()
        await wait(for: home, "/LiveStreams/Close")
        XCTAssertEqual(asked(home, "/LiveStreams/Close").map { $0.query["liveStreamId"] }, ["live-home"])
        XCTAssertTrue(asked(away, "/LiveStreams/Close").isEmpty)
        await reports(away, ["away"])
        XCTAssertEqual(away.requests(to: "/Sessions/Playing").compactMap { $0.json["LiveStreamId"] as? String }, ["live-away"])
    }

    /// The address changes before the group confirms its first film.
    func testAFilmPickedForAGroupStillPlays() async throws {
        let home = try address("home", Silence("/SetNewQueue")), away = try address("away")
        start(at: home)
        manager.sync.handle(.init(type: "SyncPlayGroupUpdate", data: Data(#"{"GroupId":"g","Type":"GroupJoined","Data":{"GroupName":"Friday","Participants":["a","b"]}}"#.utf8)))
        manager.play(item("movie-1"))
        await wait(for: home, "/SetNewQueue")
        XCTAssertFalse(manager.isActive)
        manager.use(client(away))
        await plays("movie-1")
        XCTAssertTrue(asked(away, "/SetNewQueue").isEmpty)
    }

    func testLeavingBeforeTheGroupAnswersCancelsTheFilm() async throws {
        let reply = FakeServer.Hold()
        defer { reply.release() }
        let home = try address("home", held: ["/SetNewQueue": reply])
        start(at: home)
        join()
        manager.play(item("movie-1"))
        await wait(for: home, "/SetNewQueue")
        XCTAssertTrue(manager.sync.awaitsQueue)
        manager.sync.leave()
        await wait(for: home, "/SyncPlay/Leave")
        reply.release()
        groupPicks("movie-1")
        try await settle()
        XCTAssertFalse(manager.sync.isActive)
        XCTAssertFalse(manager.sync.awaitsQueue)
        XCTAssertFalse(manager.isLookingUp)
        XCTAssertFalse(manager.isPreparing)
        XCTAssertFalse(manager.showsPlayer)
        XCTAssertFalse(manager.isActive)
        XCTAssertNil(manager.error)
        XCTAssertTrue(asked(home, "/PlaybackInfo").isEmpty)
        XCTAssertTrue(asked(home, "/SetIgnoreWait").isEmpty)
        manager.play(item("movie-2"))
        await plays("movie-2")
        XCTAssertTrue(asked(home, "/movie-1/PlaybackInfo").isEmpty)
    }

    func testLeavingWhileLookingUpEpisodesCancelsTheShow() async throws {
        let reply = FakeServer.Hold()
        defer { reply.release() }
        let home = try address("home", held: ["/Episodes": reply])
        start(at: home)
        join()
        manager.play(item("show", "Series"))
        await wait(for: home, "/Episodes")
        manager.sync.leave()
        reply.release()
        try await settle()
        XCTAssertFalse(manager.isLookingUp)
        XCTAssertFalse(manager.isPreparing)
        XCTAssertFalse(manager.isActive)
        XCTAssertTrue(asked(home, "/SetNewQueue").isEmpty)
        XCTAssertTrue(asked(home, "/PlaybackInfo").isEmpty)
    }

    func testLeavingCancelsTheNewListAndKeepsTheSongPlaying() async throws {
        for immediately in [true, false] {
            let home = try address("home")
            start(at: home)
            manager.play([item("song-1", "Audio")])
            await plays("song-1")
            join()
            XCTAssertTrue(manager.sync.isActive)
            manager.play([item("song-2", "Audio")])
            if !immediately { await wait(for: home, "/SetNewQueue") }
            manager.sync.leave()
            XCTAssertFalse(manager.isLookingUp)
            await plays("song-1", from: manager.position)
            XCTAssertTrue(asked(home, "/song-2/PlaybackInfo").isEmpty)
            XCTAssertEqual(asked(home, "/SetNewQueue").count, immediately ? 0 : 1)
            manager.stop()
        }
    }

    func testLeavingAfterTheGroupAcceptsTheOpenSongDoesNotRestartIt() async throws {
        let reply = FakeServer.Hold()
        defer { reply.release() }
        let home = try address("home", held: ["/SetNewQueue": reply])
        start(at: home)
        let song = item("song-1", "Audio")
        manager.play([song])
        await plays(song.id)
        join()
        manager.play([song])
        await wait(for: home, "/SetNewQueue")
        groupPicks(song.id)
        await wait(for: home, "/SyncPlay/Ready")
        XCTAssertFalse(manager.isLookingUp)
        manager.sync.leave()
        reply.release()
        try await settle()
        XCTAssertEqual(manager.openedID, song.id)
        XCTAssertEqual(asked(home, "/PlaybackInfo").count, 1)
        XCTAssertTrue(asked(home, "/Sessions/Playing/Stopped").isEmpty)
    }

    private func playFilmWithGroup(at home: FakeServer) async {
        start(at: home)
        manager.play(item("movie-1"))
        await plays("movie-1")
        join()
        groupPicks("movie-1")
        await wait(for: home, "/SyncPlay/Ready")
        groupPlays(from: 0)
        await plays("movie-1")
        let steady = await eventually { !self.manager.isBuffering && !self.manager.isPaused }
        XCTAssertTrue(steady)
        XCTAssertTrue(manager.sync.isShared)
    }

    func testAReplacementFilmStillPlaysWhenTheGroupRequestLosesItsAddress() async throws {
        let reply = FakeServer.Hold()
        defer { reply.release() }
        let home = try address("home", held: ["/SetNewQueue": reply]), away = try address("away")
        await playFilmWithGroup(at: home)
        manager.play(item("movie-2"))
        await wait(for: home, "/SetNewQueue")
        XCTAssertTrue(manager.sync.isShared)
        XCTAssertTrue(manager.sync.awaitsQueue)
        manager.use(client(away))
        guard !manager.sync.isActive else { return XCTFail("The unconfirmed film is still being sent to the group") }
        await plays("movie-2")
        XCTAssertEqual(asked(home, "/SetNewQueue").count, 1)
        XCTAssertTrue(asked(away, "/SetNewQueue").isEmpty)
        XCTAssertFalse(asked(away, "/movie-2/PlaybackInfo").isEmpty)
    }

    func testTheGroupFollowsAnAddressChangeAfterARejectedSong() async throws {
        for fails in [true, false] {
            let home = try address("home", instead: fails ? ["/SetNewQueue": .status(502)] : [:])
            let away = try address("away")
            await playFilmWithGroup(at: home)
            manager.sync.queuePatience = 0.3
            manager.message = nil
            manager.play([item("song-2", "Audio")])
            let refused = await eventually { self.manager.message != nil && !self.manager.isLookingUp }
            XCTAssertTrue(refused)
            if !fails { XCTAssertEqual(manager.message, "The group can't play this.") }
            XCTAssertEqual(asked(home, "/SetNewQueue").count, 1)
            XCTAssertFalse(manager.sync.awaitsQueue)
            manager.use(client(away))
            guard manager.sync.isShared else { return XCTFail("A rejected song disconnected the group") }
            let steady = await eventually { !self.manager.isBuffering && !self.manager.isPaused }
            XCTAssertTrue(steady)
            manager.sync.reconnect()
            await wait(for: away, "/SyncPlay/Ready")
            await plays("movie-1", from: manager.position)
            XCTAssertTrue(asked(away, "/SetNewQueue").isEmpty)
            XCTAssertTrue(asked(away, "/song-2/PlaybackInfo").isEmpty)
            manager.stop()
        }
    }

    func testAnEarlierFailureDoesNotClearTheNextGroupSelection() async throws {
        let reply = FakeServer.Hold(), seen = Flag()
        defer { reply.release() }
        let home = try FakeServer { request in
            if request.path.hasSuffix("/SetNewQueue"), !seen.isSet {
                seen.isSet = true
                return .held(.status(502), by: reply)
            }
            return Self.answer(request, "home")
        }
        start(at: home)
        join()
        let sync = manager.sync
        let first = Task { try await sync.setQueue(["song-1"], at: 0, position: 0) }
        await wait(for: home, "/SetNewQueue")
        try await sync.setQueue(["song-2"], at: 0, position: 0)
        XCTAssertEqual(asked(home, "/SetNewQueue").count, 2)
        XCTAssertTrue(sync.awaitsQueue)
        reply.release()
        if case .success = await first.result { XCTFail("The first request should have failed") }
        XCTAssertTrue(sync.awaitsQueue)
        groupPicks("song-2")
        XCTAssertFalse(sync.awaitsQueue)
    }

    func testTheGroupFollowsTheAccountToAnotherAddress() async throws {
        let failure = FakeServer.Hold()
        defer { failure.release() }
        let home = try address("home", instead: ["/SyncPlay/Pause": .status(503)], held: ["/SyncPlay/Pause": failure])
        let away = try address("away")
        await playFilmWithGroup(at: home)
        let sync = manager.sync
        sync.requestPause()
        await wait(for: home, "/SyncPlay/Pause")
        manager.use(client(away))
        guard sync.isShared else { return XCTFail("Moving disconnected the group") }
        sync.reconnect()
        failure.release()
        await wait(for: away, "/GetUtcTime")
        await wait(for: away, "/SyncPlay/Ready")
        try await settle()
        XCTAssertTrue(sync.isShared)
        XCTAssertEqual(sync.groupName, "Friday")
        XCTAssertEqual(manager.openedID, "movie-1")
        XCTAssertTrue(asked(away, "/SetNewQueue").isEmpty)
        XCTAssertTrue(asked(away, "/SyncPlay/Leave").isEmpty)
    }

    func testASeekAtTheOldAddressCannotEndTheGroup() async throws {
        let failure = FakeServer.Hold()
        defer { failure.release() }
        let home = try address("home", instead: ["/SyncPlay/Seek": .status(503)], held: ["/SyncPlay/Seek": failure])
        let away = try address("away")
        await playFilmWithGroup(at: home)
        manager.seek(to: 5)
        await wait(for: home, "/SyncPlay/Seek")
        XCTAssertEqual(manager.sync.pendingSeek, 5)
        manager.use(client(away))
        XCTAssertNil(manager.sync.pendingSeek)
        guard manager.sync.isShared else { return XCTFail("Moving during a seek disconnected the group") }
        manager.sync.reconnect()
        manager.seek(to: 12)
        failure.release()
        await wait(for: away, "/SyncPlay/Seek")
        XCTAssertEqual(manager.sync.pendingSeek, 12)
        groupSays("SyncPlayCommand", #""PlaylistItemId":"p","PositionTicks":120000000,"Command":"Seek""#)
        XCTAssertNil(manager.sync.pendingSeek)
        let arrived = await eventually { abs(self.manager.position - 12) < 0.4 }
        XCTAssertTrue(arrived)
        XCTAssertTrue(manager.sync.isShared)
        XCTAssertTrue(asked(away, "/SyncPlay/Leave").isEmpty)
    }

    func testMovingDoesNotReopenAGroupAfterSteppingAway() async throws {
        let home = try address("home"), away = try address("away")
        start(at: home)
        join()
        groupPicks("movie-1")
        manager.stop()
        await wait(for: home, "/SyncPlay/SetIgnoreWait")
        XCTAssertTrue(manager.sync.canRejoin)
        manager.use(client(away))
        XCTAssertFalse(manager.sync.isActive)
        XCTAssertFalse(manager.sync.canRejoin)
        manager.sync.reconnect()
        try await settle()
        XCTAssertFalse(manager.isActive)
        XCTAssertTrue(asked(away, "/SyncPlay/Join").isEmpty)
        XCTAssertTrue(asked(away, "/SyncPlay/Ready").isEmpty)
    }

    func testTheGroupDoesNotFollowAnotherSignIn() async throws {
        let home = try address("home")
        start(at: home)
        func change(to next: JellyfinClient?) {
            join()
            groupPicks("movie-1")
            XCTAssertTrue(manager.sync.isShared)
            manager.use(next)
            XCTAssertFalse(manager.sync.isActive)
            XCTAssertFalse(manager.sync.canRejoin)
        }
        change(to: JellyfinClient(base: home.url, token: "t", userID: "other"))
        change(to: JellyfinClient(base: home.url, token: "new", userID: "other"))
        change(to: nil)
    }

    func testAReceiverGetsTheFilmFromTheNewAddress() async throws {
        let silence = Silence(), home = try address("home", silence), away = try address("away")
        start(at: home)
        manager.play(item("movie-1"))
        await plays("movie-1")
        silence.set("")
        // The film was picked long ago, but it's on.
        sleeps()
        manager.airPlay.prepare()
        let isAsked = await eventually { self.asked(home, "/PlaybackInfo").count == 2 }
        XCTAssertTrue(isAsked)
        manager.use(client(away))
        let isOpen = await eventually { (self.manager.airPlay.player.currentItem?.asset as? AVURLAsset)?.url.port == away.url.port }
        XCTAssertTrue(isOpen)
    }

    /// Closed while the server was asked how the receiver can play it. It would start there with nothing to stop it.
    func testAReceiverGetsNothingThatWasClosed() async throws {
        let answer = FakeServer.Hold(), home = try address("home"), away = try address("away", held: ["/PlaybackInfo": answer])
        start(at: home)
        manager.play(item("movie-1"))
        await plays("movie-1")
        manager.use(client(away))
        manager.airPlay.prepare()
        await wait(for: away, "/PlaybackInfo")
        manager.stop()
        answer.release()
        try await settle()
        XCTAssertNil(manager.airPlay.player.currentItem)
    }

    // MARK: A stream that was found already

    func testAStreamFromAnAddressThatIsGoneIsOpenedAtTheNewOne() async throws {
        let home = try address("home", Silence("/stream.wav", "/Public")), away = try address("away")
        start(at: home)
        manager.play(item("movie-1"), from: 12)
        await wait(for: home, "/stream.wav")
        XCTAssertNotNil(manager.source)
        manager.use(client(away))
        manager.use(client(away))
        await plays("movie-1", from: 12)
        XCTAssertFalse(manager.isPaused)
        XCTAssertEqual(asked(away, "/PlaybackInfo").count, 1)
        await reports(away, ["away"])
        XCTAssertTrue(sessions(home).isEmpty)
    }

    /// A film that parts are kept of reads on at the new address by itself, also before anything of it has come.
    func testAFilmWithPartsKeptHereIsNotOpenedAgain() async throws {
        let film = try await TestFilm.data()
        let answers: [String: FakeServer.Reply] = [
            "/PlaybackInfo": .json(#"{"MediaSources":[{"Id":"movie-1","Container":"mp4","Size":\#(film.count),"RunTimeTicks":400000000,"SupportsDirectPlay":true,"MediaStreams":[]}],"PlaySessionId":"home"}"#),
            "/stream.mp4": .part(film),
        ]
        let home = try address("home", Silence("/stream.mp4", "/Public"), instead: answers), away = try address("away", instead: answers)
        start(at: home)
        manager.play(item("movie-1"), from: 3)
        await wait(for: home, "/stream.mp4")
        XCTAssertNotNil(manager.reserve)
        // There's no window here, and without one the player leaves the picture out.
        manager.player?.prepareWithoutView()
        manager.use(client(away))
        await plays("movie-1", from: 3)
        XCTAssertTrue(asked(away, "/PlaybackInfo").isEmpty)
        await reports(away, ["home"])
    }

    /// The new address failed at first, so such a film was opened at the old one. Once the app finds the new one again the film reads on there, and its subtitles come from there too.
    func testTheSubtitlesOfAFilmWithPartsKeptHereMoveToo() async throws {
        let film = try await TestFilm.data(), answer = FakeServer.Hold(), subtitle = #"{"Index":1,"Type":"Subtitle","Codec":"subrip","Language":"eng","IsExternal":true,"DeliveryMethod":"External","DeliveryUrl":"/Videos/movie-1/eng.srt"}"#
        let answers: [String: FakeServer.Reply] = [
            "/PlaybackInfo": .json(#"{"MediaSources":[{"Id":"movie-1","Container":"mp4","Size":\#(film.count),"RunTimeTicks":400000000,"SupportsDirectPlay":true,"MediaStreams":[\#(subtitle)]}],"PlaySessionId":"home"}"#),
            "/stream.mp4": .part(film),
        ]
        let home = try address("home", instead: answers, held: ["/PlaybackInfo": answer]), away = try address("away", refusing: Silence("/PlaybackInfo"), instead: answers)
        start(at: home)
        manager.play(item("movie-1"), from: 3)
        await wait(for: home, "/PlaybackInfo")
        manager.use(client(away))
        await wait(for: away, "/PlaybackInfo")
        try await settle()
        answer.release()
        let isOpen = await eventually { self.manager.reserve != nil }
        XCTAssertTrue(isOpen)
        // There's no window here, and without one the player leaves the picture out.
        manager.player?.prepareWithoutView()
        await plays("movie-1", from: 3)
        XCTAssertEqual(manager.streamClient?.base, home.url)
        manager.use(client(away))
        XCTAssertEqual(manager.streamClient?.base, away.url)
        manager.selectSubtitle(1)
        await wait(for: away, "/eng.srt")
        XCTAssertTrue(asked(home, "/eng.srt").isEmpty)
    }

    /// The page had made the film ready at home, and then the Mac woke up somewhere else. It's known how to play it, and it may be open already, with a picture or before anything came.
    func testAFilmMadeReadyAtHomeGoesOnAtTheNewAddress() async throws {
        for (isOpen, hasPicture) in [(false, false), (true, false), (true, true)] {
            let silence = Silence(), home = try address("home", silence), away = try address("away")
            if !hasPicture { silence.set("/stream.wav") }
            start(at: home)
            var film = item("movie-1")
            film.userData = UserData(playbackPositionTicks: 120_000_000)
            manager.getReady(for: film, opens: isOpen)
            await wait(for: home, isOpen ? "/stream.wav" : "/PlaybackInfo")
            try await settle()
            XCTAssertTrue(manager.isReady(for: film) == (known: true, open: isOpen))
            silence.set("")
            manager.play(film)
            let isKnown = await eventually(within: 2) { self.manager.source != nil }
            XCTAssertTrue(isKnown, "it's looked up again")
            await wait(for: home, "/stream.wav")
            manager.selectAudio(4)
            manager.selectSubtitle(2)
            manager.use(client(away))
            await plays("movie-1", from: 12)
            XCTAssertLessThan(manager.position, 20)
            XCTAssertEqual(manager.audioIndex, 4)
            XCTAssertEqual(manager.subtitleIndex, 2)
            XCTAssertEqual(asked(home, "/PlaybackInfo").count, 1)
            let again = asked(away, "/PlaybackInfo").map(\.json)
            // What's on the screen goes on with what has come.
            if hasPicture { XCTAssertTrue(again.isEmpty) } else {
                XCTAssertEqual(again.count, 1)
                XCTAssertEqual(again.first?["StartTimeTicks"] as? Int, 120_000_000)
                XCTAssertEqual(again.first?["AudioStreamIndex"] as? Int, 4)
                let shown = await eventually { self.shownSubtitles == "spa" }
                XCTAssertTrue(shown)
                await reports(away, ["away"])
            }
            manager.stop()
        }
    }

    /// Next in the middle of an episode, whose player still says a word or two about that one.
    func testTheNextStreamIsOpenedAtTheNewAddressToo() async throws {
        let silence = Silence(), answer = FakeServer.Hold(), home = try address("home", silence, held: ["/episode-2/PlaybackInfo": answer]), away = try address("away")
        start(at: home)
        manager.play(item("episode-1", "Episode"))
        await plays("episode-1")
        silence.set("/episode-2/stream.wav", "/Public")
        manager.next()
        await wait(for: home, "/episode-2/PlaybackInfo")
        try await settle()
        answer.release()
        await wait(for: home, "/episode-2/stream.wav")
        manager.use(client(away))
        await plays("episode-2")
        XCTAssertEqual(asked(away, "/PlaybackInfo").map(\.path), ["/Items/episode-2/PlaybackInfo"])
        await reports(away, ["away"])
    }

    /// Both addresses work at home, and the film is about to start. The server may even be too busy for anything but the film.
    func testAStreamThatIsOnlySlowIsLeftAlone() async throws {
        for isBusy in [false, true] {
            let stream = FakeServer.Hold(), here = FakeServer.Hold()
            let home = try address("home", instead: isBusy ? ["/Public": .gone] : [:], held: ["/stream.wav": stream, "/Public": here]), away = try address("away")
            start(at: home)
            manager.grace = 60
            manager.play(item("movie-1"))
            await wait(for: home, "/stream.wav")
            manager.use(client(away))
            await wait(for: home, "/Public")
            if !isBusy { here.release(); try await settle() }
            stream.release()
            await plays("movie-1")
            here.release()
            try await settle()
            XCTAssertTrue(asked(away, "/PlaybackInfo").isEmpty)
            XCTAssertTrue(asked(away, "/stream.wav").isEmpty)
            await reports(away, ["home"])
            manager.stop()
        }
    }

    /// The app went to the other address and straight back, while the film is on its way from the first one.
    func testAStreamFromTheAddressTheAppCameBackToIsLeftAlone() async throws {
        let stream = FakeServer.Hold(), home = try address("home", Silence("/Public"), held: ["/stream.wav": stream]), away = try address("away")
        start(at: home)
        manager.grace = 0.5
        manager.play(item("movie-1"))
        await wait(for: home, "/stream.wav")
        manager.use(client(away))
        manager.use(client(home))
        try await Task.sleep(for: .seconds(1.2))
        stream.release()
        await plays("movie-1")
        XCTAssertEqual(asked(home, "/PlaybackInfo").count, 1)
        XCTAssertEqual(asked(home, "/stream.wav").count, 1)
        XCTAssertTrue(asked(away, "/PlaybackInfo").isEmpty)
        await reports(home, ["home"])
    }

    /// The whole app, whose server at home is slow to wake up. So it goes to the other address, and back a few seconds later. The film is started once, whether it plays by then or is still on its way.
    func testAFilmIsStartedOnceWhenTheAppGoesThereAndBack() async throws {
        for plays in [true, false] {
            let silence = Silence(""), stream = FakeServer.Hold(), home = try address("home", silence)
            // Home is clearly the quicker one once it answers.
            let away = try address("away", instead: ["/Public": .after(0.05, .json(#"{"Id":"server","Version":"12.4.0"}"#))], held: plays ? [:] : ["/stream.wav": stream])
            let model = try startApp(home: home, away: away)
            // Everything up to where home answers again has to fit in between.
            model.secondLook = 7
            manager.grace = 60
            manager.play(item("movie-1"))
            await wait(for: home, "/PlaybackInfo")
            model.returned()
            await wait(for: away, "/stream.wav")
            if plays { await self.plays("movie-1") }
            let player = manager.player
            silence.set()
            let isBack = await eventually { self.manager.client?.base == home.url }
            XCTAssertTrue(isBack)
            try await Task.sleep(for: .seconds(1.5))
            XCTAssertEqual(manager.isPreparing, !plays)
            stream.release()
            await self.plays("movie-1")
            XCTAssertTrue(manager.player === player)
            XCTAssertEqual(asked(home, "/PlaybackInfo").count, 1)
            XCTAssertEqual(asked(away, "/PlaybackInfo").count, 1)
            XCTAssertTrue(asked(home, "/stream.wav").isEmpty)
            XCTAssertEqual(asked(away, "/stream.wav").count, 1)
            await reports(plays ? away : home, ["away"])
            XCTAssertTrue(sessions(plays ? home : away).isEmpty)
            manager.stop()
        }
    }

    /// The whole app again, in a place where the address at home refuses at once. There's no error for the moment it takes to find the other one.
    func testNoErrorShowsBeforeTheAppFindsTheServer() async throws {
        let home = try address("home", instead: ["": .gone]), away = try address("away"), model = try startApp(home: home, away: away)
        model.returned()
        let isChecked = await eventually { self.manager.addressChecks > 0 }
        XCTAssertTrue(isChecked)
        manager.play(item("movie-1"))
        await wait(for: home, "/PlaybackInfo")
        let isFound = await eventually { XCTAssertNil(self.manager.error); return self.manager.client?.base == away.url }
        XCTAssertTrue(isFound)
        await plays("movie-1")
        XCTAssertNil(manager.message)
        XCTAssertEqual(asked(away, "/PlaybackInfo").count, 1)
        await reports(away, ["away"])
    }

    /// The old address takes its time, and the film begins there while the new one is being asked. It doesn't matter then what the new one says.
    func testAFilmThatBeginsAfterAllIsNotOpenedAgain() async throws {
        for refuses in [false, true] {
            let stream = FakeServer.Hold(), answer = FakeServer.Hold()
            let home = try address("home", instead: ["/Public": .gone], held: ["/stream.wav": stream])
            let away = try address("away", instead: refuses ? ["/PlaybackInfo": .status(500)] : [:], held: ["/PlaybackInfo": answer])
            start(at: home)
            manager.play(item("movie-1"), from: 5)
            await wait(for: home, "/stream.wav")
            manager.use(client(away))
            await wait(for: away, "/PlaybackInfo")
            stream.release()
            await plays("movie-1", from: 5)
            let player = manager.player, place = manager.position
            answer.release()
            // The last thing that's asked when something has been opened.
            await wait(for: away, "/MediaSegments/movie-1")
            try await settle()
            XCTAssertTrue(manager.player === player)
            XCTAssertGreaterThan(manager.position, place)
            XCTAssertFalse(manager.isPreparing)
            XCTAssertNil(manager.error)
            XCTAssertTrue(asked(away, "/stream.wav").isEmpty)
            await reports(away, ["home"])
            manager.stop()
        }
    }

    /// The new address fails as well, and the error waits because the app is still looking. The film that begins meanwhile is left alone, whatever is found then.
    func testAFilmThatBeginsWhileTheErrorWaitsGoesOn() async throws {
        let stream = FakeServer.Hold(), home = try address("home", instead: ["/Public": .gone], held: ["/stream.wav": stream])
        let away = try address("away", instead: ["/PlaybackInfo": .gone]), other = try address("other")
        start(at: home)
        manager.addressChecks = 1
        manager.play(item("movie-1"), from: 5)
        await wait(for: home, "/stream.wav")
        manager.use(client(away))
        await wait(for: away, "/PlaybackInfo")
        try await settle()
        XCTAssertNil(manager.error)
        stream.release()
        await plays("movie-1", from: 5)
        let player = manager.player
        await wait(for: away, "/MediaSegments/movie-1")
        manager.use(client(other))
        manager.addressChecks = 0
        try await settle()
        XCTAssertNil(manager.error)
        XCTAssertTrue(manager.player === player)
        XCTAssertFalse(manager.isPreparing)
        XCTAssertTrue(asked(other, "/PlaybackInfo").isEmpty)
    }

    /// The film is on the screen while it's opened again, and so are its buttons.
    func testWhatIsPickedWhileAFilmIsOpenedAgainStays() async throws {
        for picksSubtitles in [false, true] {
            let answer = FakeServer.Hold(), home = try address("home", Silence("/stream.wav"), instead: ["/Public": .gone]), away = try address("away", held: ["/PlaybackInfo": answer])
            start(at: home)
            manager.play(item("movie-1"), from: 5)
            await wait(for: home, "/stream.wav")
            manager.use(client(away))
            await wait(for: away, "/PlaybackInfo")
            manager.seek(to: 15)
            if picksSubtitles { manager.selectSubtitle(2) } else { manager.pause() }
            answer.release()
            let opened = await eventually { !self.manager.isPreparing && !self.asked(away, "/stream.wav").isEmpty && self.manager.position > 14 }
            XCTAssertTrue(opened, "at \(manager.position)")
            XCTAssertEqual(manager.isPaused, !picksSubtitles)
            if picksSubtitles {
                let shown = await eventually { self.shownSubtitles == "spa" }
                XCTAssertTrue(shown)
                XCTAssertEqual(manager.subtitleIndex, 2)
                XCTAssertNil(manager.message)
            }
            XCTAssertEqual(asked(away, "/stream.wav").count, 1)
            manager.stop()
        }
    }

    /// Headphones pulled out, a call or the sleep timer. The player still has the last episode then, and has just said that it paused. Or it has a song, and a show was picked.
    func testAPauseCountsForTheNextOneToo() async throws {
        for (isShow, goesOn) in [(false, false), (false, true), (true, false), (true, true)] {
            let question = isShow ? "/Episodes" : "/episode-2/PlaybackInfo", next = isShow ? "episode-1" : "episode-2"
            let answer = FakeServer.Hold(), home = try address("home", held: [question: answer])
            start(at: home)
            if isShow {
                manager.play([item("song-1", "Audio")])
                await plays("song-1")
                manager.play(item("show", "Series"))
            } else {
                manager.play(item("episode-1", "Episode"))
                await plays("episode-1")
                manager.next()
            }
            await wait(for: home, question)
            try await settle()
            // The same button does both, on the screen, the keyboard and the headphones.
            XCTAssertFalse(manager.isPaused)
            manager.togglePlay()
            XCTAssertTrue(manager.isPaused)
            if goesOn { manager.togglePlay() }
            try await settle()
            XCTAssertEqual(manager.isPaused, !goesOn)
            isShown(paused: !goesOn)
            XCTAssertTrue(manager.isPreparing)
            XCTAssertEqual(manager.player?.isPaused, true, "the last one goes on under the name of the next")
            answer.release()
            let opened = await eventually { self.manager.openedID == next && !self.manager.isPreparing }
            XCTAssertTrue(opened)
            if goesOn { await plays(next) } else { try await settle() }
            XCTAssertEqual(manager.isPaused, !goesOn)
            let isRight = await eventually(within: 3) { self.keepsScreenOn == goesOn }
            XCTAssertTrue(isRight, "the screen may go dark: \(!keepsScreenOn)")
            await reports(home, ["home", "home"])
            manager.stop()
        }
    }

    /// The first thing that's picked, with a pause while its show is looked up or while nobody answers. Then the same for the next one.
    func testAPauseCountsBeforeAnythingIsThere() async throws {
        for (isGone, isNext) in [(false, false), (true, false), (true, true)] {
            let answer = FakeServer.Hold(), server = try address("home", held: ["/Episodes": answer])
            start(at: isGone && !isNext ? nobody : client(server))
            if isNext {
                answer.release()
                manager.play(item("episode-1", "Episode"))
                await plays("episode-1")
                manager.use(nobody)
                manager.next()
            } else { manager.play(isGone ? item("episode-2", "Episode") : item("show", "Series")) }
            if isGone {
                await fails()
                if isNext { isShown(paused: true) }
                manager.pause()
            } else {
                await wait(for: server, "/Episodes")
                manager.togglePlay()
            }
            manager.use(client(server))
            answer.release()
            let opened = await eventually { self.manager.openedID == (isGone ? "episode-2" : "episode-1") && !self.manager.isPreparing }
            XCTAssertTrue(opened)
            try await settle()
            XCTAssertTrue(manager.isPaused)
            XCTAssertEqual(manager.queue.count, 3)
            manager.stop()
        }
    }

    /// There may be only one tuner, so the first one has to be free before the channel is opened again.
    func testAChannelIsClosedBeforeItIsOpenedAgain() async throws {
        for picksSubtitles in [false, true] {
            let closed = FakeServer.Hold(), answer = FakeServer.Hold()
            let home = try address("home", Silence("/stream.wav"), instead: ["/Public": .gone]), away = try address("away", held: ["/LiveStreams/Close": closed, "/PlaybackInfo": answer])
            start(at: home)
            manager.play(item("channel-1", "TvChannel"))
            await wait(for: home, "/stream.wav")
            manager.use(client(away))
            await wait(for: away, "/LiveStreams/Close")
            try await settle()
            XCTAssertTrue(asked(away, "/PlaybackInfo").isEmpty)
            closed.release()
            await wait(for: away, "/PlaybackInfo")
            // Other subtitles need the channel once more, and the one that was just opened isn't watched then.
            if picksSubtitles { manager.selectSubtitle(2) }
            answer.release()
            await plays("channel-1")
            XCTAssertEqual(asked(away, "/PlaybackInfo").count, picksSubtitles ? 2 : 1)
            XCTAssertEqual(asked(away, "/LiveStreams/Close").map { $0.query["liveStreamId"] }, picksSubtitles ? ["live-home", "live-away"] : ["live-home"])
            manager.stop()
        }
    }

    /// Zapping on, or closing the player, before the server has said how to play a channel or before its picture is there.
    func testAChannelThatIsLeftBeforeItsPictureIsClosed() async throws {
        for (isAnswered, zapsOn) in [(false, true), (false, false), (true, true), (true, false)] {
            let answer = FakeServer.Hold(), home = try address("home", Silence("/channel-2/stream.wav"), held: ["/channel-2/PlaybackInfo": answer])
            start(at: home)
            manager.play([item("song-1", "Audio"), item("channel-2", "TvChannel"), item("movie-3")])
            await plays("song-1")
            manager.next()
            await wait(for: home, "/channel-2/PlaybackInfo")
            if isAnswered { answer.release(); await wait(for: home, "/channel-2/stream.wav") }
            if zapsOn { manager.next() } else { manager.stop() }
            answer.release()
            await wait(for: home, "/LiveStreams/Close")
            if zapsOn { await plays("movie-3") } else { try await settle() }
            manager.stop()
            try await settle()
            XCTAssertEqual(asked(home, "/LiveStreams/Close").map { $0.query["liveStreamId"] }, ["live-home"])
        }
    }

    func testWhatAlreadyPlaysGoesOnUntouched() async throws {
        let silence = Silence(), home = try address("home", silence), away = try address("away")
        start(at: home)
        manager.play(item("movie-1"))
        await plays("movie-1")
        let player = manager.player, place = manager.position
        silence.set("")
        manager.use(client(away))
        let goesOn = await eventually { self.manager.position > place + 1.6 }
        XCTAssertTrue(goesOn)
        XCTAssertTrue(manager.player === player)
        XCTAssertTrue(asked(away, "/PlaybackInfo").isEmpty)
        XCTAssertTrue(asked(away, "/stream.wav").isEmpty)
    }

    /// Another quality that couldn't be asked for: the film has played on from its buffer until the server is found.
    func testAnotherQualityStartsFromWhereTheFilmIs() async throws {
        for isPaused in [false, true] {
            let home = try address("home"), away = try address("away")
            start(at: home)
            manager.play(item("movie-1"), from: 5)
            await plays("movie-1", from: 5)
            manager.use(nobody)
            if isPaused { manager.pause(); _ = await eventually { self.manager.isPaused } }
            manager.setBitrate(4_000_000)
            await fails()
            let place = manager.position
            if !isPaused { _ = await eventually { self.manager.position > place + 3 } }
            manager.use(client(away))
            await wait(for: away, "/stream.wav")
            let opened = await eventually { !self.manager.isPreparing && self.manager.error == nil }
            XCTAssertTrue(opened)
            let question = try XCTUnwrap(asked(away, "/PlaybackInfo").first?.json), start = Double(question["StartTimeTicks"] as? Int64 ?? 0) / ticksPerSecond
            XCTAssertGreaterThan(start, isPaused ? place - 1 : place + 0.5)
            XCTAssertEqual(question["MaxStreamingBitrate"] as? Int, 4_000_000)
            XCTAssertEqual(manager.isPaused, isPaused)
            manager.stop()
        }
    }

    // MARK: Who answers

    /// The old address may be about to answer, and then the film doesn't wait for the new one.
    func testTheFirstAnswerCounts() async throws {
        let answer = FakeServer.Hold(), home = try address("home", held: ["/PlaybackInfo": answer]), away = try address("away", Silence("/PlaybackInfo"))
        start(at: home)
        manager.play(item("movie-1"))
        await wait(for: home, "/PlaybackInfo")
        manager.use(client(away))
        await wait(for: away, "/PlaybackInfo")
        answer.release()
        await plays("movie-1")
        await reports(away, ["home"])
        XCTAssertEqual(asked(away, "/stream.wav").count, 1)
        XCTAssertTrue(asked(home, "/stream.wav").isEmpty)
    }

    /// One address that fails isn't the end while the other can still answer.
    func testAnAddressThatFailsDoesNotEndTheWait() async throws {
        for (id, type) in [("movie-1", "Movie"), ("song-1", "Audio")] {
            let answer = FakeServer.Hold(), home = try address("home", instead: ["/Lyrics": .json(#"{"Lyrics":[{"Text":"One","Start":0}]}"#)], held: ["/PlaybackInfo": answer])
            start(at: home)
            manager.play([item(id, type)])
            await wait(for: home, "/PlaybackInfo")
            manager.use(nobody)
            try await settle()
            XCTAssertNil(manager.error)
            XCTAssertTrue(manager.isPreparing)
            answer.release()
            await plays(id)
            XCTAssertEqual(asked(home, "/stream.wav").count, 1)
            // The skip buttons and the lyrics come from where the stream does. Once they're here, the subtitles still do.
            let isHere = await eventually { type == "Audio" ? self.manager.lyrics != nil : !self.manager.segments.isEmpty }
            XCTAssertTrue(isHere)
            XCTAssertEqual(manager.streamClient?.base, home.url)
            if type == "Movie" {
                manager.selectSubtitle(1)
                await wait(for: home, "/eng.srt")
            }
            manager.stop()
        }
    }

    /// The stream comes from the address that was left, because the one in use failed. What goes with it is still on its way from there when the app finds a third one.
    func testWhatGoesWithTheStreamComesFromTheNextAddress() async throws {
        for (id, type, path) in [("movie-1", "Movie", "/MediaSegments/movie-1"), ("song-1", "Audio", "/song-1/Lyrics")] {
            let answer = FakeServer.Hold(), home = try address("home", Silence(path), held: ["/PlaybackInfo": answer]), away = try address("away", instead: ["/Lyrics": .json(#"{"Lyrics":[{"Text":"One","Start":0}]}"#)])
            start(at: home)
            manager.play([item(id, type)])
            await wait(for: home, "/PlaybackInfo")
            manager.use(nobody)
            try await settle()
            answer.release()
            await plays(id)
            await wait(for: home, path)
            XCTAssertEqual(manager.streamClient?.base, home.url)
            manager.use(client(away))
            let isHere = await eventually { type == "Audio" ? self.manager.lyrics != nil : !self.manager.segments.isEmpty }
            XCTAssertTrue(isHere)
            XCTAssertEqual(manager.streamClient?.base, away.url)
            manager.stop()
        }
    }

    /// The skip buttons or the lyrics of the last title come once the next one plays. They aren't shown, and the next one stays with the address that it comes from.
    func testALateAnswerChangesNothingForTheNextOne() async throws {
        let late = #"{"Items":[{"Id":"late","Type":"Intro","StartTicks":0,"EndTicks":250000000}],"Lyrics":[{"Text":"late","Start":0}]}"#
        for (last, next, type, path) in [("movie-1", "movie-2", "Movie", "/MediaSegments/movie-1"), ("song-1", "song-2", "Audio", "/song-1/Lyrics")] {
            let answer = FakeServer.Hold(), home = try address("home", instead: [path: .json(late)], held: [path: answer])
            let away = try address("away", instead: [path: .gone, "/song-2/Lyrics": .json(#"{"Lyrics":[{"Text":"new","Start":0}]}"#)])
            start(at: home)
            manager.play([item(last, type)])
            await plays(last)
            await wait(for: home, path)
            manager.use(client(away))
            await wait(for: away, path)
            try await settle()
            manager.play([item(next, type)])
            await plays(next)
            let isHere = await eventually { type == "Audio" ? self.manager.lyrics != nil : !self.manager.segments.isEmpty }
            XCTAssertTrue(isHere)
            answer.release()
            try await settle()
            if type == "Audio" { XCTAssertEqual(manager.lyrics?.lyrics?.first?.text, "new") } else { XCTAssertEqual(manager.segments.map(\.id), ["credits"]) }
            XCTAssertEqual(manager.streamClient?.base, away.url)
            manager.stop()
        }
    }

    /// The server says why it won't play the film. That its old address is gone is no reason to hide that.
    func testWhatTheServerSaysIsShown() async throws {
        let end = FakeServer.Hold(), home = try address("home", instead: ["/PlaybackInfo": .gone], held: ["/PlaybackInfo": end]), away = try address("away", instead: ["/PlaybackInfo": .status(404)])
        start(at: home)
        manager.play(item("movie-1"))
        await wait(for: home, "/PlaybackInfo")
        manager.use(client(away))
        await wait(for: away, "/PlaybackInfo")
        try await settle()
        XCTAssertNil(manager.error)
        end.release()
        await fails()
        XCTAssertEqual(manager.error, JellyfinError.server(404, "").localizedDescription)
    }

    /// The old address fails before another one is known. Someone may try again before it is.
    func testWhatFailedAtOnceStartsWhenTheServerIsFound() async throws {
        for triesAgain in [false, true] {
            let away = try address("away")
            start(at: nobody)
            manager.play(item("episode-2", "Episode"), from: 12, source: "other", audio: 2, subtitle: 1)
            await fails()
            if triesAgain { manager.reload(); try await settle(); await fails() }
            manager.use(client(away))
            await plays("episode-2", from: 12)
            XCTAssertEqual(manager.queue.map(\.item.id), ["episode-1", "episode-2", "episode-3"])
            XCTAssertEqual(manager.index, 1)
            let asked = try XCTUnwrap(asked(away, "/PlaybackInfo").first?.json)
            XCTAssertEqual(asked["MediaSourceId"] as? String, "other")
            XCTAssertEqual(asked["AudioStreamIndex"] as? Int, 2)
            XCTAssertEqual(asked["SubtitleStreamIndex"] as? Int, 1)
            await reports(away, ["away"])

            // The same for the next one, and what comes after it stays.
            manager.use(nobody)
            manager.next()
            await fails()
            if triesAgain { manager.reload(); try await settle(); await fails() }
            manager.use(client(away))
            await plays("episode-3")
            XCTAssertEqual(manager.queue.count, 3)
            XCTAssertEqual(manager.index, 2)
            await reports(away, ["away", "away"])
            manager.stop()
        }
    }

    /// A server that isn't at home anymore can say so at once, and the app is just finding it elsewhere. The error waits for that, but not for long.
    func testNoErrorWhileTheAddressIsChecked() async throws {
        for what in ["found", "not found", "slow", "closed", "replaced"] {
            let away = try address("away"), began = Date()
            start(at: nobody)
            manager.addressChecks = 1
            manager.play(item("episode-2", "Episode"))
            try await settle()
            XCTAssertNil(manager.error)
            XCTAssertTrue(manager.isPreparing)
            if what == "closed" { manager.stop() }
            if what == "replaced" { manager.play(item("movie-1")); try await settle() }
            if what == "found" || what == "replaced" { manager.use(client(away)) }
            if what != "slow" { manager.addressChecks = 0 }
            switch what {
            case "found", "replaced":
                for _ in 0 ..< 25 { XCTAssertNil(manager.error); try await Task.sleep(for: .milliseconds(20)) }
                await plays(what == "found" ? "episode-2" : "movie-1")
                XCTAssertEqual(manager.queue.count, what == "found" ? 3 : 1)
                XCTAssertEqual(asked(away, "/PlaybackInfo").count, 1)
            case "closed":
                try await settle()
                XCTAssertNil(manager.error)
                XCTAssertFalse(manager.isActive)
            default:
                let failed = await eventually(within: 20) { self.manager.error != nil }
                XCTAssertTrue(failed)
                XCTAssertFalse(manager.isPreparing)
                if what == "slow" { XCTAssertGreaterThan(Date().timeIntervalSince(began), 4.9) }
                // It's still not too late for it.
                manager.use(client(away))
                await plays("episode-2")
            }
            manager.stop()
        }
    }

    /// The song before has been on for longer than any server may take. That's no reason to give up on the episode, whose show takes a moment.
    func testWhatWasOnBeforeDoesNotCountAsWaiting() async throws {
        let answer = FakeServer.Hold(), home = try address("home", held: ["/Episodes": answer])
        start(at: home)
        manager.play([item("song-1", "Audio")])
        await plays("song-1")
        manager.patience = 0.5
        manager.play(item("episode-2", "Episode"))
        await wait(for: home, "/Episodes")
        try await Task.sleep(for: .seconds(1.5))
        manager.patience = 60
        answer.release()
        await plays("episode-2")
        let widened = await eventually { self.manager.queue.count == 3 }
        XCTAssertTrue(widened)
        XCTAssertEqual(manager.queue.count, 3)
        XCTAssertEqual(asked(home, "/song-1/PlaybackInfo").count, 1)
    }

    /// The next day at work, nobody wants to hear what didn't start at home.
    func testWhatWasPickedLongAgoDoesNotStartByItself() async throws {
        for (id, type) in [("song-1", "Audio"), ("movie-1", "Movie")] {
            for isOld in [false, true] {
                let away = try address("away")
                start(at: nobody)
                manager.play([item(id, type)])
                await fails()
                if isOld { if type == "Audio" { manager.startsOverWithin.song = 0 } else { manager.startsOverWithin.video = 0 } }
                manager.use(client(away))
                if isOld { try await settle() } else { await plays(id) }
                XCTAssertEqual(asked(away, "/PlaybackInfo").isEmpty, isOld)
                XCTAssertEqual(manager.error == nil, !isOld)
                manager.stop()
            }
        }
    }

    /// The lid was closed before there was even an error, while the server was asked for the show, the trailers, the film or a channel. That may still end the next day, with an answer or without.
    func testWhatWasLookedUpLongAgoDoesNotStartByItself() async throws {
        for (id, path, answers) in [("movie-1", "/PlaybackInfo", false), ("movie-1", "/PlaybackInfo", true), ("channel-1", "/PlaybackInfo", true), ("show", "/Episodes", false), ("show", "/Episodes", true), ("movie-1", "/Intros", false), ("movie-1", "/Intros", true)] {
            let end = FakeServer.Hold(), home = try address("home", instead: answers ? [:] : [path: .gone], held: [path: end]), away = try address("away"), other = try address("other")
            start(at: home)
            manager.preferences.cinemaMode = path == "/Intros"
            manager.play(item(id, ["movie-1": "Movie", "channel-1": "TvChannel", "show": "Series"][id] ?? "Episode"))
            await wait(for: home, path)
            sleeps()
            manager.use(client(away))
            try await settle()
            end.release()
            await fails()
            manager.use(client(other))
            try await settle()
            XCTAssertEqual(asked(home, "/PlaybackInfo").count, path == "/PlaybackInfo" ? 1 : 0, path)
            XCTAssertTrue(asked(away, "/PlaybackInfo").isEmpty)
            XCTAssertTrue(asked(other, "/PlaybackInfo").isEmpty)
            XCTAssertNotNil(manager.error)
            if answers { XCTAssertNotEqual(manager.error, JellyfinError.unreachable.localizedDescription) }
            XCTAssertTrue((home.requests + away.requests + other.requests).allSatisfy { !$0.path.contains("/stream") })
            // The channel is free again.
            XCTAssertEqual(asked(away, "/LiveStreams/Close").map { $0.query["liveStreamId"] }, id == "channel-1" ? ["live-home"] : [])
            // Whoever still wants it gets it.
            sleeps(false)
            manager.reload()
            await plays(path == "/Intros" ? "intro-1" : id == "show" ? "episode-1" : id)
            manager.stop()
        }
    }

    /// Someone paused before the first episode was there, and then closed the lid. It opens paused, unless they had pressed Play again.
    func testWhatWasPausedBeforeSleepingOpensPaused() async throws {
        for goesOn in [false, true] {
            let show = FakeServer.Hold(), answer = FakeServer.Hold(), home = try address("home", held: ["/Episodes": show, "/PlaybackInfo": answer])
            start(at: home)
            manager.play(item("show", "Series"))
            await wait(for: home, "/Episodes")
            manager.togglePlay()
            show.release()
            await wait(for: home, "/PlaybackInfo")
            XCTAssertTrue(manager.isPaused)
            if goesOn { manager.togglePlay() }
            sleeps()
            answer.release()
            if goesOn { await fails() } else {
                let opened = await eventually { self.manager.openedID == "episode-1" && !self.manager.isPreparing }
                XCTAssertTrue(opened)
                try await settle()
                XCTAssertNil(manager.error)
                XCTAssertTrue(manager.isPaused)
            }
            XCTAssertEqual(asked(home, "/stream.wav").isEmpty, goesOn)
            manager.stop()
        }
    }

    /// The same while the film itself was awaited, whether the server is somewhere else the next day or not.
    func testAFilmAwaitedLongAgoDoesNotStartByItself() async throws {
        for moves in [false, true] {
            let stream = FakeServer.Hold(), home = try address("home", instead: ["/Public": .gone], held: ["/stream.wav": stream]), away = try address("away")
            start(at: home)
            manager.play(item("movie-1"))
            await wait(for: home, "/stream.wav")
            sleeps()
            if moves { manager.use(client(away)) } else { manager.patience = 0.5 }
            await fails()
            stream.release()
            if !moves { manager.use(client(away)) }
            try await Task.sleep(for: .seconds(1))
            XCTAssertNotNil(manager.error)
            XCTAssertEqual(asked(home, "/PlaybackInfo").count, 1)
            XCTAssertTrue(asked(away, "/PlaybackInfo").isEmpty)
            XCTAssertTrue(sessions(home).isEmpty && sessions(away).isEmpty, "it plays behind the error")
            sleeps(false)
            manager.patience = 60
            manager.reload()
            await plays("movie-1")
            manager.stop()
        }
    }

    /// Waiting for a server that takes its time isn't sleeping, so the second attempt comes however long that took. It keeps a pause, and then it even comes the next day.
    func testTheSecondAttemptComesAfterALongWait() async throws {
        for isPaused in [false, true] {
            let silence = Silence("/stream.wav"), home = try address("home", silence)
            start(at: home)
            manager.play(item("movie-1"))
            await wait(for: home, "/stream.wav")
            silence.set()
            if isPaused { manager.pause() }
            // By then it has been longer than that, but awake.
            manager.startsOverWithin = (0, 0, isPaused ? -1 : 0.2)
            manager.patience = 0.5
            let isAsked = await eventually { self.asked(home, "/PlaybackInfo").count == 2 }
            XCTAssertTrue(isAsked, manager.error ?? "no error")
            // This one gets all the time it needs, however busy this Mac is.
            manager.patience = 60
            let opened = await eventually { self.asked(home, "/stream.wav").count == 2 && !self.manager.isPreparing }
            XCTAssertTrue(opened, manager.error ?? "no error")
            try await settle()
            XCTAssertNil(manager.error)
            XCTAssertEqual(manager.isPaused, isPaused)
            manager.stop()
        }
    }

    /// "Try again", and Play in the small bar or on the headphones, with all that was picked and whatever was on before. Of a show nothing is known yet.
    /// Nobody may have answered, or something in front of the server that says it isn't there.
    func testTryingAgain() async throws {
        for (wasOn, pressesPlay, isRefused) in [(false, false, false), (false, true, false), (true, false, false), (true, true, false), (false, false, true), (true, true, true)] {
            let reply = isRefused ? FakeServer.Reply.status(502) : .gone, answer = FakeServer.Hold()
            let home = try address("home"), failing = try address("failing", instead: ["/Episodes": reply, "/PlaybackInfo": reply], held: ["/Episodes": answer])
            start(at: home)
            if wasOn {
                manager.play([item("song-1", "Audio")])
                await plays("song-1")
            }
            for (picked, place, opens) in [(item("show", "Series"), 0.0, "episode-1"), (item("movie-1"), 12, "movie-1")] {
                manager.use(client(failing))
                manager.play(picked, from: place, source: place > 0 ? "other" : nil)
                if wasOn, place == 0 { await pausesForTheNext() }
                answer.release()
                await fails()
                // It was found too late to start by itself. A server that has said something doesn't start anything either.
                if !isRefused { manager.startsOverWithin = (0, 0, 60) }
                manager.use(client(home))
                try await settle()
                XCTAssertNotNil(manager.error)
                sleeps(false)
                if pressesPlay { manager.togglePlay() } else { manager.reload() }
                await plays(opens, from: place)
                XCTAssertEqual(manager.queue.count, opens == "episode-1" ? 3 : 1)
                XCTAssertEqual(manager.source?.id, place > 0 ? "other" : opens)
            }
            manager.stop()
        }
    }

    /// A film broke off and the server can't be reached. Wherever someone goes then and whichever subtitles they pick, before the error or while it's there, that's what is asked for next. The first press on the headphones does that.
    func testWhatIsPickedAfterAFilmBrokeOffStays() async throws {
        for (isShown, startsByItself, skips) in [(false, false, false), (false, true, false), (true, false, false), (true, false, true)] {
            let intro = #"{"Items":[{"Id":"intro","Type":"Intro","StartTicks":0,"EndTicks":250000000}]}"#
            let answer = FakeServer.Hold(), home = try address("home", instead: ["/stream.wav": .cut(silence30, after: 96_000), "/MediaSegments/movie-1": .json(intro)])
            let failing = try address("failing", instead: ["/PlaybackInfo": .gone], held: ["/PlaybackInfo": answer]), away = try address("away")
            start(at: home)
            manager.play(item("movie-1"), from: 1)
            await plays("movie-1", from: 1)
            let isOffered = await eventually { self.manager.currentSegment != nil }
            XCTAssertTrue(isOffered)
            manager.use(client(failing))
            await wait(for: failing, "/PlaybackInfo")
            if isShown { answer.release(); await fails() }
            // It broke off after six seconds, and that's where a step counts from.
            let end = manager.position, place = skips ? end - 2 : 15
            XCTAssertLessThan(end, 7)
            if skips { manager.skip(-2) } else { manager.seek(to: 15) }
            manager.selectSubtitle(2)
            answer.release()
            await fails()
            XCTAssertTrue(manager.isPaused)
            XCTAssertEqual(manager.position, place, accuracy: 0.01)
            let isGone = await eventually { self.manager.currentSegment == nil }
            XCTAssertTrue(isGone, "Skip intro shows over the error")
            self.isShown(paused: true)
            if !startsByItself { manager.startsOverWithin = (0, 0, 60) }
            manager.use(client(away))
            if !startsByItself {
                try await settle()
                XCTAssertNotNil(manager.error)
                manager.togglePlay()
            }
            await plays("movie-1", from: place)
            XCTAssertEqual(places(away).count, 1)
            XCTAssertEqual(places(away).first ?? 0, place, accuracy: 0.01)
            XCTAssertEqual(asked(away, "/PlaybackInfo").first?.json["SubtitleStreamIndex"] as? Int, 2)
            XCTAssertEqual(manager.subtitleIndex, 2)
            manager.stop()
        }
    }

    /// A film that was opened but never showed anything. While it's asked for again it isn't paused, and another quality doesn't make it so.
    func testWhatIsTriedAgainIsNotPaused() async throws {
        let answer = FakeServer.Hold(), home = try address("home", Silence("/stream.wav"), instead: ["/Public": .gone])
        let failing = try address("failing", instead: ["/PlaybackInfo": .gone]), away = try address("away", held: ["/PlaybackInfo": answer])
        start(at: home)
        manager.play(item("movie-1"), from: 12)
        await wait(for: home, "/stream.wav")
        manager.use(client(failing))
        await fails()
        XCTAssertTrue(manager.isPaused)
        // The player has let go of it, and says that's at the start.
        manager.skip(-2)
        XCTAssertEqual(manager.position, 10)
        manager.startsOverWithin = (0, 0, 60)
        manager.use(client(away))
        manager.togglePlay()
        await wait(for: away, "/PlaybackInfo")
        XCTAssertFalse(manager.isPaused)
        manager.pause()
        manager.togglePlay()
        XCTAssertFalse(manager.isPaused)
        manager.setBitrate(4_000_000)
        try await settle()
        answer.release()
        await plays("movie-1", from: 10)
        XCTAssertEqual(Set(places(away)), [10])
        XCTAssertEqual(asked(away, "/PlaybackInfo").last?.json["MaxStreamingBitrate"] as? Int, 4_000_000)
    }

    /// The Wi-Fi was only waking up, and the server is where it always was. What failed starts then, but only once the server answers.
    func testWhatFailedStartsWhenTheServerIsBackWhereItWas() async throws {
        for isChecking in [false, true] {
            let refused = Silence(""), home = try address("home", refusing: refused)
            start(at: home)
            if isChecking { manager.addressChecks = 1 }
            manager.play(item("movie-1"))
            await wait(for: home, "/PlaybackInfo")
            if isChecking { try await settle(); XCTAssertNil(manager.error) } else { await fails() }
            manager.use(client(home))
            try await settle()
            XCTAssertEqual(asked(home, "/PlaybackInfo").count, 1)
            refused.set()
            manager.use(client(home))
            if isChecking {
                manager.addressChecks -= 1
                let isAsked = await eventually { XCTAssertNil(self.manager.error); return self.asked(home, "/PlaybackInfo").count == 2 }
                XCTAssertTrue(isAsked)
            }
            await plays("movie-1")
            XCTAssertEqual(asked(home, "/PlaybackInfo").count, 2)
            manager.stop()
        }
    }

    /// Another quality that's picked while a show is looked up is for that show. The film before doesn't come back.
    func testAnotherQualityWhileAShowIsLookedUp() async throws {
        let answer = FakeServer.Hold(), home = try address("home", held: ["/Episodes": answer])
        start(at: home)
        manager.play(item("movie-1"))
        await plays("movie-1")
        manager.play(item("show", "Series"))
        await wait(for: home, "/Episodes")
        manager.setBitrate(4_000_000)
        try await settle()
        answer.release()
        await plays("episode-1")
        XCTAssertEqual(manager.queue.count, 3)
        XCTAssertEqual(asked(home, "/PlaybackInfo").map(\.path), ["/Items/movie-1/PlaybackInfo", "/Items/episode-1/PlaybackInfo"])
        XCTAssertEqual(asked(home, "/PlaybackInfo").last?.json["MaxStreamingBitrate"] as? Int, 4_000_000)
    }

    /// An audiobook broke off, and albums that are picked next can't be opened either. Play goes on with the book where it was.
    func testAnAlbumThatCannotBeOpenedLeavesAFailedBookAtItsPlace() async throws {
        let home = try address("home", instead: ["/stream.wav": .cut(silence30, after: 96_000)]), away = try address("away")
        start(at: home)
        manager.play([item("song-1", "AudioBook")], from: 1)
        await plays("song-1", from: 1)
        manager.use(nobody)
        await fails()
        // The second one comes before anything is known about the first.
        manager.play(item("album-1", "MusicAlbum"))
        manager.play(item("album-2", "MusicAlbum"))
        XCTAssertNil(manager.error)
        XCTAssertLessThan(manager.position, 7, "the clock is at the end of the book")
        await fails()
        manager.use(client(away))
        try await settle()
        XCTAssertNotNil(manager.error)
        XCTAssertTrue(places(away).isEmpty)
        manager.togglePlay()
        // The failed player still shows the old place until the retry begins.
        await wait(for: away, "/Items/song-1/PlaybackInfo")
        let place = try XCTUnwrap(places(away).first)
        XCTAssertGreaterThan(place, 2)
        XCTAssertLessThan(place, 7)
        await plays("song-1", from: place)
        XCTAssertFalse(manager.isPaused)
        XCTAssertEqual(places(away).count, 1)
        XCTAssertTrue(asked(away, "/Items").isEmpty)
    }

    /// The song ends while an album is looked up that can't be opened then. The next one plays.
    func testTheMusicGoesOnWhenTheSongEndedMeanwhile() async throws {
        let answer = FakeServer.Hold(), home = try address("home", instead: ["/Items": .gone], held: ["/Items": answer])
        start(at: home)
        manager.play([item("song-1", "Audio"), item("song-2", "Audio")], from: 24)
        await plays("song-1", from: 24)
        manager.play(item("album-1", "MusicAlbum"))
        await wait(for: home, "/Items")
        let hasEnded = await eventually { self.manager.player?.state == .ended }
        XCTAssertTrue(hasEnded)
        try await settle()
        XCTAssertEqual(manager.openedID, "song-1")
        XCTAssertNil(manager.message)
        answer.release()
        await plays("song-2")
        XCTAssertNotNil(manager.message)
        await reports(home, ["home", "home"])
    }

    /// An album is looked up while a song is on. When it can't be opened that's said, and nothing else changes.
    func testAnAlbumThatCannotBeOpenedLeavesTheSongAlone() async throws {
        for reply in [FakeServer.Reply.gone, .status(502), .json(#"{"Items":[]}"#)] {
            let home = try address("home", instead: ["/Items": reply])
            start(at: home)
            manager.play([item("song-1", "Audio"), item("song-2", "Audio")])
            await plays("song-1")
            manager.play(item("album-1", "MusicAlbum"))
            let isSaid = await eventually { self.manager.message != nil }
            XCTAssertTrue(isSaid)
            XCTAssertNil(manager.error)
            let lookups = asked(home, "/Items").count
            manager.pause()
            let pauses = await eventually { self.manager.player?.isPaused == true }
            XCTAssertTrue(pauses)
            let place = manager.position
            manager.togglePlay()
            await plays("song-1", from: place)
            XCTAssertEqual(asked(home, "/Items").count, lookups, "Play asks for the album again")
            manager.seek(to: 29)
            await plays("song-2")
            manager.stop()
        }
    }

    /// The same while the app is still looking for the server. The album starts once it's found.
    func testAnAlbumWaitsForTheServerWhileTheSongGoesOn() async throws {
        let home = try address("home", instead: ["/Items": .gone]), away = try address("away")
        start(at: home)
        manager.play([item("song-9", "Audio")])
        await plays("song-9")
        manager.addressChecks = 1
        manager.play(item("album-1", "MusicAlbum"))
        await wait(for: home, "/Items")
        try await settle()
        XCTAssertNil(manager.message)
        manager.togglePlay()
        XCTAssertTrue(manager.isPaused)
        manager.togglePlay()
        let place = manager.position
        await plays("song-9", from: place)
        manager.use(client(away))
        manager.addressChecks = 0
        await plays("song-1")
        XCTAssertEqual(manager.queue.count, 30)
        XCTAssertNil(manager.message)
    }

    /// The player opens for a show at once, and the song that was on has long paused when the lookup fails. That needs its error, and the show starts once the server is found or someone tries again.
    func testAShowThatCannotBeOpenedSaysSoAfterASong() async throws {
        for (reply, startsByItself) in [(FakeServer.Reply.gone, false), (.gone, true), (.status(502), false), (.json(#"{"Items":[]}"#), false)] {
            let answer = FakeServer.Hold(), home = try address("home"), failing = try address("failing", instead: ["/Episodes": reply], held: ["/Episodes": answer])
            start(at: home)
            manager.play([item("song-1", "Audio")])
            await plays("song-1")
            manager.use(client(failing))
            manager.play(item("show", "Series"))
            await wait(for: failing, "/Episodes")
            await pausesForTheNext()
            XCTAssertTrue(manager.isPreparing)
            answer.release()
            await fails()
            XCTAssertTrue(manager.showsPlayer)
            XCTAssertFalse(manager.isPreparing)
            if !startsByItself { manager.startsOverWithin = (0, 0, 60) }
            manager.use(client(home))
            if !startsByItself {
                try await settle()
                XCTAssertNotNil(manager.error)
                manager.reload()
            }
            await plays("episode-1")
            XCTAssertEqual(manager.queue.count, 3)
            await reports(failing, [])
            manager.stop()
        }
    }

    /// The place of the film that was on is the one it was left at, also when someone skips or picks something else before the show is there. Its intro is no longer offered.
    func testTheLastPlaceStaysWhilePickingAgain() async throws {
        let intro = #"{"Items":[{"Id":"intro","Type":"Intro","StartTicks":0,"EndTicks":250000000}]}"#
        let answer = FakeServer.Hold(), home = try address("home", instead: ["/MediaSegments/movie-1": .json(intro)], held: ["/Episodes": answer])
        start(at: home)
        manager.play(item("movie-1"), from: 12)
        await plays("movie-1", from: 12)
        let isOffered = await eventually { self.manager.currentSegment != nil }
        XCTAssertTrue(isOffered)
        manager.play(item("show", "Series"))
        XCTAssertNil(manager.currentSegment)
        await wait(for: home, "/Episodes")
        await pausesForTheNext()
        XCTAssertNil(manager.currentSegment)
        manager.skipSegment()
        manager.skip(10)
        manager.play(item("movie-2"))
        await plays("movie-2")
        await wait(for: home, "/Sessions/Playing/Stopped")
        let stopped = home.requests(to: "/Sessions/Playing/Stopped").map(\.json)
        XCTAssertEqual(stopped.map { $0["ItemId"] as? String }, ["movie-1"])
        let place = Double(stopped.first?["PositionTicks"] as? Int64 ?? 0) / ticksPerSecond
        XCTAssertGreaterThan(place, 12)
        XCTAssertLessThan(place, 20)
    }

    /// Everyone goes on with the episode that's open here already, so nothing is opened that would end the wait.
    func testAGroupGoesOnWithTheEpisodeThatIsOpen() async throws {
        let home = try address("home")
        start(at: home)
        manager.play(item("episode-1", "Episode"))
        await plays("episode-1")
        manager.sync.handle(.init(type: "SyncPlayGroupUpdate", data: Data(#"{"GroupId":"g","Type":"GroupJoined","Data":{"GroupName":"Friday","Participants":["a","b"]}}"#.utf8)))
        manager.play(item("show", "Series"))
        await wait(for: home, "/SetNewQueue")
        await pausesForTheNext()
        manager.skip(10)
        let list = (1 ... 3).map { #"{"ItemId":"episode-\#($0)","PlaylistItemId":"p\#($0)"}"# }.joined(separator: ",")
        manager.sync.handle(.init(type: "SyncPlayGroupUpdate", data: Data(#"{"GroupId":"g","Type":"PlayQueue","Data":{"Reason":"NewPlaylist","LastUpdate":"2026-01-01T00:00:00Z","Playlist":[\#(list)],"PlayingItemIndex":0,"StartPositionTicks":0}}"#.utf8)))
        await wait(for: home, "/SyncPlay/Ready")
        XCTAssertFalse(manager.isPreparing)
        XCTAssertEqual(asked(home, "/episode-1/PlaybackInfo").count, 1)
        XCTAssertTrue(asked(home, "/SyncPlay/Seek").isEmpty, "everyone goes to another place")
        manager.applyPlay()
        await plays("episode-1")
    }

    /// The server may fail, or say nothing because someone in the group has no access. The others go on alone then, and their Play doesn't ask for it again.
    func testAGroupThatCannotPlaySomethingSaysSo() async throws {
        // Someone else then picks another episode, or the very one that's here.
        for (isIgnored, picked) in [(true, "episode-2"), (true, "episode-1"), (false, "")] {
            let home = try address("home", instead: isIgnored ? [:] : ["/SetNewQueue": .status(502)])
            start(at: home)
            manager.sync.queuePatience = 1
            manager.play(item("episode-1", "Episode"))
            await plays("episode-1")
            manager.sync.handle(.init(type: "SyncPlayGroupUpdate", data: Data(#"{"GroupId":"g","Type":"GroupJoined","Data":{"GroupName":"Friday","Participants":["a","b"]}}"#.utf8)))
            manager.play(item("show", "Series"))
            await fails()
            XCTAssertFalse(manager.sync.awaitsQueue)
            XCTAssertEqual(manager.error == "The group can't play this.", isIgnored)
            XCTAssertFalse(manager.isPreparing)
            await wait(for: home, "/SyncPlay/SetIgnoreWait")
            manager.skip(10)
            manager.seek(to: 20)
            manager.sync.handle(.init(type: "SyncPlayCommand", data: Data(#"{"GroupId":"g","PositionTicks":0,"Command":"Unpause"}"#.utf8)))
            try await settle()
            XCTAssertEqual(asked(home, "/SetNewQueue").count, 1)
            XCTAssertTrue(asked(home, "/SyncPlay/Seek").isEmpty, "everyone goes to another place")
            if picked != "episode-1" {
                manager.togglePlay()
                let isAsked = await eventually { self.asked(home, "/SetNewQueue").count == 2 }
                XCTAssertTrue(isAsked)
            }
            if isIgnored {
                manager.sync.handle(.init(type: "SyncPlayGroupUpdate", data: Data(#"{"GroupId":"g","Type":"PlayQueue","Data":{"Reason":"NewPlaylist","LastUpdate":"2026-01-01T00:00:00Z","Playlist":[{"ItemId":"\#(picked)","PlaylistItemId":"p2"}],"PlayingItemIndex":0,"StartPositionTicks":0}}"#.utf8)))
                let opens = await eventually { self.manager.openedID == picked && !self.manager.isPreparing && self.manager.error == nil }
                XCTAssertTrue(opens)
                try await Task.sleep(for: .seconds(1.5))
                XCTAssertNil(manager.error)
                XCTAssertFalse(manager.sync.isAway)
            }
            manager.stop()
        }
    }

    func testClosingBeforeTheFirstGroupQueueWaitsForANewPick() async throws {
        let reply = FakeServer.Hold()
        defer { reply.release() }
        let home = try address("home", held: ["/SetNewQueue": reply])
        start(at: home)
        join()
        manager.play(item("movie-1"))
        await wait(for: home, "/SetNewQueue")
        manager.stop()
        groupPicks("movie-1")
        XCTAssertTrue(manager.sync.canRejoin)
        XCTAssertFalse(manager.isActive)
        groupPicks("movie-2", from: 12)
        await wait(for: home, "/SyncPlay/Ready")
        XCTAssertEqual(manager.openedID, "movie-2")
        XCTAssertEqual(places(home), [12])
    }

    func testAnotherJoinWhileRetryingDoesNotHideTheFirstGroupPick() async throws {
        let home = try address("home")
        start(at: home)
        join()
        manager.sync.queuePatience = 1
        manager.play(item("movie-1"))
        await fails()
        manager.sync.queuePatience = 60
        manager.tryAgain()
        let retried = await eventually { self.asked(home, "/SetNewQueue").count == 2 }
        XCTAssertTrue(retried)
        join()
        groupPicks("movie-1", from: 12)
        guard manager.sync.isShared else { return XCTFail("The group accepted the retry but the player stayed away") }
        await wait(for: home, "/SyncPlay/Ready")
        XCTAssertEqual(manager.openedID, "movie-1")
        XCTAssertEqual(places(home), [12])
    }

    /// The group ignores a show and takes it the second time. The episode that was open here was stopped for the error, so it's opened where the group is.
    func testAGroupStartsAtItsPlaceAfterTryingAgain() async throws {
        let home = try address("home")
        start(at: home)
        manager.play(item("episode-1", "Episode"))
        await plays("episode-1")
        join()
        manager.sync.queuePatience = 1
        manager.play(item("show", "Series"))
        await fails()
        manager.sync.queuePatience = 60
        manager.togglePlay()
        let isAsked = await eventually { self.asked(home, "/SetNewQueue").count == 2 }
        XCTAssertTrue(isAsked)
        groupPicks("episode-1", from: 12)
        await wait(for: home, "/SyncPlay/Ready")
        groupPlays(from: 12)
        await plays("episode-1", from: 12)
        XCTAssertEqual(places(home), [0, 12])
    }

    /// What the group picked can't be opened here. Once someone there presses Play it's asked for again, at the place where they are by then.
    func testWhatFailedInAGroupIsAskedForAtItsPlace() async throws {
        let home = try address("home", instead: ["/PlaybackInfo": .gone])
        start(at: home)
        join()
        groupPicks("movie-1")
        await fails()
        groupPlays(from: 12)
        let isAsked = await eventually { self.places(home).count == 2 }
        XCTAssertTrue(isAsked)
        XCTAssertEqual(places(home).last ?? 0, 12, accuracy: 1)
    }

    /// The last command for another entry must not replace the one the player needs on retry.
    func testRetryIgnoresAGroupCommandForAnotherEntry() async throws {
        let home = try address("home", instead: ["/PlaybackInfo": .gone])
        start(at: home)
        join()
        groupPicks("movie-1", from: 3)
        await fails()
        groupSays("SyncPlayCommand", #""PlaylistItemId":"p","PositionTicks":120000000,"Command":"Pause""#)
        groupSays("SyncPlayCommand", #""PlaylistItemId":"other","PositionTicks":230000000,"Command":"Pause""#)
        manager.tryAgain()
        let retried = await eventually { self.places(home).count >= 2 }
        XCTAssertTrue(retried)
        XCTAssertEqual(places(home), [3, 12])
    }

    /// Both queues call their only entry "p". The first film's command belongs to that queue alone.
    func testRetryUsesTheNewFilmsPlaceEvenWhenTheGroupReusesTheEntryID() async throws {
        let home = try address("home", instead: ["/PlaybackInfo": .gone])
        start(at: home)
        join()
        groupPicks("movie-1", from: 3)
        await fails()
        groupSays("SyncPlayCommand", #""PlaylistItemId":"p","PositionTicks":120000000,"Command":"Pause""#)
        groupPicks("movie-2", from: 7)
        let failed = await eventually {
            !self.asked(home, "/movie-2/PlaybackInfo").isEmpty && self.manager.error != nil && !self.manager.isPreparing
        }
        XCTAssertTrue(failed)
        manager.tryAgain()
        let retried = await eventually { self.asked(home, "/movie-2/PlaybackInfo").count >= 2 }
        XCTAssertTrue(retried)
        XCTAssertEqual(places(home), [3, 7, 7])
    }

    /// Closing the player resets its index to zero. The group is still on the second entry.
    func testAnUntaggedGroupCommandWhileAwayUsesTheGroupsIndex() async throws {
        let home = try address("home", instead: ["/PlaybackInfo": .gone])
        start(at: home)
        join()
        groupSays("SyncPlayGroupUpdate", #""Type":"PlayQueue","Data":{"Reason":"NewPlaylist","Playlist":[{"ItemId":"movie-1","PlaylistItemId":"first"},{"ItemId":"movie-2","PlaylistItemId":"second"}],"PlayingItemIndex":1,"StartPositionTicks":30000000}"#)
        await fails()
        manager.stop()
        XCTAssertTrue(manager.sync.canRejoin)
        groupSays("SyncPlayCommand", #""PositionTicks":140000000,"Command":"Pause""#)
        groupSays("SyncPlayCommand", #""PlaylistItemId":"first","PositionTicks":230000000,"Command":"Pause""#)
        manager.sync.rejoin()
        let retried = await eventually { self.asked(home, "/movie-2/PlaybackInfo").count >= 2 }
        XCTAssertTrue(retried)
        XCTAssertEqual(places(home), [3, 14])
    }

    /// Songs are picked while something else is on, which goes on when the group can't be given them.
    func testSongsAGroupCannotPlayLeaveTheSongAlone() async throws {
        for isAlbum in [true, false] {
            let home = try address("home", instead: ["/SetNewQueue": .status(502)])
            start(at: home)
            manager.play([item("song-1", "Audio")])
            await plays("song-1")
            manager.sync.handle(.init(type: "SyncPlayGroupUpdate", data: Data(#"{"GroupId":"g","Type":"GroupJoined","Data":{"GroupName":"Friday","Participants":["a","b"]}}"#.utf8)))
            if isAlbum { manager.play(item("album-1", "MusicAlbum")) } else { manager.play([item("song-2", "Audio")]) }
            let isSaid = await eventually { self.manager.message != nil }
            XCTAssertTrue(isSaid)
            XCTAssertFalse(manager.sync.isAway)
            await plays("song-1", from: manager.position)
            await reports(home, ["home"])
            manager.stop()
        }
    }

    /// An answer that says no is the server's last word, and what was closed or replaced isn't wanted anymore.
    func testOnlyWhatIsStillWantedStartsWhenTheServerIsFound() async throws {
        for what in ["refused", "closed", "replaced"] {
            let home = try address("home", instead: ["/PlaybackInfo": .json("nonsense")]), away = try address("away")
            start(at: what == "refused" ? client(home) : nobody)
            manager.play(item("movie-1"))
            await fails()
            if what == "closed" { manager.stop() }
            if what == "replaced" {
                manager.play(item("movie-2"))
                await fails()
            }
            manager.use(client(away))
            if what == "replaced" { await plays("movie-2") } else { try await Task.sleep(for: .seconds(1)) }
            XCTAssertEqual(asked(away, "/PlaybackInfo").map(\.path), what == "replaced" ? ["/Items/movie-2/PlaybackInfo"] : [], what)
            XCTAssertEqual(manager.isActive, what != "closed")
            XCTAssertEqual(manager.error == nil, what != "refused")
            manager.stop()
        }
    }

    /// The error comes when the last address has given up, and only once.
    func testNoAddressAnswers() async throws {
        let end = FakeServer.Hold(), home = try address("home", instead: ["/PlaybackInfo": .gone], held: ["/PlaybackInfo": end])
        start(at: home)
        manager.play(item("movie-1"))
        await wait(for: home, "/PlaybackInfo")
        manager.use(nobody)
        try await settle()
        XCTAssertNil(manager.error)
        end.release()
        await fails()
        for _ in 0 ..< 50 {
            XCTAssertEqual(manager.error, JellyfinError.unreachable.localizedDescription)
            XCTAssertFalse(manager.isPreparing)
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    /// An iPhone that isn't allowed to look into the network at home says so in its own words.
    func testWhatCountsAsNoAnswer() {
        XCTAssertTrue(JellyfinError.unreachable.isSilence)
        XCTAssertTrue(JellyfinError.blocked.isSilence)
        XCTAssertFalse(JellyfinError.server(500, "").isSilence)
    }

    // MARK: What isn't wanted anymore

    func testAFilmThatWasClosedStaysClosed() async throws {
        for cinema in [false, true] {
            let home = try address("home", Silence("")), away = try address("away")
            start(at: home)
            manager.preferences.cinemaMode = cinema
            manager.play(item("movie-1"))
            await wait(for: home, cinema ? "/Intros" : "/PlaybackInfo")
            manager.stop()
            manager.use(client(away))
            try await Task.sleep(for: .seconds(1))
            XCTAssertFalse(manager.isActive)
            XCTAssertFalse(manager.showsPlayer)
            XCTAssertFalse(manager.isPreparing)
            XCTAssertNil(manager.error)
            XCTAssertTrue(away.requests.isEmpty, "\(away.requests.map(\.path))")
        }
    }

    func testOnlyTheLastThingChosenPlays() async throws {
        let home = try address("home", Silence("")), away = try address("away")
        start(at: home)
        manager.play([item("song-1", "Audio"), item("song-2", "Audio"), item("song-3", "Audio")])
        await wait(for: home, "/song-1/PlaybackInfo")
        manager.next()
        await wait(for: home, "/song-2/PlaybackInfo")
        manager.play(item("movie-1"))
        await wait(for: home, "/movie-1/PlaybackInfo")
        manager.use(client(away))
        await plays("movie-1")
        XCTAssertEqual(asked(away, "/PlaybackInfo").map(\.path), ["/Items/movie-1/PlaybackInfo"])
        await reports(away, ["away"])
    }

    #if os(iOS)
    @Observable @MainActor final class Outside { var phase = ScenePhase.inactive }
    private struct Phone: View {
        let model: AppModel, outside: Outside
        var body: some View { Color.clear.modifier(MobileSetup(model: model, controls: PlayerControls())).environment(\.scenePhase, outside.phase) }
    }

    /// A call, or leaving the app, while the first show is still being looked up. Nothing is playing yet that could be paused.
    func testACallPausesWhatIsLookedUp() async throws {
        for leaves in [false, true] {
            let home = try address("home", Silence("/Episodes")), away = try address("away"), model = try startApp(home: home, away: away), outside = Outside()
            let window = UIWindow(windowScene: try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first))
            window.rootViewController = UIHostingController(rootView: Phone(model: model, outside: outside))
            window.isHidden = false
            defer { window.isHidden = true; window.rootViewController = nil }
            try await settle()
            manager.play(item("show", "Series"))
            await wait(for: home, "/Episodes")
            XCTAssertFalse(manager.isPaused)
            if leaves { outside.phase = .background } else {
                NotificationCenter.default.post(name: AVAudioSession.interruptionNotification, object: nil, userInfo: [AVAudioSessionInterruptionTypeKey: AVAudioSession.InterruptionType.began.rawValue])
            }
            let pauses = await eventually(within: 10) { self.manager.isPaused }
            XCTAssertTrue(pauses)
            XCTAssertTrue(manager.isPreparing)
            manager.stop()
            // The phone is upright again before the window goes.
            try await settle()
        }
    }
    #endif

    func testAnotherAccountStopsEverything() async throws {
        let home = try address("home", Silence("")), away = try address("away")
        start(at: home)
        manager.play(item("movie-1"))
        await wait(for: home, "/PlaybackInfo")
        manager.use(client(away, token: "other"))
        try await Task.sleep(for: .seconds(1))
        XCTAssertFalse(manager.isActive)
        XCTAssertFalse(manager.showsPlayer)
        XCTAssertTrue(away.requests.isEmpty, "\(away.requests.map(\.path))")
    }
}

private let silence30 = silence(seconds: 30)
