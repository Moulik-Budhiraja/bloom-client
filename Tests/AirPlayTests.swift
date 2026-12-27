import AVFoundation
import XCTest
@testable import Bloom

/// What happens when a receiver takes the picture. There's none here, so the player only says that one has it.
@MainActor
final class AirPlayTests: XCTestCase {
    /// As with a real one, that ends as soon as there's nothing to show.
    private final class Receiver: AVPlayer {
        private let lock = NSLock()
        nonisolated(unsafe) private var isChosen = false, isShowing = false
        nonisolated override var isExternalPlaybackActive: Bool { lock.withLock { isShowing } }

        var willPlay: (() -> Void)?
        private(set) var starts = 0
        override func play() {
            MainActor.assumeIsolated {
                starts += 1
                if isExternalPlaybackActive { willPlay?() }
            }
            super.play()
        }

        // Keep the opening seek outstanding until the receiver has been chosen.
        nonisolated(unsafe) private var holdsNextSeek = false, reserved = false
        nonisolated(unsafe) private var frame: CMTime?
        nonisolated(unsafe) private var finishSeek: (@Sendable () -> Void)?
        nonisolated override func currentTime() -> CMTime {
            if let time = lock.withLock({ frame }) { return time }
            return super.currentTime()
        }
        func holdNextSeek(reporting time: CMTime? = nil) { lock.withLock { holdsNextSeek = true; frame = time } }
        var hasHeldSeek: Bool { lock.withLock { finishSeek != nil } }
        func releaseSeek() {
            let finish = lock.withLock {
                holdsNextSeek = false
                reserved = false
                frame = nil
                defer { finishSeek = nil }
                return finishSeek
            }
            finish?()
        }
        nonisolated override func seek(to time: CMTime, toleranceBefore: CMTime, toleranceAfter: CMTime,
                                       completionHandler: @escaping @Sendable (Bool) -> Void) {
            // A handoff seek that was already underway must finish normally.
            let hold = lock.withLock {
                guard holdsNextSeek, !reserved else { return false }
                reserved = true
                return true
            }
            super.seek(to: time, toleranceBefore: toleranceBefore, toleranceAfter: toleranceAfter) { [weak self] finished in
                guard hold, let self else { return completionHandler(finished) }
                let held = self.lock.withLock {
                    guard self.holdsNextSeek else { return false }
                    self.holdsNextSeek = false
                    self.finishSeek = { completionHandler(finished) }
                    return true
                }
                if !held { completionHandler(finished) }
            }
        }

        func choose(_ on: Bool) { isChosen = on; update() }
        /// The route can disappear before its observer gets a turn.
        func disconnectBeforeNotification() {
            isChosen = false
            lock.withLock { isShowing = false }
        }
        override func replaceCurrentItem(with item: AVPlayerItem?) {
            super.replaceCurrentItem(with: item)
            MainActor.assumeIsolated { update() }
        }
        private func update() {
            let shows = isChosen && currentItem != nil
            guard shows != isExternalPlaybackActive else { return }
            willChangeValue(for: \.isExternalPlaybackActive)
            lock.withLock { isShowing = shows }
            didChangeValue(for: \.isExternalPlaybackActive)
        }

        /// What it plays, or would.
        var film: String? { (currentItem?.asset as? AVURLAsset)?.url.pathComponents.first { $0.hasPrefix("film-") } }
    }

    /// What the server has nothing to play for, and how long it thinks about the rest.
    private final class Refused: @unchecked Sendable {
        private let lock = NSLock()
        private var held: Set<String> = [], isForReceiver = false, seconds = 0.0
        private var release: DispatchSemaphore?
        var gate: DispatchSemaphore? { get { lock.withLock { release } } set { lock.withLock { release = newValue } } }
        var ids: Set<String> { get { lock.withLock { held } } set { lock.withLock { held = newValue } } }
        /// Whether that's only so for a receiver.
        var onlyThere: Bool { get { lock.withLock { isForReceiver } } set { lock.withLock { isForReceiver = newValue } } }
        var wait: Double { get { lock.withLock { seconds } } set { lock.withLock { seconds = newValue } } }
    }

    private var manager: PlaybackManager!
    private var receiver: Receiver!
    private var holdPause: (() async -> Void)?
    private var server: FakeServer!
    private let refused = Refused()

