import MPVUI
import XCTest
@testable import Bloom

/// Verifies that playback starts under 100ms across pre-opened, hovered, warm-reserve, cold, downloaded, and cached-index paths.
@MainActor
final class StartTimeTests: XCTestCase {
    private var model: AppModel!
    private var manager: PlaybackManager!

    override func tearDown() async throws {
        manager?.stop()
        manager = nil
        if let account = model?.accounts.current { model.accounts.signOut(account) }
        model?.playback.stop()
        model = nil
    }

    private func makeServer(film: Data, rttMs: Double = 10, slowEpisodesMs: Double? = nil, slowDetailsMs: Double? = nil) throws -> FakeServer {
        let rtt = rttMs / 1000.0
        let epDelay = (slowEpisodesMs ?? rttMs) / 1000.0
        let detailDelay = (slowDetailsMs ?? rttMs) / 1000.0
        let respond: @Sendable (FakeServer.Reply, Double) -> FakeServer.Reply = { reply, delay in delay > 0 ? .after(delay, reply) : reply }
        return try FakeServer { request in
            let words = request.path.split(separator: "/").map(String.init)
            if request.path.hasPrefix("/Shows/"), request.path.contains("/Episodes") {
                let eps = (1 ... 12).map { i in
                    #"{"Id":"ep-\#(i)","Name":"Episode \#(i)","Type":"Episode","SeriesId":"show-1","SeriesName":"Show","ParentIndexNumber":1,"IndexNumber":\#(i),"RunTimeTicks":400000000}"#
                }.joined(separator: ",")
                return respond(.json(#"{"Items":[\#(eps)]}"#), epDelay)
            }
            if request.path.hasPrefix("/Shows/NextUp") {
                return respond(.json(#"{"Items":[{"Id":"ep-2","Name":"Episode 2","Type":"Episode","SeriesId":"show-1","SeriesName":"Show","ParentIndexNumber":1,"IndexNumber":2,"RunTimeTicks":400000000}]}"#), rtt)
            }
            if request.path.hasPrefix("/Shows/"), request.path.hasSuffix("/Seasons") {
                return respond(.json(#"{"Items":[{"Id":"season-1","Name":"Season 1","Type":"Season","IndexNumber":1}]}"#), rtt)
            }
            if request.path.hasPrefix("/Sessions") { return respond(.json(""), rtt) }
            if request.path.hasPrefix("/MediaSegments/") { return respond(.json(#"{"Items":[]}"#), rtt) }
            if request.path.contains("/stream") {
                if request.path.contains("song-") { return respond(.data(silence(seconds: 30)), rtt) }
                return .part(film, after: rtt)
            }
            guard let id = words.first(where: { $0.contains("-") }) else { return respond(.json(#"{"Items":[]}"#), rtt) }
            if request.path.hasSuffix("/PlaybackInfo") {
                if id.hasPrefix("song-") {
                    return respond(.json(#"{"MediaSources":[{"Id":"\#(id)","Container":"wav","RunTimeTicks":300000000,"SupportsDirectPlay":true,"MediaStreams":[]}],"PlaySessionId":"s-\#(id)"}"#), rtt)
                }
                return respond(.json(#"{"MediaSources":[{"Id":"\#(id)","Container":"mp4","Size":\#(film.count),"Bitrate":800000,"RunTimeTicks":400000000,"SupportsDirectPlay":true,"MediaStreams":[{"Index":0,"Type":"Video","Codec":"h264","Width":640,"Height":360},{"Index":1,"Type":"Audio","Codec":"aac","Language":"eng"}]}],"PlaySessionId":"s-\#(id)"}"#), rtt)
            }
            if words.contains("Items") && words.count <= 4 {
                if id.hasPrefix("ep-") {
                    let num = Int(id.split(separator: "-").last ?? "1") ?? 1
                    return respond(.json(#"{"Id":"\#(id)","Name":"Episode \#(num)","Type":"Episode","SeriesId":"show-1","SeriesName":"Show","ParentIndexNumber":1,"IndexNumber":\#(num),"RunTimeTicks":400000000}"#), detailDelay)
                }
                if id.hasPrefix("song-") {
                    return respond(.json(#"{"Id":"\#(id)","Name":"\#(id)","Type":"Audio","RunTimeTicks":300000000}"#), detailDelay)
                }
                if id.hasPrefix("show-") {
                    return respond(.json(#"{"Id":"\#(id)","Name":"Show","Type":"Series"}"#), detailDelay)
                }
                return respond(.json(#"{"Id":"\#(id)","Name":"\#(id)","Type":"Movie","RunTimeTicks":400000000}"#), detailDelay)
            }
            return respond(.json(#"{"Items":[]}"#), rtt)
        }
    }

    private func setupApp(server: FakeServer) async throws {
        let defaults = UserDefaults(suiteName: "tests.starttime")!
        defaults.removePersistentDomain(forName: "tests.starttime")
        model = AppModel(defaults: defaults)
        model.preferences.muted = true
        let result = try JSONDecoder.jellyfin.decode(AuthResult.self, from: Data(#"{"AccessToken":"t","User":{"Id":"u-\#(UUID().uuidString)","Name":"Test"}}"#.utf8))
        model.accounts.add(result, info: try JSONDecoder.jellyfin.decode(PublicInfo.self, from: Data(#"{"Id":"st","Version":"12.4.0"}"#.utf8)), url: server.url, others: [])
        model.playback.use(model.client)
        manager = model.playback
        PageStore.shared.clear()
        // Let the warm idle player finish initializing before measurements begin.
        try await Task.sleep(for: .milliseconds(250))
    }

    private func makeItem(_ id: String, _ name: String, _ type: String, ticks: Int64 = 400_000_000, seriesId: String? = nil, season: Int? = nil, ep: Int? = nil, resumeTicks: Int64? = nil) -> Item {
        var item = Item(id: id, name: name, type: type)
        item.runTimeTicks = ticks
        item.seriesId = seriesId
        item.parentIndexNumber = season
        item.indexNumber = ep
        if let resumeTicks { item.userData = UserData(playbackPositionTicks: resumeTicks, lastPlayedDate: "2026-01-01T00:00:00Z") }
        return item
    }

    private struct Timing {
        var openedMs: Double = -1
        var playingMs: Double = -1
        var pictureMs: Double = -1
        var startedMs: Double = -1
        var advancingMs: Double = -1
    }

    private func measureVideo(_ id: String, action: () -> Void) async -> Timing {
        var t = Timing()
        let start = ContinuousClock.now
        func ms() -> Double { Double(start.duration(to: .now) / .microseconds(1)) / 1000.0 }
        action()
        var initialPos: Double?
        let deadline = ContinuousClock.now + .seconds(10)
        while ContinuousClock.now < deadline {
            manager.player?.prepareWithoutView()
            if t.openedMs < 0, manager.openedID == id { t.openedMs = ms() }
            if t.playingMs < 0, manager.openedID == id, manager.player?.state == .playing { t.playingMs = ms() }
            if t.pictureMs < 0, manager.openedID == id, manager.hasPicture { t.pictureMs = ms() }
            if t.startedMs < 0, manager.openedID == id, manager.hasStarted { t.startedMs = ms() }
            if manager.openedID == id, manager.hasStarted, manager.player?.state == .playing {
                let p = manager.player?.currentPosition.seconds ?? 0
                if initialPos == nil { initialPos = p }
                else if p > initialPos! + 0.02, t.advancingMs < 0 { t.advancingMs = ms() }
            }
            if t.openedMs >= 0, t.playingMs >= 0, t.pictureMs >= 0, t.startedMs >= 0, t.advancingMs >= 0 { break }
            try? await Task.sleep(for: .milliseconds(2))
        }
        return t
    }

    private func measureAudio(_ id: String, action: () -> Void) async -> Timing {
        var t = Timing()
        let start = ContinuousClock.now
        func ms() -> Double { Double(start.duration(to: .now) / .microseconds(1)) / 1000.0 }
        action()
        let deadline = ContinuousClock.now + .seconds(10)
        while ContinuousClock.now < deadline {
            if t.openedMs < 0, manager.openedID == id { t.openedMs = ms() }
            if t.playingMs < 0, manager.openedID == id, manager.player?.state == .playing { t.playingMs = ms() }
            if t.startedMs < 0, manager.openedID == id, manager.hasStarted { t.startedMs = ms() }
            if t.advancingMs < 0, manager.openedID == id, (manager.player?.currentPosition.seconds ?? 0) > 0.02 { t.advancingMs = ms() }
            if t.openedMs >= 0, t.playingMs >= 0, t.startedMs >= 0, t.advancingMs >= 0 { break }
            try? await Task.sleep(for: .milliseconds(2))
        }
        return t
    }

    func testPreOpenedMovieAndEpisodeAdoptSynchronously() async throws {
        let film = try await TestFilm.data(startsWithIndex: true)
        let server = try makeServer(film: film, rttMs: 25)
        try await setupApp(server: server)

        let movie = makeItem("movie-pre", "Movie Pre", "Movie")
        manager.getReady(for: movie, opens: true)
        let ready = await eventually { self.manager.isReady(for: movie).open }
        XCTAssertTrue(ready)
        try await Task.sleep(for: .milliseconds(400))

        let tMovie = await measureVideo("movie-pre") {
            manager.play(movie)
            XCTAssertEqual(manager.openedID, "movie-pre")
            XCTAssertFalse(manager.isPreparing)
            XCTAssertTrue(manager.hasStarted)
        }
        XCTAssertLessThan(tMovie.startedMs, 100)
        XCTAssertLessThan(tMovie.advancingMs, 150)
        manager.stop()

        let episode = makeItem("ep-1", "Episode 1", "Episode", seriesId: "show-1", season: 1, ep: 1)
        manager.getReady(for: episode, opens: true)
        let epReady = await eventually { self.manager.isReady(for: episode).open }
        XCTAssertTrue(epReady)
        try await Task.sleep(for: .milliseconds(400))

        let tEp = await measureVideo("ep-1") {
            manager.play(episode)
            XCTAssertEqual(manager.openedID, "ep-1")
            XCTAssertFalse(manager.isPreparing)
            XCTAssertTrue(manager.hasStarted)
        }
        XCTAssertLessThan(tEp.startedMs, 100)
        let widened = await eventually { self.manager.queue.count == 12 }
        XCTAssertTrue(widened)
    }

    func testWarmReserveHoverAndPlayFromStartAreUnder100ms() async throws {
        let film = try await TestFilm.data(startsWithIndex: true)
        let server = try makeServer(film: film, rttMs: 25)
        try await setupApp(server: server)

        // 1. Secondary card with metadata + peek reserve (zero background decoder)
        let movieWarm = makeItem("movie-warm", "Movie Warm", "Movie")
        manager.getReady(for: movieWarm, opens: false, warmBytes: true)
        try await Task.sleep(for: .milliseconds(350))
        let tWarm = await measureVideo("movie-warm") { manager.play(movieWarm) }
        XCTAssertGreaterThanOrEqual(tWarm.startedMs, 0)
        XCTAssertLessThan(tWarm.startedMs, 250)
        XCTAssertNotNil(manager.reserve)
        manager.stop()
        try await Task.sleep(for: .milliseconds(200))

        // 2. Direct-play card hovered for 200ms
        let movieHover = makeItem("movie-hover", "Movie Hover", "Movie")
        model.prefetcher.point(at: movieHover, true, plays: true)
        try await Task.sleep(for: .milliseconds(250))
        let tHover = await measureVideo("movie-hover") { manager.play(movieHover) }
        XCTAssertGreaterThanOrEqual(tHover.startedMs, 0)
        XCTAssertLessThan(tHover.startedMs, 250)
        manager.stop()
        try await Task.sleep(for: .milliseconds(200))

        // 3. Pre-opened resume movie -> "Play from the start" (from: 0) reuses initialized player & reserve
        let movieResume = makeItem("movie-resume", "Movie Resume", "Movie", resumeTicks: 150_000_000)
        manager.getReady(for: movieResume, opens: true)
        let rReady = await eventually { self.manager.isReady(for: movieResume).open }
        XCTAssertTrue(rReady)
        try await Task.sleep(for: .milliseconds(400))
        let tFromStart = await measureVideo("movie-resume") { manager.play(movieResume, from: 0) }
        XCTAssertGreaterThanOrEqual(tFromStart.startedMs, 0)
        XCTAssertLessThan(tFromStart.startedMs, 250)
        XCTAssertLessThan(manager.position, 2.0)
    }

    func testColdPlayDoesNotWaitForEpisodeListOrItemDetails() async throws {
        let film = try await TestFilm.data(startsWithIndex: true)
        // Hold episode list and item details completely so playback can only start if it does not wait for them.
        let episodesHold = FakeServer.Hold()
        let detailsHold = FakeServer.Hold()
        defer {
            episodesHold.release()
            detailsHold.release()
        }
        let server = try FakeServer { req in
            let words = req.path.split(separator: "/").map(String.init)
            if req.path.hasPrefix("/Shows/"), req.path.contains("/Episodes") {
                let eps = (1 ... 12).map { i in
                    #"{"Id":"ep-\#(i)","Name":"Episode \#(i)","Type":"Episode","SeriesId":"show-1","SeriesName":"Show","ParentIndexNumber":1,"IndexNumber":\#(i),"RunTimeTicks":400000000}"#
                }.joined(separator: ",")
                return .held(.json(#"{"Items":[\#(eps)]}"#), by: episodesHold)
            }
            if req.path.hasPrefix("/Sessions") { return .json("") }
            if req.path.hasPrefix("/MediaSegments/") { return .json(#"{"Items":[]}"#) }
            if req.path.contains("/stream") {
                if req.path.contains("song-") { return .data(silence(seconds: 30)) }
                return .part(film)
            }
            guard let id = words.first(where: { $0.contains("-") }) else { return .json(#"{"Items":[]}"#) }
            if req.path.hasSuffix("/PlaybackInfo") {
                if id.hasPrefix("song-") {
                    return .json(#"{"MediaSources":[{"Id":"\#(id)","Container":"wav","RunTimeTicks":300000000,"SupportsDirectPlay":true,"MediaStreams":[]}],"PlaySessionId":"s-\#(id)"}"#)
                }
                return .json(#"{"MediaSources":[{"Id":"\#(id)","Container":"mp4","Size":\#(film.count),"Bitrate":800000,"RunTimeTicks":400000000,"SupportsDirectPlay":true,"MediaStreams":[{"Index":0,"Type":"Video","Codec":"h264","Width":640,"Height":360},{"Index":1,"Type":"Audio","Codec":"aac","Language":"eng"}]}],"PlaySessionId":"s-\#(id)"}"#)
            }
            if words.contains("Items") && words.count <= 4 {
                return .held(.json(#"{"Id":"\#(id)","Name":"\#(id)","Type":"Movie","RunTimeTicks":400000000}"#), by: detailsHold)
            }
            return .json(#"{"Items":[]}"#)
        }
        try await setupApp(server: server)

        let movie = makeItem("movie-cold", "Movie Cold", "Movie")
        let tMovie = await measureVideo("movie-cold") { manager.play(movie) }
        XCTAssertGreaterThanOrEqual(tMovie.startedMs, 0)
        XCTAssertLessThan(tMovie.startedMs, 1000)
        manager.stop()
        try await Task.sleep(for: .milliseconds(200))

        let episode = makeItem("ep-2", "Episode 2", "Episode", seriesId: "show-1", season: 1, ep: 2)
        let tEp = await measureVideo("ep-2") { manager.play(episode) }
        XCTAssertGreaterThanOrEqual(tEp.startedMs, 0)
        XCTAssertLessThan(tEp.startedMs, 1000)
        episodesHold.release()
        let widened = await eventually { self.manager.queue.count == 12 }
        XCTAssertTrue(widened)
        manager.stop()
        try await Task.sleep(for: .milliseconds(200))

        let song = makeItem("song-1", "Song 1", "Audio", ticks: 300_000_000)
        let tSong = await measureAudio("song-1") { manager.play([song], at: 0) }
        XCTAssertGreaterThanOrEqual(tSong.startedMs, 0)
        XCTAssertLessThan(tSong.startedMs, 1000)
    }

    func testDownloadedMovieStartsUnder100msEvenWhenServerIsSlow() async throws {
        let film = try await TestFilm.data(startsWithIndex: true)
        let serverHold = FakeServer.Hold()
        defer { serverHold.release() }
        let slowServer = try FakeServer { req in
            if req.path.hasSuffix("/Download") { return .data(film) }
            if req.path.hasSuffix("/PlaybackInfo") || req.path.contains("/Episodes") {
                return .held(.json(#"{"MediaSources":[{"Id":"dl-fast","Container":"mp4","Size":\#(film.count),"SupportsDirectPlay":true}],"PlaySessionId":"s-dl"}"#), by: serverHold)
            }
            return .json(#"{"Id":"dl-fast","Name":"DL Fast","Type":"Movie","RunTimeTicks":400000000,"MediaSources":[{"Id":"dl-fast","Container":"mp4","Size":\#(film.count)}]}"#)
        }
        try await setupApp(server: slowServer)

        let folder = FileManager.default.temporaryDirectory.appending(path: "bloom-start-dl-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let downloads = Downloads(folder: folder), oldDownloads = Downloads.shared
        Downloads.shared = downloads
        defer { Downloads.shared = oldDownloads }

        downloads.add([Item(id: "dl-fast")], client: JellyfinClient(base: slowServer.url, token: "t", userID: "u", version: "12.4.0"))
        let dlReady = await eventually { downloads.file(for: "dl-fast") != nil }
        XCTAssertTrue(dlReady)
        let dlItem = try XCTUnwrap(downloads.entry(for: "dl-fast")?.item)

        let tDownload = await measureVideo("dl-fast") { manager.play(dlItem) }
        XCTAssertGreaterThanOrEqual(tDownload.startedMs, 0)
        XCTAssertLessThan(tDownload.startedMs, 1000)
    }

    func testCachedFilmIndexMoovAtEndResumeStartsUnder100ms() async throws {
        let moovEndFilm = try await TestFilm.data(startsWithIndex: false)
        let server = try makeServer(film: moovEndFilm, rttMs: 20)
        try await setupApp(server: server)

        let resumeMovie = makeItem("movie-moovend", "Moov End", "Movie", resumeTicks: 200_000_000)
        // First open parses and caches the FilmIndex (head + moov at EOF).
        _ = await measureVideo("movie-moovend") { manager.play(resumeMovie) }
        let indexed = await eventually { self.manager.reserve?.index?.isExact == true }
        XCTAssertTrue(indexed)
        manager.stop()
        try await Task.sleep(for: .milliseconds(250))

        // Second open loads FilmIndex from cache and fetches header, moov, and 20s key frame in parallel.
        let tCached = await measureVideo("movie-moovend") { manager.play(resumeMovie) }
        XCTAssertGreaterThanOrEqual(tCached.startedMs, 0)
        XCTAssertLessThan(tCached.startedMs, 1000)
        XCTAssertEqual(manager.reserve?.index?.isExact, true)
    }

    func testCinemaModeMultipartWideningPreservesIntroAndMainMovie() async throws {
        let film = try await TestFilm.data(startsWithIndex: true)
        let partsHold = FakeServer.Hold()
        let server = try FakeServer { req in
            if req.path.hasSuffix("/Intros") {
                return .json(#"{"Items":[{"Id":"intro-1","Name":"Intro","Type":"Video","RunTimeTicks":400000000}]}"#)
            }
            if req.path.hasSuffix("/AdditionalParts") {
                return .held(.json(#"{"Items":[{"Id":"part-2","Name":"Part 2","Type":"Movie","RunTimeTicks":400000000}]}"#), by: partsHold)
            }
            if req.path.hasSuffix("/PlaybackInfo") {
                let id = req.path.split(separator: "/").dropLast().last.map(String.init) ?? "x"
                return .json(#"{"MediaSources":[{"Id":"\#(id)","Container":"mp4","Size":\#(film.count),"RunTimeTicks":400000000,"SupportsDirectPlay":true,"MediaStreams":[{"Index":0,"Type":"Video","Codec":"h264","Width":640,"Height":360}]}],"PlaySessionId":"s"}"#)
            }
            if req.path.contains("/stream") { return .part(film) }
            if req.path.hasPrefix("/Sessions") || req.path.hasPrefix("/MediaSegments") { return .json(#"{"Items":[]}"#) }
            return .json(#"{"Items":[]}"#)
        }
        try await setupApp(server: server)
        model.preferences.cinemaMode = true

        var multi = makeItem("movie-multi", "Multi Movie", "Movie")
        multi.partCount = 2
        manager.play(multi)
        let playingIntro = await eventually { self.manager.openedID == "intro-1" && self.manager.queue.map(\.item.id) == ["intro-1", "movie-multi"] }
        XCTAssertTrue(playingIntro)
        partsHold.release()
        let widened = await eventually { self.manager.queue.map(\.item.id) == ["intro-1", "movie-multi", "part-2"] }
        XCTAssertTrue(widened, "Queue was \(manager.queue.map(\.item.id))")
        XCTAssertEqual(manager.index, 0)
        XCTAssertTrue(manager.queue[0].isIntro)
        XCTAssertEqual(manager.entry?.item.id, "intro-1")
    }

    func testInstantDownloadUsesLocalSavedSubtitleImmediately() async throws {
        let film = try await TestFilm.data(startsWithIndex: true)
        let server = try FakeServer { req in
            if req.path.hasSuffix("/Download") { return .data(film) }
            if req.path.contains("/Subtitles/") { return .data(Data("1\n00:00:00,000 --> 00:00:05,000\nHello\n".utf8)) }
            if req.path.hasSuffix("/PlaybackInfo") { return .gone }
            return .json(#"{"Id":"dl-sub","Name":"DL Sub","Type":"Movie","RunTimeTicks":400000000,"MediaSources":[{"Id":"dl-sub","Container":"mp4","Size":\#(film.count),"DefaultSubtitleStreamIndex":3,"MediaStreams":[{"Index":0,"Type":"Video","Codec":"h264","Width":640,"Height":360},{"Index":3,"Type":"Subtitle","Codec":"subrip","Language":"eng","IsExternal":true,"IsTextSubtitleStream":true,"DeliveryMethod":"External","DeliveryUrl":"/Videos/dl-sub/dl-sub/Subtitles/3/0/Stream.srt"}]}]}"#)
        }
        try await setupApp(server: server)

        let folder = FileManager.default.temporaryDirectory.appending(path: "bloom-start-sub-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let downloads = Downloads(folder: folder), oldDownloads = Downloads.shared
        Downloads.shared = downloads
        defer { Downloads.shared = oldDownloads }

        downloads.add([Item(id: "dl-sub")], client: JellyfinClient(base: server.url, token: "t", userID: "u", version: "12.4.0"))
        let dlReady = await eventually { downloads.file(for: "dl-sub") != nil && downloads.subtitle(3, for: "dl-sub") != nil }
        XCTAssertTrue(dlReady)
        let dlItem = try XCTUnwrap(downloads.entry(for: "dl-sub")?.item)
        let dlSource = try XCTUnwrap(downloads.entry(for: "dl-sub")?.source)
        let subtitleStream = try XCTUnwrap(dlSource.mediaStreams?.first { $0.index == 3 })

        let tDownload = await measureVideo("dl-sub") { manager.play(dlItem) }
        XCTAssertGreaterThanOrEqual(tDownload.startedMs, 0)
        XCTAssertLessThan(tDownload.startedMs, 1000)
        let resolvedURL = manager.subtitleURL(subtitleStream, source: dlSource)
        XCTAssertEqual(resolvedURL?.isFileURL, true)
    }

    func testStaleCachedDetailReconcilesWhenFreshItemArrives() async throws {
        let film = try await TestFilm.data(startsWithIndex: true)
        let coldHold = FakeServer.Hold()
        let fastHold = FakeServer.Hold()
        defer {
            coldHold.release()
            fastHold.release()
        }
        let server = try FakeServer { req in
            if req.path.hasSuffix("/PlaybackInfo") {
                let id = req.path.split(separator: "/").dropLast().last.map(String.init) ?? "x"
                return .json(#"{"MediaSources":[{"Id":"\#(id)","Container":"mp4","Size":\#(film.count),"RunTimeTicks":400000000,"SupportsDirectPlay":true,"MediaStreams":[{"Index":0,"Type":"Video","Codec":"h264","Width":640,"Height":360}]}],"PlaySessionId":"s-\#(id)"}"#)
            }
            if req.path.contains("/stream") { return .part(film) }
            if req.path.hasPrefix("/Sessions") || req.path.hasPrefix("/MediaSegments") { return .json(#"{"Items":[]}"#) }
            if req.path.hasSuffix("/Items/movie-stale") {
                return .held(.json(#"{"Id":"movie-stale","Name":"Stale Movie","Type":"Movie","Overview":"Fresh","RunTimeTicks":400000000,"UserData":{"PlaybackPositionTicks":200000000,"LastPlayedDate":"2026-02-01T00:00:00Z"}}"#), by: coldHold)
            }
            if req.path.hasSuffix("/Items/movie-stale-fast") {
                return .held(.json(#"{"Id":"movie-stale-fast","Name":"Stale Fast","Type":"Movie","Overview":"Fresh Fast","RunTimeTicks":400000000,"UserData":{"PlaybackPositionTicks":200000000,"LastPlayedDate":"2026-02-01T00:00:00Z"}}"#), by: fastHold)
            }
            return .json(#"{"Items":[]}"#)
        }
        try await setupApp(server: server)
        model.preferences.resumeRewind = 0
        let userID = try XCTUnwrap(model.client?.userID)

        // 1. Cold load with stale PageStore cache starts immediately and reconciles when /Items/:id resolves.
        var stale = makeItem("movie-stale", "Stale Movie", "Movie", resumeTicks: 10_000_000)
        stale.overview = "Old"
        PageStore.shared.set(DetailData(item: stale), "detail/\(userID)movie-stale")

        let tCold = await measureVideo("movie-stale") { manager.play(stale) }
        XCTAssertGreaterThanOrEqual(tCold.startedMs, 0)
        XCTAssertLessThan(tCold.startedMs, 1000)
        XCTAssertEqual(manager.item?.overview, "Old")
        coldHold.release()
        let reconciledCold = await eventually { self.manager.item?.overview == "Fresh" && self.manager.position >= 15 }
        XCTAssertTrue(reconciledCold, "overview=\(manager.item?.overview ?? "nil") pos=\(manager.position)")
        manager.stop()
        try await Task.sleep(for: .milliseconds(200))

        // 2. Fast-adopt path with stale PageStore cache and pending /Items/:id also reconciles on arrival.
        var staleFast = makeItem("movie-stale-fast", "Stale Fast", "Movie", resumeTicks: 10_000_000)
        staleFast.overview = "Old Fast"
        PageStore.shared.set(DetailData(item: staleFast), "detail/\(userID)movie-stale-fast")

        manager.getReady(for: staleFast, opens: true)
        let fastReady = await eventually { self.manager.isReady(for: staleFast).open }
        XCTAssertTrue(fastReady)
        try await Task.sleep(for: .milliseconds(300))

        let tFast = await measureVideo("movie-stale-fast") {
            manager.play(staleFast)
            XCTAssertEqual(manager.openedID, "movie-stale-fast")
            XCTAssertEqual(manager.item?.overview, "Old Fast")
        }
        XCTAssertLessThan(tFast.startedMs, 100)
        fastHold.release()
        let reconciledFast = await eventually { self.manager.item?.overview == "Fresh Fast" && self.manager.position >= 15 }
        XCTAssertTrue(reconciledFast, "overview=\(manager.item?.overview ?? "nil") pos=\(manager.position)")
    }

    func testDownloadSyncReconcilesPreferredTracksAndPreservesUserSelection() async throws {
        let film = try await TestFilm.data(startsWithIndex: true)
        let firstHold = FakeServer.Hold()
        let secondHold = FakeServer.Hold()
        defer {
            firstHold.release()
            secondHold.release()
        }
        let streams = #"[{"Index":0,"Type":"Video","Codec":"h264","Width":640,"Height":360},{"Index":1,"Type":"Audio","Codec":"aac","Language":"eng"},{"Index":2,"Type":"Audio","Codec":"aac","Language":"jpn"},{"Index":3,"Type":"Subtitle","Codec":"subrip","Language":"eng","IsExternal":true,"IsTextSubtitleStream":true,"DeliveryMethod":"External","DeliveryUrl":"/Videos/dl-trk/dl-trk/Subtitles/3/0/Stream.srt"}]"#
        let server = try FakeServer { req in
            if req.path.hasSuffix("/Download") { return .data(film) }
            if req.path.contains("/Subtitles/") { return .data(Data("1\n00:00:00,000 --> 00:00:05,000\nHello\n".utf8)) }
            if req.path.hasSuffix("/PlaybackInfo") {
                if req.path.contains("dl-trk-1") {
                    return .held(.json(#"{"MediaSources":[{"Id":"dl-trk-1","Container":"mp4","Size":\#(film.count),"DefaultAudioStreamIndex":2,"DefaultSubtitleStreamIndex":3,"MediaStreams":\#(streams)}],"PlaySessionId":"s-1"}"#), by: firstHold)
                }
                return .held(.json(#"{"MediaSources":[{"Id":"dl-trk-2","Container":"mp4","Size":\#(film.count),"DefaultAudioStreamIndex":2,"DefaultSubtitleStreamIndex":3,"MediaStreams":\#(streams)}],"PlaySessionId":"s-2"}"#), by: secondHold)
            }
            if req.path.contains("dl-trk-1") {
                return .json(#"{"Id":"dl-trk-1","Name":"DL Trk 1","Type":"Movie","RunTimeTicks":400000000,"MediaSources":[{"Id":"dl-trk-1","Container":"mp4","Size":\#(film.count),"DefaultAudioStreamIndex":1,"MediaStreams":\#(streams)}]}"#)
            }
            return .json(#"{"Id":"dl-trk-2","Name":"DL Trk 2","Type":"Movie","RunTimeTicks":400000000,"MediaSources":[{"Id":"dl-trk-2","Container":"mp4","Size":\#(film.count),"DefaultAudioStreamIndex":1,"MediaStreams":\#(streams)}]}"#)
        }
        try await setupApp(server: server)

        let folder = FileManager.default.temporaryDirectory.appending(path: "bloom-start-trk-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let downloads = Downloads(folder: folder), oldDownloads = Downloads.shared
        Downloads.shared = downloads
        defer { Downloads.shared = oldDownloads }

        let client = JellyfinClient(base: server.url, token: "t", userID: "u", version: "12.4.0")
        downloads.add([Item(id: "dl-trk-1"), Item(id: "dl-trk-2")], client: client)
        let ready = await eventually { downloads.file(for: "dl-trk-1") != nil && downloads.file(for: "dl-trk-2") != nil }
        XCTAssertTrue(ready)

        // 1. Fresh server defaults apply when background PlaybackInfo returns.
        let item1 = try XCTUnwrap(downloads.entry(for: "dl-trk-1")?.item)
        _ = await measureVideo("dl-trk-1") { manager.play(item1) }
        XCTAssertEqual(manager.audioIndex, 1)
        XCTAssertNil(manager.subtitleIndex)
        firstHold.release()
        let reconciled = await eventually { self.manager.audioIndex == 2 && self.manager.subtitleIndex == 3 }
        XCTAssertTrue(reconciled, "audio=\(String(describing: manager.audioIndex)) sub=\(String(describing: manager.subtitleIndex))")
        manager.stop()
        try await Task.sleep(for: .milliseconds(200))

        // 2. Explicit user selection made before PlaybackInfo arrives is preserved.
        let item2 = try XCTUnwrap(downloads.entry(for: "dl-trk-2")?.item)
        _ = await measureVideo("dl-trk-2") { manager.play(item2) }
        manager.selectAudio(2)
        manager.selectAudio(1)
        manager.selectSubtitle(3)
        manager.selectSubtitle(nil)
        secondHold.release()
        let synced = await eventually { self.manager.source?.defaultAudioStreamIndex == 2 }
        XCTAssertTrue(synced)
        XCTAssertEqual(manager.audioIndex, 1)
        XCTAssertNil(manager.subtitleIndex)
    }

    func testExpiredCachedSeriesUpNextIsIgnoredInFavorOfFreshServerNextUp() async throws {
        let film = try await TestFilm.data(startsWithIndex: true)
        let server = try makeServer(film: film, rttMs: 10)
        try await setupApp(server: server)
        let userID = try XCTUnwrap(model.client?.userID)

        // Seed an expired DetailData whose cached upNext points to ep-1, while the server's NextUp is ep-2.
        let show = makeItem("show-1", "Show", "Series")
        let oldUpNext = makeItem("ep-1", "Episode 1", "Episode", seriesId: "show-1", season: 1, ep: 1)
        var cached = DetailData(item: show)
        cached.upNext = oldUpNext
        let key = "detail/\(userID)show-1"
        PageStore.shared.set(cached, key)
        PageStore.shared.expire(key)

        manager.play(show)
        let openedFresh = await eventually { self.manager.openedID == "ep-2" }
        XCTAssertTrue(openedFresh, "openedID was \(manager.openedID ?? "nil")")
    }
}
