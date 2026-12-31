import AVFoundation
import ImageIO
import MPVUI
import os
import SwiftUI
import XCTest
@testable import Bloom

/// Plays silent files from a pretend server.
@MainActor
final class PlaybackTests: XCTestCase {
    private var manager: PlaybackManager!

    /// Items are named by their length in seconds: "song-3" is a three-second file. Ones starting with "broken" have no file, and "converted" ones
    /// have to be converted, which takes the server a while.
    /// - Parameter later: How long it thinks about how something can be played when it's asked again, and about the rest of a series.
    /// - Parameter hold: Keeps that back for the ones with "held" in their name.
    private func server(sourceTicks: Int64? = nil, later: Double = 0, _ hold: FakeServer.Hold = .init()) throws -> FakeServer {
        let asked = OSAllocatedUnfairLock(initialState: 0)
        return try FakeServer { request in
            let words = request.path.split(separator: "/").map(String.init)
            if request.path.hasPrefix("/Shows/") { return .late(#"{"Items":[]}"#, seconds: later) }
            guard let id = words.first(where: { $0.contains("-") }) else { return request.path == "/GetUtcTime" ? .status(500) : .json("{}") }
            let seconds = Int(id.split(separator: "-").last ?? "") ?? 1
            let kind = id.hasPrefix("song") ? "Audio" : id.hasPrefix("episode") ? "Episode" : "Movie"
            let item = #"{"Id":"\#(id)","Name":"\#(id)","Type":"\#(kind)","RunTimeTicks":\#(seconds * 10_000_000)\#(id.contains("moved") ? #","UserData":{"PlaybackPositionTicks":200000000,"LastPlayedDate":"2026-02-02T00:00:00Z"}"# : "")}"#
            if request.path.hasSuffix("/PlaybackInfo") {
                let converts = (request.json["EnableDirectPlay"] as? Bool) == false || id.contains("converted")
                let ticks = sourceTicks ?? Int64(seconds) * 10_000_000
                let isAgain = asked.withLock { $0 += 1; return $0 > 1 }
                let subtitles = !id.contains("subtitled") ? "" : ["eng", "spa"].enumerated().map { #"{"Index":\#($0 + 1),"Type":"Subtitle","Codec":"subrip","Language":"\#($1)","IsExternal":true,"DeliveryUrl":"/Videos/\#(id)/\#($1).srt"}"# }.joined(separator: ",")
                let answer = #"{"MediaSources":[{"Id":"\#(id)","Container":"wav","RunTimeTicks":\#(ticks),"SupportsDirectPlay":\#(!converts),"SupportsTranscoding":true,"TranscodingUrl":"/videos/\#(id)/master.m3u8","MediaStreams":[\#(subtitles)]}],"PlaySessionId":"s"}"#
                return id.contains("held") ? .held(.json(answer), by: hold) : .late(answer, seconds: isAgain ? later : 0)
            }
            if request.path.hasSuffix(".srt") { return .data(Data("1\n00:00:00,000 --> 00:00:30,000\nHello\n".utf8)) }
            if request.path.contains("/stream") { 
                if id.hasPrefix("broken") { return .status(404) }
                if id.contains("silent") { return .late("", seconds: 60) }
                return id.contains("cut") ? .cut(silence(seconds: 120), after: 16000 * seconds) : .data(silence(seconds: seconds))
            }
            if request.path.contains("/master.m3u8") { return id.contains("converted") ? .after(3, .status(500)) : .status(500) }
            if words.count <= 4, words.contains("Items") { return id.contains("late") ? .late(item, seconds: 3) : .json(item) }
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

    #if os(macOS)
    /// Left to choose, the system shows films in HDR at half their brightness, and browsers show them at all of it.
    func testFilmsInHDRGetAllThatTheScreenHas() async throws {
        guard #available(macOS 26, *) else { throw XCTSkip("Older systems have no such setting.") }
        for (policy, range) in [(MPVPlayerConfiguration.HDRPolicy.automatic, CALayer.DynamicRange.high), (.disabled, .standard)] {
            let player = MPVPlayer(configuration: .init(hdrPolicy: policy, videoOutput: .sampleBuffer))
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 180), styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: MPVVideoPlayer(player: player).frame(width: 320, height: 180))
            window.contentView?.layoutSubtreeIfNeeded()
            /// The one for the film, which is under the one for the subtitles.
            func film(in view: NSView) -> AVSampleBufferDisplayLayer? {
                (view.layer?.sublayers ?? []).lazy.compactMap { $0 as? AVSampleBufferDisplayLayer }.first ?? view.subviews.lazy.compactMap { film(in: $0) }.first
            }
            let isThere = await eventually { film(in: window.contentView!) != nil }
            XCTAssertTrue(isThere)
            XCTAssertEqual(film(in: window.contentView!)?.preferredDynamicRange, range)
            window.contentView = nil
            window.close()
        }
    }
    #endif

    /// The system's decoder stops when a film says that it has Dolby Vision and doesn't.
    func testOnlyFilmsThatLostDolbyVisionAreCopied() throws {
        let server = try server()
        start(server)
        let client = JellyfinClient(base: server.url, token: "t", userID: "user", version: "12.4.0")
        func decoder(_ picture: String) throws -> String? {
            let source = try JSONDecoder.jellyfin.decode(MediaSource.self, from: Data(#"{"Id":"f","MediaStreams":[{"Type":"Video","Codec":"hevc",\#(picture)}]}"#.utf8))
            return manager.configuration(for: source, client: client).additionalOptions["hwdec"]
        }
        XCTAssertEqual(try decoder(#""DvProfile":8,"VideoRangeType":"DOVIWithHDR10","ColorTransfer":"bt709""#), "videotoolbox-copy")
        XCTAssertEqual(try decoder(#""DvProfile":7,"VideoRangeType":"DOVIInvalid","ColorTransfer":"bt709""#), "videotoolbox-copy")
        XCTAssertNil(try decoder(#""DvProfile":8,"VideoRangeType":"DOVIWithHDR10","ColorTransfer":"smpte2084""#))
        XCTAssertNil(try decoder(#""VideoRangeType":"HDR10","ColorTransfer":"smpte2084""#))
        XCTAssertNil(try decoder(#""VideoRangeType":"SDR","ColorTransfer":"bt709""#))
    }

    func testWhenAFilmNeedsTheConnection() {
        func needs(_ now: Bool, _ ahead: Double, left: Double = 5000, room: Double = 200) -> Bool { PlaybackManager.needsConnection(now, ahead: ahead, left: left, room: room) }
        XCTAssertTrue(needs(false, 0), "it's only starting")
        // It takes the connection when there's little left, and keeps it until there's plenty.
        XCTAssertEqual([needs(false, 11), needs(false, 13), needs(true, 13), needs(true, 29), needs(true, 31)], [true, false, true, true, false])
        // A 4K film on a phone, where not even half a minute fits in the memory.
        XCTAssertEqual([needs(false, 6, room: 20), needs(false, 5, room: 20), needs(true, 11, room: 20), needs(true, 13, room: 20)], [false, true, true, false])
        // Near the end there's nothing more to get.
        XCTAssertFalse(needs(true, 5, left: 8))
        XCTAssertFalse(needs(false, 0, left: 0))
    }

    func testASharpPictureFillsTheSmallerPlayerBuffer() {
        var converted = PlaybackManager.ReceiverStore()
        func needs(_ megabytes: Int64, buffering: Bool = false) -> Bool {
            PlaybackManager.needsConnection(true, method: .direct, converted: &converted, ahead: 3, left: 500, room: 12,
                                            isBuffering: buffering, bytesAhead: megabytes << 20, limit: 96 << 20)
        }
        XCTAssertTrue(needs(40))
        XCTAssertFalse(needs(94))
        XCTAssertTrue(needs(94, buffering: true))
    }

    /// Every download stood still for a whole film on a television that doesn't say how much it has, or that never has much.
    func testAReceiverGivesTheConnectionBack() {
        var receiver = PlaybackManager.ReceiverStore(), now = false
        func ask(_ ahead: Double, isBuffering: Bool = false) -> Bool { now = receiver.needsConnection(now, ahead: ahead, left: 5000, room: 200, isBuffering: isBuffering); return now }
        /// For how many seconds it has the connection to itself with this much in store.
        func alone(_ ahead: [Double]) -> Double {
            var seconds = 0.0
            while ask(ahead[Int(seconds * 2) % ahead.count]), seconds < 5000 { seconds += 0.5 }
            return seconds
        }
        for ahead in [[0.0], [10], [11, 13]] {
            (receiver, now) = (.init(), false)
            for _ in 0 ..< 100 { XCTAssertTrue(ask(0, isBuffering: true), "it's loading") }
            XCTAssertEqual(alone(ahead), 60, accuracy: 1, "\(ahead)")
            for number in 0 ..< 10000 { XCTAssertFalse(ask(ahead[number % ahead.count])) }
        }
        // At first it had more than it ever has again, or it stops telling.
        for (first, then) in [(25.0, 12.0), (10, 0)] {
            (receiver, now) = (.init(), false)
            _ = ask(0, isBuffering: true)
            for _ in 0 ..< 20 { XCTAssertTrue(ask(first)) }
            XCTAssertEqual(alone([then]), 50, accuracy: 1)
            XCTAssertLessThan((0 ..< 10000).filter { _ in ask(then) }.count, 125, "once more at most")
        }
        // It had to stop, and the downloads leave it alone for longer.
        for seconds in [120.0, 240] {
            XCTAssertTrue(ask(0, isBuffering: true))
            XCTAssertEqual(alone([0]), seconds, accuracy: 1)
            for _ in 0 ..< 100 { _ = ask(0) }
        }
        // Someone jumped to another place.
        receiver.stopped()
        XCTAssertTrue(ask(0, isBuffering: true))
        XCTAssertEqual(alone([0]), 240, accuracy: 1)
    }

    /// The downloads take a little more than the connection has to spare, so a receiver that says what it has runs dry slowly.
    func testAReceiverThatRunsDrySlowlyIsHelpedInTime() {
        var receiver = PlaybackManager.ReceiverStore(), now = false
        func ask(_ ahead: Double) -> Bool { now = receiver.needsConnection(now, ahead: ahead, left: 5000, room: 200, isBuffering: false); return now }
        /// What's left when it gets the connection to itself, from this much on.
        func drain(from start: Double) -> Double { stride(from: start, to: 0, by: -0.05).first { ask($0) } ?? 0 }
        _ = receiver.needsConnection(now, ahead: 0, left: 5000, room: 200, isBuffering: true)
        now = true
        for ahead in [5.0, 29] { XCTAssertTrue(ask(ahead)) }
        XCTAssertFalse(ask(31))
        for _ in 0 ..< 3 {
            XCTAssertEqual(drain(from: 30), 12, accuracy: 0.1)
            XCTAssertTrue(ask(29))
            XCTAssertFalse(ask(31))
        }
        // One that never has more than 25 seconds isn't left alone for good, and isn't forgotten either.
        XCTAssertTrue(ask(11))
        var seconds = 0.0
        while ask(25), seconds < 5000 { seconds += 0.5 }
        XCTAssertEqual(seconds, 60, accuracy: 1)
        XCTAssertEqual(drain(from: 25), 7.5, accuracy: 0.1)
        XCTAssertTrue(ask(14))
        XCTAssertFalse(ask(16))
    }

    /// A server may convert a film hardly faster than it's watched. However fast the connection is, there's never more in store then, and every download stood still until the end.
    func testAConvertedFilmGivesTheConnectionBack() {
        var converted = PlaybackManager.ReceiverStore(), now = false
        func ask(_ ahead: Double, isBuffering: Bool = false, isBlamed: Bool = true, method: PlayMethod = .transcode) -> Bool {
            now = PlaybackManager.needsConnection(now, method: method, converted: &converted, ahead: ahead, left: 5000, room: 60, isBuffering: isBuffering, isBlamed: isBlamed)
            return now
        }
        /// For how many seconds it has the connection to itself with this much in store.
        func alone(_ ahead: Double, method: PlayMethod = .transcode) -> Double {
            var seconds = 0.0
            while ask(ahead, method: method), seconds < 5000 { seconds += 0.5 }
            return seconds
        }
        XCTAssertTrue(ask(0, isBuffering: true))
        XCTAssertEqual(alone(14), 5000, "with so little a download could make it stop")
        XCTAssertEqual(alone(16), 60, accuracy: 1)
        XCTAssertEqual((0 ..< 10000).filter { _ in ask(16) }.count, 0)
        // The server was slow for a moment, and nothing else was going on.
        XCTAssertTrue(ask(0, isBuffering: true, isBlamed: false))
        XCTAssertEqual(alone(16), 60, accuracy: 1)
        for _ in 0 ..< 100 { _ = ask(16) }
        XCTAssertTrue(ask(0, isBuffering: true))
        XCTAssertEqual(alone(16), 120, accuracy: 1)
        // One that comes as it is gets as much as the connection can send, so it keeps it until there's plenty.
        XCTAssertTrue(ask(0, isBuffering: true, method: .direct))
        XCTAssertEqual(alone(16, method: .direct), 5000)
        XCTAssertFalse(ask(31, method: .direct))
        // It had almost enough for a moment, and never again. That says nothing about what it usually has.
        (converted, now) = (.init(), false)
        XCTAssertTrue(ask(0, isBuffering: true))
        XCTAssertTrue(ask(29))
        XCTAssertEqual(alone(16), 59.5, accuracy: 1)
        XCTAssertEqual((0 ..< 10000).filter { _ in ask(16) }.count, 0)
    }

    /// Every download stood still for as long as a channel was on, because it never has much in store.
    func testAChannelGivesTheConnectionBack() {
        /// One that usually has this much in store, after its first seconds.
        func channel(_ usual: Double) -> PlaybackManager.ChannelStore {
            var channel = PlaybackManager.ChannelStore()
            XCTAssertTrue(channel.needsConnection(false, ahead: 0, isBuffering: true))
            XCTAssertTrue(channel.needsConnection(true, ahead: usual, isBuffering: false), "nobody knows yet how much it usually has")
            for _ in 0 ..< 10 { _ = channel.needsConnection(true, ahead: usual, isBuffering: false) }
            return channel
        }
        func needs(_ now: Bool, _ ahead: Double, _ usual: Double) -> Bool { var channel = channel(usual); return channel.needsConnection(now, ahead: ahead, isBuffering: false) }
        XCTAssertFalse(needs(true, 1, 1), "someone else is watching it already, so there's nothing but the present")
        XCTAssertFalse(needs(true, -3000, 0), "a receiver that doesn't say how much it has")
        // A download gets in its way. It takes the connection, and gives it back when it has caught up.
        XCTAssertEqual([needs(false, 2, 6), needs(false, 1, 6), needs(true, 3, 6), needs(true, 4, 6)], [false, true, true, false])
        XCTAssertEqual([needs(false, 5, 60), needs(true, 9, 60)], [false, false], "a few seconds are enough")
        // A receiver that no longer says how much it has.
        var quiet = channel(6), seconds = 0.0
        while quiet.needsConnection(seconds > 0, ahead: 0, isBuffering: false), seconds < 5000 { seconds += 0.5 }
        XCTAssertLessThan(seconds, 200)
    }

    /// With a second in store it ran dry before anyone noticed, got its second back, and ran dry again.
    func testAChannelThatRunsDryIsLeftAlone() {
        var channel = PlaybackManager.ChannelStore(), now = false
        /// For how many seconds it has the connection to itself, with one second in store.
        func alone() -> Double {
            var seconds = 0.0
            while channel.needsConnection(now, ahead: 1, isBuffering: false), seconds < 5000 { now = true; seconds += 0.5 }
            now = false
            return seconds
        }
        func runsDry() { for _ in 0 ..< 4 { now = channel.needsConnection(now, ahead: 0, isBuffering: true) } }
        runsDry()
        XCTAssertEqual(alone(), 5, accuracy: 1, "it had to start, which is nobody's fault")
        runsDry()
        XCTAssertEqual(alone(), 60, accuracy: 1)
        runsDry()
        XCTAssertEqual(alone(), 120, accuracy: 1)
        // Paused, it has to be loaded again as well.
        channel.stopped()
        runsDry()
        XCTAssertEqual(alone(), 0)
        // No download was going on, so waiting would change nothing.
        for _ in 0 ..< 4 { now = channel.needsConnection(now, ahead: 0, isBuffering: true, isBlamed: false) }
        XCTAssertEqual(alone(), 0)
        for _ in 0 ..< 8 { runsDry(); _ = alone() }
        runsDry()
        XCTAssertEqual(alone(), 1800, accuracy: 1, "there's still some time for the downloads")
    }

    func testAFilmAsksForTheConnectionWhileItStarts() async throws {
        let server = try server()
        start(server)
        var asked: [Bool] = []
        manager.askForConnection = { if asked.last != $0 { asked.append($0) } }
        manager.play([item("film-60")])
        let hasEnough = await eventually { asked.count == 2 && self.manager.position > 0 }
        XCTAssertTrue(hasEnough)
        XCTAssertEqual(asked, [true, false], "all of it is there after a moment")
        manager.stop()
        XCTAssertEqual(asked.last, false)
    }

    /// Finding out how it can be played takes a while on a slow line, and a download would make that longer.
    func testAFilmGoesFirstFromTheMomentItIsAskedFor() async throws {
        let server = try server()
        start(server)
        var asked: [Bool] = []
        manager.askForConnection = { if asked.last != $0 { asked.append($0) } }
        manager.play(item("broken-60"))
        XCTAssertEqual(asked, [true])
        let fails = await eventually(within: 40) { self.manager.error != nil }
        XCTAssertTrue(fails)
        XCTAssertEqual(asked.last, false, "Nothing comes of it, so the downloads go on")
        manager.stop()
        asked = []
        manager.play(item("song-30"))
        let plays = await eventually { self.manager.position > 0.3 }
        XCTAssertTrue(plays)
        XCTAssertEqual(asked, [false], "A song needs next to nothing")
    }

    /// Whoever skips or moves along the timeline waits for what's there, even while the film is paused.
    func testWhoLooksForAPlaceGoesBeforeTheDownloads() async throws {
        let server = try server()
        start(server)
        var asked: [Bool] = []
        manager.askForConnection = { if asked.last != $0 { asked.append($0) } }
        manager.play([item("film-60")])
        let hasEnough = await eventually { asked == [true, false] && self.manager.position > 0 }
        XCTAssertTrue(hasEnough)
        manager.pause()
        let rests = await eventually { self.manager.player?.state == .paused }
        XCTAssertTrue(rests)
        for goes in [{ self.manager.look(at: 30); self.manager.look(at: nil) }, { self.manager.skip(20) }, { self.manager.skip(-10) }] {
            asked = [false]
            goes()
            XCTAssertEqual(asked, [false, true], "They give way at once")
            let isBack = await eventually { asked == [false, true, false] }
            XCTAssertTrue(isBack, "\(asked)")
        }
    }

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

    /// The second one is still being looked up or converted when a third is picked, or when somebody has had enough. All that the server hears about the first is
    /// where it was left, and about the second it hears nothing.
    func testTheFirstKeepsItsPlaceWhateverComesNext() async throws {
        for (second, waitsFor) in [("episode-30", "/Shows/series"), ("movie-30", "/Items/movie-30/PlaybackInfo"), ("movie-converted-30", "/movie-converted-30/master.m3u8")] {
            for third in ["movie-20", nil] {
                let name = "\(second), then \(third ?? "nothing")", server = try server(later: 1)
                start(server)
                manager.play(item("movie-90"), from: 40)
                let plays = await eventually { self.manager.position > 40.3 }
                XCTAssertTrue(plays, name)
                var next = item(second)
                if second.hasPrefix("episode") { next.seriesId = "series" }
                manager.play(next)
                let waits = await eventually { server.requests.contains { $0.path.contains(waitsFor) } }
                XCTAssertTrue(waits, name)
                // By now the first one has said that it's paused.
                try await Task.sleep(for: .milliseconds(200))
                if let third {
                    manager.play(item(third))
                    let opens = await eventually { self.manager.openedID == third && self.manager.position > 0.3 }
                    XCTAssertTrue(opens, name)
                } else { manager.stop() }
                func places(_ id: String, _ path: String) -> [Double] {
                    server.requests.filter { $0.path.hasPrefix(path) && $0.json["ItemId"] as? String == id }.compactMap { $0.json["PositionTicks"] as? Double }.map { $0 / ticksPerSecond }
                }
                let isClosed = await eventually { !places("movie-90", "/Sessions/Playing/Stopped").isEmpty }
                XCTAssertTrue(isClosed, name)
                XCTAssertEqual(places("movie-90", "/Sessions/Playing/Stopped").count, 1, name)
                XCTAssertTrue(places("movie-90", "/Sessions/Playing").allSatisfy { $0 > 39 }, "\(name): \(places("movie-90", "/Sessions/Playing"))")
                XCTAssertEqual(places(second, "/Sessions/Playing"), [], name)
                manager.stop()
            }
        }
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
        let moved = Reserve.now
        manager.seek(to: 3)
        try await Task.sleep(for: .seconds(3.5))
        XCTAssertGreaterThan(manager.position, 3)
        XCTAssertLessThan(manager.position, 4 + Reserve.now - moved)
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
        for _ in 0 ..< 20 {
            let bytes = server.bytesRead
            if bytes > 0, bytes == last { return bytes }
            last = bytes
            try await Task.sleep(for: .seconds(1.5))
        }
        XCTFail("The film never reached a steady byte count")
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
        let isReported = await eventually { self.ids(server.requests(to: "/Sessions/Playing")).count > 1 }
        XCTAssertTrue(isReported)
        XCTAssertEqual(ids(server.requests(to: "/Sessions/Playing")), ["episode-1-320", "episode-2-320"])
        XCTAssertEqual(ids(server.requests(to: "/Sessions/Playing/Stopped")), ["episode-1-320"])
    }

    /// Next in the middle of an episode: the player says that the last one has paused while the new one is still being looked up.
    func testChosenSubtitlesCarryOverToTheNextEpisode() async throws {
        let hold = FakeServer.Hold(), server = try server(hold)
        start(server)
        manager.play([item("episode-subtitled-30"), item("episodeb-held-subtitled-30")])
        _ = await eventually { self.manager.position > 0.5 }
        var shown: String? { manager.player?.subtitleTracks.first(where: \.isSelected)?.language }
        manager.selectSubtitle(2)
        let isChosen = await eventually { shown == "spa" }
        XCTAssertTrue(isChosen)
        manager.next()
        try await Task.sleep(for: .milliseconds(500))
        hold.release()
        let moved = await eventually { self.manager.openedID == "episodeb-held-subtitled-30" && self.manager.position > 0.3 }
        XCTAssertTrue(moved)
        XCTAssertEqual(manager.subtitleIndex, 2)
        let stays = await eventually { shown == "spa" }
        XCTAssertTrue(stays, "\(shown ?? "nothing") is shown")
    }

    /// How long the server may take counts from when this one was opened. The one before can have been on for an hour.
    func testLookingUpTheNextOneMayTakeAMoment() async throws {
        let hold = FakeServer.Hold(), server = try server(hold)
        start(server)
        // The next song would have been looked up while this one plays.
        manager.play([item("episode-2"), item("episodeb-held-30")])
        let asked = await eventually { !server.requests(to: "/Items/episodeb-held-30/PlaybackInfo").isEmpty }
        XCTAssertTrue(asked)
        manager.patience = 1
        try await Task.sleep(for: .seconds(1.2))
        manager.patience = 60
        hold.release()
        let moved = await eventually { self.manager.openedID == "episodeb-held-30" && self.manager.position > 0.3 }
        XCTAssertTrue(moved)
        XCTAssertEqual(server.requests(to: "/Items/episodeb-held-30/PlaybackInfo").count, 1)
    }

    func testAnEpisodeThatNeverComesIsNotWaitedForForever() async throws {
        let server = try server()
        start(server)
        manager.play([item("episode-30"), item("episodeb-silent-30")])
        _ = await eventually { self.manager.position > 0.5 }
        manager.patience = 1
        manager.next()
        let again = await eventually { server.requests(to: "/Items/episodeb-silent-30/PlaybackInfo").count >= 2 }
        XCTAssertTrue(again)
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
        XCTAssertEqual(manager.player?.currentPosition.seconds ?? 0, 120, accuracy: 1, "The player should be claiming to be at the end")
        XCTAssertLessThan(manager.position, 5)
        XCTAssertEqual(manager.index, 0)
        XCTAssertEqual(server.requests(to: "/Items/episodecut-2/PlaybackInfo").count, 2)
        manager.stop()
        _ = await eventually { !server.requests(to: "/Sessions/Playing/Stopped").isEmpty }
        let place = try XCTUnwrap(server.requests(to: "/Sessions/Playing/Stopped").last?.json["PositionTicks"] as? Int64)
        XCTAssertLessThan(Double(place) / ticksPerSecond, 5)
    }

    /// The player that broke off says it's at the very end. Whoever goes back a bit while it's opened again means from where it broke off.
    func testASkipWhileABrokenStreamReopens() async throws {
        let server = try server(sourceTicks: 1_200_000_000, later: 4)
        start(server)
        manager.play([item("moviecut-6")])
        let reopens = await eventually(within: 30) { self.manager.isPreparing && self.manager.player?.state == .ended }
        XCTAssertTrue(reopens)
        XCTAssertLessThan(manager.position, 7)
        manager.skip(-3)
        XCTAssertLessThan(manager.position, 4)
        let opens = await eventually(within: 30) { !self.manager.isPreparing }
        XCTAssertTrue(opens)
        XCTAssertLessThan(manager.position, 7)
        XCTAssertNil(manager.error)
    }

    /// Somebody can pause before the next one is there, and then it doesn't start by itself.
    func testAPauseWhileTheNextIsLookedUp() async throws {
        let server = try server(later: 1.5)
        start(server)
        manager.play([item("song-30"), item("songb-30")])
        let plays = await eventually { self.manager.position > 0.3 }
        XCTAssertTrue(plays)
        manager.next()
        // The player can ask about the next song before the listener presses Next.
        let asks = await eventually { self.manager.index == 1 && !server.requests(to: "/Items/songb-30/PlaybackInfo").isEmpty }
        XCTAssertTrue(asks)
        // What was on before is silent, and what comes will play until somebody says otherwise.
        XCTAssertFalse(manager.isPaused)
        XCTAssertTrue(manager.isPreparing)
        XCTAssertEqual(manager.stored, 0, "The last song's buffer belongs to that song")
        manager.togglePlay()
        XCTAssertTrue(manager.isPaused)
        let opens = await eventually { self.manager.openedID == "songb-30" && self.manager.player?.state == .paused }
        XCTAssertTrue(opens)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertTrue(manager.isPaused)
        XCTAssertLessThan(manager.position, 1)
        // Nothing keeps the Mac or the screen awake for it until it plays.
        let rests = await eventually { self.manager.activity == nil }
        XCTAssertTrue(rests)
        manager.togglePlay()
        let goesOn = await eventually { self.manager.position > 0.3 }
        XCTAssertTrue(goesOn)
        XCTAssertNotNil(manager.activity)
    }

    /// An episode takes a moment to look up, and that has nothing to do with how long ago the song before it was opened, or with whoever presses play meanwhile.
    func testWhatWasOnBeforeDoesNotComeBack() async throws {
        let server = try server(later: 2)
        start(server)
        manager.play([item("song-30")])
        let plays = await eventually { self.manager.position > 0.3 }
        XCTAssertTrue(plays)
        manager.pause()
        manager.patience = 0.2
        try await Task.sleep(for: .milliseconds(300))
        var next = item("episode-30")
        next.seriesId = "series"
        manager.play(next)
        manager.resume()
        try await Task.sleep(for: .seconds(1))
        manager.patience = 60
        XCTAssertEqual(manager.player?.state, .paused, "The song plays")
        let opens = await eventually { self.manager.openedID == "episode-30" && self.manager.position > 0.3 }
        XCTAssertTrue(opens)
        XCTAssertEqual(server.requests(to: "/Items/song-30/PlaybackInfo").count, 1)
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
        // Nothing more comes until someone answers, so the downloads can go on.
        let hasGiven = await eventually { !self.manager.needsConnection }
        XCTAssertTrue(hasGiven)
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

    func testQueueEditsDuringOpeningKeepTheNewSongAndItsFirstSeek() async throws {
        let server = try server()
        start(server)
        let sync = manager.sync
        func update(_ data: String) { sync.handle(.init(type: "SyncPlayGroupUpdate", data: Data(data.utf8))) }
        update(#"{"GroupId":"g","Type":"GroupJoined","Data":{"GroupName":"Friday","Participants":["a","b"]}}"#)
        update(#"{"GroupId":"g","Type":"PlayQueue","Data":{"Reason":"NewPlaylist","Playlist":[{"ItemId":"song-30","PlaylistItemId":"a"}],"PlayingItemIndex":0}}"#)
        let opened = await eventually { !server.requests(to: "/SyncPlay/Ready").isEmpty }
        guard opened else { return XCTFail("The first song did not open") }

        // The old player ends after the server advances and before the new lookup gets a turn.
        update(#"{"GroupId":"g","Type":"PlayQueue","Data":{"Reason":"NextItem","Playlist":[{"ItemId":"song-20","PlaylistItemId":"b"}],"PlayingItemIndex":0}}"#)
        sync.requestNext(automatic: true)
        sync.handle(.init(type: "SyncPlayCommand", data: Data(#"{"GroupId":"g","Command":"Seek","PlaylistItemId":"b","PositionTicks":50000000}"#.utf8)))
        update(#"{"GroupId":"g","Type":"PlayQueue","Data":{"Reason":"QueueItem","Playlist":[{"ItemId":"song-5","PlaylistItemId":"c"},{"ItemId":"song-20","PlaylistItemId":"b"},{"ItemId":"song-10","PlaylistItemId":"d"}],"PlayingItemIndex":1}}"#)
        let ready = await eventually(within: 15) {
            self.manager.queue.map(\.item.id) == ["song-5", "song-20", "song-10"] &&
                self.manager.entry?.item.id == "song-20" && abs(self.manager.position - 5) < 0.3 &&
                server.requests(to: "/SyncPlay/Ready").count == 2
        }
        XCTAssertTrue(ready)
        XCTAssertTrue(manager.isPaused)
        XCTAssertTrue(server.requests(to: "/SyncPlay/NextItem").isEmpty)
        sync.requestNext(automatic: true)
        let sent = await eventually { server.requests(to: "/SyncPlay/NextItem").count == 1 }
        XCTAssertTrue(sent)
    }

    func testTheGroupFollowsTheAccountToAnotherAddress() async throws {
        let home = try server(), away = try server()
        start(home)
        let sync = manager.sync
        sync.handle(.init(type: "SyncPlayGroupUpdate", data: Data(#"{"GroupId":"g","Type":"GroupJoined","Data":{"GroupName":"Friday","Participants":["a","b"]}}"#.utf8)))
        sync.handle(.init(type: "SyncPlayGroupUpdate", data: Data(#"{"GroupId":"g","Type":"PlayQueue","Data":{"Reason":"NewPlaylist","Playlist":[{"ItemId":"song-30","PlaylistItemId":"p"}],"PlayingItemIndex":0}}"#.utf8)))
        let ready = await eventually { !home.requests(to: "/SyncPlay/Ready").isEmpty }
        guard ready else { return XCTFail("The first address never received the ready position") }
        sync.requestSeek(5)
        XCTAssertEqual(sync.pendingSeek, 5)
        manager.use(JellyfinClient(base: away.url, token: "t", userID: "user", version: "12.4.0"))
        XCTAssertTrue(sync.isShared)
        XCTAssertNil(sync.pendingSeek)
        sync.reconnect()
        let returned = await eventually {
            let ready = !away.requests(to: "/SyncPlay/Ready").isEmpty
            let joining = !away.requests(to: "/SyncPlay/Join").isEmpty
            return (ready || joining) && !away.requests(to: "/GetUtcTime").isEmpty
        }
        XCTAssertTrue(returned)
        XCTAssertEqual(sync.groupName, "Friday")
        XCTAssertEqual(manager.entry?.item.id, "song-30")
        XCTAssertTrue(away.requests(to: "/SyncPlay/Leave").isEmpty)

        // Do not send an unanswered queue change to both addresses.
        let songs = (0 ..< 500).map { "song-\($0)" }
        try await sync.setQueue(songs, at: songs.endIndex, position: 0)
        XCTAssertFalse(sync.awaitsQueue)
        XCTAssertTrue(away.requests(to: "/SyncPlay/SetNewQueue").isEmpty)
        try await sync.setQueue(songs, at: 120, position: 0)
        let request = try XCTUnwrap(away.requests(to: "/SyncPlay/SetNewQueue").first)
        XCTAssertEqual(request.json.first { $0.key.lowercased() == "playingqueue" }?.value as? [String], Array(songs[70 ... 370]))
        XCTAssertEqual(request.json.first { $0.key.lowercased() == "playingitemposition" }?.value as? Int, 50)
        XCTAssertTrue(sync.awaitsQueue)
        manager.use(JellyfinClient(base: home.url, token: "t", userID: "user", version: "12.4.0"))
        XCTAssertFalse(sync.isActive)
        XCTAssertFalse(sync.awaitsQueue)
        XCTAssertEqual(away.requests(to: "/SyncPlay/SetNewQueue").count, 1)
        XCTAssertTrue(home.requests(to: "/SyncPlay/SetNewQueue").isEmpty)
    }

    func testTheGroupDoesNotFollowAnotherSignIn() async throws {
        let home = try server()
        start(home)
        let sync = manager.sync
        func join() {
            sync.handle(.init(type: "SyncPlayGroupUpdate", data: Data(#"{"GroupId":"g","Type":"GroupJoined","Data":{"GroupName":"Friday","Participants":["a","b"]}}"#.utf8)))
            sync.handle(.init(type: "SyncPlayGroupUpdate", data: Data(#"{"GroupId":"g","Type":"PlayQueue","Data":{"Reason":"NewPlaylist","Playlist":[{"ItemId":"song-30","PlaylistItemId":"p"}],"PlayingItemIndex":0}}"#.utf8)))
            XCTAssertTrue(sync.isShared)
        }
        join()
        manager.use(JellyfinClient(base: home.url, token: "t", userID: "other"))
        XCTAssertFalse(sync.isActive)
        join()
        manager.use(JellyfinClient(base: home.url, token: "new", userID: "other"))
        XCTAssertFalse(sync.isActive)
        join()
        manager.use(nil)
        XCTAssertFalse(sync.isActive)
    }

    func testTheNewestSeekSurvivesAnEarlierFailure() async throws {
        let media = try server(), release = DispatchSemaphore(value: 0)
        let group = try FakeServer { request in
            guard request.path == "/SyncPlay/Seek" else { return .json("{}") }
            let ticks = request.json.first { $0.key.lowercased() == "positionticks" }?.value as? Int
            if ticks == 50_000_000 { _ = release.wait(timeout: .now() + 10); return .status(503) }
            return .status(ticks == 140_000_000 ? 503 : 204)
        }
        defer { release.signal(); withExtendedLifetime(media) {} }
        start(media)
        let sync = manager.sync
        sync.client = JellyfinClient(base: group.url, token: "t", userID: "user", version: "12.4.0")
        sync.handle(.init(type: "SyncPlayGroupUpdate", data: Data(#"{"GroupId":"g","Type":"GroupJoined","Data":{"GroupName":"Friday","Participants":["a","b"]}}"#.utf8)))
        sync.handle(.init(type: "SyncPlayGroupUpdate", data: Data(#"{"GroupId":"g","Type":"PlayQueue","Data":{"Reason":"NewPlaylist","Playlist":[{"ItemId":"song-30","PlaylistItemId":"p"}],"PlayingItemIndex":0}}"#.utf8)))
        let opened = await eventually { !group.requests(to: "/SyncPlay/Ready").isEmpty }
        XCTAssertTrue(opened)
        func seeks() -> [Int] {
            group.requests(to: "/SyncPlay/Seek").compactMap { $0.json.first { $0.key.lowercased() == "positionticks" }?.value as? Int }
        }
        manager.seek(to: 5)
        let sent = await eventually { seeks() == [50_000_000] }
        XCTAssertTrue(sent)
        manager.skip(5)
        manager.skip(2)
        XCTAssertEqual(sync.pendingSeek, 12)
        release.signal()
        let latest = await eventually { seeks() == [50_000_000, 120_000_000] }
        XCTAssertTrue(latest)
        XCTAssertTrue(sync.isShared)
        manager.seek(to: 14)
        let left = await eventually { !sync.isActive }
        XCTAssertTrue(left)
        XCTAssertNil(sync.pendingSeek)
        XCTAssertEqual(seeks(), [50_000_000, 120_000_000, 140_000_000])
        XCTAssertTrue(manager.isActive)
    }

    func testSkippingWhileAwayDoesNotMoveTheGroup() async throws {
        let server = try server()
        start(server)
        let sync = manager.sync
        sync.handle(.init(type: "SyncPlayGroupUpdate", data: Data(#"{"GroupId":"g","Type":"GroupJoined","Data":{"GroupName":"Friday","Participants":["a","b"]}}"#.utf8)))
        sync.handle(.init(type: "SyncPlayGroupUpdate", data: Data(#"{"GroupId":"g","Type":"PlayQueue","Data":{"Reason":"NewPlaylist","Playlist":[{"ItemId":"song-30","PlaylistItemId":"p"}],"PlayingItemIndex":0}}"#.utf8)))
        let opened = await eventually { !server.requests(to: "/SyncPlay/Ready").isEmpty }
        XCTAssertTrue(opened)
        sync.stepAway()
        manager.skip(10)
        let moved = await eventually { abs(self.manager.position - 10) < 0.4 }
        XCTAssertTrue(moved)
        XCTAssertTrue(server.requests(to: "/SyncPlay/Seek").isEmpty)
        XCTAssertTrue(sync.canRejoin)
        let away = try self.server()
        manager.use(JellyfinClient(base: away.url, token: "t", userID: "user"))
        sync.reconnect()
        XCTAssertFalse(sync.isActive)
        XCTAssertTrue(away.requests(to: "/SyncPlay/Join").isEmpty)
    }

    func testSteppingAwayCancelsAnUnansweredReconnect() async throws {
        let server = try await openGroupForReconnect()
        let sync = manager.sync
        sync.reconnect()
        sync.stepAway()
        sync.handle(.init(type: "SyncPlayGroupUpdate", data: Data(#"{"GroupId":"g","Type":"NotInGroup"}"#.utf8)))
        XCTAssertFalse(sync.isActive)
        sync.handle(.init(type: "SyncPlayGroupUpdate", data: Data(#"{"GroupId":"g","Type":"GroupJoined","Data":{"GroupName":"Friday","Participants":["a","b"]}}"#.utf8)))
        sync.handle(.init(type: "SyncPlayGroupUpdate", data: Data(#"{"GroupId":"g","Type":"PlayQueue","Data":{"Reason":"NewPlaylist","Playlist":[{"ItemId":"song-20","PlaylistItemId":"q"}],"PlayingItemIndex":0}}"#.utf8)))
        XCTAssertFalse(sync.isActive)
        let away = await eventually { !server.requests(to: "/SyncPlay/SetIgnoreWait").isEmpty }
        XCTAssertTrue(away)
        XCTAssertEqual(server.requests(to: "/SyncPlay/Ready").count, 1)
        XCTAssertTrue(server.requests(to: "/SyncPlay/Join").isEmpty)
    }

    private func openGroupForReconnect() async throws -> FakeServer {
        let server = try server()
        start(server)
        let sync = manager.sync
        sync.handle(.init(type: "SyncPlayGroupUpdate", data: Data(#"{"GroupId":"g","Type":"GroupJoined","Data":{"GroupName":"Friday","Participants":["a","b"]}}"#.utf8)))
        sync.handle(.init(type: "SyncPlayGroupUpdate", data: Data(#"{"GroupId":"g","Type":"PlayQueue","Data":{"Reason":"NewPlaylist","Playlist":[{"ItemId":"song-30","PlaylistItemId":"p"}],"PlayingItemIndex":0}}"#.utf8)))
        let opened = await eventually { !server.requests(to: "/SyncPlay/Ready").isEmpty && !self.manager.isBuffering }
        XCTAssertTrue(opened)
        return server
    }

    private func requestFallbackJoin() {
        manager.sync.reconnect()
        manager.sync.handle(.init(type: "SyncPlayGroupUpdate", data: Data(#"{"GroupId":"g","Type":"NotInGroup"}"#.utf8)))
    }

    func testPauseDuringReconnectReportsThePausedPositionOnce() async throws {
        let server = try await openGroupForReconnect()
        let sync = manager.sync
        sync.handle(.init(type: "SyncPlayCommand", data: Data(#"{"GroupId":"g","PlaylistItemId":"p","Command":"Unpause","PositionTicks":0}"#.utf8)))
        let playing = await eventually { !self.manager.isPaused && !self.manager.isBuffering && self.manager.position > 0.15 }
        guard playing else { return XCTFail("The song did not start") }
        sync.reconnect()
        sync.reconnect()
        sync.requestPause()
        let sent = await eventually { server.requests(to: "/SyncPlay/Ready").count == 2 && server.requests(to: "/SyncPlay/Pause").count == 1 }
        XCTAssertTrue(sent)
        let report = server.requests(to: "/SyncPlay/Ready").last?.json
        XCTAssertEqual(report?.first { $0.key.lowercased() == "isplaying" }?.value as? Bool, false)
        XCTAssertGreaterThan(report?.first { $0.key.lowercased() == "positionticks" }?.value as? Int ?? 0, 0)
        XCTAssertTrue(server.requests(to: "/SyncPlay/Join").isEmpty)
    }

    func testOnlyTheLatestFallbackJoinSurvivesAPause() async throws {
        let server = try await openGroupForReconnect()
        let sync = manager.sync
        // No suspension until the reconnect, duplicate notification and pause are queued.
        requestFallbackJoin()
        requestFallbackJoin()
        sync.requestPause()
        sync.handle(.init(type: "SyncPlayGroupUpdate", data: Data(#"{"GroupId":"g","Type":"NotInGroup"}"#.utf8)))
        let sent = await eventually { server.requests(to: "/SyncPlay/Join").count == 1 && server.requests(to: "/SyncPlay/Pause").count == 1 }
        XCTAssertTrue(sent)
        XCTAssertTrue(sync.isShared)
        requestFallbackJoin()
        sync.leave()
        let left = await eventually { !server.requests(to: "/SyncPlay/Leave").isEmpty }
        XCTAssertTrue(left)
        XCTAssertFalse(sync.isActive)
        XCTAssertEqual(server.requests(to: "/SyncPlay/Ready").count, 1)
        XCTAssertEqual(server.requests(to: "/SyncPlay/Join").count, 1)
    }

    func testBackAndChangingAddressCancelQueuedFallbackJoins() async throws {
        let home = try await openGroupForReconnect()
        let away = try server()
        let sync = manager.sync
        requestFallbackJoin()
        sync.requestPause()
        manager.use(JellyfinClient(base: away.url, token: "t", userID: "user"))
        XCTAssertTrue(sync.isShared)
        requestFallbackJoin()
        sync.stepAway()
        let closed = await eventually { !away.requests(to: "/SyncPlay/SetIgnoreWait").isEmpty }
        XCTAssertTrue(closed)
        XCTAssertTrue(sync.canRejoin)
        for server in [home, away] {
            XCTAssertTrue(server.requests(to: "/SyncPlay/Join").isEmpty)
            XCTAssertTrue(server.requests(to: "/SyncPlay/Pause").isEmpty)
        }
    }

    func testLeavingIgnoresAnEarlierJoinUntilTheViewerJoinsAgain() async throws {
        let server = try await openGroupForReconnect()
        let sync = manager.sync
        func update(_ data: String) { sync.handle(.init(type: "SyncPlayGroupUpdate", data: Data(data.utf8))) }
        let joined = #"{"GroupId":"g","Type":"GroupJoined","Data":{"GroupName":"Friday","Participants":["a","b"]}}"#
        let queue = #"{"GroupId":"g","Type":"PlayQueue","Data":{"Reason":"NewPlaylist","Playlist":[{"ItemId":"song-20","PlaylistItemId":"q"}],"PlayingItemIndex":0}}"#
        update(#"{"GroupId":"g","Type":"StateUpdate","Data":{"State":"Waiting"}}"#)
        sync.reconnect()
        let sent = await eventually { !server.requests(to: "/SyncPlay/Join").isEmpty }
        guard sent else { return XCTFail("The join was never sent") }
        sync.leave()
        manager.stop()
        update(#"{"GroupId":"g","Type":"GroupLeft"}"#)
        update(joined)
        update(queue)
        XCTAssertFalse(sync.isActive)
        XCTAssertFalse(manager.isActive)
        try await sync.join(SyncGroup(groupId: "g"))
        update(joined)
        update(queue)
        let opened = await eventually { self.manager.entry?.item.id == "song-20" }
        XCTAssertTrue(opened)
        XCTAssertTrue(sync.isShared)
        XCTAssertEqual(server.requests(to: "/SyncPlay/Join").count, 2)
    }

    func testAnOlderJoinSnapshotDoesNotHideTheNextGroupSelection() throws {
        let server = try server()
        start(server)
        let sync = manager.sync
        func update(_ data: String) { sync.handle(.init(type: "SyncPlayGroupUpdate", data: Data(data.utf8))) }
        let joined = #"{"GroupId":"g","Type":"GroupJoined","Data":{"GroupName":"Friday","Participants":["a","b"]}}"#
        update(joined)
        update(#"{"GroupId":"g","Type":"PlayQueue","Data":{"Reason":"NewPlaylist","LastUpdate":"2026-01-01T00:00:02Z","Playlist":[{"ItemId":"song-30","PlaylistItemId":"p"}],"PlayingItemIndex":0}}"#)
        manager.stop()
        update(joined)
        update(#"{"GroupId":"g","Type":"PlayQueue","Data":{"Reason":"NewPlaylist","LastUpdate":"2026-01-01T00:00:01Z","Playlist":[],"PlayingItemIndex":0}}"#)
        XCTAssertTrue(sync.canRejoin)
        XCTAssertFalse(manager.isActive)
        update(#"{"GroupId":"g","Type":"PlayQueue","Data":{"Reason":"NewPlaylist","LastUpdate":"2026-01-01T00:00:03Z","Playlist":[{"ItemId":"song-20","PlaylistItemId":"q"}],"PlayingItemIndex":0}}"#)
        XCTAssertTrue(sync.isShared)
    }

    func testAJoinAlreadySentCannotReopenAClosedPlayer() async throws {
        let media = try server()
        let group = try FakeServer { request in
            request.path == "/SyncPlay/Join" ? .late("{}", seconds: 2) : .json("{}")
        }
        start(media)
        let sync = manager.sync
        sync.client = JellyfinClient(base: group.url, token: "t", userID: "user")
        func update(_ data: String) { sync.handle(.init(type: "SyncPlayGroupUpdate", data: Data(data.utf8))) }
        let joined = #"{"GroupId":"g","Type":"GroupJoined","Data":{"GroupName":"Friday","Participants":["a","b"]}}"#
        let queue = #"{"GroupId":"g","Type":"PlayQueue","Data":{"Reason":"NewPlaylist","Playlist":[{"ItemId":"song-30","PlaylistItemId":"p"}],"PlayingItemIndex":0}}"#
        update(joined)
        update(queue)
        let ready = await eventually { !group.requests(to: "/SyncPlay/Ready").isEmpty }
        guard ready else { return XCTFail("The song did not open") }
        update(#"{"GroupId":"g","Type":"StateUpdate","Data":{"State":"Waiting"}}"#)
        sync.reconnect()
        let sent = await eventually { !group.requests(to: "/SyncPlay/Join").isEmpty }
        guard sent else { return XCTFail("The join was never sent") }
        manager.stop()
        update(joined)
        update(queue)
        let away = await eventually { group.requests(to: "/SyncPlay/SetIgnoreWait").count == 2 }
        XCTAssertTrue(away)
        XCTAssertTrue(sync.canRejoin)
        XCTAssertFalse(manager.isActive)
        sync.rejoin()
        let reopened = await eventually { self.manager.entry?.item.id == "song-30" && self.manager.isActive }
        XCTAssertTrue(reopened)
    }

    func testClosingAGroupBeforeItsFirstFrameCancelsTheLoad() async throws {
        let server = try server()
        start(server)
        let sync = manager.sync
        sync.handle(.init(type: "SyncPlayGroupUpdate", data: Data(#"{"GroupId":"g","Type":"GroupJoined","Data":{"GroupName":"Friday","Participants":["a","b"]}}"#.utf8)))
        sync.handle(.init(type: "SyncPlayGroupUpdate", data: Data(#"{"GroupId":"g","Type":"PlayQueue","Data":{"Reason":"NewPlaylist","Playlist":[{"ItemId":"song-30","PlaylistItemId":"p"}],"PlayingItemIndex":0}}"#.utf8)))
        sync.reconnect()
        manager.stop()
        sync.handle(.init(type: "SyncPlayCommand", data: Data(#"{"GroupId":"g","PlaylistItemId":"p","Command":"Unpause","PositionTicks":10000000}"#.utf8)))
        let ignored = await eventually { !server.requests(to: "/SyncPlay/SetIgnoreWait").isEmpty }
        XCTAssertTrue(ignored)
        XCTAssertFalse(manager.isActive)
        XCTAssertTrue(sync.canRejoin)
        XCTAssertTrue(server.requests(to: "/SyncPlay/Join").isEmpty)
        XCTAssertTrue(server.requests(to: "/SyncPlay/Ready").isEmpty)
        XCTAssertTrue(server.requests(to: "/SyncPlay/Leave").isEmpty)
        XCTAssertTrue(server.requests(to: "/SyncPlay/Pause").isEmpty)
    }

    func testReturningUsesAnUntaggedCommandOnlyForTheVideoItCameWith() async throws {
        let server = try server()
        start(server)
        let sync = manager.sync
        func update(_ details: String) {
            sync.handle(.init(type: "SyncPlayGroupUpdate", data: Data(details.utf8)))
        }
        update(#"{"GroupId":"g","Type":"GroupJoined","Data":{"GroupName":"Friday","Participants":["a","b"]}}"#)
        update(#"{"GroupId":"g","Type":"PlayQueue","Data":{"Reason":"NewPlaylist","Playlist":[{"ItemId":"song-30","PlaylistItemId":"p"}],"PlayingItemIndex":0}}"#)
        manager.stop()
        sync.handle(.init(type: "SyncPlayCommand", data: Data(#"{"GroupId":"g","Command":"Pause","PositionTicks":120000000}"#.utf8)))
        sync.handle(.init(type: "SyncPlayCommand", data: Data(#"{"GroupId":"g","Command":"Pause","PlaylistItemId":"other","PositionTicks":70000000}"#.utf8)))
        sync.rejoin()
        let returned = await eventually { !self.manager.isPreparing && abs(self.manager.position - 12) < 0.25 }
        XCTAssertTrue(returned)
        manager.stop()
        // The replacement uses the same entry id. Both late messages came from the old film.
        update(#"{"GroupId":"g","Type":"PlayQueue","Data":{"Reason":"NextItem","LastUpdate":"2026-01-01T00:00:02Z","Playlist":[{"ItemId":"song-20","PlaylistItemId":"p"}],"PlayingItemIndex":0,"StartPositionTicks":30000000}}"#)
        sync.handle(.init(type: "SyncPlayCommand", data: Data(#"{"GroupId":"g","Command":"Pause","EmittedAt":"2026-01-01T00:00:01Z","PositionTicks":120000000}"#.utf8)))
        sync.handle(.init(type: "SyncPlayCommand", data: Data(#"{"GroupId":"g","Command":"Pause","PlaylistItemId":"p","EmittedAt":"2026-01-01T00:00:01Z","PositionTicks":90000000}"#.utf8)))
        XCTAssertTrue(sync.canRejoin)
        sync.rejoin()
        let next = await eventually { self.manager.openedID == "song-20" && !self.manager.isPreparing && abs(self.manager.position - 3) < 0.25 }
        XCTAssertTrue(next)
        // Stop can lack an entry id. Only the one sent since the new film started applies.
        sync.handle(.init(type: "SyncPlayCommand", data: Data(#"{"GroupId":"g","Command":"Stop","EmittedAt":"2026-01-01T00:00:01Z"}"#.utf8)))
        XCTAssertTrue(manager.isActive)
        sync.handle(.init(type: "SyncPlayCommand", data: Data(#"{"GroupId":"g","Command":"Stop","EmittedAt":"2026-01-01T00:00:03Z"}"#.utf8)))
        XCTAssertFalse(manager.isActive)
    }

    func testTheLatestGroupCommandWinsAndLeavingRestoresSpeed() async throws {
        let server = try server()
        start(server)
        manager.setSpeed(1.5)
        let sync = manager.sync
        sync.handle(.init(type: "SyncPlayGroupUpdate", data: Data(#"{"GroupId":"g","Type":"GroupJoined","Data":{"GroupName":"Friday","Participants":["a","b"]}}"#.utf8)))
        sync.handle(.init(type: "SyncPlayGroupUpdate", data: Data(#"{"GroupId":"g","Type":"PlayQueue","Data":{"Reason":"NewPlaylist","Playlist":[{"ItemId":"song-30","PlaylistItemId":"p"}],"PlayingItemIndex":0,"StartPositionTicks":0}}"#.utf8)))
        // A command may arrive before the file opens and before the first clock sample.
        func command(_ action: String, sent: Int, at time: Int, group: String = "g", entry: String = "p", place: Int = 0) {
            let data = #"{"GroupId":"\#(group)","PlaylistItemId":"\#(entry)","Command":"\#(action)","EmittedAt":"2020-01-01T00:00:0\#(sent)Z","When":"2020-01-01T00:00:0\#(time)Z","PositionTicks":\#(place * 10_000_000)}"#
            sync.handle(.init(type: "SyncPlayCommand", data: Data(data.utf8)))
        }
        command("Unpause", sent: 1, at: 1)
        let plays = await eventually(within: 15) { !self.manager.isPaused && self.manager.position > 0.15 }
        XCTAssertTrue(plays)
        XCTAssertEqual(manager.speed, 1.5)
        XCTAssertEqual(manager.effectiveSpeed, 1, accuracy: 0.06)
        XCTAssertTrue(server.requests(to: "/SyncPlay/Unpause").isEmpty)
        command("Pause", sent: 2, at: 2, place: 4)
        let paused = await eventually { self.manager.isPaused && abs(self.manager.position - 4) < 0.2 }
        XCTAssertTrue(paused)
        command("Unpause", sent: 1, at: 1)
        command("Unpause", sent: 3, at: 3, group: "other")
        command("Unpause", sent: 3, at: 3, entry: "other")
        XCTAssertTrue(manager.offersPlay)
        manager.seek(to: 7, exact: false)
        XCTAssertNil(sync.pendingSeek)
        manager.seek(to: 6)
        manager.skip(5)
        manager.skip(-2)
        XCTAssertEqual(sync.pendingSeek, 9)
        let asked = await eventually { !server.requests(to: "/SyncPlay/Seek").isEmpty }
        XCTAssertTrue(asked)
        XCTAssertEqual(server.requests(to: "/SyncPlay/Seek").count, 1)
        XCTAssertEqual(server.requests(to: "/SyncPlay/Seek").first?.json.first { $0.key.lowercased() == "positionticks" }?.value as? Int, 90_000_000)
        command("Seek", sent: 4, at: 4, place: 9)
        XCTAssertNil(sync.pendingSeek)
        let ready = await eventually { !server.requests(to: "/SyncPlay/Ready").isEmpty }
        XCTAssertTrue(ready)
        command("Unpause", sent: 5, at: 6, place: 9)
        XCTAssertFalse(manager.offersPlay)
        manager.togglePlay()
        XCTAssertTrue(manager.offersPlay)
        sync.leave()
        try await Task.sleep(for: .milliseconds(1150))
        XCTAssertTrue(manager.isPaused)
        XCTAssertEqual(manager.effectiveSpeed, 1.5)
        XCTAssertEqual(server.requests(to: "/SyncPlay/Pause").count, 1)
    }

    /// The group starts everyone at once. What it says while the next one is looked up is still about the last one.
    func testAGroupsNextOneWaitsForEveryone() async throws {
        let hold = FakeServer.Hold(), server = try server(hold)
        start(server)
        manager.sync.handle(.init(type: "SyncPlayGroupUpdate", data: Data(#"{"GroupId":"g","Type":"GroupJoined","Data":{"GroupName":"Friday","Participants":["a","b"]}}"#.utf8)))
        manager.sync.handle(.init(type: "SyncPlayGroupUpdate", data: Data(#"""
        {"GroupId":"g","Type":"PlayQueue","Data":{"Reason":"NewPlaylist","LastUpdate":"2026-01-01T00:00:00Z","Playlist":[{"ItemId":"song-held-30","PlaylistItemId":"p1"}],"PlayingItemIndex":0,"StartPositionTicks":0}}
        """#.utf8)))
        let asked = await eventually { !server.requests(to: "/Items/song-held-30/PlaybackInfo").isEmpty }
        XCTAssertTrue(asked)
        manager.sync.handle(.init(type: "SyncPlayCommand", data: Data(#"{"GroupId":"g","PlaylistItemId":"p1","PositionTicks":0,"Command":"Unpause"}"#.utf8)))
        let heard = await eventually { !self.manager.isPaused }
        XCTAssertTrue(heard)
        hold.release()
        let opened = await eventually { self.manager.openedID == "song-held-30" && !self.manager.isPreparing }
        XCTAssertTrue(opened)
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertTrue(manager.isPaused)
    }
}

/// Takes pictures out of a video, or gets them from the server.
@MainActor
final class PreviewTests: XCTestCase {
    /// Two sheets of four pictures, ten seconds each: red, green, blue and white, then the other way round.
    private final class Sheets: @unchecked Sendable {
        let lock = NSLock()
        var asked: [Int] = []
        var isBroken = false
        /// The ones that don't get an answer for now.
        var held: Set<Int> = []
    }

    private func shelf(_ sheets: Sheets, count: Int = 8) -> TileShelf {
        TileShelf(Trickplay(width: 320, height: 180, tileWidth: 2, tileHeight: 2, thumbnailCount: count, interval: 10000)) { sheet in
            let isBroken = sheets.lock.withLock { sheets.asked.append(sheet); return sheets.isBroken }
            while sheets.lock.withLock({ sheets.held.contains(sheet) }), !Task.isCancelled { try? await Task.sleep(for: .milliseconds(10)) }
            return isBroken ? nil : Self.sheet(sheet)
        }
    }

    nonisolated private static func sheet(_ sheet: Int) -> Data {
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

    func testTheServersPicturesAreThereBeforeAnyoneAsks() async throws {
        let sheets = Sheets(), shelf = shelf(sheets, count: 14)
        XCTAssertNil(shelf.nearest(to: 5))
        shelf.fill(around: { 125 }) { true }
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

    /// Every sheet takes something away from a film whose line is hardly faster than the film.
    func testSheetsWaitForAHeadStart() async throws {
        let sheets = Sheets(), shelf = shelf(sheets, count: 14)
        var hasRoom = false, looks = 0
        shelf.fill(around: { 5 }) { looks += 1; return hasRoom }
        let waits = await eventually { looks > 1 }
        XCTAssertTrue(waits)
        XCTAssertEqual(sheets.asked, [])
        // Whoever looks at a place gets its picture all the same, and nothing else comes along with it.
        let image = await shelf.image(at: 95)
        XCTAssertEqual(color(try XCTUnwrap(image)), [0, 1, 0])
        XCTAssertEqual(sheets.asked, [2])
        hasRoom = true
        let isFull = await eventually { stride(from: 5.0, to: 140, by: 40).allSatisfy { shelf.nearest(to: $0) != nil } }
        XCTAssertTrue(isFull)
        XCTAssertEqual(sheets.asked, [2, 0, 1, 3])
    }

    /// A head start that's used up in the middle has to come back first.
    func testEachSheetWaitsForAHeadStart() async throws {
        let sheets = Sheets(), shelf = shelf(sheets, count: 14)
        var room = 2, looks = 0
        shelf.fill(around: { 5 }) { looks += 1; return sheets.lock.withLock { sheets.asked.count } < room }
        let hasTwo = await eventually { shelf.nearest(to: 45) != nil }
        XCTAssertTrue(hasTwo)
        let before = looks
        let waits = await eventually { looks > before + 1 }
        XCTAssertTrue(waits)
        XCTAssertEqual(sheets.asked, [0, 1])
        room = 4
        let isFull = await eventually { shelf.nearest(to: 125) != nil }
        XCTAssertTrue(isFull)
        XCTAssertEqual(sheets.asked, [0, 1, 2, 3])
    }

    /// Someone jumps to another place while the sheets still wait for room.
    func testTheSheetClosestToTheFilmComesFirstAfterAJump() async throws {
        let sheets = Sheets(), shelf = shelf(sheets, count: 20)
        var place = 5.0, hasRoom = false, looks = 0
        // The film goes back to its start once the second sheet is asked for.
        shelf.fill(around: { place }) { looks += 1; if sheets.lock.withLock({ sheets.asked.count }) == 2 { place = 5 }; return hasRoom }
        let waits = await eventually { looks > 0 }
        XCTAssertTrue(waits)
        place = 125
        hasRoom = true
        let isFull = await eventually { stride(from: 5.0, to: 200, by: 40).allSatisfy { shelf.nearest(to: $0) != nil } }
        XCTAssertTrue(isFull)
        XCTAssertEqual(sheets.asked, [3, 2, 0, 1, 4])
    }

    func testTheFilmComesBeforePicturesOfIt() {
        // A long film with a buffer of 400 MB, on a Mac.
        func hasRoom(ahead: Double, left: Double = 5000, megabytes: Int64 = 60, comesByItself: Bool = false, areGrabbed: Bool = false, isTired: Bool = false, headStart: Double = 45) -> Bool {
            PlaybackManager.hasRoom(ahead: ahead, left: left, bytes: megabytes << 20, limit: 400 << 20, comesByItself: comesByItself, areGrabbed: areGrabbed, isTired: isTired, headStart: headStart)
        }
        XCTAssertTrue(hasRoom(ahead: 45))
        XCTAssertFalse(hasRoom(ahead: 44))
        XCTAssertTrue(hasRoom(ahead: 20, headStart: 20))
        XCTAssertFalse(hasRoom(ahead: 19, headStart: 20))
        // Near the end there's less than that to come.
        XCTAssertTrue(hasRoom(ahead: 26, left: 30))
        XCTAssertFalse(hasRoom(ahead: 24, left: 30))
        // 42 seconds at 80 Mbit/s are all that fits.
        XCTAssertTrue(hasRoom(ahead: 42, megabytes: 399))
        XCTAssertFalse(hasRoom(ahead: 30, megabytes: 300))
        // With AirPlay the buffer here stands still while the TV goes on, and a download never needs one.
        XCTAssertTrue(hasRoom(ahead: -600, comesByItself: true))
        // Short of power, a phone still fetches what the server has, but takes nothing out of the file itself.
        XCTAssertTrue(hasRoom(ahead: 45, isTired: true))
        XCTAssertFalse(hasRoom(ahead: 44, isTired: true))
        XCTAssertFalse(hasRoom(ahead: 45, areGrabbed: true, isTired: true))
        XCTAssertFalse(hasRoom(ahead: 0, comesByItself: true, areGrabbed: true, isTired: true))
        XCTAssertTrue(hasRoom(ahead: 45, areGrabbed: true))
    }

    /// The timeline takes the last picture away before it asks for the next, so one that's in memory has to come before anything else gets its turn.
    func testAPictureInMemoryComesWithoutAGap() async throws {
        let server = try FakeServer { request in request.path.contains("/Images/Chapter/") ? .data(Self.sheet(0)) : .status(404) }
        var item = Item(id: UUID().uuidString, name: "film", type: "Movie")
        item.chapters = [Chapter(startPositionTicks: 0, name: "one", imageTag: "a")]
        let made = await PreviewImages.make(client: JellyfinClient(base: server.url, token: "t", userID: "user", version: "12.4.0"), item: item, source: MediaSource(id: "s"))
        let previews = try XCTUnwrap(made), first = await previews.image(at: 5)
        XCTAssertNotNil(first)
        var wasLate = false
        Task { wasLate = true }
        let again = await previews.image(at: 6)
        XCTAssertNotNil(again)
        XCTAssertFalse(wasLate)
    }

    /// A finger goes over many sheets within a second, and only the place it stays at is worth the line.
    func testSheetsThatAHandOnlyPassesAreLeftOut() async throws {
        let sheets = Sheets(), shelf = shelf(sheets, count: 40)
        sheets.held = [0]
        var hand = Task { await shelf.image(at: 5) }
        let asks = await eventually { sheets.lock.withLock { sheets.asked } == [0] }
        XCTAssertTrue(asks)
        for time in stride(from: 45.0, to: 400, by: 40) {
            hand.cancel()
            hand = Task { await shelf.image(at: time) }
            for _ in 0 ..< 10 { await Task.yield() }
        }
        sheets.lock.withLock { sheets.held = [] }
        let image = await hand.value
        XCTAssertEqual(color(try XCTUnwrap(image)), [1, 1, 1])
        XCTAssertEqual(sheets.asked, [0, 9])
    }

    func testASheetThatHangsDoesntHoldUpTheOthers() async throws {
        let sheets = Sheets(), shelf = shelf(sheets)
        sheets.held = [0]
        let first = Task { await shelf.image(at: 5) }, asks = await eventually { sheets.lock.withLock { sheets.asked } == [0] }
        XCTAssertTrue(asks)
        first.cancel()
        let second = Task { await shelf.image(at: 45) }, isThere = await eventually(within: 5) { shelf.nearest(to: 45) != nil }
        XCTAssertTrue(isThere)
        second.cancel()
    }

    /// The film is over before there was ever any room.
    func testNobodyWaitsForRoomAfterTheFilm() async throws {
        let sheets = Sheets()
        var shelf: TileShelf? = shelf(sheets), looks = 0
        shelf?.fill(around: { 5 }) { looks += 1; return false }
        let waits = await eventually { looks > 0 }
        XCTAssertTrue(waits)
        weak var left = shelf
        shelf = nil
        XCTAssertNil(left)
        let before = looks
        try await Task.sleep(for: .seconds(1.5))
        XCTAssertLessThanOrEqual(looks, before + 1)
        XCTAssertEqual(sheets.asked, [])
    }

    /// Plays the film of 40 seconds from a pretend server that has four sheets for it, and sends no more of it than it's told to.
    private func play(_ film: Data, endsAt end: Int) async throws -> (FakeServer, PlaybackManager) {
        // The sheets of a film that was here before would come from the disk.
        let id = UUID().uuidString
        let server = try FakeServer { request in
            if request.path.contains("/Trickplay/") { return .data(Self.sheet(Int(request.path.split(separator: "/").last!.prefix { $0.isNumber })!)) }
            if request.path.hasSuffix("/PlaybackInfo") { return .json(#"{"MediaSources":[{"Id":"\#(id)","Container":"mp4","RunTimeTicks":400000000,"SupportsDirectPlay":true,"MediaStreams":[]}],"PlaySessionId":"s"}"#) }
            // The list of what's in it comes last, and is sent whatever happens.
            if request.path.contains("/stream") { return Int(request.range?.dropFirst(6).prefix { $0.isNumber } ?? "") ?? 0 < end ? .stuck(film, after: end) : .data(film) }
            return .status(404)
        }
        let defaults = UserDefaults(suiteName: "tests")!
        defaults.removePersistentDomain(forName: "tests")
        let preferences = Preferences(defaults: defaults)
        preferences.muted = true
        let manager = PlaybackManager(preferences: preferences)
        manager.use(JellyfinClient(base: server.url, token: "t", userID: "user", version: "12.4.0"))
        var item = Item(id: id, name: "film", type: "Movie")
        item.runTimeTicks = 400_000_000
        item.trickplay = [id: ["320": Trickplay(width: 320, height: 180, tileWidth: 2, tileHeight: 2, thumbnailCount: 16, interval: 2500)]]
        manager.play(item)
        let opens = await eventually(within: 20) { manager.openedID == id }
        XCTAssertTrue(opens)
        // There's no window here, and without one the player leaves the picture out.
        manager.player?.prepareWithoutView()
        let hasPreviews = await eventually(within: 30) { manager.previews != nil }
        XCTAssertTrue(hasPreviews)
        return (server, manager)
    }

    private func sheets(_ server: FakeServer) -> [String] { server.requests.map(\.path).filter { $0.contains("/Trickplay/") }.map { String($0.split(separator: "/").last!) } }

    func testAFilmComesBeforeItsSheets() async throws {
        let film = try await TestFilm.data()
        let (server, manager) = try await play(film, endsAt: film.count / 3)
        defer { manager.stop() }
        let image = await manager.previews?.image(at: 31)
        XCTAssertEqual(color(try XCTUnwrap(image)), [1, 1, 1])
        XCTAssertEqual(sheets(server), ["3.jpg"])
    }

    func testAFilmThatIsHereToItsEndGetsAllItsSheets() async throws {
        let film = try await TestFilm.data()
        let (server, manager) = try await play(film, endsAt: film.count)
        defer { manager.stop() }
        let isFull = await eventually(within: 20) { stride(from: 5.0, to: 40, by: 10).allSatisfy { manager.previews?.nearest(to: $0) != nil } }
        XCTAssertTrue(isFull)
        XCTAssertEqual(sheets(server), ["0.jpg", "1.jpg", "2.jpg", "3.jpg"])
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

    func testOnlyTheLatestPredictedSheetIsFetched() async throws {
        let sheets = Sheets(), shelf = shelf(sheets, count: 40)
        for time in [5.0, 45, 125, 365, 85] { shelf.expect(time) }
        let arrived = await eventually { shelf.nearest(to: 85)?.width == 320 }
        XCTAssertTrue(arrived)
        XCTAssertEqual(sheets.lock.withLock { sheets.asked }, [2])
    }

    func testLettingGoCancelsTheSheetWaitingItsTurn() async throws {
        let sheets = Sheets(), shelf = shelf(sheets)
        sheets.held = [0]
        let first = Task { await shelf.image(at: 5) }
        let waiting = await eventually { sheets.lock.withLock { sheets.asked } == [0] }
        XCTAssertTrue(waiting)
        shelf.expect(45)
        for _ in 0 ..< 10 { await Task.yield() }
        shelf.expect(nil)
        sheets.lock.withLock { sheets.held = [] }
        _ = await first.value
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(sheets.lock.withLock { sheets.asked }, [0])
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
        let url = try await TestFilm.file()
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
        let url = try await TestFilm.file()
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
