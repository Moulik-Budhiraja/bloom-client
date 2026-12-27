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
    /// "broken" ones have no file, and for "empty" ones the server has nothing to play.
    private func start() throws -> FakeServer {
        let server = try FakeServer { request in
            guard let id = request.path.split(separator: "/").map(String.init).first(where: { $0.contains("-") }) else { return request.path == "/GetUtcTime" ? .status(500) : .json("{}") }
            let seconds = Int(id.split(separator: "-").last ?? "") ?? 1, isLong = id.hasPrefix("stuck") || id.hasPrefix("episodecut")
            if request.path.hasSuffix("/PlaybackInfo") {
                let info = #"{"MediaSources":[{"Id":"\#(id)","Container":"wav","RunTimeTicks":\#((isLong ? 120 : seconds) * 10_000_000),"SupportsDirectPlay":true,"TranscodingUrl":"/videos/\#(id)/master.m3u8","MediaStreams":[]}],"PlaySessionId":"s"}"#
                return id.contains("slow") ? .late(id.hasPrefix("empty") ? "{}" : info, seconds: 1) : .json(info)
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
        let failed = await eventually { self.manager.error != nil }
        XCTAssertTrue(failed)
        try await Task.sleep(for: .seconds(1.5))
        XCTAssertFalse(manager.isPaused)
        XCTAssertEqual(kept, .screen)
        await runsDry()
        let ends = Date().addingTimeInterval(2)
        await stays(.screen, "It waits for more of the film") { Date() > ends }
        XCTAssertTrue(manager.isBuffering)
        XCTAssertTrue(manager.needsConnection, "Downloads give way to it as before")
        XCTAssertNotNil(manager.error)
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
