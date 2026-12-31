import AVFoundation
import XCTest
@testable import Bloom

/// What happens when a receiver takes the picture. There's none here, so the player only says that one has it.
@MainActor
final class AirPlayTests: XCTestCase {
    /// As with a real one, that ends as soon as there's nothing to show.
    final class Receiver: AVPlayer {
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
        private var held: Set<String> = [], isForReceiver = false, seconds = 0.0, waiting: [String: FakeServer.Hold] = [:]
        private var release: DispatchSemaphore?
        var gate: DispatchSemaphore? { get { lock.withLock { release } } set { lock.withLock { release = newValue } } }
        var ids: Set<String> { get { lock.withLock { held } } set { lock.withLock { held = newValue } } }
        /// Whether that's only so for a receiver.
        var onlyThere: Bool { get { lock.withLock { isForReceiver } } set { lock.withLock { isForReceiver = newValue } } }
        var wait: Double { get { lock.withLock { seconds } } set { lock.withLock { seconds = newValue } } }
        /// Answers that the test lets go of, by what they're about.
        var holds: [String: FakeServer.Hold] { get { lock.withLock { waiting } } set { lock.withLock { waiting = newValue } } }
        /// Whether a channel is shown on this device without taking a tuner.
        var needsNone: Bool { get { lock.withLock { isFree } } set { lock.withLock { isFree = newValue } } }
        private var isFree = false
        /// What the server has taken back, at whichever address. One that refuses or says nothing takes nothing.
        var takenBack: [String] { lock.withLock { closed } }
        func takeBack(_ tuner: String) { lock.withLock { closed.append(tuner) } }
        private var closed: [String] = []
        private var names: [String]?
        /// The tuners given out since each gets a name of its own. Until then the name only says who it's for.
        var tuners: [String] { lock.withLock { names ?? [] } }
        func nameTuners() { lock.withLock { names = [] } }
        func tuner(_ place: String) -> String {
            lock.withLock {
                guard let all = names else { return place }
                let name = "\(place)\(all.filter { $0.hasPrefix(place) }.count + 1)"
                names = all + [name]
                return name
            }
        }
    }

    private var manager: PlaybackManager!
    private var receiver: Receiver!
    private var holdPause: (() async -> Void)?
    private var server: FakeServer!
    private let refused = Refused()
    /// What the server says, at whichever address.
    private var answer: (@Sendable (FakeServer.Request) -> FakeServer.Reply)!

