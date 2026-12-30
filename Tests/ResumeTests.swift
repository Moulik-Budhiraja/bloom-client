import AVFoundation
import CoreImage
import XCTest
@testable import Bloom

/// Where a film goes on that was left in the middle. This one has a key frame every ten seconds and was left after seventeen.
/// It's just short enough that no pictures for the timeline are taken from it, which would open it once more. The server knows of an intro from the eleventh second
/// to the sixteenth. "sparse" has a key frame at its beginning only, and it takes a second until anything comes of "slow". The server only says how large "kept" is,
/// and only such a film is read through a reserve. "elsewhere" has been watched up to the twelfth second on another device, which the server takes a while to say.
@MainActor
final class ResumeTests: XCTestCase {
    private var manager: PlaybackManager!
    private var receiver: AirPlayTests.Receiver!
    private var server: FakeServer!
    private let details = FakeServer.Hold()
    private let pendingSubtitles = FakeServer.Hold()
    private let heldStream = FakeServer.Hold()
    /// What mpv has written in its log.
    private var log: [String] = []
    private static var made: [Int: Data] = [:]
    private static var madeLarge: Data?

    override func setUp() async throws {
        let film = try await film(keyFrameEvery: 100), sparse = try await self.film(keyFrameEvery: 300), large = try await largeFilm()
        let (head, rest) = texts(), details = self.details, pendingSubtitles = self.pendingSubtitles, heldStream = self.heldStream
        server = try FakeServer { request in
            if request.path.contains("texts") {
                if request.path.hasSuffix("/PlaybackInfo") {
                    let info = #"{"MediaSources":[{"Id":"texts","Container":"mkv","RunTimeTicks":300000000,"SupportsDirectPlay":true,"DefaultSubtitleStreamIndex":2,"MediaStreams":[{"Index":0,"Type":"Audio","Codec":"pcm_s16le"},{"Index":1,"Type":"Subtitle","Codec":"subrip"},{"Index":2,"Type":"Subtitle","Codec":"subrip"}]}],"PlaySessionId":"s"}"#
                    if request.path == "/Items/textspending/PlaybackInfo" { return .held(.json(info), by: pendingSubtitles) }
                    return .late(info, seconds: 0.5)
                }
                if request.path.contains("/stream") {
                    // The line is slow: what's in the file is known a while before anything of the film arrives.
                    let isFirst = request.range == nil || request.range == "bytes=0-"
                    if !isFirst { Thread.sleep(forTimeInterval: 1) }
                    return .file(head + rest, breaksAt: isFirst ? head.count : nil)
                }
            }
            if request.path.hasSuffix("/PlaybackInfo") {
                let count = request.path.contains("sparse") ? sparse.count : request.path.contains("index") ? large.count : film.count
                let size = request.path.contains("kept") ? #""Size":\#(count),"# : ""
                return .json(#"{"MediaSources":[{"Id":"film","Container":"mp4",\#(size)"RunTimeTicks":300000000,"SupportsDirectPlay":true,"MediaStreams":[{"Index":0,"Type":"Video","Codec":"h264","Width":160,"Height":90}]}],"PlaySessionId":"s"}"#)
            }
            if request.path.contains("song/stream") { return .data(silence(seconds: 30)) }
            if request.path.contains("/stream"), request.path.contains("kept") {
                if request.path.contains("held") { return .held(.part(film), by: heldStream) }
                if request.path.contains("index") {
                    // The index sits in the first 64 KB, while the key frame at 10s sits past it and is held back.
                    return (request.span?.lowerBound ?? 0) == 0 ? .part(large) : .held(.part(large), by: heldStream)
                }
                return .part(request.path.contains("sparse") ? sparse : film)
            }
            if request.path.contains("/stream") { return request.path.contains("slow") ? .after(1, .data(film)) : .data(request.path.contains("sparse") ? sparse : film) }
            if request.path.hasPrefix("/MediaSegments/") { return .json(#"{"Items":[{"Id":"intro","Type":"Intro","StartTicks":110000000,"EndTicks":160000000}]}"#) }
            if request.path.contains("/Subtitles/") { return .status(404) }
            if request.path.hasSuffix("/Items/elsewheresparse") {
                return .held(.json(#"{"Id":"elsewheresparse","Name":"film","Type":"Movie","RunTimeTicks":300000000,"UserData":{"PlaybackPositionTicks":120000000,"LastPlayedDate":"2026-02-02T00:00:00Z"}}"#), by: details)
            }
            return request.path == "/GetUtcTime" ? .status(500) : request.path.hasSuffix("/Items/film") ? .json(#"{"Id":"film","Name":"film","Type":"Movie","RunTimeTicks":300000000}"#) : .json("{}")
        }
        let defaults = UserDefaults(suiteName: "tests")!
        defaults.removePersistentDomain(forName: "tests")
        let preferences = Preferences(defaults: defaults)
        preferences.muted = true
        receiver = AirPlayTests.Receiver()
        receiver.isMuted = true
        manager = PlaybackManager(preferences: preferences, airPlay: AirPlayEngine(player: receiver))
        manager.use(JellyfinClient(base: server.url, token: "t", userID: "user", version: "12.4.0"))
        // The pretend server is as near as can be, so only this tells the app that the line may be slow.
        manager.isMetered = true
    }

    override func tearDown() async throws {
        manager?.stop()
        manager = nil
        receiver = nil
    }

    private func item(_ id: String = "film", leftAt place: Double) -> Item {
        var item = Item(id: id, name: id, type: "Movie")
        item.runTimeTicks = 300_000_000
        item.userData = UserData(playbackPositionTicks: Int64(place * ticksPerSecond), lastPlayedDate: "2026-01-01T00:00:00Z")
        return item
    }

    /// Plays without a window, and gives the earliest place that was shown before it got past the one given.
    private func play(_ item: Item, from position: Double? = nil, until end: Double) async -> Double {
        manager.play(item, from: position)
        // For a moment there's a picture already while the player still gives the place that it was asked for.
        return await places(until: end, not: position ?? item.resumePosition).min() ?? 0
    }

    /// Every place that's shown without a window until it gets past the one given.
    private func places(until end: Double, not asked: Double? = nil) async -> [Double] {
        var places: [Double] = []
        let plays = await eventually(within: 40) {
            self.manager.player?.prepareWithoutView()
            let place = self.manager.position
            guard self.manager.hasStarted, asked.map({ abs(place - $0) > 0.05 }) ?? true else { return false }
            places.append(place)
            return place > end
        }
        XCTAssertTrue(plays, "It doesn't play")
        return places
    }

    /// Closes the film, and gives the place that the server is told.
    private func close() async -> Double {
        let before = server.requests(to: "/Sessions/Playing/Stopped").count
        manager.stop()
        _ = await eventually { self.server.requests(to: "/Sessions/Playing/Stopped").count > before }
        return Double(server.requests(to: "/Sessions/Playing/Stopped").last?.json["PositionTicks"] as? Int64 ?? 0) / ticksPerSecond
    }

    func testFarFromHomeItStartsAtTheKeyFrameBefore() async throws {
        for id in ["film", "kept"] {
            let first = await play(item(id, leftAt: 17), until: 10.2)
            XCTAssertLessThan(first, 15, id)
            XCTAssertGreaterThan(first, 9, id)
            XCTAssertEqual(manager.reserve != nil, id == "kept")
            // A receiver or a group goes on from where it was left.
            XCTAssertEqual(manager.resumePlace, 17, accuracy: 0.01, id)
            let place = await close()
            XCTAssertEqual(place, 17, accuracy: 0.01, id)
        }
    }

    /// It can be picked while the film is a little before that, or before there's a picture at all.
    func testAReceiverStartsAtThePlace() async throws {
        for isShown in [true, false] {
            let id = isShown ? "kept" : "keptheld"
            if isShown {
                let here = await play(item(id, leftAt: 17), until: 10.2)
                XCTAssertLessThan(here, 15)
            } else {
                manager.play(item(id, leftAt: 17))
                let opens = await eventually { self.manager.openedID == id }
                XCTAssertTrue(opens)
                XCTAssertFalse(manager.hasStarted)
            }
            let before = server.requests(to: "/Items/\(id)/PlaybackInfo").count
            // The menu gets it ready, which may be done by the time that a receiver is picked.
            manager.airPlay.prepare()
            if isShown {
                let isReady = await eventually { self.receiver.currentItem?.status == .readyToPlay }
                XCTAssertTrue(isReady)
            }
            receiver.choose(true)
            if !isShown { heldStream.release() }
            var first = Double.greatestFiniteMagnitude
            let plays = await eventually {
                guard self.manager.airPlay.isActive else { return false }
                // The film here is only open once it has a picture, which has no window to go to.
                self.manager.player?.prepareWithoutView()
                first = min(first, self.manager.position)
                return !self.manager.isPreparing && self.receiver.timeControlStatus == .playing && self.manager.position > 17.3
            }
            XCTAssertTrue(plays, "\(isShown): \(manager.error ?? "no error") at \(manager.position)")
            XCTAssertGreaterThan(first, 16.9, "\(isShown)")
            let asked = server.requests(to: "/Items/\(id)/PlaybackInfo")
            XCTAssertEqual(asked.count, before + 1, "\(isShown)")
            XCTAssertEqual(Double(asked.last?.json["StartTimeTicks"] as? Int64 ?? 0) / ticksPerSecond, 17, accuracy: 0.01, "\(isShown)")
            let place = await close()
            XCTAssertGreaterThan(place, 16.9, "\(isShown)")
            receiver.choose(false)
        }
    }

    /// Nothing is shown here, so it stays on its way.
    func testTheReserveBeginsAtTheKeyFrameToo() async throws {
        manager.play(item("keptindex", leftAt: 17))
        let begins = await eventually { self.manager.reserve.map { abs($0.outlook.place - 10) < 0.5 } ?? false }
        XCTAssertTrue(begins)
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertFalse(manager.hasStarted)
        XCTAssertEqual(manager.reserve?.outlook.place ?? 0, 10, accuracy: 0.5)
    }

    /// Someone else's network, or one's own from somewhere else, isn't always a mobile connection.
    func testAwayFromHomeItDoesTheSame() async throws {
        manager.isMetered = false
        // Whether the server is near is looked up once it's known, and this has to come after that.
        for _ in 0 ..< 10 { try await Task.sleep(for: .milliseconds(50)); manager.isAtHome = false }
        let first = await play(item(leftAt: 17), until: 10.2)
        XCTAssertLessThan(first, 15)
        XCTAssertGreaterThan(first, 9)
    }

    func testAtHomeItStartsAtThePlace() async throws {
        manager.isMetered = false
        let first = await play(item(leftAt: 17), until: 17.5)
        XCTAssertGreaterThan(first, 16.8)
    }

    func testAPlaceThatWasAskedForIsExact() async throws {
        let first = await play(item(leftAt: 5), from: 17, until: 17.5)
        XCTAssertGreaterThan(first, 16.8)
        manager.stop()
        // Also when that's what is open already, a little early.
        manager.getReady(for: item(leftAt: 17), opens: true)
        try await Task.sleep(for: .seconds(1))
        let again = await play(item(leftAt: 17), from: 17, until: 17.5)
        XCTAssertGreaterThan(again, 16.8)
    }

    /// On the way home the film opened at the preceding key frame. That isn't the place someone asked for.
    func testAPlaceChosenAfterTheConnectionChangesIsExact() async throws {
        let film = item(leftAt: 17)
        manager.getReady(for: film, opens: true)
        let opened = await eventually { self.manager.isReady(for: film).open && self.server.requests.contains { $0.path.contains("film/stream") } }
        XCTAssertTrue(opened)
        try await Task.sleep(for: .seconds(1))
        manager.isMetered = false
        let first = await play(film, from: 17, until: 17.5)
        XCTAssertGreaterThan(first, 16.8)
    }

    /// Otherwise it would go back a little every time.
    func testOpeningAndClosingItKeepsThePlace() async throws {
        var place = 17.0
        for _ in 0 ..< 3 {
            let first = await play(item(leftAt: place), until: 10.2)
            XCTAssertLessThan(first, 15)
            place = await close()
            XCTAssertEqual(place, 17, accuracy: 0.01)
        }
        // Another film that's chosen meanwhile closes this one as well.
        _ = await play(item(leftAt: place), until: 10.2)
        manager.play(item("other", leftAt: 0))
        let closed = await eventually { self.server.requests(to: "/Sessions/Playing/Stopped").count > 3 }
        XCTAssertTrue(closed)
        XCTAssertEqual(Double(server.requests(to: "/Sessions/Playing/Stopped").last?.json["PositionTicks"] as? Int64 ?? 0) / ticksPerSecond, 17, accuracy: 0.01)
    }

    func testWatchingOnAndGoingBackCount() async throws {
        _ = await play(item(leftAt: 12), until: 14.5)
        let further = await close()
        XCTAssertGreaterThan(further, 13)
        _ = await play(item(leftAt: 17), until: 10.2)
        manager.seek(to: 3)
        let moved = await eventually { self.manager.position > 4 && self.manager.position < 9 }
        XCTAssertTrue(moved)
        let back = await close()
        XCTAssertLessThan(back, 9)
        XCTAssertGreaterThanOrEqual(back, 3)
    }

    /// Its buttons tell the player directly.
    func testGoingBackInTheSmallWindowCounts() async throws {
        _ = await play(item(leftAt: 17), until: 11.5)
        manager.player?.seek(to: .seconds(3))
        let moved = await eventually { self.manager.position > 4.5 && self.manager.position < 9 }
        XCTAssertTrue(moved)
        let back = await close()
        XCTAssertLessThan(back, 9)
        XCTAssertGreaterThanOrEqual(back, 3)
    }

    /// It opens the film again.
    func testAnotherQualityKeepsThePlace() async throws {
        _ = await play(item(leftAt: 17), until: 10.2)
        let before = server.requests(to: "/Items/film/PlaybackInfo").count
        manager.setBitrate(2_000_000)
        let asked = await eventually { self.server.requests(to: "/Items/film/PlaybackInfo").count > before }
        XCTAssertTrue(asked)
        XCTAssertEqual(Double(server.requests(to: "/Items/film/PlaybackInfo").last?.json["StartTimeTicks"] as? Int64 ?? 0) / ticksPerSecond, 17, accuracy: 0.01)
    }

    func testASkipWhileItOpensIsExact() async throws {
        manager.play(item("slow", leftAt: 17))
        let opens = await eventually { self.manager.openedID == "slow" }
        XCTAssertTrue(opens)
        manager.seek(to: 15)
        let first = await places(until: 15.5).min() ?? 0
        XCTAssertGreaterThan(first, 14.8)
    }

    /// Everyone waits until all of them are at the same place.
    func testAGroupStartsAtThePlace() async throws {
        // It hears where that is while the film opens, or is only there by then.
        for knows in [true, false] {
            try await manager.sync.join(SyncGroup(groupId: "g"))
            manager.play(item("slow", leftAt: 17))
            let opens = await eventually { self.manager.openedID == "slow" }
            XCTAssertTrue(opens)
            manager.sync.handle(.init(type: "SyncPlayGroupUpdate", data: Data(#"{"GroupId":"g","Type":"GroupJoined","Data":{"GroupName":"Friday","Participants":["a","b"]}}"#.utf8)))
            XCTAssertTrue(manager.sync.isActive)
            if knows { await manager.replaceQueue([item("slow", leftAt: 17)], at: 0, position: 17, paused: false) }
            XCTAssertFalse(manager.hasStarted)
            let places = await places(until: 17.5)
            XCTAssertFalse(places.contains { $0 > (knows ? 0 : 13) && $0 < 16.8 }, "\(knows): \(places)")
            manager.stop()
            manager.sync.leave()
        }
    }

    /// Nobody wants to see a whole minute again.
    func testKeyFramesFarApartDoNotStartItMuchEarlier() async throws {
        for id in ["sparse", "keptsparse"] {
            manager.play(item(id, leftAt: 22))
            let places = await places(until: 23.5)
            XCTAssertFalse(places.contains { $0 > 3 && $0 < 21.8 }, "\(id): \(places)")
            let place = await close()
            XCTAssertGreaterThan(place, 22, id)
        }
    }

    /// The film starts near zero and corrects itself to 22. A newer reply says 12.
    /// Only the age of that reply is controlled. Opening and seeking still use the real player.
    private func newerPlace(after delay: TimeInterval) async throws {
        let start = Date(timeIntervalSinceReferenceDate: 0)
        manager.detailTime = { start }
        manager.play(item("elsewheresparse", leftAt: 22))
        let started = await eventually(within: 40) {
            guard let player = self.manager.player else { return false }
            player.prepareWithoutView()
            return self.manager.hasStarted && player.currentPosition.seconds > 22.2
        }
        XCTAssertTrue(started, "The player never reached the saved place")
        manager.pause()
        let paused = await eventually { self.manager.player?.state == .paused }
        XCTAssertTrue(paused)
        XCTAssertEqual(manager.item?.resumePosition, 22)
        manager.detailTime = { start.addingTimeInterval(delay) }
        details.release()
        // Even a reply too late to move playback must update the item.
        let arrived = await eventually { self.manager.item?.resumePosition == 12 }
        XCTAssertTrue(arrived)
    }

    /// Going on to the exact place by itself isn't the same as somebody choosing it.
    func testANewerPlaceStillCountsAfterThat() async throws {
        try await newerPlace(after: 4.99)
        let moved = await eventually {
            guard let player = self.manager.player else { return false }
            return player.state == .paused && abs(player.currentPosition.seconds - 12) < 0.3
        }
        XCTAssertTrue(moved)
    }

    func testANewerPlaceAtFiveSecondsDoesNotMoveTheFilm() async throws {
        try await newerPlace(after: 5)
        XCTAssertGreaterThan(manager.position, 21.8)
        XCTAssertGreaterThan(try XCTUnwrap(manager.player).currentPosition.seconds, 21.8)
    }

    func testANewerPlaceAfterFiveSecondsDoesNotMoveTheFilm() async throws {
        try await newerPlace(after: 6)
        XCTAssertGreaterThan(manager.position, 21.8)
        XCTAssertGreaterThan(try XCTUnwrap(manager.player).currentPosition.seconds, 21.8)
    }

    func testAnIntroThatWasOverIsNotOfferedOrSkippedAgain() async throws {
        manager.preferences.segmentActions["Intro"] = .ask
        manager.play(item(leftAt: 17))
        var offered = false
        let plays = await eventually(within: 40) {
            self.manager.player?.prepareWithoutView()
            if self.manager.currentSegment != nil { offered = true }
            return self.manager.hasStarted && self.manager.position > 13 && self.manager.position < 16
        }
        XCTAssertTrue(plays)
        XCTAssertFalse(offered)
        XCTAssertFalse(server.requests(to: "/MediaSegments/film").isEmpty)
        // Whoever goes back to it is asked as always.
        manager.seek(to: 11.5)
        let isBack = await eventually { self.manager.currentSegment?.type == "Intro" }
        XCTAssertTrue(isBack)
        manager.stop()
        manager.preferences.segmentActions["Intro"] = .skip
        manager.play(item(leftAt: 17))
        let playsOn = await eventually(within: 40) {
            self.manager.player?.prepareWithoutView()
            return self.manager.hasStarted && self.manager.position > 12.5 && self.manager.position < 15.5
        }
        XCTAssertTrue(playsOn, "It was skipped")
    }

    /// The next one starts at its beginning, where there's no difference between a key frame and the place.
    func testWhatIsReadyFollowsByItself() async throws {
        for id in ["next", "song"] {
            var next = item(id, leftAt: 0)
            if id == "song" { next.type = "Audio" }
            manager.play([item(leftAt: 0), next])
            let plays = await eventually(within: 40) { self.manager.player?.prepareWithoutView(); return self.manager.hasStarted }
            XCTAssertTrue(plays)
            manager.getReady(for: next, opens: true, afterThis: true)
            let opened = await eventually(within: 15) { self.manager.isReady(for: next).open }
            XCTAssertTrue(opened, id)
            manager.seek(to: 28.5)
            let follows = await eventually(within: 40) {
                self.manager.player?.prepareWithoutView()
                return self.manager.openedID == id && self.manager.position > 0.5
            }
            XCTAssertTrue(follows, id)
            XCTAssertEqual(server.requests.filter { $0.path.contains("/\(id)/stream") }.count, 1, id)
            manager.stop()
        }
    }

    func testAFilmThatIsReadyStartsThereToo() async throws {
        for id in ["film", "kept"] {
            manager.getReady(for: item(id, leftAt: 17), opens: true)
            let opened = await eventually { self.manager.isReady(for: self.item(id, leftAt: 17)).open && self.server.requests.contains { $0.path.contains("\(id)/stream") } }
            XCTAssertTrue(opened, id)
            try await Task.sleep(for: .seconds(1))
            let first = await play(item(id, leftAt: 17), until: 10.2)
            XCTAssertLessThan(first, 15, id)
            XCTAssertGreaterThan(first, 9, id)
            if id == "film" { XCTAssertEqual(server.requests.filter { $0.path.contains("/stream") }.count, 1) }
            let place = await close()
            XCTAssertEqual(place, 17, accuracy: 0.01, id)
        }
    }

    /// They have mpv read from ten seconds further back when they're switched on after the film was opened, as a second track of them always is.
    func testSubtitlesDoNotStartItEvenEarlier() async throws {
        // Picked while the server is still being asked, or from the menu once the file's tracks are known.
        for (isOpen, text, second) in [(false, 2, 1), (true, 2, 1), (true, 1, nil)] as [(Bool, Int, Int?)] {
            let id = isOpen ? "texts" : "textspending"
            manager.play(item(id, leftAt: 27))
            // The menu needs the tracks, so open paused. For the earlier choice the server still has the answer.
            if isOpen { manager.pause() }
            let isTime = await eventually {
                if isOpen { return self.manager.openedID == id && self.manager.player?.subtitleTracks.count == 2 && self.manager.player?.isPaused == true }
                return !self.server.requests(to: "/Items/textspending/PlaybackInfo").isEmpty
            }
            XCTAssertTrue(isTime)
            XCTAssertNotEqual(manager.player?.state, .playing)
            XCTAssertFalse(manager.hasStarted)
            if !isOpen { XCTAssertNil(manager.openedID) }
            if let second { manager.selectSecondSubtitle(second) } else { manager.selectSubtitle(text) }
            if isOpen { manager.resume() } else { pendingSubtitles.release() }
            var first = Double.greatestFiniteMagnitude
            let plays = await eventually(within: 40) {
                guard self.manager.openedID == id, let player = self.manager.player, player.state == .playing, self.manager.position > 0 else { return false }
                first = min(first, self.manager.position)
                return self.manager.position > 27.5 && player.selectedSubtitle()?.mpvID == text && player.selectedSubtitle(for: .secondary)?.mpvID == second
            }
            XCTAssertTrue(plays, "It doesn't play")
            XCTAssertGreaterThan(first, 25, "\(isOpen), \(text)")
            manager.stop()
        }
    }

    /// The player was told of those as it opened the film. Being sent to the place once more would only have it read the same part again.
    func testUsualSubtitlesDoNotSendItThereTwice() async throws {
        // Then mpv's log has everything it's told.
        setenv("BLOOM_MPV_LOG", "1", 1)
        defer { unsetenv("BLOOM_MPV_LOG") }
        manager.play(item("textsbefore", leftAt: 0))
        let begins = await eventually { self.manager.openedID == "textsbefore" && self.manager.player?.state == .playing }
        XCTAssertTrue(begins)
        // The next films play in the same player, so nothing it's told about them is missed.
        let player = try XCTUnwrap(manager.player)
        player.logHandler = { [weak self] in self?.log.append($0.message) }
        // A second track is new to it, so with that one it has to be sent there again.
        for (id, second) in [("texts", nil), ("textstoo", 1)] as [(String, Int?)] {
            log = []
            manager.play(item(id, leftAt: 27))
            let asked = await eventually { !self.server.requests(to: "/Items/\(id)/PlaybackInfo").isEmpty }
            XCTAssertTrue(asked, id)
            if let second { manager.selectSecondSubtitle(second) }
            let plays = await eventually(within: 40) { self.manager.openedID == id && player.state == .playing && self.manager.position > 27.5 }
            XCTAssertTrue(plays, id)
            XCTAssertTrue(manager.player === player, id)
            XCTAssertEqual(player.selectedSubtitle()?.mpvID, 2, id)
            XCTAssertTrue(log.contains { $0.hasPrefix("Set property: sid") }, "mpv's log is missing")
            XCTAssertEqual(log.filter { $0.hasPrefix("Set property: time-pos") }.count, second == nil ? 0 : 1, id)
        }
    }

    /// Half a minute of silence with two subtitle tracks, as a Matroska file in two parts: what's in it, and the rest.
    private func texts() -> (head: Data, rest: Data) {
        func element(_ id: [UInt8], _ content: Data) -> Data { Data(id) + [0x01] + withUnsafeBytes(of: UInt64(content.count).bigEndian) { Data($0.dropFirst()) } + content }
        func number(_ id: [UInt8], _ value: UInt32) -> Data { element(id, withUnsafeBytes(of: value.bigEndian) { Data($0) }) }
        func track(_ index: UInt32, _ type: UInt32, _ codec: String, _ rest: Data = Data()) -> Data {
            element([0xAE], number([0xD7], index) + number([0x73, 0xC5], index) + number([0x83], type) + element([0x86], Data(codec.utf8)) + rest)
        }
        let sound = element([0xE1], element([0xB5], withUnsafeBytes(of: 8000.0.bitPattern.bigEndian) { Data($0) }) + number([0x9F], 1) + number([0x62, 0x64], 16))
        var clusters = Data()
        for second in 0 ..< 30 as Range<UInt32> {
            clusters += element([0x1F, 0x43, 0xB6, 0x75], number([0xE7], second * 1000) + element([0xA3], Data([0x81, 0, 0, 0x80]) + Data(count: 16000))
                + element([0xA0], element([0xA1], Data([0x83, 0, 0, 0x80]) + Data("Line \(second)".utf8)) + number([0x9B], 900)))
        }
        let about = element([0x15, 0x49, 0xA9, 0x66], number([0x2A, 0xD7, 0xB1], 1_000_000) + element([0x44, 0x89], withUnsafeBytes(of: 30000.0.bitPattern.bigEndian) { Data($0) }))
        let tracks = element([0x16, 0x54, 0xAE, 0x6B], track(1, 2, "A_PCM/INT/LIT", sound) + track(2, 17, "S_TEXT/UTF8") + track(3, 17, "S_TEXT/UTF8"))
        let all = element([0x1A, 0x45, 0xDF, 0xA3], element([0x42, 0x82], Data("matroska".utf8))) + element([0x18, 0x53, 0x80, 0x67], about + tracks + clusters)
        return (all.dropLast(clusters.count), clusters)
    }

    private func film(keyFrameEvery frames: Int) async throws -> Data {
        if let made = Self.made[frames] { return made }
        let url = FileManager.default.temporaryDirectory.appending(path: "film-\(UUID().uuidString).mp4")
        defer { try? FileManager.default.removeItem(at: url) }
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 160, AVVideoHeightKey: 90,
                                                                           AVVideoCompressionPropertiesKey: [AVVideoMaxKeyFrameIntervalKey: frames, AVVideoAllowFrameReorderingKey: false]])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: 160, kCVPixelBufferHeightKey as String: 90])
        // Its index comes first, so that it takes one request.
        writer.shouldOptimizeForNetworkUse = true
        writer.add(input)
        XCTAssertTrue(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        var made: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, try XCTUnwrap(adaptor.pixelBufferPool), &made)
        let buffer = try XCTUnwrap(made)
        CIContext().render(CIImage(color: .gray).cropped(to: CGRect(x: 0, y: 0, width: 160, height: 90)), to: buffer)
        for frame in 0 ..< 300 {
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
            adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 10))
        }
        input.markAsFinished()
        await writer.finishWriting()
        let film = try Data(contentsOf: url)
        Self.made[frames] = film
        return film
    }

    /// Same 10-second key frames as `film(keyFrameEvery: 100)`, with enough bytes in the opening ten seconds that the 10s key frame sits well past 64 KB on every encoder.
    private func largeFilm() async throws -> Data {
        if let made = Self.madeLarge { return made }
        let url = FileManager.default.temporaryDirectory.appending(path: "film-large-\(UUID().uuidString).mp4")
        defer { try? FileManager.default.removeItem(at: url) }
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 640, AVVideoHeightKey: 360,
            AVVideoCompressionPropertiesKey: [AVVideoMaxKeyFrameIntervalKey: 100, AVVideoAllowFrameReorderingKey: false, AVVideoAverageBitRateKey: 2_000_000],
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelBufferPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: 640, kCVPixelBufferHeightKey as String: 360,
        ])
        writer.shouldOptimizeForNetworkUse = true
        writer.add(input)
        XCTAssertTrue(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        var state: UInt64 = 0x1234_5678_9ABC_DEF0
        var grayBuffer: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, try XCTUnwrap(adaptor.pixelBufferPool), &grayBuffer)
        let gray = try XCTUnwrap(grayBuffer)
        CIContext().render(CIImage(color: .gray).cropped(to: CGRect(x: 0, y: 0, width: 640, height: 360)), to: gray)
        for frame in 0 ..< 300 {
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
            let chosen: CVPixelBuffer
            if frame < 100, frame % 5 == 0 {
                var noiseBuffer: CVPixelBuffer?
                CVPixelBufferPoolCreatePixelBuffer(nil, try XCTUnwrap(adaptor.pixelBufferPool), &noiseBuffer)
                let noisy = try XCTUnwrap(noiseBuffer)
                CVPixelBufferLockBaseAddress(noisy, [])
                if let base = CVPixelBufferGetBaseAddress(noisy) {
                    let count = CVPixelBufferGetBytesPerRow(noisy) * CVPixelBufferGetHeight(noisy)
                    let bytes = base.assumingMemoryBound(to: UInt8.self)
                    for i in stride(from: 0, to: count, by: 4) {
                        state = state &* 6364136223846793005 &+ 1
                        let v = UInt8(truncatingIfNeeded: state >> 56)
                        bytes[i] = v; bytes[i + 1] = v ^ 0x5A; bytes[i + 2] = v ^ 0xA5; bytes[i + 3] = 255
                    }
                }
                CVPixelBufferUnlockBaseAddress(noisy, [])
                chosen = noisy
            } else {
                chosen = gray
            }
            adaptor.append(chosen, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 10))
        }
        input.markAsFinished()
        await writer.finishWriting()
        let data = try Data(contentsOf: url)
        Self.madeLarge = data
        return data
    }
}
