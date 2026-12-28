import XCTest
@testable import Bloom
#if os(macOS)
import IOKit.pwr_mgt
#endif

/// What the system is told to keep awake, as the system itself has it.
@MainActor
final class AwakeTests: XCTestCase {
    private var manager: PlaybackManager!

    /// Items are named by their length in seconds, as in PlaybackTests. "slow" ones take a second to open, "stuck" ones send nothing more after that long,
    /// "broken" ones have no file, for "empty" ones the server has nothing to play, and "spoken" ones come with tracks to pick from.
    private func start() throws -> FakeServer {
        let server = try FakeServer { request in
            guard let id = request.path.split(separator: "/").map(String.init).first(where: { $0.contains("-") }) else { return request.path == "/GetUtcTime" ? .status(500) : .json("{}") }
            let seconds = Int(id.split(separator: "-").last ?? "") ?? 1, isLong = id.hasPrefix("stuck") || id.hasPrefix("episodecut")
            if request.path.hasSuffix("/PlaybackInfo") {
                let info = #"{"MediaSources":[{"Id":"\#(id)","Container":"wav","RunTimeTicks":\#((isLong ? 120 : seconds) * 10_000_000),"SupportsDirectPlay":true,"TranscodingUrl":"/videos/\#(id)/master.m3u8","MediaStreams":[\#(id.hasPrefix("spoken") ? #"{"Type":"Audio","Index":1},{"Type":"Audio","Index":2},{"Type":"Subtitle","Index":3}"# : "")]}],"PlaySessionId":"s"}"#
                return .late(id.hasPrefix("empty") ? "{}" : info, seconds: id.contains("slow") ? 1 : 0)
            }
            if request.path.contains("/stream"), !id.hasPrefix("broken") {
                if id.hasPrefix("stuck") { return .stuck(silence(seconds: 120), after: 16000 * seconds) }
                return isLong ? .cut(silence(seconds: 120), after: 16000 * seconds) : .data(silence(seconds: seconds))
            }
            return .status(404)
        }
        let defaults = UserDefaults(suiteName: "tests")!
        defaults.removePersistentDomain(forName: "tests")
        let preferences = Preferences(defaults: defaults)
        preferences.muted = true
        manager = PlaybackManager(preferences: preferences)
        manager.use(JellyfinClient(base: server.url, token: "t", userID: "user", version: "12.4.0"))
        return server
    }

    override func tearDown() async throws {
        manager?.stop()
        manager = nil
        XCTAssertEqual(kept, .nothing, "Nothing is kept awake once the player is closed")
    }

    private func item(_ id: String) -> Item {
        var item = Item(id: id, name: id, type: id.hasPrefix("song") ? "Audio" : id.hasPrefix("episode") ? "Episode" : "Movie")
        item.runTimeTicks = 10_000_000 * (Int64(id.split(separator: "-").last ?? "") ?? 1)
        return item
    }

    private enum Kept { case nothing, device, screen }
    private var kept: Kept {
        #if os(macOS)
        var found: Unmanaged<CFDictionary>?
        guard IOPMCopyAssertionsByProcess(&found) == kIOReturnSuccess, let all = found?.takeRetainedValue() as? [NSNumber: [[String: Any]]] else { return .nothing }
        // The sound has requests of its own.
        let types = (all[NSNumber(value: getpid())] ?? []).filter { $0["AssertName"] as? String == "Playing media" }.compactMap { $0["AssertType"] as? String }
        return types.contains("PreventUserIdleDisplaySleep") ? .screen : types.isEmpty ? .nothing : .device
        #else
        // Only the screen can be asked about there.
        return UIApplication.shared.isIdleTimerDisabled ? .screen : .nothing
        #endif
    }
    private let music: Kept = Platform.isMac ? .device : .nothing

    private func becomes(_ wanted: Kept, _ message: String, line: UInt = #line) async {
        let did = await eventually { self.kept == wanted }
        XCTAssertTrue(did, message, line: line)
    }

