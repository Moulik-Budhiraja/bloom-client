import XCTest
@testable import Bloom

/// What the Lock Screen, the Dynamic Island, the system's own card and the Downloads page say, and when.
@MainActor
final class DownloadCardTests: XCTestCase {
    typealias Overview = Downloads.Overview

    private func one(_ share: Double, left: Double? = nil, speed: Double? = nil, isAbout: Bool = false) -> Overview {
        Overview(title: "Ray Gunn", done: 0, count: 1, failed: 0, share: share, left: left, isOver: false, isVideo: true, bytes: 4_200_000_000, isAbout: isAbout, speed: speed)
    }

    private func season(done: Int, failed: Int = 0, left: Double? = nil, speed: Double? = nil, isOver: Bool = false) -> Overview {
        Overview(title: "Pioneer One", done: done, count: 12, failed: failed, share: Double(done) / 12, left: left, isOver: isOver, isVideo: true, bytes: 12_600_000_000, speed: speed)
    }

    func testOne() {
        XCTAssertEqual(one(0.38, left: 700, speed: 4_600_000).progress, "38% of 4.2 GB · 4.6 MB/s")
        XCTAssertEqual(one(0.38, left: 700, speed: 4_600_000).summary, "38% · 4.6 MB/s · 12 min left")
        XCTAssertEqual(one(0.38, left: 700, speed: 4_600_000).contents, "4.2 GB")
        XCTAssertEqual(one(0.38, left: 700, speed: 4_600_000, isAbout: true).progress, "38% of about 4.2 GB · 4.6 MB/s")
        // It stands still, or has only just begun.
        XCTAssertEqual(one(0.38).progress, "38% of 4.2 GB")
        XCTAssertEqual(one(0.38).summary, "38%")
        XCTAssertEqual(one(0).progress, "Waiting")
        XCTAssertEqual(one(0).summary, "Waiting")
        XCTAssertEqual(one(0).contents, "4.2 GB")
        var unknown = one(0.1, speed: 840_000)
        unknown.bytes = 0
        XCTAssertEqual(unknown.progress, "10% · 840 KB/s")
        XCTAssertEqual(unknown.contents, "Downloading")
    }

    func testSeveral() {
        XCTAssertEqual(season(done: 3, left: 2460, speed: 4_600_000).progress, "3 of 12 · 4.6 MB/s")
        XCTAssertEqual(season(done: 3, left: 2460, speed: 4_600_000).summary, "3 of 12 · 4.6 MB/s · 41 min left")
        XCTAssertEqual(season(done: 3).contents, "12 episodes")
        var album = season(done: 3)
        album.isVideo = false
        XCTAssertEqual(album.contents, "12 songs")
        // Its name has the number already.
        var films = season(done: 3)
        films.title = "12 movies"
        XCTAssertEqual(films.contents, "12.6 GB")
    }

    func testHowItEnds() {
        XCTAssertEqual(season(done: 12, isOver: true).standing, "Ready to watch")
        XCTAssertEqual(season(done: 11, failed: 1, isOver: true).standing, "11 downloaded, 1 failed")
        XCTAssertEqual(season(done: 0, failed: 12, isOver: true).standing, "Couldn't be downloaded")
        var song = one(1)
        song.isOver = true
        song.isVideo = false
        XCTAssertEqual(song.standing, "Downloaded")
        XCTAssertEqual(song.summary, "Downloaded")
        XCTAssertNil(one(0.4).standing)
        // One of them that can't be made doesn't make the others a failure.
        XCTAssertEqual([season(done: 11, failed: 1, isOver: true), season(done: 0, failed: 12, isOver: true), season(done: 0, failed: 1)].map(\.hasFailed), [false, true, false])
    }