    override func setUp() async throws {
        // The player here makes do with silence.
        let film = try await TestFilm.data(startsWithIndex: true), sound = silence(seconds: 40), refused = refused
        let answer: @Sendable (FakeServer.Request) -> FakeServer.Reply = { request in
            if request.path == "/System/Info/Public" { return .json(#"{"Id":"server","Version":"12.4.0"}"#) }
            if request.path == "/Shows/show/Episodes" {
                let reply = refused.ids.contains("server") ? FakeServer.Reply.gone : refused.ids.contains("show") ? .status(502) : .json(#"{"Items":[{"Id":"film-b","Name":"film-b","Type":"Episode","RunTimeTicks":400000000}]}"#)
                return refused.holds["show"].map { FakeServer.Reply.held(reply, by: $0) } ?? reply
            }
            if request.path == "/LiveStreams/Close", let live = request.query["liveStreamId"] { refused.takeBack(live) }
            if request.path == "/LiveStreams/Close", let live = request.query["liveStreamId"], let hold = refused.holds[live] { return .held(.json("{}"), by: hold) }
            guard let id = request.path.split(separator: "/").map(String.init).first(where: { $0.hasPrefix("film-") }) else { return request.path == "/GetUtcTime" ? .status(500) : .json("{}") }
            if request.path.hasSuffix("/PlaybackInfo") {
                // The player here takes any kind of file, and a receiver only some.
                let isForReceiver = ((request.json["DeviceProfile"] as? [String: Any])?["DirectPlayProfiles"] as? [[String: Any]])?.first?["Container"] != nil
                if refused.ids.contains("offline") { return .gone }
                if refused.ids.contains(id), isForReceiver || !refused.onlyThere { return .json("{}") }
                if let gate = refused.gate { _ = gate.wait(timeout: .now() + 10) }
                // That's what it says when it's asked for the file of another film.
                if let file = request.json["MediaSourceId"] as? String, file != id { return .json(#"{"MediaSources":[],"ErrorCode":"NoCompatibleStream"}"#) }
                let live = id == "film-live" && (isForReceiver || !refused.needsNone) || id == "film-shared" ? #","RequiresClosing":true,"LiveStreamId":"\#(id == "film-shared" ? "here" : refused.tuner(isForReceiver ? "there" : "here"))""# : ""
                let reply = FakeServer.Reply.late(#"{"MediaSources":[{"Id":"\#(id)","Container":"mp4","RunTimeTicks":400000000,"SupportsDirectPlay":true,"MediaStreams":[]\#(live)}],"PlaySessionId":"s"}"#, seconds: refused.wait)
                guard let hold = refused.holds[isForReceiver ? id : "local"] else { return reply }
                return .held(reply, by: hold)
            }
            if request.path.contains("/stream") { return request.query["ApiKey"] == nil ? .data(sound) : .part(film) }
            return .status(404)
        }
        self.answer = answer
        server = try FakeServer { request in refused.holds["home"].map { FakeServer.Reply.held(.gone, by: $0) } ?? answer(request) }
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
        // The receiver inherits the current place. Its clock must move, and the local player reports its pause on a separate queue.
        var since: ContinuousClock.Instant?, previous: Double?
        var overlap = Duration.zero
        let does = await eventually {
            let playing = self.manager.airPlay.isActive && self.receiver.timeControlStatus == .playing
            let now = ContinuousClock.now
            if let since { overlap = max(overlap, now - since) }
            if playing, self.manager.player?.isPaused == false {
                since = since ?? now
            } else {
                since = nil
            }
            guard playing, since == nil, self.receiver.film == id, self.manager.item?.id == id,
                  !self.manager.isPreparing, self.manager.position > place else { previous = nil; return false }
            let time = self.receiver.currentTime().seconds
            defer { previous = time }
            return time.isFinite && time > (previous ?? time)
        }
        XCTAssertLessThan(overlap, .milliseconds(250), "The local player must pause promptly when the receiver plays", line: line)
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

    /// Whatever became of what was picked after it, a film was never seen again from before where it began.
    private func keepsPlace(_ id: String, from place: Double, line: UInt = #line) async {
        let isLeft = await eventually { self.server.requests(to: "/Sessions/Playing/Stopped").contains { $0.json["ItemId"] as? String == id } }
        XCTAssertTrue(isLeft, line: line)
        let places = server.requests.filter { $0.path.hasPrefix("/Sessions/Playing") && $0.json["ItemId"] as? String == id }.compactMap { ($0.json["PositionTicks"] as? NSNumber).map { $0.doubleValue / ticksPerSecond } }
        XCTAssertGreaterThan(places.min() ?? 0, place - 0.5, "\(places)", line: line)
    }

    /// Nothing is known of a show until the server lists it, and the film from before is still open then. The receiver gets the show all the same.
    /// It may fail there once more, or have failed only a moment ago, before anybody was told.
    func testAShowThatFailedGoesToTheReceiver() async throws {
        for (isHeldBack, failsAgain) in [(false, false), (false, true), (true, true)] {
            manager.play([item("film-a", at: 10)])
            await plays("film-a", past: 10.3)
            // Only when nobody answers can the server be about to be found, and then the error waits.
            refused.ids = [isHeldBack ? "server" : "show"]
            manager.addressChecks = isHeldBack ? 1 : 0
            let asked = server.requests(to: "/Shows/show/Episodes").count
            manager.play(Item(id: "show", name: "show", type: "Series"))
            let isRefused = await eventually { isHeldBack ? self.server.requests(to: "/Shows/show/Episodes").count > asked : self.manager.error != nil }
            XCTAssertTrue(isRefused)
            if !failsAgain { refused.ids = [] }
            await choose()
            if failsAgain {
                let fails = await eventually { self.manager.airPlay.isActive && self.manager.error != nil }
                XCTAssertTrue(fails, "It waits forever")
                XCTAssertTrue(manager.isPaused)
                XCTAssertEqual(receiver.timeControlStatus, .paused)
                refused.ids = []
                manager.resume()
            }
            await isShown("film-b")
            XCTAssertNil(manager.error)
            await keepsPlace("film-a", from: 10)
            manager.addressChecks = 0
            manager.stop()
            receiver.choose(false)
        }
    }

    /// Until the show is found there's nothing to see, least of all the film from before, from its start.
    func testAReceiverChosenWhileAShowIsLookedUp() async throws {
        manager.play([item("film-a", at: 10)])
        await plays("film-a", past: 10.3)
        let list = FakeServer.Hold()
        refused.holds = ["show": list]
        manager.play(Item(id: "show", name: "show", type: "Series"))
        let asks = await eventually { !self.server.requests(to: "/Shows/show/Episodes").isEmpty }
        XCTAssertTrue(asks)
        await choose()
        let isChosen = await eventually { self.manager.airPlay.isActive }
        XCTAssertTrue(isChosen)
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(receiver.timeControlStatus, .paused)
        XCTAssertTrue(manager.isPreparing)
        list.release()
        await isShown("film-b")
        await keepsPlace("film-a", from: 10)
    }

    func testLeavingTheReceiverWhileTheServerFindsAShow() async throws {
        manager.play([item("film-a", at: 10)])
        await plays("film-a", past: 10.3)
        let list = FakeServer.Hold()
        refused.holds = ["show": list]
        manager.play(Item(id: "show", name: "show", type: "Series"))
        let asked = await eventually { !self.server.requests(to: "/Shows/show/Episodes").isEmpty }
        XCTAssertTrue(asked)
        await choose()
        let on = await eventually { self.manager.airPlay.isActive }
        XCTAssertTrue(on)
        let previous = server.requests(to: "/Items/film-a/PlaybackInfo").count
        receiver.choose(false)
        let off = await eventually { !self.manager.airPlay.isActive }
        XCTAssertTrue(off)
        list.release()
        await plays("film-b")
        XCTAssertEqual(server.requests(to: "/Items/film-a/PlaybackInfo").count, previous)
        await keepsPlace("film-a", from: 10)
    }

    /// The second film only played on the receiver. The device cannot open it on the first try.
    private func takeFilmBack(offline: Bool) async throws -> NSNumber {
        manager.play([item("film-a"), item("film-b", at: 5)])
        await plays("film-a")
        await choose()
        await isShown("film-a")
        manager.next()
        await isShown("film-b", past: 5.3)
        manager.seek(to: 25)
        await isShown("film-b", past: 25.3)
        refused.ids = [offline ? "offline" : "film-b"]
        let path = "/Items/film-b/PlaybackInfo", sent = server.requests(to: path).count
        receiver.choose(false)
        await fails("film-b")
        XCTAssertFalse(manager.airPlay.isActive)
        let handoff = try XCTUnwrap(server.requests(to: path).dropFirst(sent).last?.json["StartTimeTicks"] as? NSNumber)
        XCTAssertGreaterThan(handoff.doubleValue / ticksPerSecond, 24)
        refused.ids = []
        return handoff
    }

    private func playAfterHandoff(at position: NSNumber) async throws {
        let path = "/Items/film-b/PlaybackInfo", sent = server.requests(to: path).count
        manager.resume()
        await plays("film-b")
        let retry = try XCTUnwrap(server.requests(to: path).dropFirst(sent).last?.json["StartTimeTicks"] as? NSNumber)
        XCTAssertEqual(retry, position)
        XCTAssertGreaterThan(manager.position, 24)
    }

    func testRetryAfterTakingAFilmBackKeepsTheReceiversPlace() async throws {
        let position = try await takeFilmBack(offline: false)
        try await playAfterHandoff(at: position)
    }

    /// The receiver played past the saved place. A failed handoff must not send it back there.
    func testReturningToAirPlayAfterAFailedHandoffKeepsTheReceiversPlace() async throws {
        let position = try await takeFilmBack(offline: false)
        XCTAssertEqual(manager.resumePlace, position.doubleValue / ticksPerSecond, accuracy: 0.01)
        let path = "/Items/film-b/PlaybackInfo", sent = server.requests(to: path).count
        await choose()
        await isShown("film-b")
        let places = server.requests(to: path).dropFirst(sent).compactMap { $0.json["StartTimeTicks"] as? NSNumber }
        XCTAssertFalse(places.isEmpty)
        for place in places { XCTAssertEqual(place.doubleValue, position.doubleValue, accuracy: 1) }
        XCTAssertGreaterThan(manager.position, 24)
    }

    func testAnExplicitStartBelongsOnlyToTheFilmThatFailed() async throws {
        refused.ids = ["film-a", "film-b"]
        manager.play([item("film-a", at: 5)], from: 23)
        await fails("film-a")
        XCTAssertEqual(manager.resumePlace, 23)
        manager.play([item("film-b", at: 11)])
        await fails("film-b")
        XCTAssertEqual(manager.resumePlace, 11)
        refused.ids = []
        await choose()
        await isShown("film-b", past: 11.3)
        XCTAssertLessThan(manager.position, 20)
    }

    func testReconnectingDoesNotExtendTheWaitAfterLeavingAirPlay() async throws {
        let away = try FakeServer { _ in .gone }
        let path = "/Items/film-b/PlaybackInfo"
        let position = try await takeFilmBack(offline: true)
        let failed = Moment()
        try await Task.sleep(for: .milliseconds(300))

        // The first reconnect is in time. It tries the receiver's place, but the connection drops again.
        let reconnected = Moment()
        manager.use(JellyfinClient(base: away.url, token: "t", userID: "user", version: "12.4.0"))
        let failedAgain = await eventually { !away.requests(to: path).isEmpty && self.manager.error != nil && !self.manager.isPreparing }
        XCTAssertTrue(failedAgain)
        XCTAssertEqual(away.requests(to: path).last?.json["StartTimeTicks"] as? NSNumber, position)

        // Put the limit between the two ages, however long the second failure took.
        // Only a clock restarted at the first reconnect would allow another attempt now.
        let sent = server.requests(to: path).count
        let limit = (failed.age + reconnected.age) / 2
        manager.startsOverWithin = (limit, limit, 60)
        manager.use(JellyfinClient(base: server.url, token: "t", userID: "user", version: "12.4.0"))
        let count = await settled { self.server.requests(to: path).count }
        XCTAssertEqual(count, sent)
        XCTAssertNotNil(manager.error)
        XCTAssertFalse(manager.isPreparing)
        XCTAssertTrue(manager.isPaused)
        try await playAfterHandoff(at: position)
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

    /// Stop cancels a selection. Next starts its own task, whose reply can arrive long after Stop.
    func testStoppingWhileTheReceiverWaitsForAChannelFreesBothTuners() async throws {
        let live = Item(id: "film-live", name: "Live", type: "TvChannel")
        for cancels in [false, true] {
            manager.play([item("film-a"), live])
            await plays("film-a")
            await choose()
            await isShown("film-a")
            let answer = FakeServer.Hold()
            defer { answer.release() }
            let path = "/Items/film-live/PlaybackInfo", close = "/LiveStreams/Close"
            let asked = server.requests(to: path).count, closed = server.requests(to: close).count
            refused.holds = [live.id: answer]
            if cancels { manager.play([live]) } else { manager.next() }
            let waiting = await eventually { self.server.requests(to: path).count == asked + 2 }
            XCTAssertTrue(waiting)
            manager.stop()
            let freed = await eventually { self.server.requests(to: close).count > closed }
            XCTAssertTrue(freed)
            XCTAssertEqual(server.requests(to: close).dropFirst(closed).compactMap { $0.query["liveStreamId"] }, ["here"])
            answer.release()
            let both = await eventually { self.server.requests(to: close).count >= closed + 2 }
            XCTAssertTrue(both)
            let total = await settled { self.server.requests(to: close).count }
            XCTAssertEqual(total, closed + 2)
            XCTAssertEqual(server.requests(to: close).dropFirst(closed).compactMap { $0.query["liveStreamId"] }, ["here", "there"])
            XCTAssertFalse(manager.isActive)
            XCTAssertNil(receiver.currentItem)
            XCTAssertEqual(receiver.timeControlStatus, .paused)
            XCTAssertFalse(server.requests.contains { $0.path.contains("/film-live/stream") })
            XCTAssertFalse(server.requests(to: "/Sessions/Playing").contains { $0.json["ItemId"] as? String == live.id })
            receiver.choose(false)
        }
    }

    /// The answer for the receiver comes after the one for this device, and the lid may have been closed for a night until then. A pause makes it open, paused.
    func testNothingStartsOnTheReceiverLongAfterItWasPicked() async throws {
        for (id, isPaused) in [("film-b", false), ("film-b", true), ("film-live", false)] {
            manager.play([item("film-a"), id == "film-live" ? Item(id: id, name: id, type: "TvChannel") : item(id, at: 15)])
            await plays("film-a")
            await choose()
            await isShown("film-a")
            let answer = FakeServer.Hold(), asked = server.requests(to: "/Items/\(id)/PlaybackInfo").count
            refused.holds = [id: answer]
            manager.next()
            let asks = await eventually { self.server.requests(to: "/Items/\(id)/PlaybackInfo").count == asked + 2 }
            XCTAssertTrue(asks)
            if isPaused { manager.pause() }
            manager.startsOverWithin = (0, 0, -1)
            answer.release()
            if isPaused {
                let isOpen = await eventually { self.receiver.film == id && !self.manager.isPreparing }
                XCTAssertTrue(isOpen, manager.error ?? "no error")
                XCTAssertNil(manager.error)
                XCTAssertEqual(manager.position, 15, accuracy: 0.5)
            } else {
                await fails(id)
                XCTAssertEqual(manager.error, "This was picked a while ago.")
                XCTAssertEqual(receiver.film, "film-a")
            }
            try await Task.sleep(for: .milliseconds(500))
            XCTAssertTrue(manager.isPaused)
            XCTAssertEqual(receiver.timeControlStatus, .paused)
            // A channel was opened twice by then, and both have to be free for whoever tries again.
            XCTAssertEqual(server.requests(to: "/LiveStreams/Close").compactMap { $0.query["liveStreamId"] }, id == "film-live" ? ["there", "here"] : [])
            refused.holds = [:]
            manager.startsOverWithin = (60, 10, 60)
            manager.resume()
            await isShown(id, past: id == "film-live" ? 0.3 : 15.3)
            XCTAssertNil(manager.error)
            manager.stop()
            receiver.choose(false)
        }
    }

    /// A receiver may share the tuner that the app opened, or get a second one of its own.
    func testStoppingOrChangingAPlayingChannelReleasesEachTunerOnce() async throws {
        for (id, changes) in [("film-shared", false), ("film-live", false), ("film-live", true)] {
            let live = Item(id: id, name: "Live", type: "TvChannel")
            let close = "/LiveStreams/Close", closed = server.requests(to: close).count
            manager.play([item("film-a"), live, item("film-b")])
            await plays("film-a")
            await choose()
            await isShown("film-a")
            manager.next()
            await isShown(id)
            XCTAssertEqual(server.requests(to: close).count, closed)
            if changes {
                manager.next()
                await isShown("film-b")
            } else {
                manager.stop()
            }
            let expected = id == "film-shared" ? ["here"] : ["here", "there"]
            let freed = await eventually { self.server.requests(to: close).count >= closed + expected.count }
            XCTAssertTrue(freed)
            manager.stop()
            let total = await settled { self.server.requests(to: close).count }
            XCTAssertEqual(total, closed + expected.count)
            XCTAssertEqual(server.requests(to: close).dropFirst(closed).compactMap { $0.query["liveStreamId"] }.sorted(), expected)
            receiver.choose(false)
        }
    }

    func testLeavingTheReceiverFreesOnlyItsOwnTuner() async throws {
        manager.play([Item(id: "film-live", name: "Live", type: "TvChannel")])
        await plays("film-live")
        await choose()
        await isShown("film-live")
        receiver.choose(false)
        await plays("film-live")
        let close = "/LiveStreams/Close"
        let freed = await eventually { !self.server.requests(to: close).isEmpty }
        XCTAssertTrue(freed)
        XCTAssertEqual(server.requests(to: close).compactMap { $0.query["liveStreamId"] }, ["there"])
        manager.stop()
        let both = await eventually { self.server.requests(to: close).count >= 2 }
        XCTAssertTrue(both)
        let total = await settled { self.server.requests(to: close).count }
        XCTAssertEqual(total, 2)
        XCTAssertEqual(server.requests(to: close).compactMap { $0.query["liveStreamId"] }, ["there", "here"])
    }

    /// How often the server was asked about it, for a receiver or for this device. A receiver only takes some kinds of file.
    private func asked(_ id: String, forReceiver: Bool) -> Int {
        server.requests(to: "/Items/\(id)/PlaybackInfo").filter {
            let isForReceiver = (($0.json["DeviceProfile"] as? [String: Any])?["DirectPlayProfiles"] as? [[String: Any]])?.first?["Container"] != nil
            return isForReceiver == forReceiver
        }.count
    }

    private var freed: [String] { freed(at: server) }
    private func freed(at server: FakeServer) -> [String] { server.requests(to: "/LiveStreams/Close").compactMap { $0.query["liveStreamId"] } }

    private func leave(line: UInt = #line) async {
        receiver.choose(false)
        let isGone = await eventually { !self.manager.airPlay.isActive }
        XCTAssertTrue(isGone, line: line)
    }

    /// A channel plays here and then on the receiver, and each tuner has a name of its own.
    private func showChannel() async {
        refused.nameTuners()
        manager.play([Item(id: "film-live", name: "Live", type: "TvChannel")])
        await plays("film-live")
        await choose()
        await isShown("film-live")
    }

    /// The same, and then it's here again.
    private func takeChannelBack() async {
        await showChannel()
        receiver.choose(false)
        await plays("film-live")
        let isFree = await eventually { self.freed == ["there1"] }
        XCTAssertTrue(isFree)
    }

    /// - Parameter tuners: all that were ever given out, in that order.
    /// - Parameter used: which of them are still open.
    private func isOpen(_ used: Set<String>, of tuners: [String], line: UInt = #line) async {
        _ = await settled { self.freed.count }
        XCTAssertEqual(refused.tuners, tuners, line: line)
        XCTAssertEqual(freed.sorted(), tuners.filter { !used.contains($0) }.sorted(), "What's in use stays open", line: line)
    }

    private func stopFreesEachOnce(line: UInt = #line) async {
        manager.stop()
        _ = await eventually(within: 5) { self.freed.count >= self.refused.tuners.count }
        _ = await settled { self.freed.count }
        XCTAssertEqual(freed.sorted(), refused.tuners.sorted(), line: line)
    }

    func testOpeningTheMenuAgainGetsTheReceiverANewTuner() async throws {
        await takeChannelBack()
        let last = receiver.currentItem
        manager.airPlay.prepare()
        let isReady = await eventually(within: 5) { self.receiver.currentItem !== last && self.receiver.currentItem?.status == .readyToPlay }
        XCTAssertTrue(isReady, "The receiver still has what was closed")
        receiver.choose(true)
        await isShown("film-live")
        await isOpen(["here1", "there2"], of: ["here1", "there1", "there2"])
        await stopFreesEachOnce()
    }

    func testAReceiverThatComesBackByItselfGetsANewTuner() async throws {
        await takeChannelBack()
        receiver.choose(true)
        await isShown("film-live")
        await isOpen(["here1", "there2"], of: ["here1", "there1", "there2"])
        // A channel that was paused there stays paused here.
        manager.pause()
        let isPaused = await eventually { self.manager.isPaused }
        XCTAssertTrue(isPaused)
        await leave()
        await isOpen(["here1"], of: ["here1", "there1", "there2"])
        XCTAssertTrue(manager.isPaused)
        await stopFreesEachOnce()
    }

    /// It's picked before the menu has it ready, then lost and found again, all while the server still thinks. The answer for the first one can't end the second.
    func testATunerThatComesTooLateIsFreedAndNotTheOneInUse() async throws {
        await takeChannelBack()
        let answer = FakeServer.Hold()
        defer { answer.release() }
        refused.holds = ["film-live": answer]
        manager.airPlay.prepare()
        let isAsked = await eventually(within: 5) { self.refused.tuners.last == "there2" }
        XCTAssertTrue(isAsked)
        receiver.choose(true)
        let isActive = await eventually { self.manager.airPlay.isActive }
        XCTAssertTrue(isActive)
        await isOpen(["here1", "there2"], of: ["here1", "there1", "there2"])
        receiver.choose(false)
        await plays("film-live")
        receiver.choose(true)
        let isAskedAgain = await eventually(within: 5) { self.refused.tuners.last == "there3" }
        XCTAssertTrue(isAskedAgain)
        answer.release()
        await isShown("film-live")
        await isOpen(["here1", "there3"], of: ["here1", "there1", "there2", "there3"])
        await isShown("film-live")
        await stopFreesEachOnce()
    }

    /// The menu is opened once more before the first answer is there. When that comes, the receiver still waits for the second one and needs no third.
    func testALateAnswerLeavesWhatTheMenuAskedForSince() async throws {
        await takeChannelBack()
        let first = FakeServer.Hold(), second = FakeServer.Hold()
        defer { first.release(); second.release() }
        refused.holds = ["film-live": first]
        manager.airPlay.prepare()
        let isAsked = await eventually(within: 5) { self.refused.tuners.last == "there2" }
        XCTAssertTrue(isAsked)
        receiver.choose(true)
        let isActive = await eventually { self.manager.airPlay.isActive }
        XCTAssertTrue(isActive)
        receiver.choose(false)
        await plays("film-live")
        refused.holds = ["film-live": second]
        manager.airPlay.prepare()
        let isAskedAgain = await eventually(within: 5) { self.refused.tuners.last == "there3" }
        XCTAssertTrue(isAskedAgain)
        first.release()
        let isFree = await eventually(within: 5) { self.freed.contains("there2") }
        XCTAssertTrue(isFree)
        receiver.choose(true)
        let isActiveAgain = await eventually { self.manager.airPlay.isActive }
        XCTAssertTrue(isActiveAgain)
        // Another one would be asked for right away.
        await isOpen(["here1", "there3"], of: ["here1", "there1", "there2", "there3"])
        second.release()
        await isShown("film-live")
        await isOpen(["here1", "there3"], of: ["here1", "there1", "there2", "there3"])
        await stopFreesEachOnce()
    }

    func testAPauseHoldsWhileTheReceiverGetsANewTuner() async throws {
        for opensMenu in [true, false] {
            if opensMenu { await takeChannelBack() } else { await leave() }
            let answer = FakeServer.Hold(), last = receiver.currentItem, count = refused.tuners.count
            defer { answer.release() }
            refused.holds = ["film-live": answer]
            if opensMenu { manager.airPlay.prepare() }
            receiver.choose(true)
            let isWaiting = await eventually(within: 5) { self.manager.airPlay.isActive && self.refused.tuners.count == count + 1 }
            XCTAssertTrue(isWaiting)
            manager.pause()
            answer.release()
            let isReady = await eventually(within: 5) { self.receiver.currentItem !== last && self.receiver.currentItem?.status == .readyToPlay }
            XCTAssertTrue(isReady)
            try await Task.sleep(for: .milliseconds(500))
            XCTAssertTrue(manager.isPaused)
            XCTAssertEqual(receiver.timeControlStatus, .paused)
            manager.resume()
            await isShown("film-live")
        }
        await isOpen(["here1", "there3"], of: ["here1", "there1", "there2", "there3"])
        await stopFreesEachOnce()
    }

    /// The receiver gets no new tuner. That's said, and the one here stays the only one.
    private func refuseNewTuner() async {
        await takeChannelBack()
        (refused.ids, refused.onlyThere) = (["film-live"], true)
        receiver.choose(true)
        await fails("film-live")
        XCTAssertEqual(manager.error, "This can't be opened over AirPlay.")
        XCTAssertEqual(asked("film-live", forReceiver: true), 2)
        XCTAssertEqual(asked("film-live", forReceiver: false), 1)
        await isOpen(["here1"], of: ["here1", "there1"])
    }

    func testTryingAgainOnlyAsksForTheReceiversTuner() async throws {
        await refuseNewTuner()
        manager.resume()
        XCTAssertNil(manager.error)
        await fails("film-live")
        XCTAssertEqual(asked("film-live", forReceiver: true), 3)
        refused.ids = []
        manager.resume()
        await isShown("film-live")
        XCTAssertEqual(asked("film-live", forReceiver: true), 4)
        XCTAssertEqual(asked("film-live", forReceiver: false), 1)
        await isOpen(["here1", "there2"], of: ["here1", "there1", "there2"])
        await stopFreesEachOnce()
    }

    func testStoppingAfterTheReceiverGotNoTunerFreesTheOneHere() async throws {
        await refuseNewTuner()
        await stopFreesEachOnce()
    }

    func testAChannelGoesOnHereAfterTheReceiverGotNoTuner() async throws {
        await refuseNewTuner()
        await leave()
        manager.resume()
        await plays("film-live")
        XCTAssertNil(manager.error)
        XCTAssertEqual(asked("film-live", forReceiver: true), 2)
        XCTAssertEqual(asked("film-live", forReceiver: false), 1)
        await isOpen(["here1"], of: ["here1", "there1"])
        await stopFreesEachOnce()
    }

    /// The device slept until the answer came.
    func testAChannelDoesNotGoBackToTheReceiverAfterANight() async throws {
        await takeChannelBack()
        manager.startsOverWithin = (60, 10, -1)
        receiver.choose(true)
        await fails("film-live")
        XCTAssertEqual(manager.error, "This was picked a while ago.")
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(receiver.timeControlStatus, .paused)
        await isOpen(["here1"], of: ["here1", "there1", "there2"])
        manager.startsOverWithin = (60, 10, 60)
        manager.resume()
        await isShown("film-live")
        await isOpen(["here1", "there3"], of: ["here1", "there1", "there2", "there3"])
        await stopFreesEachOnce()
    }

    /// The channel is on the receiver, and opening it again for both of them fails there. The second tuner for this device goes back at once, as the player here still reads from the first.
    private func failToReload() async {
        await showChannel()
        (refused.ids, refused.onlyThere) = (["film-live"], true)
        manager.reload()
        await fails("film-live")
        await isOpen(["here1"], of: ["here1", "there1", "here2"])
        refused.ids = []
    }

    func testAReceiverThatComesBackAfterAFailedReloadGetsANewTuner() async throws {
        await failToReload()
        await leave()
        receiver.choose(true)
        await isShown("film-live")
        XCTAssertNil(manager.error)
        await isOpen(["here1", "there2"], of: ["here1", "there1", "here2", "there2"])
        await stopFreesEachOnce()
    }

    func testStoppingAfterAFailedReloadFreesEachTunerOnce() async throws {
        await failToReload()
        await stopFreesEachOnce()
    }

    /// When it works the next time, the player here still has its first.
    func testTryingAFailedReloadAgainKeepsTheTunerHere() async throws {
        await failToReload()
        manager.resume()
        await isShown("film-live")
        await isOpen(["here1", "there2"], of: ["here1", "there1", "here2", "here3", "there2"])
        receiver.choose(false)
        await plays("film-live")
        await isOpen(["here1"], of: ["here1", "there1", "here2", "here3", "there2"])
        await stopFreesEachOnce()
    }

    /// A server can give everybody the same one. What isn't needed of it any more is still what plays here.
    func testAFailedReloadLeavesASharedTunerOpen() async throws {
        manager.play([Item(id: "film-shared", name: "Live", type: "TvChannel")])
        await plays("film-shared")
        await choose()
        await isShown("film-shared")
        (refused.ids, refused.onlyThere) = (["film-shared"], true)
        manager.reload()
        await fails("film-shared")
        _ = await settled { self.freed.count }
        XCTAssertEqual(freed, [])
        refused.ids = []
        manager.resume()
        await isShown("film-shared")
        XCTAssertEqual(freed, [])
        manager.stop()
        _ = await eventually(within: 5) { !self.freed.isEmpty }
        _ = await settled { self.freed.count }
        XCTAssertEqual(freed, ["here"])
    }

    /// The new answer can come without a tuner for this device. The one that the player here reads from still has to be freed in the end.
    func testAReloadThatNeedsNoTunerHereStillFreesTheFirst() async throws {
        await showChannel()
        (refused.ids, refused.onlyThere, refused.needsNone) = (["film-live"], true, true)
        manager.reload()
        await fails("film-live")
        await isOpen(["here1"], of: ["here1", "there1"])
        refused.ids = []
        manager.resume()
        await isShown("film-live")
        await isOpen(["here1", "there2"], of: ["here1", "there1", "there2"])
        receiver.choose(false)
        await plays("film-live")
        await isOpen(["here1"], of: ["here1", "there1", "there2"])
        await stopFreesEachOnce()
    }

    /// The app has gone to another address since. The tuners are still freed where they were opened.
    func testStoppingAtAnotherAddressFreesTheTunerWhereItWasOpened() async throws {
        await failToReload()
        let away = try FakeServer { _ in .gone }
        manager.use(JellyfinClient(base: away.url, token: "t", userID: "user", version: "12.4.0"))
        await stopFreesEachOnce()
        XCTAssertTrue(away.requests(to: "/LiveStreams/Close").isEmpty)
    }

    /// The server is slow to take back the tuner that this device doesn't need. Until then the receiver asks for nothing, as there may be none left for it.
    private func waitForSpare() async -> FakeServer.Hold {
        await showChannel()
        let free = FakeServer.Hold()
        refused.holds = ["here2": free]
        manager.reload()
        let isAsked = await eventually(within: 5) { self.freed.contains("here2") }
        XCTAssertTrue(isAsked)
        await isOpen(["here1", "there1"], of: ["here1", "there1", "here2"])
        return free
    }

    func testTheReceiverWaitsUntilTheSpareTunerIsFree() async throws {
        let free = await waitForSpare()
        defer { free.release() }
        manager.pause()
        free.release()
        let isAsked = await eventually(within: 5) { self.refused.tuners.last == "there2" && !self.manager.isPreparing }
        XCTAssertTrue(isAsked)
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertTrue(manager.isPaused)
        XCTAssertEqual(receiver.timeControlStatus, .paused)
        manager.resume()
        await isShown("film-live")
        await isOpen(["here1", "there2"], of: ["here1", "there1", "here2", "there2"])
        await stopFreesEachOnce()
    }

    func testStoppingBeforeTheSpareTunerIsFreeOpensNoOther() async throws {
        let free = await waitForSpare()
        manager.stop()
        free.release()
        await stopFreesEachOnce()
        XCTAssertEqual(refused.tuners, ["here1", "there1", "here2"])
    }

    func testAnotherReloadBeforeTheSpareTunerIsFree() async throws {
        let free = await waitForSpare()
        defer { free.release() }
        manager.reload()
        let isAsked = await eventually(within: 5) { self.refused.tuners.last == "there2" }
        XCTAssertTrue(isAsked)
        await isShown("film-live")
        free.release()
        await isOpen(["here1", "there2"], of: ["here1", "there1", "here2", "here3", "there2"])
        await isShown("film-live")
        await stopFreesEachOnce()
    }

    /// By then the spare one is closed and can't be played here, so another is asked for.
    func testLeavingTheReceiverBeforeTheSpareTunerIsFree() async throws {
        let free = await waitForSpare()
        defer { free.release() }
        await leave()
        free.release()
        let isAsked = await eventually(within: 5) { self.refused.tuners.last == "here3" }
        XCTAssertTrue(isAsked)
        await plays("film-live")
        await isOpen(["here3"], of: ["here1", "there1", "here2", "here3"])
        await stopFreesEachOnce()
    }

    func testReturningToTheChannelWhileTheLocalPlayerStillReportsPaused() async throws {
        let free = await waitForSpare()
        defer { free.release() }
        await leave()
        // Keep the local player in its AirPlay state until the replacement stream arrives.
        manager.player?.pause()
        await manager.player?.waitForPendingUpdates()
        XCTAssertTrue(manager.isPaused)
        free.release()
        await plays("film-live")
        await isOpen(["here3"], of: ["here1", "there1", "here2", "here3"])
        await stopFreesEachOnce()
    }

    func testPausingBeforeLeavingTheReceiverKeepsTheReplacementChannelPaused() async throws {
        let free = await waitForSpare()
        defer { free.release() }
        manager.pause()
        await leave()
        free.release()
        let opened = await eventually { self.refused.tuners.last == "here3" && !self.manager.isPreparing }
        XCTAssertTrue(opened)
        XCTAssertTrue(manager.isPaused)
        manager.resume()
        await plays("film-live")
        await stopFreesEachOnce()
    }

    func testStoppingDuringAReloadFreesEachTunerOnce() async throws {
        await showChannel()
        let answer = FakeServer.Hold()
        defer { answer.release() }
        refused.holds = ["film-live": answer]
        manager.reload()
        let isAsked = await eventually(within: 5) { self.refused.tuners.last == "there2" }
        XCTAssertTrue(isAsked)
        await isOpen(["here1", "there2"], of: ["here1", "there1", "here2", "there2"])
        manager.stop()
        answer.release()
        await stopFreesEachOnce()
    }

    /// One reload takes over from another, and then the receiver is left before it has either. The channel is opened anew here, and what comes after that is too late.
    func testReloadsThatReplaceEachOtherFreeEachTunerOnce() async throws {
        await showChannel()
        let answer = FakeServer.Hold()
        defer { answer.release() }
        refused.holds = ["film-live": answer]
        for tuner in ["there2", "there3"] {
            manager.reload()
            let isAsked = await eventually(within: 5) { self.refused.tuners.last == tuner }
            XCTAssertTrue(isAsked, tuner)
        }
        receiver.choose(false)
        let isOpenedHere = await eventually(within: 5) { self.refused.tuners.last == "here4" }
        XCTAssertTrue(isOpenedHere)
        await plays("film-live")
        answer.release()
        _ = await eventually(within: 5) { self.freed.contains("there2") && self.freed.contains("there3") }
        await isOpen(["here4"], of: ["here1", "there1", "here2", "there2", "here3", "there3", "here4"])
        await plays("film-live")
        await stopFreesEachOnce()
    }

    func testAReloadHereFreesTheFirstTuner() async throws {
        refused.nameTuners()
        manager.play([Item(id: "film-live", name: "Live", type: "TvChannel")])
        await plays("film-live")
        manager.reload()
        let isAsked = await eventually(within: 5) { self.refused.tuners.last == "here2" }
        XCTAssertTrue(isAsked)
        await plays("film-live")
        await isOpen(["here2"], of: ["here1", "here2"])
        await stopFreesEachOnce()
    }

    /// The receiver goes on to a channel that this device has never opened, although a tuner was taken for it.
    private func goOnToChannel() async {
        refused.nameTuners()
        manager.play([item("film-a"), Item(id: "film-live", name: "Live", type: "TvChannel")])
        await plays("film-a")
        await choose()
        await isShown("film-a")
        manager.next()
        await isShown("film-live")
    }

    func testTakingAChannelThatOnlyTheReceiverHadFreesItsTuners() async throws {
        await goOnToChannel()
        receiver.choose(false)
        await plays("film-live")
        await isOpen(["here2"], of: ["here1", "there1", "here2"])
        // There may be only one, so the first is free before the next is asked for.
        let free = try XCTUnwrap(server.requests.firstIndex { $0.path == "/LiveStreams/Close" && $0.query["liveStreamId"] == "here1" })
        let asked = try XCTUnwrap(server.requests.lastIndex { $0.path == "/Items/film-live/PlaybackInfo" })
        XCTAssertLessThan(free, asked)
        await stopFreesEachOnce()
    }

    func testAFailedReloadOfAChannelThatOnlyTheReceiverHadFreesItsTuners() async throws {
        await goOnToChannel()
        (refused.ids, refused.onlyThere) = (["film-live"], true)
        manager.reload()
        await fails("film-live")
        await isOpen([], of: ["here1", "there1", "here2"])
        refused.ids = []
        await leave()
        manager.resume()
        await plays("film-live")
        await isOpen(["here3"], of: ["here1", "there1", "here2", "here3"])
        await stopFreesEachOnce()
    }

    /// The app goes over to another address of the server while the first one still works. Channels can be opened there, but it doesn't take back what was opened before.
    /// - Parameter takesBack: that it does after all, as the same server would.
    private func move(takesBack: Bool = false) throws -> FakeServer {
        let before = takesBack ? [] : refused.tuners, answer = answer!
        let away = try FakeServer { request in
            if request.path == "/LiveStreams/Close", let live = request.query["liveStreamId"], before.contains(live) { return .status(404) }
            return answer(request)
        }
        manager.use(JellyfinClient(base: away.url, token: "t", userID: "user", version: "12.4.0"))
        return away
    }

    /// Which tuners each address was asked to take back, whether it did or not.
    private func areFreed(_ first: [String], _ second: [String], at away: FakeServer, line: UInt = #line) async {
        _ = await settled { self.freed.count + self.freed(at: away).count }
        XCTAssertEqual(freed.sorted(), first, "At the first address", line: line)
        XCTAssertEqual(freed(at: away).sorted(), second, "At the other address", line: line)
    }

    private func stopFrees(_ first: [String], _ second: [String], at away: FakeServer, line: UInt = #line) async {
        manager.stop()
        _ = await eventually(within: 5) { self.freed.count + self.freed(at: away).count >= self.refused.tuners.count }
        XCTAssertEqual(refused.tuners.sorted(), (first + second).sorted(), line: line)
        await areFreed(first, second, at: away, line: line)
    }

    func testAReloadAtAnotherAddressFreesTheFirstTunerWhereItWasOpened() async throws {
        refused.nameTuners()
        manager.play([Item(id: "film-live", name: "Live", type: "TvChannel")])
        await plays("film-live")
        let away = try move()
        manager.reload()
        let isAsked = await eventually(within: 5) { self.refused.tuners.last == "here2" }
        XCTAssertTrue(isAsked)
        await plays("film-live")
        await areFreed(["here1"], [], at: away)
        await stopFrees(["here1"], ["here2"], at: away)
    }

    /// The next one is only asked for once the first address has taken back what it opened.
    func testTakingAChannelBackAtAnotherAddressFreesItsTunersWhereTheyWereOpened() async throws {
        await goOnToChannel()
        let away = try move(), free = FakeServer.Hold()
        defer { free.release() }
        refused.holds = ["here1": free]
        receiver.choose(false)
        let isAsked = await eventually(within: 5) { self.freed.contains("here1") }
        XCTAssertTrue(isAsked)
        _ = await settled { self.refused.tuners.count }
        XCTAssertEqual(refused.tuners, ["here1", "there1"])
        free.release()
        await plays("film-live")
        await areFreed(["here1", "there1"], [], at: away)
        await stopFrees(["here1", "there1"], ["here2"], at: away)
    }

    func testReloadingAChannelThatOnlyTheReceiverHasAtAnotherAddress() async throws {
        await goOnToChannel()
        let away = try move()
        manager.reload()
        let isAsked = await eventually(within: 5) { self.refused.tuners.last == "there2" }
        XCTAssertTrue(isAsked)
        await isShown("film-live")
        await areFreed(["here1", "there1"], [], at: away)
        await stopFrees(["here1", "there1"], ["here2", "there2"], at: away)
    }

    /// The player here still reads from its first tuner, and the spare one goes back to the address that gave it.
    func testATunerThatIsKeptIsFreedWhereItWasOpened() async throws {
        await showChannel()
        let away = try move()
        manager.reload()
        let isAsked = await eventually(within: 5) { self.refused.tuners.last == "there2" }
        XCTAssertTrue(isAsked)
        await isShown("film-live")
        await areFreed(["there1"], ["here2"], at: away)
        await stopFrees(["here1", "there1"], ["here2", "there2"], at: away)
    }

    /// As when somebody leaves home. The first address says nothing at all, and the other one is asked before that times out.
    func testAnAddressThatIsGoneDoesNotHoldUpTheChannel() async throws {
        await goOnToChannel()
        let away = try move(takesBack: true), silence = FakeServer.Hold()
        defer { silence.release() }
        refused.holds = ["home": silence]
        receiver.choose(false)
        let isAsked = await eventually(within: 5) { self.refused.tuners.last == "here2" }
        XCTAssertTrue(isAsked)
        await plays("film-live")
        await areFreed([], ["here1", "there1"], at: away)
        XCTAssertEqual(refused.takenBack.sorted(), ["here1", "there1"])
        await stopFrees([], ["here1", "here2", "there1"], at: away)
        XCTAssertEqual(refused.takenBack.sorted(), ["here1", "here2", "there1"])
    }

    /// Nothing was closed of a film, or of a channel through the same tuner as here. The receiver goes on with what it has.
    func testAReceiverKeepsWhatWasNotClosed() async throws {
        for id in ["film-a", "film-shared"] {
            manager.play([id == "film-a" ? item(id) : Item(id: id, name: id, type: "TvChannel")])
            await plays(id)
            await choose()
            await isShown(id)
            for opensMenu in [true, false] {
                receiver.choose(false)
                await plays(id)
                if opensMenu { manager.airPlay.prepare() }
                receiver.choose(true)
                await isShown(id)
            }
            XCTAssertEqual(asked(id, forReceiver: true), 1, id)
            XCTAssertEqual(asked(id, forReceiver: false), 1, id)
            XCTAssertEqual(freed, [], id)
            manager.stop()
            receiver.choose(false)
        }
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

    /// The group waits on a channel which is still open here when the receiver cannot get its own tuner.
    private func refuseSharedChannel() async {
        await takeChannelBack()
        tell("GroupJoined", #"{"GroupName":"Friday","Participants":["a","b"]}"#)
        tell("PlayQueue", #"{"Reason":"NewPlaylist","Playlist":[{"ItemId":"film-live","PlaylistItemId":"p-live"}],"PlayingItemIndex":0,"StartPositionTicks":0}"#)
        let paused = await eventually {
            self.manager.sync.isShared && self.manager.isPaused && !self.manager.isPreparing && !self.server.requests(to: "/SyncPlay/Ready").isEmpty
        }
        XCTAssertTrue(paused)
        (refused.ids, refused.onlyThere) = (["film-live"], true)
        receiver.choose(true)
        await fails("film-live")
        XCTAssertEqual(manager.error, "This can't be opened over AirPlay.")
        refused.ids = []
    }

    private func channelCommand(_ name: String) {
        manager.sync.handle(.init(type: "SyncPlayCommand", data: Data(#"{"GroupId":"g","PlaylistItemId":"p-live","Command":"\#(name)","PositionTicks":0}"#.utf8)))
    }

    func testChangingQualityAfterATunerFailureWaitsForTheGroupOnTheReceiver() async throws {
        await refuseSharedChannel()
        let last = receiver.currentItem, before = receiver.starts
        manager.setBitrate(6_000_000)
        let opened = await eventually {
            self.receiver.currentItem !== last && self.receiver.currentItem?.status == .readyToPlay && !self.manager.isBuffering
        }
        XCTAssertTrue(opened)
        let starts = await settled { self.receiver.starts }
        XCTAssertEqual(starts, before)
        XCTAssertTrue(manager.isPaused)
        XCTAssertEqual(receiver.rate, 0)
        channelCommand("Unpause")
        await isShown("film-live")
        await isOpen(["here1", "there2"], of: ["here1", "there1", "there2"])
        await stopFreesEachOnce()
    }

    func testChangingQualityAfterATunerFailureWaitsForTheGroupHere() async throws {
        await refuseSharedChannel()
        await leave()
        manager.setBitrate(6_000_000)
        await manager.player?.waitForPendingUpdates()
        XCTAssertNil(manager.error)
        XCTAssertTrue(manager.isPaused)
        channelCommand("Unpause")
        await plays("film-live")
        await isOpen(["here1"], of: ["here1", "there1"])
        await stopFreesEachOnce()
    }

    func testTheGroupResumesWithoutReplacingTheLocalTuner() async throws {
        await refuseSharedChannel()
        channelCommand("Unpause")
        await isShown("film-live")
        XCTAssertEqual(asked("film-live", forReceiver: false), 1)
        await isOpen(["here1", "there2"], of: ["here1", "there1", "there2"])
        await leave()
        await plays("film-live")
        await isOpen(["here1"], of: ["here1", "there1", "there2"])
        await stopFreesEachOnce()
    }

    func testTheGroupWaitsForTheNewReceiverTunerBeforeReady() async throws {
        await refuseSharedChannel()
        let answer = FakeServer.Hold(), before = receiver.starts
        defer { answer.release() }
        refused.holds = ["film-live": answer]
        receiver.holdNextSeek()
        defer { receiver.releaseSeek() }
        let count = server.requests(to: "/SyncPlay/Ready").count
        manager.tryAgain()
        let asked = await eventually { self.refused.tuners.last == "there2" }
        XCTAssertTrue(asked)
        let reported = await settled { self.server.requests(to: "/SyncPlay/Ready").count }
        XCTAssertEqual(reported, count)
        answer.release()
        let seeking = await eventually { self.receiver.hasHeldSeek }
        guard seeking else { return XCTFail("The receiver did not hold the opening seek") }
        manager.sync.check()
        let duringSeek = await settled { self.server.requests(to: "/SyncPlay/Ready").count }
        XCTAssertEqual(duringSeek, count)
        receiver.releaseSeek()
        let ready = await eventually { self.server.requests(to: "/SyncPlay/Ready").count > count }
        XCTAssertTrue(ready)
        XCTAssertEqual(receiver.starts, before)
        XCTAssertTrue(manager.isPaused)
        channelCommand("Unpause")
        await isShown("film-live")
        await isOpen(["here1", "there2"], of: ["here1", "there1", "there2"])
        await stopFreesEachOnce()
    }

    func testTheGroupCanPauseAgainBeforeTheReceiverTunerArrives() async throws {
        await refuseSharedChannel()
        let answer = FakeServer.Hold(), last = receiver.currentItem, before = receiver.starts
        defer { answer.release() }
        refused.holds = ["film-live": answer]
        channelCommand("Unpause")
        let asked = await eventually { self.refused.tuners.last == "there2" }
        XCTAssertTrue(asked)
        XCTAssertFalse(manager.isPaused)
        channelCommand("Pause")
        XCTAssertTrue(manager.isPaused)
        answer.release()
        let opened = await eventually {
            self.receiver.currentItem !== last && self.receiver.currentItem?.status == .readyToPlay && !self.manager.isBuffering
        }
        XCTAssertTrue(opened)
        let starts = await settled { self.receiver.starts }
        XCTAssertEqual(starts, before)
        XCTAssertTrue(manager.isPaused)
        channelCommand("Unpause")
        await isShown("film-live")
        await isOpen(["here1", "there2"], of: ["here1", "there1", "there2"])
        await stopFreesEachOnce()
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
        let starts = await settled { self.receiver.starts }
        XCTAssertEqual(starts, 0)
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
        let local = FakeServer.Hold(), answer = FakeServer.Hold()
        defer { local.release(); answer.release() }
        refused.holds = ["local": local, "film-b": answer]
        let asked = server.requests(to: "/Items/film-b/PlaybackInfo").count
        receiver.defaultRate = 1.5
        receiver.choose(true)
        let lookingUp = await eventually { self.server.requests(to: "/Items/film-b/PlaybackInfo").count > asked }
        XCTAssertTrue(lookingUp)
        XCTAssertTrue(manager.isPaused)
        XCTAssertEqual(receiver.defaultRate, Float(manager.effectiveSpeed))
        local.release()
        let waiting = await eventually { self.server.requests(to: "/Items/film-b/PlaybackInfo").count >= asked + 2 }
        XCTAssertTrue(waiting)
        XCTAssertTrue(manager.isPaused)
        XCTAssertEqual(receiver.starts, 0)

        answer.release()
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

    #if os(iOS)
    /// The phone's sound goes to a receiver, or comes back. Whether that takes the picture too is up to `choose`.
    private func sendSound(away: Bool) {
        manager.airPlay.isOnReceiver = { away }
        NotificationCenter.default.post(name: AVAudioSession.routeChangeNotification, object: nil)
    }

    /// The film plays here with sound, and without any on a receiver that may have a screen.
    private func tryForScreen() async {
        // Nobody has to hear what the test plays.
        receiver.volume = 0
        manager.play([item("film-a")])
        await plays("film-a")
        manager.setMuted(false)
        sendSound(away: true)
        let isTried = await eventually { self.receiver.timeControlStatus == .playing }
        XCTAssertTrue(isTried)
        XCTAssertTrue(receiver.isMuted)
    }

    /// The sound comes back and goes there again while the first try still waits. When that gives up, the second one goes on, and the screen gets the sound once it has the picture.
    func testASecondTryForAScreenIsNotEndedByTheFirst() async throws {
        await tryForScreen()
        let last = receiver.currentItem
        try await Task.sleep(for: .seconds(3))
        sendSound(away: false)
        sendSound(away: true)
        let isTriedAgain = await eventually(within: 1.5) { self.receiver.currentItem !== last && self.receiver.timeControlStatus == .playing }
        XCTAssertTrue(isTriedAgain)
        // The first one's five seconds end in here, and the second one's don't.
        let isDisturbed = await eventually(within: 3) { !self.receiver.isMuted || self.receiver.timeControlStatus == .paused }
        XCTAssertFalse(isDisturbed)
        receiver.choose(true)
        await isShown("film-a")
        let isHeard = await eventually(within: 2) { !self.receiver.isMuted }
        XCTAssertTrue(isHeard)
    }

    /// Somebody who has muted the film doesn't hear it there either.
    func testAScreenThatIsFoundStaysMutedIfTheFilmIs() async throws {
        await tryForScreen()
        manager.setMuted(true)
        receiver.choose(true)
        await isShown("film-a")
        try await Task.sleep(for: .seconds(1))
        XCTAssertTrue(receiver.isMuted)
    }

    func testASpeakerWithoutAScreenIsLeftAlone() async throws {
        await tryForScreen()
        let isOver = await eventually(within: 10) { self.receiver.currentItem == nil }
        XCTAssertTrue(isOver)
        XCTAssertFalse(receiver.isMuted)
        XCTAssertEqual(receiver.timeControlStatus, .paused)
        await plays("film-a")
    }

    /// Another film is on by the time the try is over, and the menu has got that one ready.
    func testATryForAScreenLeavesWhatTheMenuGotReadySince() async throws {
        await tryForScreen()
        manager.stop()
        XCTAssertNil(receiver.currentItem)
        manager.play([item("film-b")])
        await plays("film-b")
        manager.airPlay.prepare()
        let isReady = await eventually { self.receiver.film == "film-b" && self.receiver.currentItem?.status == .readyToPlay }
        XCTAssertTrue(isReady)
        let isOver = await eventually(within: 10) { !self.receiver.isMuted }
        XCTAssertTrue(isOver)
        XCTAssertEqual(receiver.film, "film-b")
        XCTAssertEqual(receiver.timeControlStatus, .paused)
        await plays("film-b")
        receiver.choose(true)
        await isShown("film-b")
    }
    #endif
}