    override func setUp() async throws {
        // The player here makes do with silence.
        let film = try await TestFilm.data(startsWithIndex: true), sound = silence(seconds: 40), refused = refused
        server = try FakeServer { request in
            guard let id = request.path.split(separator: "/").map(String.init).first(where: { $0.hasPrefix("film-") }) else { return request.path == "/GetUtcTime" ? .status(500) : .json("{}") }
            if request.path.hasSuffix("/PlaybackInfo") {
                // The player here takes any kind of file, and a receiver only some.
                let isForReceiver = ((request.json["DeviceProfile"] as? [String: Any])?["DirectPlayProfiles"] as? [[String: Any]])?.first?["Container"] != nil
                if refused.ids.contains(id), isForReceiver || !refused.onlyThere { return .json("{}") }
                if let gate = refused.gate { _ = gate.wait(timeout: .now() + 10) }
                // That's what it says when it's asked for the file of another film.
                if let file = request.json["MediaSourceId"] as? String, file != id { return .json(#"{"MediaSources":[],"ErrorCode":"NoCompatibleStream"}"#) }
                return .late(#"{"MediaSources":[{"Id":"\#(id)","Container":"mp4","RunTimeTicks":400000000,"SupportsDirectPlay":true,"MediaStreams":[]}],"PlaySessionId":"s"}"#, seconds: refused.wait)
            }
            if request.path.contains("/stream") { return request.query["ApiKey"] == nil ? .data(sound) : .part(film) }
            return .status(404)
        }
        let defaults = UserDefaults(suiteName: "tests")!
        defaults.removePersistentDomain(forName: "tests")
        let preferences = Preferences(defaults: defaults)
        preferences.muted = true
        preferences.resumeRewind = 0
        receiver = Receiver()
        receiver.isMuted = true
        let airPlay = AirPlayEngine(player: receiver) { [weak self] local in
            await local.waitForPendingUpdates()
            await self?.holdPause?()
        }
        manager = PlaybackManager(preferences: preferences, airPlay: airPlay)
        receiver.willPlay = { [weak manager] in
            XCTAssertTrue(manager?.player?.isPaused ?? true, "Pause local playback before starting the receiver")
        }
        manager.use(JellyfinClient(base: server.url, token: "t", userID: "user", version: "12.4.0"))
    }

    override func tearDown() async throws {
        manager?.stop()
        manager = nil
        receiver = nil
        server = nil
    }

    private func item(_ id: String, at place: Double = 0) -> Item {
        var item = Item(id: id, name: id, type: "Movie")
        item.runTimeTicks = 400_000_000
        if place > 0 { item.userData = UserData(playbackPositionTicks: Int64(place * ticksPerSecond)) }
        return item
    }

    private func plays(_ id: String, past place: Double = 0.3, line: UInt = #line) async {
        let does = await eventually { !self.manager.airPlay.isActive && self.manager.openedID == id && self.manager.item?.id == id && !self.manager.isPreparing && !self.manager.isPaused && self.manager.position > place }
        XCTAssertTrue(does, "\(id) should play here: \(manager.error ?? "no error")", line: line)
    }

    private func isShown(_ id: String, past place: Double = 0.3, line: UInt = #line) async {
        let does = await eventually { self.manager.airPlay.isActive && self.receiver.film == id && self.manager.item?.id == id && !self.manager.isPreparing && self.receiver.timeControlStatus == .playing && self.manager.position > place }
        XCTAssertTrue(does, "\(id) should play on the receiver: \(manager.error ?? "no error"), \(receiver.film ?? "nothing") at \(manager.position)", line: line)
        XCTAssertEqual(manager.player?.isPaused ?? true, true, "Only one of them plays", line: line)
        XCTAssertFalse(manager.isPaused, line: line)
    }

    /// As when somebody opens the menu and picks one.
    private func choose() async {
        manager.airPlay.prepare()
        let isReady = await eventually { self.receiver.currentItem?.status == .readyToPlay }
        XCTAssertTrue(isReady, receiver.currentItem?.error?.localizedDescription ?? "Nothing to show")
        receiver.choose(true)
    }

    private func fails(_ id: String, line: UInt = #line) async {
        let does = await eventually { self.manager.item?.id == id && self.manager.error != nil }
        XCTAssertTrue(does, "\(id) can't be opened", line: line)
    }

    func testAReceiverTakesTheFilmAndGivesItBack() async throws {
        manager.play([item("film-a", at: 10)])
        await plays("film-a", past: 10.5)
        await choose()
        await isShown("film-a", past: 11)
        XCTAssertLessThan(manager.position, 20)
        manager.seek(to: 25)
        await isShown("film-a", past: 25.3)
        receiver.choose(false)
        await plays("film-a", past: 25.5)
        XCTAssertLessThan(manager.position, 35)
    }

    func testReturningBeforeTheLocalPauseIsConfirmedKeepsTheReceiverQuiet() async throws {
        var release: CheckedContinuation<Void, Never>?
        var returned = false
        holdPause = {
            await withCheckedContinuation { release = $0 }
            returned = true
        }
        manager.play([item("film-a")])
        await plays("film-a")
        await choose()
        let waiting = await eventually { release != nil }
        XCTAssertTrue(waiting)
        manager.setSpeed(1.5)
        manager.pause()
        XCTAssertTrue(manager.isPaused)
        manager.resume()
        XCTAssertFalse(manager.isPaused)
        XCTAssertEqual(receiver.rate, 0)
        XCTAssertEqual(receiver.starts, 0)

        receiver.choose(false)
        await plays("film-a")
        release?.resume()
        let finished = await eventually { returned }
        XCTAssertTrue(finished)
        XCTAssertEqual(receiver.starts, 0)
        XCTAssertTrue(manager.player?.isPaused == false)
    }

    func testTheRouteCanDisappearJustAsTheLocalPauseIsConfirmed() async throws {
        holdPause = { [weak receiver] in receiver?.disconnectBeforeNotification() }
        manager.play([item("film-a")])
        await plays("film-a")
        await choose()
        let gone = await eventually { !self.receiver.isExternalPlaybackActive }
        XCTAssertTrue(gone)
        XCTAssertEqual(receiver.starts, 0)
        await plays("film-a")
    }

    func testSeekingWhileTheReceiverChangesFilmsOnlyMovesTheNewFilm() async throws {
        manager.play([item("film-a"), item("film-b")])
        await plays("film-a")
        await choose()
        await isShown("film-a")
        refused.wait = 1
        manager.next()
        let changing = await eventually { self.manager.item?.id == "film-b" && self.manager.isPreparing }
        XCTAssertTrue(changing)
        XCTAssertEqual(manager.stored, 0, "The receiver still holds the first film")
        manager.seek(to: 25)
        XCTAssertEqual(manager.position, 25)
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertEqual(receiver.film, "film-a")
        XCTAssertEqual(receiver.timeControlStatus, .paused)
        XCTAssertLessThan(receiver.currentTime().seconds, 10)
        await isShown("film-b", past: 25.3)
        XCTAssertLessThan(receiver.currentTime().seconds, 32)
    }

    /// Trying again and whatever comes next stay on the receiver. Until then nothing plays at all, least of all what was on before.
    func testAFilmThatCannotBeOpenedKeepsTheReceiver() async throws {
        manager.play([item("film-a"), item("film-b"), item("film-c")])
        await plays("film-a")
        await choose()
        await isShown("film-a")
        refused.ids = ["film-b"]
        manager.next()
        await fails("film-b")
        try await Task.sleep(for: .seconds(1))
        XCTAssertTrue(manager.airPlay.isActive)
        XCTAssertEqual(receiver.timeControlStatus, .paused)
        manager.resume()
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(receiver.timeControlStatus, .paused)
        XCTAssertNotEqual(manager.player?.state, .playing)
        refused.ids = []
        manager.reload()
        await isShown("film-b")
        XCTAssertNil(manager.error)
        // And the next one after another failure.
        refused.ids = ["film-a"]
        manager.jump(to: manager.queue[0])
        await fails("film-a")
        manager.next()
        await isShown("film-b")
    }

    /// The player here still has the one from before, which nobody wants to hear by then.
    func testTheLastFilmStaysQuietOnceTheReceiverIsGone() async throws {
        manager.play([item("film-a"), item("film-b", at: 15)])
        await plays("film-a")
        await choose()
        await isShown("film-a")
        refused.ids = ["film-b"]
        manager.next()
        await fails("film-b")
        receiver.choose(false)
        let isGone = await eventually { !self.manager.airPlay.isActive }
        XCTAssertTrue(isGone)
        refused.ids = []
        // The next film can open in less than a frame. Keep it on the server until we've checked the old one.
        let gate = DispatchSemaphore(value: 0)
        refused.gate = gate
        let count = server.requests(to: "/Items/film-b/PlaybackInfo").count
        manager.resume()
        let asked = await eventually { self.server.requests(to: "/Items/film-b/PlaybackInfo").count > count }
        XCTAssertTrue(asked)
        await manager.player?.waitForPendingUpdates()
        XCTAssertNil(manager.openedID)
        XCTAssertNotEqual(manager.player?.state, .playing, "That's the last one")
        refused.gate = nil
        gate.signal()
        await plays("film-b", past: 15.3)
    }

    /// Its place was shown and never reached, and must not be lost for that.
    func testAReceiverChosenAfterAFailureBeginsAtTheRightPlace() async throws {
        refused.ids = ["film-a"]
        manager.play([item("film-a", at: 20)])
        await fails("film-a")
        refused.ids = []
        await choose()
        await isShown("film-a", past: 20.3)
        XCTAssertNil(manager.error)
        XCTAssertNotNil(manager.source)
        let reports = await eventually { !self.server.requests(to: "/Sessions/Playing").isEmpty }
        XCTAssertTrue(reports)
        let places = server.requests.filter { $0.path.hasPrefix("/Sessions/Playing") }.compactMap { ($0.json["PositionTicks"] as? NSNumber).map { $0.doubleValue / ticksPerSecond } }
        XCTAssertGreaterThan(places.min() ?? 0, 19.5, "\(places)")
    }

    /// The player here was stopped when the other one failed, although it's the first film's once more.
    func testAFilmGoesOnHereAfterAnotherOneFailed() async throws {
        manager.play([item("film-a", at: 10), item("film-b")])
        await plays("film-a", past: 10.3)
        await choose()
        await isShown("film-a", past: 10.5)
        refused.ids = ["film-b"]
        manager.next()
        await fails("film-b")
        manager.jump(to: manager.queue[0])
        await isShown("film-a")
        manager.seek(to: 25)
        await isShown("film-a", past: 25.3)
        manager.pause()
        receiver.choose(false)
        let isHere = await eventually { !self.manager.airPlay.isActive && !self.manager.isPreparing && self.manager.openedID == "film-a" }
        XCTAssertTrue(isHere)
        XCTAssertTrue(manager.isPaused)
        manager.resume()
        await plays("film-a", past: 25.3)
        XCTAssertLessThan(manager.position, 32)
    }

    /// What can't be opened again on the receiver goes on where that was, and not where it took over.
    func testAFilmThatFailedOnTheReceiverGoesOnFromThere() async throws {
        manager.play([item("film-a", at: 5), item("film-b")])
        await plays("film-a", past: 5.3)
        await choose()
        await isShown("film-a", past: 5.5)
        manager.seek(to: 25)
        await isShown("film-a", past: 25.3)
        refused.ids = ["film-a"]
        manager.reload()
        await fails("film-a")
        receiver.choose(false)
        let isGone = await eventually { !self.manager.airPlay.isActive }
        XCTAssertTrue(isGone)
        refused.ids = []
        manager.resume()
        await plays("film-a", past: 25.3)
        XCTAssertLessThan(manager.position, 32)
        // Reusing the receiver's existing item must still advance at the end.
        receiver.choose(true)
        await isShown("film-a", past: 25.3)
        NotificationCenter.default.post(name: AVPlayerItem.didPlayToEndTimeNotification, object: try XCTUnwrap(receiver.currentItem))
        await isShown("film-b")
    }

    /// Opening the menu gets the film ready, and that takes a moment. It can be picked before that's done, or once something else is on.
    func testAReceiverChosenEarlyOrLateShowsWhatIsOn() async throws {
        manager.play([item("film-a", at: 10), item("film-b", at: 15)])
        await plays("film-a", past: 10.3)
        refused.wait = 1
        manager.airPlay.prepare()
        receiver.choose(true)
        XCTAssertFalse(manager.airPlay.isActive)
        await isShown("film-a", past: 10.5)
        XCTAssertLessThan(manager.position, 20)
        receiver.choose(false)
        await plays("film-a", past: 10.5)
        refused.wait = 0
        await choose()
        await isShown("film-a", past: 10.5)
        receiver.choose(false)
        await plays("film-a", past: 10.5)
        // The receiver would still get the last one.
        XCTAssertEqual(receiver.film, "film-a")
        manager.next()
        await plays("film-b", past: 15.3)
        receiver.choose(true)
        await isShown("film-b", past: 15.5)
        XCTAssertLessThan(manager.position, 25)
    }

    /// The player for the receiver can still have a copy from before, which begins right away. What the menu gets ready doesn't stop it then.
    func testWhatTheMenuGetsReadyDoesNotPauseTheReceiver() async throws {
        manager.play([item("film-a"), item("film-b", at: 15)])
        await plays("film-a")
        await choose()
        await isShown("film-a")
        manager.next()
        await isShown("film-b", past: 15.3)
        receiver.choose(false)
        await plays("film-b", past: 15.5)
        refused.wait = 1
        let asked = server.requests(to: "/Items/film-b/PlaybackInfo").count
        manager.airPlay.prepare()
        let asks = await eventually { self.server.requests(to: "/Items/film-b/PlaybackInfo").count == asked + 1 }
        XCTAssertTrue(asks)
        receiver.choose(true)
        await isShown("film-b", past: 15.5)
        try await Task.sleep(for: .seconds(2))
        await isShown("film-b", past: 17)
    }

    /// While it's tried again it's about to play, and pressing play in the meantime changes nothing about that.
    func testPlayWhileAFilmIsTriedAgainOnTheReceiver() async throws {
        manager.play([item("film-a", at: 10)])
        await plays("film-a", past: 10.3)
        await choose()
        await isShown("film-a", past: 10.5)
        refused.ids = ["film-a"]
        manager.reload()
        await fails("film-a")
        XCTAssertTrue(manager.isPaused)
        refused.ids = []
        refused.wait = 1
        manager.tryAgain()
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertTrue(manager.isPreparing)
        XCTAssertFalse(manager.isPaused)
        manager.resume()
        await isShown("film-a", past: 10.5)
        XCTAssertLessThan(manager.position, 20)
    }

    /// Not everything that plays here can be shown there.
    func testAFilmThatOnlyPlaysHere() async throws {
        refused.onlyThere = true
        refused.ids = ["film-b"]
        manager.play([item("film-a"), item("film-b", at: 15)])
        await plays("film-a")
        await choose()
        await isShown("film-a")
        manager.next()
        await fails("film-b")
        receiver.choose(false)
        let isGone = await eventually { !self.manager.airPlay.isActive }
        XCTAssertTrue(isGone)
        manager.tryAgain()
        await plays("film-b", past: 15.3)
        XCTAssertNil(manager.error)
        // Opening the menu again asks once more, as the server may have thought better of it.
        manager.airPlay.prepare()
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertNotEqual(receiver.film, "film-b")
        refused.ids = []
        manager.airPlay.prepare()
        let isReady = await eventually { self.receiver.film == "film-b" && self.receiver.currentItem?.status == .readyToPlay }
        XCTAssertTrue(isReady)
        receiver.choose(true)
        await isShown("film-b", past: 15.5)
    }

    private func tell(_ type: String, _ data: String) { manager.sync.handle(.init(type: "SyncPlayGroupUpdate", data: Data(#"{"GroupId":"g","Type":"\#(type)","Data":\#(data)}"#.utf8))) }

    private func open(_ index: Int, _ time: Int, _ reason: String) {
        tell("PlayQueue", #"{"Reason":"\#(reason)","LastUpdate":"2026-01-01T00:00:0\#(time)Z","Playlist":[{"ItemId":"film-a","PlaylistItemId":"p-a"},{"ItemId":"film-b","PlaylistItemId":"p-b"}],"PlayingItemIndex":\#(index),"StartPositionTicks":0}"#)
    }

    private func startGroup() async {
        tell("GroupJoined", #"{"GroupName":"Friday","Participants":["a","b"]}"#)
        open(0, 0, "NewPlaylist")
        let opened = await eventually { self.manager.openedID == "film-a" && !self.manager.isPreparing }
        XCTAssertTrue(opened)
        manager.applyPlay()
        await plays("film-a")
    }

    func testTheGroupWaitsForTheReceiverToFinishSeeking() async throws {
        tell("GroupJoined", #"{"GroupName":"Friday","Participants":["a","b"]}"#)
        open(0, 0, "NewPlaylist")
        let started = await eventually { !self.server.requests(to: "/SyncPlay/Ready").isEmpty }
        guard started else { return XCTFail("The group did not open the first film") }
        manager.applyPlay()
        await plays("film-a")
        await choose()
        await isShown("film-a")
        let before = server.requests(to: "/SyncPlay/Ready").count
        receiver.holdNextSeek()
        defer { receiver.releaseSeek() }
        manager.sync.handle(.init(type: "SyncPlayCommand", data: Data(#"{"GroupId":"g","PlaylistItemId":"p-a","Command":"Seek","PositionTicks":150000000}"#.utf8)))
        let held = await eventually { self.receiver.hasHeldSeek }
        guard held else { return XCTFail("The receiver did not hold the seek") }
        manager.sync.check()
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(server.requests(to: "/SyncPlay/Ready").count, before)
        receiver.releaseSeek()
        let reported = await eventually { self.server.requests(to: "/SyncPlay/Ready").count > before }
        XCTAssertTrue(reported)
        let ready = server.requests(to: "/SyncPlay/Ready")
        XCTAssertEqual(ready.count, before + 1)
        let ticks = ready.last?.json["PositionTicks"] as? NSNumber
        XCTAssertEqual((ticks?.doubleValue ?? 0) / ticksPerSecond, 15, accuracy: 0.3)
        XCTAssertTrue(manager.isPaused)
    }

    func testReturningToTheSameFilmUsesTheReceiverFrameBetweenTimeUpdates() async throws {
        await startGroup()
        await choose()
        await isShown("film-a")
        manager.applyPause()
        let label = manager.position
        receiver.holdNextSeek(reporting: CMTime(seconds: label + 0.4, preferredTimescale: 600))
        defer { receiver.releaseSeek() }
        await manager.replaceQueue([item("film-a")], at: 0, position: label, paused: true)
        let held = await eventually { self.receiver.hasHeldSeek }
        XCTAssertTrue(held)
    }

    func testAPausedGroupPicksTheReceiverDuringItsOpeningSeek() async throws {
        await startGroup()
        manager.applyPause()
        let paused = await eventually { self.manager.isPaused && self.manager.position > 0 }
        XCTAssertTrue(paused)
        let place = manager.resumePlace
        receiver.holdNextSeek()
        defer { receiver.releaseSeek() }
        manager.airPlay.prepare()
        let held = await eventually { self.receiver.hasHeldSeek }
        guard held else { return XCTFail("The receiver did not hold the opening seek") }
        XCTAssertFalse(manager.airPlay.isActive)
        receiver.defaultRate = 1.5
        receiver.choose(true)
        let opening = await eventually { self.manager.airPlay.isActive }
        XCTAssertTrue(opening)
        XCTAssertTrue(receiver.hasHeldSeek)
        XCTAssertTrue(manager.isPaused)
        XCTAssertEqual(receiver.defaultRate, Float(manager.effectiveSpeed))

        receiver.releaseSeek()
        let arrived = await eventually {
            self.receiver.starts > 0 || self.receiver.currentItem?.status == .readyToPlay && abs(self.receiver.currentTime().seconds - place) < 0.3
        }
        XCTAssertTrue(arrived)
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(receiver.starts, 0)
        XCTAssertTrue(manager.isPaused)
        XCTAssertEqual(receiver.rate, 0)
        manager.applyPlay()
        await isShown("film-a", past: place)
    }

    func testAPausedGroupPicksAReceiverHoldingThePreviousFilm() async throws {
        await startGroup()
        manager.airPlay.prepare()
        let prepared = await eventually { self.receiver.currentItem?.status == .readyToPlay }
        XCTAssertTrue(prepared)
        open(1, 1, "NextItem")
        let paused = await eventually {
            self.manager.openedID == "film-b" && !self.manager.isPreparing && self.manager.isPaused
        }
        XCTAssertTrue(paused)
        XCTAssertEqual(receiver.film, "film-a")
        let gate = DispatchSemaphore(value: 0)
        refused.gate = gate
        defer { gate.signal(); gate.signal() }
        let asked = server.requests(to: "/Items/film-b/PlaybackInfo").count
        receiver.defaultRate = 1.5
        receiver.choose(true)
        let lookingUp = await eventually { self.server.requests(to: "/Items/film-b/PlaybackInfo").count > asked }
        XCTAssertTrue(lookingUp)
        XCTAssertTrue(manager.isPaused)
        XCTAssertEqual(receiver.defaultRate, Float(manager.effectiveSpeed))
        gate.signal()
        let waiting = await eventually { self.server.requests(to: "/Items/film-b/PlaybackInfo").count >= asked + 2 }
        XCTAssertTrue(waiting)
        XCTAssertTrue(manager.isPaused)
        XCTAssertEqual(receiver.starts, 0)

        refused.gate = nil
        gate.signal()
        let opened = await eventually { self.receiver.film == "film-b" && !self.manager.isPreparing }
        XCTAssertTrue(opened, manager.error ?? "Could not open the new film")
        XCTAssertTrue(manager.isPaused)
        XCTAssertEqual(receiver.starts, 0)
        XCTAssertEqual(receiver.rate, 0)
        manager.sync.handle(.init(type: "SyncPlayCommand", data: Data(#"{"GroupId":"g","PlaylistItemId":"p-b","Command":"Unpause","PositionTicks":0}"#.utf8)))
        await isShown("film-b")
    }

    /// The others didn't wait for it.
    func testTryingAgainGoesToWhereTheGroupIs() async throws {
        await startGroup()
        let since = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down))
        manager.sync.handle(.init(type: "SyncPlayCommand", data: Data(#"{"GroupId":"g","PlaylistItemId":"p-a","When":"\#(ISO8601DateFormatter().string(from: since))","PositionTicks":100000000,"Command":"Unpause"}"#.utf8)))
        await plays("film-a", past: 10.3)
        refused.ids = ["film-a"]
        manager.reload()
        await fails("film-a")
        // The previous player may still be running after the failed reload. Only the group clock should advance.
        manager.applyPause()
        let paused = await eventually { self.manager.isPaused }
        XCTAssertTrue(paused)
        try await Task.sleep(for: .seconds(3))
        refused.ids = []
        let expected = 10 + Date().timeIntervalSince(since)
        manager.tryAgain()
        let isBack = await eventually { !self.manager.isPreparing && !self.manager.isPaused && self.manager.error == nil && abs(self.manager.position - 10 - Date().timeIntervalSince(since)) < 1.5 }
        XCTAssertTrue(isBack, "\(manager.position) after \(Date().timeIntervalSince(since)) s")
        let start = try XCTUnwrap(server.requests(to: "/Items/film-a/PlaybackInfo").last?.json["StartTimeTicks"] as? NSNumber)
        XCTAssertGreaterThanOrEqual(start.doubleValue / ticksPerSecond, expected - 0.1)
    }

    /// It's shown right away, but the file that's known by then is still the last one's.
    func testAGroupIsAskedForTheFilmTheReceiverBeganWith() async throws {
        await startGroup()
        await choose()
        await isShown("film-a")
        open(1, 1, "NextItem")
        let isThere = await eventually { self.receiver.film == "film-b" && self.manager.item?.id == "film-b" && !self.manager.isPreparing }
        XCTAssertTrue(isThere)
        manager.applyPlay()
        await isShown("film-b")
        manager.play(item("film-a"))
        let asks = await eventually { !self.server.requests(to: "/SyncPlay/SetNewQueue").isEmpty }
        XCTAssertTrue(asks)
        open(0, 2, "NewPlaylist")
        let isOpen = await eventually { self.receiver.film == "film-a" && self.manager.item?.id == "film-a" && !self.manager.isPreparing }
        XCTAssertTrue(isOpen, manager.error ?? "no error")
        manager.applyPlay()
        await isShown("film-a")
    }

    /// What's open here is then what comes next, and still has to be opened on the receiver.
    func testAGroupGoesBackToTheFilmTheReceiverBeganWith() async throws {
        await startGroup()
        await choose()
        await isShown("film-a")
        for (time, index, id, reason) in [(1, 1, "film-b", "NextItem"), (2, 0, "film-a", "PreviousItem")] {
            open(index, time, reason)
            let isThere = await eventually { self.receiver.film == id && self.manager.item?.id == id && !self.manager.isPreparing }
            XCTAssertTrue(isThere, "\(id): \(manager.error ?? "no error")")
            manager.applyPlay()
            await isShown(id)
        }
        XCTAssertNil(manager.error)
    }
}