    /// What goes on later says what it waits for, and never that it failed.
    func testWhatItWaitsFor() {
        var waiting = one(0.38)
        waiting.waits = .app
        XCTAssertEqual([waiting.progress, waiting.summary, waiting.contents], Array(repeating: "Open Bloom to continue", count: 3))
        waiting.waits = .video
        XCTAssertEqual([waiting.progress, waiting.summary, waiting.contents], Array(repeating: "Goes on after the video", count: 3))
        waiting.waits = .server
        XCTAssertEqual(waiting.progress, "Waiting for the server")
        XCTAssertEqual(waiting.contents, "Open Bloom to continue")
        // The system asks the server by itself, so nobody has to do anything.
        waiting.waits = .answer
        XCTAssertEqual([waiting.progress, waiting.summary, waiting.contents], Array(repeating: "Waiting for the server", count: 3))
    }

    func testABrokenConnectionIsNoFailure() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let server = try FakeServer { request in
            if request.path.hasSuffix("/Download") { return .status(503) }
            return .json(#"{"Id":"film","Name":"Film","Type":"Movie","MediaSources":[{"Id":"film","Container":"mkv","Size":4000}]}"#)
        }
        let downloads = Downloads(folder: folder), client = JellyfinClient(base: server.url, token: "t", userID: "11111111", version: "12.4.0")
        downloads.account = "one"
        downloads.waits = [0.02]
        downloads.add([Item(id: "film", name: "Film", type: "Movie")], client: client)
        let hasStopped = await eventually { downloads.entries.first?.failed != nil }
        XCTAssertTrue(hasStopped)
        let overview = try XCTUnwrap(downloads.overview)
        XCTAssertEqual(overview.waits, .server)
        XCTAssertEqual(overview.failed, 0)
        XCTAssertFalse(overview.isOver)
        // Nothing here is made smaller, which is all the system's card is about.
        XCTAssertNil(downloads.conversions)
    }

    #if os(iOS)
    private let now = Date()

    func testWhatAnAwakeAppSays() throws {
        let state = DownloadActivity.state(one(0.38, left: 700, speed: 4_600_000), now: now)
        XCTAssertEqual(state.detail(isOld: false), "38% of 4.2 GB · 4.6 MB/s")
        XCTAssertEqual(try XCTUnwrap(state.ends).timeIntervalSince(now), 700, accuracy: 0.01)
        // Nobody corrected it, so the speed may be long out of date.
        XCTAssertEqual(state.detail(isOld: true), "4.2 GB")
        XCTAssertEqual(try XCTUnwrap(DownloadActivity.content(state, now: now).staleDate).timeIntervalSince(now), 30, accuracy: 0.01)
        // It should have been over before the numbers are too old.
        let last = DownloadActivity.state(one(0.98, left: 12, speed: 4_600_000), now: now)
        XCTAssertEqual(last.detail(isOld: true), "Still downloading")
        XCTAssertEqual(try XCTUnwrap(DownloadActivity.content(last, now: now).staleDate).timeIntervalSince(now), 14, accuracy: 0.01)
    }

    /// Nothing that changes, apart from what goes on by itself.
    func testWhatASleepingAppLeavesBehind() throws {
        for overview in [one(0.38, left: 700, speed: 4_600_000), season(done: 3, left: 700, speed: 4_600_000)] {
            let state = DownloadActivity.state(overview, isAwake: false, now: now)
            XCTAssertNil(state.now)
            for word in ["MB/s", "%", "3 of"] { XCTAssertFalse(state.detail(isOld: false).contains(word)) }
            XCTAssertEqual(try XCTUnwrap(DownloadActivity.content(state).staleDate).timeIntervalSince(now), 702, accuracy: 0.01)
            XCTAssertFalse(state.isLate(isOld: false), "Only the system knows that nobody said anything")
            XCTAssertEqual(state.detail(isOld: true), "Still downloading")
        }
    }