    /// Looks all the time, because a moment is enough for a screen that nobody has touched for hours.
    private func stays(_ wanted: Kept, _ message: String, until isOver: () -> Bool, line: UInt = #line) async {
        let end = Date().addingTimeInterval(20)
        while !isOver(), Date() < end {
            guard kept == wanted else { return XCTFail(message, line: line) }
            try? await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(isOver(), "It never got there", line: line)
    }

    private func plays(_ id: String, past place: Double = 0.3) async {
        let does = await eventually(within: 20) { self.manager.openedID == id && !self.manager.isPreparing && self.manager.position > place }
        XCTAssertTrue(does, "\(id) should play")
    }

    /// Plays "stuck-40" to where the server sends nothing more. From much later than 36 the player never gets as far as playing.
    private func runsDry(line: UInt = #line) async {
        manager.seek(to: 36)
        let waits = await eventually(within: 15) { self.manager.isBuffering && self.manager.position > 39.5 }
        XCTAssertTrue(waits, "Nothing comes after 40 seconds", line: line)
    }

    /// Whoever fell asleep doesn't answer.
    func testTheScreenMayGoDarkAtTheQuestion() async throws {
        let server = try start()
        manager.preferences.stillWatchingAfter = 1
        manager.play([item("episode-2"), item("episodeb-30")])
        await plays("episode-2")
        await becomes(.screen, "An episode keeps the screen on")
        let asked = await eventually(within: 20) { self.manager.asksStillWatching }
        XCTAssertTrue(asked)
        await becomes(.nothing, "The question lets go of the screen")
        try await Task.sleep(for: .seconds(1.5))
        XCTAssertEqual(kept, .nothing)
        manager.keepWatching()
        await becomes(.screen, "The answer takes it back")
        await plays("episodeb-30")
        XCTAssertEqual(kept, .screen)
        withExtendedLifetime(server) {}
    }

    func testTheScreenMayGoDarkAfterAnError() async throws {
        let server = try start()
        manager.play([item("episodecut-2"), item("episodeb-30")])
        await plays("episodecut-2")
        await becomes(.screen, "It plays at first")
        let failed = await eventually(within: 60) { self.manager.error != nil }
        XCTAssertTrue(failed)
        await becomes(.nothing, "An error lets go of the screen")
        try await Task.sleep(for: .seconds(1.5))
        XCTAssertEqual(kept, .nothing)
        manager.next()
        await becomes(.screen, "Going on to the next one takes it back")
        await plays("episodeb-30")
        XCTAssertEqual(kept, .screen)
        withExtendedLifetime(server) {}
    }

    /// Neither the file nor the server's conversion can be opened, and the player isn't at the end of anything.
    func testTheScreenMayGoDarkAfterAFilmThatNeverPlayed() async throws {
        let server = try start()
        manager.play([item("broken-30")])
        let failed = await eventually(within: 40) { self.manager.error != nil }
        XCTAssertTrue(failed)
        XCTAssertNotEqual(manager.player?.state, .ended)
        await becomes(.nothing, "An error lets go of the screen")
        try await Task.sleep(for: .seconds(1.5))
        XCTAssertEqual(kept, .nothing)
        withExtendedLifetime(server) {}
    }

    /// The first thing that's opened, before anything else has asked for the screen.
    func testTheScreenStaysOnWhileTheFirstFilmIsOpened() async throws {
        let server = try start()
        manager.play([item("emptyslow-30")])
        var opens = await eventually { self.manager.isPreparing }
        XCTAssertTrue(opens)
        await stays(.screen, "It's on its way") { !self.manager.isPreparing }
        XCTAssertNotNil(manager.error)
        await becomes(.nothing, "It can't be opened")
        manager.stop()
        manager.play([item("filmslow-30")])
        opens = await eventually { self.manager.isPreparing }
        XCTAssertTrue(opens)
        await stays(.screen, "It's on its way") { self.manager.position > 0.3 }
        withExtendedLifetime(server) {}
    }

    func testTheScreenMayGoDarkWhilePaused() async throws {
        let server = try start()
        manager.play([item("film-60")])
        await plays("film-60")
        await becomes(.screen, "A film keeps the screen on")
        manager.pause()
        await becomes(.nothing, "Pausing lets go of the screen")
        manager.setBitrate(8_000_000)
        let opened = await eventually { server.requests(to: "/Items/film-60/PlaybackInfo").count == 2 && !self.manager.isPreparing }
        XCTAssertTrue(opened)
        await becomes(.nothing, "Another quality is opened paused, and lets go again")
        try await Task.sleep(for: .seconds(1.5))
        XCTAssertTrue(manager.isPaused)
        XCTAssertEqual(kept, .nothing)
        manager.resume()
        await becomes(.screen, "Going on takes it back")
    }

    func testTheScreenStaysOnFromOneEpisodeToTheNext() async throws {
        let server = try start()
        manager.play([item("episode-2"), item("episodeslow-30"), item("episodeslowb-30")])
        await plays("episode-2")
        await becomes(.screen, "An episode keeps the screen on")
        await stays(.screen, "The next episode is on its way") { self.manager.openedID == "episodeslow-30" && self.manager.position > 0.5 }
        // As when the credits are skipped, in the middle of the episode.
        manager.next()
        await stays(.screen, "The one after it is on its way") { self.manager.openedID == "episodeslowb-30" && self.manager.position > 0.5 }
        withExtendedLifetime(server) {}
    }

    /// A bad line can take minutes, with nobody touching anything.
    func testTheScreenStaysOnWhileAFilmWaitsForTheServer() async throws {
        let server = try start()
        manager.play([item("stuck-40")])
        await plays("stuck-40")
        await runsDry()
        let ends = Date().addingTimeInterval(5)
        await stays(.screen, "It waits for more of the film") { Date() > ends }
        XCTAssertTrue(manager.isBuffering)
        XCTAssertNil(manager.error)
        withExtendedLifetime(server) {}
    }

    /// Another album that can't be opened is only said in passing while a video plays on in the small window.
    func testTheScreenStaysOnForAVideoThatPlaysOnAfterAnError() async throws {
        let server = try start()
        manager.play([item("stuck-40")])
        await plays("stuck-40")
        manager.showsPlayer = false
        manager.play(Item(id: "missing", name: "missing", type: "MusicAlbum"))
        let failed = await eventually { self.manager.message != nil }
        XCTAssertTrue(failed)
        try await Task.sleep(for: .seconds(1.5))
        XCTAssertFalse(manager.isPaused)
        XCTAssertEqual(kept, .screen)
        await runsDry()
        let ends = Date().addingTimeInterval(2)
        await stays(.screen, "It waits for more of the film") { Date() > ends }
        XCTAssertTrue(manager.isBuffering)
        XCTAssertTrue(manager.needsConnection, "Downloads give way to it as before")
        XCTAssertNil(manager.error, "That would cover the video once it's back")
        withExtendedLifetime(server) {}
    }

    func testMusicKeepsTheDeviceAwakeButNotTheScreen() async throws {
        let server = try start()
        manager.play([item("film-60")])
        await plays("film-60")
        await becomes(.screen, "A film keeps the screen on")
        manager.play([item("song-3")])
        await plays("song-3")
        await becomes(music, "A song leaves the screen alone")
        let ended = await eventually(within: 15) { self.manager.player?.state == .ended }
        XCTAssertTrue(ended)
        await becomes(.nothing, "The end of the queue lets go")
        withExtendedLifetime(server) {}
    }

    private func tell(_ type: String, _ data: String) {
        manager.sync.handle(.init(type: "SyncPlayGroupUpdate", data: Data(#"{"GroupId":"g","Type":"\#(type)","Data":\#(data)}"#.utf8)))
    }

    private func open(_ index: Int, of ids: [String], because reason: String) {
        let list = ids.map { #"{"ItemId":"\#($0)","PlaylistItemId":"p-\#($0)"}"# }.joined(separator: ",")
        tell("PlayQueue", #"{"Reason":"\#(reason)","LastUpdate":"2026-01-01T00:00:0\#(index)Z","Playlist":[\#(list)],"PlayingItemIndex":\#(index),"StartPositionTicks":0}"#)
    }

    /// The command to play takes effect a little after the server has said that the group plays.
    private func groupPlays(_ message: String) async {
        tell("StateUpdate", #"{"State":"Playing"}"#)
        let starts = Date().addingTimeInterval(0.8)
        await stays(.screen, message) { Date() > starts }
        manager.applyPlay()
    }

    /// What a server says to a group whose episodes follow each other, and where someone joins in the middle. That it waits for everyone to open something isn't part of it.
    func testTheScreenStaysOnWhileAGroupGoesOn() async throws {
        let server = try start(), ids = ["episode-7", "episodeslow-9"]
        tell("GroupJoined", #"{"GroupName":"Friday","Participants":["a","b"]}"#)
        for (index, id) in ids.enumerated() {
            open(index, of: ids, because: index == 0 ? "NewPlaylist" : "NextItem")
            if index == 0 { await becomes(.screen, "It's opened for everyone") }
            await stays(.screen, "\(id) is opened") { self.manager.openedID == id && !self.manager.isPreparing }
            XCTAssertTrue(manager.isPaused)
            let slowest = Date().addingTimeInterval(1.5)
            await stays(.screen, "Someone else is still opening \(id)") { Date() > slowest }
            await groupPlays("\(id) is about to play")
            await stays(.screen, "\(id) plays") { self.manager.position > 0.3 }
            if index == 0 {
                await stays(.screen, "\(id) plays to its end") { self.manager.player?.state == .ended }
                let named = Date().addingTimeInterval(1.5)
                await stays(.screen, "The server has yet to name the next one") { Date() > named }
            }
        }
        // By then nothing is left of what was held for the start, as at the end of the first one.
        await stays(.screen, "The second one plays") { self.manager.position > 5 }
        // Someone the group already knows, as after a lost connection.
        tell("UserJoined", #""b""#)
        manager.applyPause()
        let joined = Date().addingTimeInterval(1.5)
        await stays(.screen, "Someone who joined is still opening it") { Date() > joined }
        XCTAssertTrue(manager.isPaused)
        await groupPlays("It's about to go on for everyone")
        await stays(.screen, "The group plays") { !self.manager.isPaused }
        tell("StateUpdate", #"{"State":"Paused"}"#)
        manager.applyPause()
        await becomes(.nothing, "Someone in the group paused")
        tell("StateUpdate", #"{"State":"Playing"}"#)
        manager.applyPlay()
        await becomes(.screen, "The group plays")
        // The server has nothing more to say after the last one, which stays open.
        let ended = await eventually(within: 15) { self.manager.player?.state == .ended }
        XCTAssertTrue(ended)
        await becomes(.nothing, "The end of the queue lets go")
        withExtendedLifetime(server) {}
    }

    /// The server says nothing when somebody in the group isn't allowed to see what was picked.
    func testAGroupThatCannotPlaySomethingGoesOnWithWhatItHas() async throws {
        let server = try start()
        tell("GroupJoined", #"{"GroupName":"Friday","Participants":["a","b"]}"#)
        manager.play(item("filmb-30"))
        var asks = await eventually { !server.requests(to: "/SyncPlay/SetNewQueue").isEmpty }
        XCTAssertTrue(asks)
        let gaveUp = await eventually { self.manager.error != nil }
        XCTAssertTrue(gaveUp, "There's nothing to go back to")
        XCTAssertFalse(manager.isPreparing)
        await becomes(.nothing, "Nobody goes on")
        // Trying again asks the group again.
        manager.tryAgain()
        asks = await eventually { server.requests(to: "/SyncPlay/SetNewQueue").count == 2 }
        XCTAssertTrue(asks)
        let stillNot = await eventually { self.manager.error != nil }
        XCTAssertTrue(stillNot)
        // The same with something on.
        open(0, of: ["film-60"], because: "NewPlaylist")
        let opened = await eventually { self.manager.openedID == "film-60" && !self.manager.isPreparing }
        XCTAssertTrue(opened)
        XCTAssertNil(manager.error)
        manager.sync.handle(.init(type: "SyncPlayCommand", data: Data(#"{"GroupId":"g","PlaylistItemId":"p-film-60","PositionTicks":200000000,"Command":"Pause"}"#.utf8)))
        let isThere = await eventually { abs(self.manager.position - 20) < 0.5 }
        XCTAssertTrue(isThere)
        manager.play(item("filmb-30"))
        asks = await eventually { server.requests(to: "/SyncPlay/SetNewQueue").count == 3 }
        XCTAssertTrue(asks)
        XCTAssertEqual(manager.item?.id, "filmb-30")
        XCTAssertTrue(manager.isPreparing)
        // It may still say yes, and nothing plays until then.
        manager.applyPlay()
        XCTAssertEqual(manager.player?.isPaused, true)
        let isBack = await eventually { self.manager.item?.id == "film-60" && !self.manager.isPreparing }
        XCTAssertTrue(isBack)
        XCTAssertEqual(manager.message, "The group can't play this.")
        XCTAssertNil(manager.error)
        XCTAssertTrue(manager.isPaused)
        XCTAssertEqual(manager.position, 20, accuracy: 0.5)
        manager.applyPlay()
        await plays("film-60", past: 20.3)
        // Music doesn't take anything's place until it comes, so the film plays on and is still reported.
        let isReported = await eventually { !server.requests(to: "/Sessions/Playing").isEmpty }
        XCTAssertTrue(isReported)
        let reports = server.requests(to: "/Sessions/Playing").count
        let stops = server.requests(to: "/Sessions/Playing/Stopped").count
        manager.message = nil
        manager.play([item("song-3")])
        asks = await eventually { server.requests(to: "/SyncPlay/SetNewQueue").count == 4 }
        XCTAssertTrue(asks)
        // Nor does it keep the group from doing something with it.
        for (command, place) in [("Pause", 30), ("Unpause", 31)] {
            manager.sync.handle(.init(type: "SyncPlayCommand", data: Data(#"{"GroupId":"g","PlaylistItemId":"p-film-60","PositionTicks":\#(place * 10_000_000),"Command":"\#(command)"}"#.utf8)))
            let follows = await eventually(within: 2) { self.manager.isPaused == (command == "Pause") && abs(self.manager.position - Double(place)) < 1.5 }
            XCTAssertTrue(follows, "\(command) at \(manager.position)")
        }
        XCTAssertNil(manager.message, "It isn't refused yet")
        let isRefused = await eventually { self.manager.message != nil }
        XCTAssertTrue(isRefused)
        XCTAssertFalse(manager.isPaused)
        XCTAssertGreaterThan(manager.position, 31)
        let progress = server.requests(to: "/Sessions/Playing/Progress").count
        manager.report()
        let goesOn = await eventually { server.requests(to: "/Sessions/Playing/Progress").count > progress }
        XCTAssertTrue(goesOn)
        XCTAssertEqual(server.requests(to: "/Sessions/Playing/Progress").last?.json["ItemId"] as? String, "film-60")
        XCTAssertEqual(server.requests(to: "/Sessions/Playing").count, reports)
        XCTAssertEqual(server.requests(to: "/Sessions/Playing/Stopped").count, stops)
        open(0, of: ["film-30"], because: "NewPlaylist")
        let changed = await eventually { self.manager.openedID == "film-30" && server.requests(to: "/Sessions/Playing/Stopped").count == stops + 1 }
        XCTAssertTrue(changed)
        XCTAssertEqual(server.requests(to: "/Sessions/Playing/Stopped").last?.json["ItemId"] as? String, "film-60")
    }

    func testGroupSkipsAddUpWhileTheServerAnswers() async throws {
        let server = try start()
        tell("GroupJoined", #"{"GroupName":"Friday","Participants":["a","b"]}"#)
        open(0, of: ["film-60"], because: "NewPlaylist")
        let opened = await eventually { self.manager.openedID == "film-60" && !self.manager.isPreparing }
        XCTAssertTrue(opened)
        func seeks() -> [Int] {
            server.requests(to: "/SyncPlay/Seek").compactMap { request in
                (request.json.first { $0.key.lowercased() == "positionticks" }?.value as? NSNumber).map { $0.intValue / 10_000_000 }
            }
        }
        func acknowledge(_ second: Int) {
            manager.sync.handle(.init(type: "SyncPlayCommand", data: Data(#"{"GroupId":"g","PlaylistItemId":"p-film-60","PositionTicks":\#(second * 10_000_000),"Command":"Seek"}"#.utf8)))
        }
        manager.seek(to: 5, exact: false)
        XCTAssertNil(manager.sync.pendingSeek)
        manager.seek(to: 20)
        manager.look(at: nil)
        let first = await eventually { seeks() == [20] }
        XCTAssertTrue(first)
        manager.skip(15)
        manager.skip(15)
        manager.skip(-10)
        let asked = await eventually { seeks().last == 40 }
        XCTAssertTrue(asked, "\(seeks())")
        XCTAssertEqual(manager.position, 0, accuracy: 0.5)
        acknowledge(20)
        let earlier = await eventually { abs(self.manager.position - 20) < 0.5 }
        XCTAssertTrue(earlier)
        XCTAssertEqual(manager.sync.pendingSeek, 40)
        acknowledge(40)
        let arrived = await eventually { abs(self.manager.position - 40) < 0.5 }
        XCTAssertTrue(arrived)
        XCTAssertNil(manager.sync.pendingSeek)
        manager.skip(-10)
        XCTAssertEqual(manager.sync.pendingSeek, 30)
        manager.stop()
        XCTAssertNil(manager.sync.pendingSeek)
    }

    func testReturningToAGroupWaitsForItsStartTime() async throws {
        let server = try start()
        defer { withExtendedLifetime(server) {} }
        tell("GroupJoined", #"{"GroupName":"Friday","Participants":["a","b"]}"#)
        open(0, of: ["film-60"], because: "NewPlaylist")
        let opened = await eventually { self.manager.openedID == "film-60" && !self.manager.isPreparing }
        XCTAssertTrue(opened)
        manager.sync.stepAway()
        // The server starts in three seconds, even if the device clock changes while we wait.
        let sent = ContinuousClock.now
        manager.sync.handle(.init(type: "SyncPlayCommand", data: Data(#"{"GroupId":"g","PlaylistItemId":"p-film-60","PositionTicks":200000000,"Command":"Unpause","EmittedAt":"2026-01-01T00:00:01Z","When":"2026-01-01T00:00:04Z"}"#.utf8)))
        manager.sync.rejoin()
        var ready = false
        while sent.duration(to: .now) < .milliseconds(2900) {
            guard manager.isPaused else { return XCTFail("Playback started after \(sent.duration(to: .now)) with the group due at 3 seconds") }
            if abs(manager.position - 20) < 0.5 && !manager.isBuffering { ready = true }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertTrue(ready, "The film should be cued at 20 seconds before the group starts")
        await plays("film-60", past: 20.3)
    }

    /// What's on already can be picked once more, and then the group begins it again.
    func testAGroupBeginsTheSameFilmAgain() async throws {
        let server = try start()
        tell("GroupJoined", #"{"GroupName":"Friday","Participants":["a","b"]}"#)
        open(0, of: ["film-60"], because: "NewPlaylist")
        let opened = await eventually { self.manager.openedID == "film-60" && !self.manager.isPreparing }
        XCTAssertTrue(opened)
        manager.applyPlay()
        await plays("film-60", past: 1)
        manager.play(item("film-60"))
        let asks = await eventually { !server.requests(to: "/SyncPlay/SetNewQueue").isEmpty }
        XCTAssertTrue(asks)
        open(0, of: ["film-60"], because: "NewPlaylist")
        let isBack = await eventually { !self.manager.isPreparing && self.manager.isPaused && self.manager.position < 0.5 }
        XCTAssertTrue(isBack)
        try await Task.sleep(for: .seconds(6))
        XCTAssertNil(manager.message)
        manager.applyPlay()
        await plays("film-60")
    }

    /// However it's tried again.
    func testWhatNeverOpenedKeepsItsPlace() async throws {
        let server = try start()
        manager.preferences.resumeRewind = 0
        manager.play([item("film-60")])
        await plays("film-60")
        var next = item("emptyslow-30")
        next.userData = UserData(playbackPositionTicks: 200_000_000)
        manager.play([next])
        let failed = await eventually { self.manager.error != nil }
        XCTAssertTrue(failed)
        XCTAssertEqual(manager.resumePlace, 20)
        manager.resume()
        func places() -> [Int64] { server.requests(to: "/Items/emptyslow-30/PlaybackInfo").compactMap { ($0.json["StartTimeTicks"] as? NSNumber)?.int64Value } }
        let again = await eventually { places().count == 2 && self.manager.error != nil }
        XCTAssertTrue(again)
        XCTAssertEqual(places(), [200_000_000, 200_000_000])
    }

    /// Music has no other button for that than the one that plays it.
    func testASongThatCouldNotBeOpenedIsTriedAgain() async throws {
        let server = try start()
        var song = item("empty-3")
        song.type = "Audio"
        manager.play([song])
        for times in 1 ... 3 {
            let failed = await eventually { server.requests(to: "/Items/empty-3/PlaybackInfo").count == times && self.manager.error != nil }
            XCTAssertTrue(failed)
            XCTAssertTrue(manager.isPaused)
            if times < 3 { manager.togglePlay() }
        }
        XCTAssertNil(manager.player, "Nothing has been open yet")
    }

    /// Another film has other tracks under the same numbers.
    func testTryingAgainAsksForNoTracksOfTheLastFilm() async throws {
        let server = try start()
        manager.play([item("spoken-60"), item("empty-30")])
        await plays("spoken-60")
        manager.reload()
        let isBack = await eventually { server.requests(to: "/Items/spoken-60/PlaybackInfo").count == 2 && !self.manager.isPreparing }
        XCTAssertTrue(isBack)
        XCTAssertNotNil(server.requests(to: "/Items/spoken-60/PlaybackInfo").last?.json["AudioStreamIndex"], "Its own ones are kept")
        manager.next()
        for times in 0 ..< 3 {
            let failed = await eventually { server.requests(to: "/Items/empty-30/PlaybackInfo").count == times + 1 && self.manager.error != nil }
            XCTAssertTrue(failed)
            if times == 1 { manager.reload() } else { manager.tryAgain() }
        }
        let failed = await eventually { server.requests(to: "/Items/empty-30/PlaybackInfo").count == 4 && self.manager.error != nil }
        XCTAssertTrue(failed)
        for request in server.requests(to: "/Items/empty-30/PlaybackInfo") {
            XCTAssertNil(request.json["AudioStreamIndex"])
            XCTAssertNil(request.json["SubtitleStreamIndex"])
        }
    }

    /// The server doesn't say so when the last one who was still loading leaves a paused film.
    func testTheScreenDoesNotWaitForAGroupForever() async throws {
        let server = try start()
        tell("GroupJoined", #"{"GroupName":"Friday","Participants":["a","b"]}"#)
        open(0, of: ["film-60"], because: "NewPlaylist")
        let opened = await eventually { self.manager.openedID == "film-60" && !self.manager.isPreparing }
        XCTAssertTrue(opened)
        tell("StateUpdate", #"{"State":"Paused"}"#)
        await becomes(.nothing, "The group is paused")
        manager.sync.patience = 1.5
        tell("StateUpdate", #"{"State":"Waiting"}"#)
        await becomes(.screen, "The group is about to go on")
        // Saying it again and again doesn't make it longer.
        let gaveUp = await eventually { self.tell("StateUpdate", #"{"State":"Waiting"}"#); return self.kept == .nothing }
        XCTAssertTrue(gaveUp, "Nobody goes on")
        XCTAssertTrue(manager.sync.isWaiting)
        withExtendedLifetime(server) {}
    }
}