    /// The system wakes the app for a moment in the middle, and the running bar and the time were gone from then on.
    func testAWokenAppLeavesTheBarAlone() {
        let old = DownloadActivity.state(one(0.38, left: 700, speed: 4_600_000), isAwake: false, now: now), later = now + 300
        for share in [0, 0.38] {
            let woken = DownloadActivity.state(one(share), isAwake: false, after: old, now: later)
            XCTAssertEqual(woken, old)
            XCTAssertFalse(DownloadActivity.isWorthSending(woken, after: old, age: 300, isSeen: true, now: later))
        }
        // The app was gone before it could take back the speed. That goes, and the rest stays.
        let open = DownloadActivity.state(one(0.38, left: 700, speed: 4_600_000), now: now), next = DownloadActivity.state(one(0), isAwake: false, after: open, now: later)
        XCTAssertNil(next.now)
        XCTAssertEqual([next.began, next.ends], [open.began, open.ends])
        XCTAssertTrue(DownloadActivity.isWorthSending(next, after: open, age: 300, isSeen: true, now: later))
        XCTAssertEqual(next.detail(isOld: true), "Still downloading")
        // It knows better: how fast it goes, that it stands still, or what it waits for.
        XCTAssertEqual(DownloadActivity.state(one(0.5, left: 100, speed: 4_600_000), isAwake: false, after: old, now: later).ends, later + 100)
        XCTAssertNil(DownloadActivity.state(one(0.4), after: old, now: later).ends)
        var waiting = one(0.4)
        waiting.waits = .server
        XCTAssertNil(DownloadActivity.state(waiting, isAwake: false, after: old, now: later).ends)
        // It stood still when the app fell asleep, or the card was about something else.
        XCTAssertNil(DownloadActivity.state(season(done: 3), isAwake: false, after: old, now: later).ends)
        XCTAssertNil(DownloadActivity.state(one(0.4), isAwake: false, after: DownloadActivity.state(one(0.4), now: now), now: later).ends)
    }

    /// The server started again while the phone was locked. The download went on at once, and the bar stood still until it was over.
    func testTheBarGoesOnAfterAWait() throws {
        let old = DownloadActivity.state(one(0.3, left: 700, speed: 4_600_000), isAwake: false, now: now)
        for wait in [Overview.Wait.answer, .server] {
            var waiting = one(0.3)
            waiting.waits = wait
            let stopped = DownloadActivity.state(waiting, isAwake: false, after: old, now: now + 350), still = DownloadActivity.state(waiting, isAwake: true, after: stopped, now: now + 5000)
            XCTAssertNil(stopped.ends)
            if wait == .answer { XCTAssertEqual(try XCTUnwrap(stopped.share), 0.65, accuracy: 0.001, "the bar stays where it was") } else { XCTAssertNil(stopped.share) }
            XCTAssertFalse(DownloadActivity.isWorthSending(DownloadActivity.state(waiting, isAwake: false, after: stopped, now: now + 5000), after: stopped, age: 4650, now: now + 5000))
            // The app may have been started for this, and hasn't heard anything yet.
            for share in [0, 0.3] {
                let next = DownloadActivity.state(one(share), isAwake: false, after: still, now: now + 6000)
                XCTAssertEqual(next.phase, .coming)
                XCTAssertEqual(try XCTUnwrap(next.ends).timeIntervalSince(now), 6350, accuracy: 0.01)
                XCTAssertEqual(try XCTUnwrap(next.ends).timeIntervalSince(XCTUnwrap(next.began)), 1000, accuracy: 0.01)
                XCTAssertGreaterThan(try XCTUnwrap(next.share), 0)
                XCTAssertEqual(next.detail(isOld: true), "Still downloading")
                XCTAssertEqual(DownloadActivity.state(one(share), isAwake: false, after: next, now: now + 6100), next)
            }
        }
        // It took longer than it should have before it had to wait.
        var waiting = one(0.9)
        waiting.waits = .answer
        let late = DownloadActivity.state(one(0.9), isAwake: false, after: DownloadActivity.state(waiting, isAwake: false, after: old, now: now + 900), now: now + 1000)
        XCTAssertEqual(try XCTUnwrap(late.ends).timeIntervalSince(now), 1000, accuracy: 0.01)
        // A card from the version before has nothing to go on from, and can still be read.
        let before = try JSONDecoder().decode(DownloadActivity.State.self, from: Data(#"{"title":"Ray Gunn","lasting":"4.2 GB","done":0,"phase":"waiting","isLateWhenOld":false}"#.utf8))
        XCTAssertNil(DownloadActivity.state(one(0.3), isAwake: false, after: before, now: now).ends)
    }

    /// The card only named the size for as long as the server was away.
    func testTheSystemTriesAgainInAMinute() {
        let old = DownloadActivity.state(one(0.3, left: 700, speed: 4_600_000), isAwake: false, now: now)
        var delayed = one(0)
        delayed.isDelayed = true
        let state = DownloadActivity.state(delayed, isAwake: false, after: old, now: now + 350)
        XCTAssertEqual(state.detail(isOld: false), "Waiting for the server")
        XCTAssertEqual(state.share, 0)
        XCTAssertNil(state.ends)
        XCTAssertTrue(DownloadActivity.isWorthSending(state, after: old, age: 350, isSeen: true, now: now + 350))
        // Nobody says when it goes on, so it only holds for a while.
        XCTAssertNotNil(DownloadActivity.content(state).staleDate)
        XCTAssertEqual(state.detail(isOld: true), "4.2 GB")
        XCTAssertEqual(delayed.summary, "Waiting for the server")
    }

    func testWhatWaitsOrIsOver() {
        var waiting = one(0.38)
        waiting.waits = .app
        let state = DownloadActivity.state(waiting, now: now)
        XCTAssertEqual(state.phase, .waiting)
        XCTAssertEqual(state.share, 0.38)
        XCTAssertNil(DownloadActivity.content(state).staleDate)
        XCTAssertEqual(state.detail(isOld: true), "Open Bloom to continue")
        waiting.waits = .server
        XCTAssertEqual(DownloadActivity.state(waiting, now: now).detail(isOld: false), "Waiting for the server")
        XCTAssertEqual(DownloadActivity.state(waiting, isAwake: false, now: now).detail(isOld: false), "Open Bloom to continue")
        XCTAssertNil(DownloadActivity.state(waiting, now: now).share, "Nobody knows how much of it is still there")
        waiting.waits = .answer
        XCTAssertEqual(DownloadActivity.state(waiting, isAwake: false, now: now).detail(isOld: true), "Waiting for the server")
        XCTAssertEqual(DownloadActivity.state(waiting, now: now).phase, .waiting)
        XCTAssertEqual(DownloadActivity.state(waiting, now: now).share, 0.38)
        waiting.share = 0
        XCTAssertNil(DownloadActivity.state(waiting, now: now).share)
        XCTAssertEqual(DownloadActivity.state(season(done: 12, isOver: true)).phase, .over)
        XCTAssertEqual(DownloadActivity.state(season(done: 11, failed: 1, isOver: true)).phase, .over)
        XCTAssertEqual(DownloadActivity.state(season(done: 0, failed: 12, isOver: true)).phase, .failed)
        XCTAssertNil(DownloadActivity.state(season(done: 12, isOver: true)).share)
    }

    /// A cancelled download left a card about one from the day before.
    func testOlderOnesGetNoCard() {
        var old = one(1), new = one(0.4)
        (old.isOver, old.batch, new.batch) = (true, now - 86400, now)
        XCTAssertTrue(DownloadActivity.isAnother(old, than: now))
        XCTAssertFalse(DownloadActivity.isAnother(old, than: old.batch), "it was the one on the card")
        XCTAssertFalse(DownloadActivity.isAnother(old, than: nil), "the app was closed meanwhile")
        XCTAssertFalse(DownloadActivity.isAnother(new, than: old.batch))
        (old.isOver, old.waits) = (false, .server)
        XCTAssertTrue(DownloadActivity.isAnother(old, than: now))
        old.waits = nil
        XCTAssertFalse(DownloadActivity.isAnother(old, than: now), "it's on its way again")
    }

    func testWhatIsSentWhen() {
        func state(_ share: Double, _ left: Double?, _ speed: Double?, isAwake: Bool = true, after: Double = 0) -> DownloadActivity.State { DownloadActivity.state(one(share, left: left, speed: speed), isAwake: isAwake, now: now + after) }
        let first = state(0.5, 100, 4_600_000)
        func isWorthIt(_ new: DownloadActivity.State, isSeen: Bool, age: TimeInterval = 5) -> Bool { DownloadActivity.isWorthSending(new, after: first, age: age, isSeen: isSeen, now: now + age) }
        // It runs as expected, and only the numbers changed.
        XCTAssertFalse(isWorthIt(state(0.525, 95, 4_700_000, after: 5), isSeen: false))
        XCTAssertTrue(isWorthIt(state(0.525, 95, 4_700_000, after: 5), isSeen: true))
        // The same numbers have to be said again before they're taken for old.
        XCTAssertFalse(isWorthIt(state(0.525, 95, 4_600_000, after: 5).with(first.now), isSeen: true))
        XCTAssertTrue(isWorthIt(state(0.55, 84, 4_600_000, after: 16).with(first.now), isSeen: true, age: 16))
        // It came to a standstill, or the app falls asleep.
        XCTAssertTrue(isWorthIt(state(0.5, nil, nil, after: 5), isSeen: true))
        XCTAssertTrue(isWorthIt(state(0.525, 95, 4_600_000, isAwake: false, after: 5), isSeen: true))
        // Its pictures are here.
        var drawn = first
        drawn.art = "film.art"
        XCTAssertTrue(isWorthIt(drawn, isSeen: false, age: 0))
    }

    /// The system takes no more than 4 KB.
    func testAStateIsSmall() throws {
        var overview = one(0.38, left: 700, speed: 4_600_000)
        overview.title = String(repeating: "Dr. Strangelove or: How I Learned to Stop Worrying and Love the Bomb ", count: 4)
        var state = DownloadActivity.state(overview)
        (state.art, state.logo) = (UUID().uuidString + ".art", UUID().uuidString + ".logo")
        XCTAssertLessThan(try JSONEncoder().encode(state).count, 2000)
    }

    // MARK: Pictures

    private func drawing(_ width: Int, _ height: Int, _ part: CGRect, isOpaque: Bool = false) throws -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = isOpaque
        return try XCTUnwrap(UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format).image { context in
            UIColor.white.setFill()
            context.fill(part)
        }.pngData())
    }

    func testPicturesAreMadeToFit() throws {
        let art = try XCTUnwrap(DownloadArt.picture(drawing(3840, 2160, CGRect(x: 0, y: 0, width: 900, height: 900), isOpaque: true)).flatMap(UIImage.init))
        XCTAssertEqual(art.size, CGSize(width: 960, height: 540))
        // The empty edges are gone, so that it's in line with the bar below.
        let logo = try XCTUnwrap(DownloadArt.logo(drawing(600, 300, CGRect(x: 100, y: 40, width: 400, height: 80))).flatMap(UIImage.init))
        XCTAssertEqual(logo.size, CGSize(width: 400, height: 80))
        XCTAssertNil(try DownloadArt.logo(drawing(600, 300, .zero)))
        XCTAssertNil(DownloadArt.picture(Data("no picture".utf8)))
    }

    func testPicturesReachTheExtension() throws {
        let name = UUID().uuidString + ".art", other = UUID().uuidString + ".art", data = Data(repeating: 7, count: 150_000)
        XCTAssertEqual(DownloadArt.leave(data, name), name)
        XCTAssertEqual(DownloadArt.leave(Data([1]), other), other)
        XCTAssertEqual(DownloadPictures.read(name), data)
        // In the part that belongs to it, which is the only one it can read.
        var found: CFTypeRef?
        SecItemCopyMatching(DownloadPictures.query(name).merging([kSecReturnAttributes as String: true]) { $1 } as CFDictionary, &found)
        XCTAssertEqual((found as? [String: Any])?[kSecAttrAccessGroup as String].map { "\($0)".hasSuffix(Bundle.main.bundleIdentifier! + ".Activity") }, true)
        DownloadArt.keep(only: [name])
        XCTAssertEqual(DownloadPictures.read(name), data)
        XCTAssertNil(DownloadPictures.read(other))
        DownloadArt.keep(only: [])
        XCTAssertNil(DownloadPictures.read(name))
    }
    #endif
}

#if os(iOS)
private extension DownloadStatus.ContentState {
    func with(_ now: String?) -> Self {
        var new = self
        new.now = now
        return new
    }
}
#endif
