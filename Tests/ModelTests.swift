import XCTest
@testable import Bloom

final class ModelTests: XCTestCase {
    private func item(_ json: String) throws -> Item { try JSONDecoder.jellyfin.decode(Item.self, from: Data(json.utf8)) }
    private func stream(_ json: String) throws -> MediaStream { try JSONDecoder.jellyfin.decode(MediaStream.self, from: Data(json.utf8)) }

    func testDatesWithSevenDigits() {
        XCTAssertEqual(parseDate("2026-12-22T10:30:00.1234567Z")!.timeIntervalSince(parseDate("2026-12-22T10:30:00Z")!), 0.1234567, accuracy: 0.0001)
        XCTAssertEqual(parseDate("2026-12-22T10:30:00+02:00"), parseDate("2026-12-22T08:30:00Z"))
        // 10.8 leaves the zone out of some dates.
        XCTAssertEqual(parseDate("2026-12-22T08:30:00.0000000"), parseDate("2026-12-22T08:30:00Z"))
        XCTAssertNil(parseDate("soon"))
    }

    func testMusicGenresStartWithACapital() {
        XCTAssertEqual(Item(id: "1", name: "trip hop", type: "MusicGenre").title, "Trip hop")
        XCTAssertEqual(Item(id: "1", name: "eraserhead", type: "Movie").title, "eraserhead")
    }

    func testArtistsHaveNoYear() {
        var artist = Item(id: "1", name: "Björk", type: "MusicArtist")
        artist.productionYear = 1965
        XCTAssertEqual(artist.subtitle, "")
        artist.type = "Movie"
        XCTAssertEqual(artist.subtitle, "1965")
    }

    /// Each name in a song's line leads to its own page. When the lists don't agree with the line, all of it leads to the first artist.
    func testArtistsOfASongLeadToTheirPages() throws {
        func names(_ json: String) throws -> [String] { try decodeJSON(Item.self, from: Data(json.utf8)).linkedArtists.map { "\($0.name ?? "")=\($0.id ?? "")" } }
        XCTAssertEqual(try names(#"{"Id":"1","Artists":["A","B"],"ArtistItems":[{"Name":"A","Id":"a"},{"Name":"B","Id":"b"}],"AlbumArtists":[{"Name":"C","Id":"c"}]}"#), ["A=a", "B=b"])
        XCTAssertEqual(try names(#"{"Id":"1","AlbumArtist":"C","ArtistItems":[],"AlbumArtists":[{"Name":"C","Id":"c"}]}"#), ["C=c"])
        XCTAssertEqual(try names(#"{"Id":"1","Artists":["A feat. B"],"ArtistItems":[{"Name":"A","Id":"a"},{"Name":"B","Id":"b"}]}"#), ["A feat. B=a"])
        XCTAssertEqual(try names(#"{"Id":"1","Artists":["A"]}"#), [])
        XCTAssertEqual(try names(#"{"Id":"1","ArtistItems":[{"Name":"A","Id":"a"}]}"#), [])
    }

    @MainActor func testAStudioShowsWhatItMade() {
        let studio = GenrePage.query(Item(id: "s", name: "A24", type: "Studio"), in: nil), genre = GenrePage.query(Item(id: "g", name: "Drama", type: "Genre"), in: nil)
        XCTAssertEqual(studio["studioIds"], "s")
        XCTAssertNil(studio["genreIds"] ?? nil)
        XCTAssertEqual(studio["includeItemTypes"], "Movie,Series")
        XCTAssertEqual(genre["genreIds"], "g")
        XCTAssertNil(genre["studioIds"] ?? nil)
        XCTAssertEqual(GenrePage.query(Item(id: "m", name: "Jazz", type: "MusicGenre"), in: nil)["includeItemTypes"], "MusicAlbum")
        let model = AppModel(defaults: UserDefaults(suiteName: "tests.studio")!)
        model.open(id: "s", name: "A24", type: "Studio")
        XCTAssertEqual(model.page.route, .genre(Item(id: "s", name: "A24", type: "Studio"), library: nil))
    }

    func testEpisodeCodes() throws {
        XCTAssertEqual(try item(#"{"Id":"1","Type":"Episode","ParentIndexNumber":2,"IndexNumber":5}"#).episodeCode, "S2 E5")
        XCTAssertEqual(try item(#"{"Id":"1","Type":"Episode","ParentIndexNumber":2,"IndexNumber":5,"IndexNumberEnd":6}"#).episodeCode, "S2 E5–6")
        XCTAssertEqual(try item(#"{"Id":"1","Type":"Episode","ParentIndexNumber":0,"IndexNumber":3}"#).episodeCode, "Special 3")
        XCTAssertNil(try item(#"{"Id":"1","Type":"Episode"}"#).episodeCode)
    }

    func testShowYears() throws {
        XCTAssertEqual(try item(#"{"Id":"1","Type":"Series","ProductionYear":2022,"Status":"Continuing"}"#).yearLine, "2022 – Present")
        XCTAssertEqual(try item(#"{"Id":"1","Type":"Series","ProductionYear":2008,"Status":"Ended","EndDate":"2013-09-29T00:00:00Z"}"#).yearLine, "2008 – 2013")
        XCTAssertEqual(try item(#"{"Id":"1","Type":"Series","ProductionYear":2019,"Status":"Ended","EndDate":"2019-06-03T00:00:00Z"}"#).yearLine, "2019")
    }

    func testPictureLabels() throws {
        let wide = try stream(#"{"Type":"Video","Width":3840,"Height":1600,"VideoRange":"HDR","VideoRangeType":"DOVIWithHDR10"}"#)
        XCTAssertEqual(wide.resolution, "4K")
        XCTAssertEqual(wide.rangeLabel, "Dolby Vision")
        XCTAssertTrue(wide.isHDR)
        // 10.8 has no range type, only the transfer curve.
        XCTAssertEqual(try stream(#"{"Type":"Video","ColorTransfer":"smpte2084"}"#).rangeLabel, "HDR10")
        XCTAssertNil(try stream(#"{"Type":"Video","VideoRange":"SDR","VideoRangeType":"SDR"}"#).rangeLabel)
    }

    @MainActor func testVersionNames() throws {
        func source(_ id: String, _ name: String, _ width: Int) throws -> MediaSource {
            try JSONDecoder.jellyfin.decode(MediaSource.self, from: Data(#"{"Id":"\#(id)","Name":"\#(name)","MediaStreams":[{"Type":"Video","Width":\#(width),"Height":\#(width * 9 / 16)}]}"#.utf8))
        }
        XCTAssertEqual(AppModel.versionNames([try source("a", "Film", 3840), try source("b", "Film", 1920)]), ["4K", "1080p"])
        XCTAssertEqual(AppModel.versionNames([try source("a", "Director's cut", 1920), try source("b", "Theatrical", 1920)]), ["Director's cut", "Theatrical"])
        XCTAssertEqual(AppModel.versionNames([try source("a", "Film", 1920), try source("b", "Film", 1920)]), ["Film (1)", "Film (2)"])
    }

    func testTimes() {
        XCTAssertEqual(Format.clock(65), "1:05")
        XCTAssertEqual(Format.clock(3 * 3600 + 5), "3:00:05")
        XCTAssertEqual(Format.clock(.nan), "0:00")
        XCTAssertEqual(Format.left(59), "1 min left")
        XCTAssertEqual(Format.left(7200), "2 hr left")
        XCTAssertEqual(Format.runtime(148 * 60), "2h 28m")
    }

    /// Lists where a film's versions each have a place show it once, with the place.
    @MainActor func testContinueWatchingShowsATitleOnce() {
        var untouched = Item(id: "a", name: "Dune", type: "Movie"), started = Item(id: "b", name: "Dune", type: "Movie")
        untouched.productionYear = 2021
        started.productionYear = 2021
        started.userData = UserData(playbackPositionTicks: 900)
        var older = Item(id: "c", name: "Dune", type: "Movie")
        older.productionYear = 1984
        XCTAssertEqual(HomePage.withoutVersions([untouched, started, older]).map(\.id), ["b", "c"])
    }

    @MainActor func testPeopleAreListedOnceWithDirectorsLast() throws {
        let people = try JSONDecoder.jellyfin.decode([Person].self, from: Data("""
        [{"Id":"1","Name":"Bradley Cooper","Role":"Jack","Type":"Actor"},{"Id":"2","Name":"Lady Gaga","Role":"Ally","Type":"Actor"},
         {"Id":"1","Name":"Bradley Cooper","Type":"Director"},{"Id":"1","Name":"Bradley Cooper","Type":"Writer"}]
        """.utf8))
        let credits = DetailPage.oneTileEach(people)
        XCTAssertEqual(credits.map(\.person.id), ["1", "2"])
        XCTAssertEqual(credits[0].roles, ["Jack", "Writer", "Director"])

        let crew = try JSONDecoder.jellyfin.decode([Person].self, from: Data(#"[{"Id":"3","Name":"Brad Bird","Type":"Director"},{"Id":"1","Name":"Sam Rockwell","Role":"Ray","Type":"Actor"},{"Id":"4","Name":"Matthew Robbins","Type":"Writer"}]"#.utf8))
        XCTAssertEqual(DetailPage.oneTileEach(crew).map(\.person.id), ["1", "4", "3"])
    }

    @MainActor func testTheBackdropBlursGraduallyWithScrolling() {
        let steps = stride(from: CGFloat(0), through: 900, by: 90).map { Frost.amount(scrolled: $0, height: 900) }
        XCTAssertEqual(steps.first, 0)
        XCTAssertEqual(steps.last, 1)
        XCTAssertEqual(steps, steps.sorted())
        XCTAssertGreaterThan(Set(steps).count, 6)
        XCTAssertEqual(Frost.amount(scrolled: -40, height: 900), 0)
    }
}

final class ServerTests: XCTestCase {
    func testVersionsCompareByNumber() {
        XCTAssertLessThan(ServerVersion("10.8.13"), ServerVersion("10.10.0"))
        XCTAssertGreaterThanOrEqual(ServerVersion("12.4"), ServerVersion("12.4.0"))
        XCTAssertFalse(JellyfinClient(base: URL(string: "http://a")!, version: "10.8.10").isModern)
        XCTAssertTrue(JellyfinClient(base: URL(string: "http://a")!, version: "10.9.0").isModern)
    }

    func testTypedAddresses() {
        XCTAssertEqual(Discovery.candidates(for: "192.168.1.5").first?.absoluteString, "http://192.168.1.5:8096")
        XCTAssertEqual(Discovery.candidates(for: "media.example.com").first?.absoluteString, "https://media.example.com")
        XCTAssertEqual(Discovery.candidates(for: "https://media.example.com/jellyfin/web/index.html").map(\.absoluteString), ["https://media.example.com/jellyfin"])
        XCTAssertEqual(Discovery.candidates(for: "https://media.example.com/web/#/home.html").map(\.absoluteString), ["https://media.example.com"])
        XCTAssertTrue(Discovery.candidates(for: "not an address").isEmpty)
        XCTAssertTrue(Discovery.candidates(for: " ").isEmpty)
    }

    func testAddressesKeepTheirPathAndEscapes() {
        let client = JellyfinClient(base: URL(string: "https://example.com/jellyfin/")!)
        XCTAssertEqual(client.url("/Items", ["searchTerm": "a+b & c"]).absoluteString, "https://example.com/jellyfin/Items?searchTerm=a%2Bb%20%26%20c")
        XCTAssertEqual(client.resolve("/videos/1/master.m3u8?x=1")?.absoluteString, "https://example.com/jellyfin/videos/1/master.m3u8?x=1")
    }

    /// Two people on one Mac would otherwise sign each other out, because a server keeps one token per device.
    func testEachUserIsADeviceOfTheirOwn() {
        let base = URL(string: "http://a")!
        XCTAssertNotEqual(JellyfinClient(base: base, userID: "11111111aa").deviceID, JellyfinClient(base: base, userID: "22222222aa").deviceID)
    }

    /// 10.8 restarts the clock of MP4 segments after a seek.
    func testOldServersAreAskedForTransportStreams() {
        let old = DeviceProfile.mpv(bitrate: 0, startsClockAgain: true).transcodingProfiles.filter { $0.type == "Video" }
        XCTAssertEqual(old.map(\.container), ["ts"])
        XCTAssertEqual(old.first?.videoCodec, "h264")
        XCTAssertEqual(DeviceProfile.mpv(bitrate: 0).transcodingProfiles.first?.container, "mp4")
        XCTAssertEqual(DeviceProfile.airPlay(bitrate: 0, startsClockAgain: true).transcodingProfiles.first?.container, "ts")
    }

    func testIntrosFromThePlugin() async throws {
        let server = try FakeServer { request in
            switch request.path {
            case "/Episode/both/IntroSkipperSegments": .json(#"{"Introduction":{"EpisodeId":"both","Valid":true,"IntroStart":10.5,"IntroEnd":40},"Credits":{"Valid":false,"IntroStart":0,"IntroEnd":0}}"#)
            case "/Episode/old/IntroTimestamps/v1": .json(#"{"EpisodeId":"old","Valid":true,"IntroStart":5,"IntroEnd":35}"#)
            default: .status(404)
            }
        }
        let client = JellyfinClient(base: server.url, version: "10.8.10")
        let both = await client.segments("both"), old = await client.segments("old"), none = await client.segments("none")
        XCTAssertEqual(both.map(\.type), ["Intro"])
        XCTAssertEqual(both.first?.start, 10.5)
        XCTAssertEqual(old.first?.end, 35)
        XCTAssertTrue(none.isEmpty)
    }

    func testIntrosFromTheServer() async throws {
        let server = try FakeServer { request in
            request.path == "/MediaSegments/1" ? .json(#"{"Items":[{"Id":"a","Type":"Recap","StartTicks":0,"EndTicks":300000000}],"TotalRecordCount":1}"#) : .status(404)
        }
        let found = await JellyfinClient(base: server.url, version: "12.4.0").segments("1")
        XCTAssertEqual(found.map(\.end), [30])
        XCTAssertEqual(server.requests.count, 1)
    }

    func testErrorsSayWhatHappened() async throws {
        let server = try FakeServer { .status($0.path == "/a" ? 401 : 500) }
        let client = JellyfinClient(base: server.url)
        do { _ = try await client.data("GET", "/a"); XCTFail("expected an error") } catch { XCTAssertEqual(error as? JellyfinError, .unauthorized) }
        do { _ = try await client.data("GET", "/b"); XCTFail("expected an error") } catch { XCTAssertEqual(error as? JellyfinError, .server(500, "")) }
        do { _ = try await JellyfinClient(base: URL(string: "http://127.0.0.1:1")!).data("GET", "/c"); XCTFail("expected an error") } catch { XCTAssertEqual(error as? JellyfinError, .unreachable) }
    }

    @MainActor func testFoldersInALibraryHaveAWayBack() {
        let model = AppModel(defaults: UserDefaults(suiteName: "tests.folders")!)
        // With the bar at the top, which a phone doesn't have.
        #if os(iOS)
        model.useTabs(false)
        #endif
        let books = Item(id: "books", name: "Books", type: "CollectionFolder")
        model.libraries = [books]
        XCTAssertFalse(model.showsBack)
        model.open(.library(books))
        XCTAssertFalse(model.showsBack)
        model.open(Item(id: "carroll", name: "Lewis Carroll", type: "Folder"))
        XCTAssertTrue(model.showsBack)
        XCTAssertTrue(model.isAt(.library(books)))
    }

    private func publicServer(_ id: String) throws -> FakeServer { try FakeServer { _ in .json(#"{"Id":"\#(id)","Version":"10.8.10","ServerName":"Home"}"#) } }

    func testFoundServersCanBeReachedWithoutTheirName() async throws {
        let direct = try publicServer("a")
        let announced = FoundServer(address: "https://media.invalid", id: "a", name: "Home", sender: "192.168.1.5")
        XCTAssertEqual(announced.urls.map(\.absoluteString), ["https://media.invalid", "http://192.168.1.5:8096"])
        let found = try await Discovery.reach([URL(string: "https://media.invalid")!, direct.url])
        XCTAssertEqual(found.url, direct.url)
    }

    func testTheFirstAddressWinsWhenSeveralAnswer() async throws {
        let first = try publicServer("a"), second = try publicServer("a"), other = try publicServer("b")
        let found = try await Discovery.reach([other.url, first.url, second.url], accepts: { $0.id == "a" })
        XCTAssertEqual(found.url, first.url)
        do { _ = try await Discovery.reach([other.url], accepts: { $0.id == "a" }); XCTFail("Another server was accepted") } catch {}
        do { _ = try await Discovery.reach([]); XCTFail("Nothing was reached") } catch {}
    }

    func testASilentAddressDoesNotHoldUpTheOthers() async throws {
        let server = try publicServer("a"), start = Date()
        // Nothing answers at a documentation address, so it only ever times out.
        let found = try await Discovery.reach([URL(string: "http://192.0.2.1:8096")!, server.url], patience: 0.3)
        XCTAssertEqual(found.url, server.url)
        XCTAssertLessThan(Date().timeIntervalSince(start), 5)
    }

    func testSimilarResponseTimesKeepTheCurrentAddress() {
        let current = PublicInfo(id: "a", serverName: "Current")
        let other = PublicInfo(id: "a", serverName: "Other")
        func choice(_ seconds: Double, against faster: Double) -> PublicInfo? {
            Discovery.preferred([(1, other, faster), (0, current, seconds)])?.info
        }
        XCTAssertEqual(choice(0.001, against: 0.001), current)
        XCTAssertEqual(choice(0.0059, against: 0.001), current)
        XCTAssertEqual(choice(0.006, against: 0.001), other)
        XCTAssertEqual(choice(0.0299, against: 0.020), current)
        XCTAssertEqual(choice(0.030, against: 0.020), other)
        XCTAssertEqual(Discovery.preferred([(0, current, 0.150), (2, other, 0.001)])?.index, 2)
        XCTAssertEqual(Discovery.preferred([(1, other, 0.150), (0, current, 0.001)])?.index, 0)
        XCTAssertEqual(Discovery.preferred([(1, other, 0.025)])?.info, other)
        XCTAssertNil(Discovery.preferred([]))
    }

    func testTheQuickestAddressHasToKnowTheAccount() async throws {
        let copy = try publicServer("a"), own = try publicServer("a"), other = try publicServer("b")
        let silent = URL(string: "http://192.0.2.1:8096")!
        let isA: @Sendable (PublicInfo) -> Bool = { $0.id == "a" }
        let knows: @Sendable (URL) async -> Bool? = { $0 == own.url }
        let moved = try await Discovery.quickest([copy.url, other.url, own.url], accepts: isA, knows: knows)
        XCTAssertEqual(moved.url, own.url)
        XCTAssertEqual(moved.strangers, [copy.url])
        let kept = try await Discovery.quickest([own.url, copy.url], accepts: isA, knows: knows)
        XCTAssertEqual(kept.url, own.url)
        let start = Date(), away = try await Discovery.quickest([silent, own.url], patience: 0.3, accepts: isA)
        XCTAssertEqual(away.url, own.url)
        XCTAssertLessThan(Date().timeIntervalSince(start), 5)
        do { _ = try await Discovery.quickest([other.url, other.url], accepts: isA); XCTFail("Another server was accepted") } catch {}
    }

    @MainActor func testAnAccountMovesToTheAddressThatWorks() async throws {
        let server = try publicServer("a")
        let defaults = UserDefaults(suiteName: "tests.addresses")!
        defaults.removePersistentDomain(forName: "tests.addresses")
        let home = URL(string: "http://192.0.2.1:8096")!
        let accounts = Accounts(defaults: defaults)
        let result = try JSONDecoder.jellyfin.decode(AuthResult.self, from: Data(#"{"AccessToken":"t","User":{"Id":"u","Name":"Test"}}"#.utf8))
        let info = try JSONDecoder.jellyfin.decode(PublicInfo.self, from: Data(#"{"Id":"a","Version":"10.8.10"}"#.utf8))
        accounts.add(result, info: info, url: home, others: [server.url])
        let before = accounts.connection
        await accounts.refresh()
        XCTAssertEqual(accounts.current?.serverURL, server.url)
        XCTAssertEqual(accounts.current?.otherURLs, [home])
        XCTAssertGreaterThan(accounts.connection, before)
        accounts.signOut(accounts.current!)
    }

    /// Its own for every test, because a sign-in left in the keychain by a run that was stopped makes macOS ask about it.
    private let serverID = UUID().uuidString

    /// Answers like a server that only takes one sign-in.
    private func server(_ name: String, takes token: String) throws -> FakeServer {
        try FakeServer { [serverID] request in
            if request.path == "/System/Info/Public" { return .json(#"{"Id":"\#(serverID)","Version":"12.1.0","ServerName":"\#(name)"}"#) }
            guard request.authorization?.contains("Token=\"\(token)\"") == true else { return .status(401) }
            return .json(request.path == "/Users/Me" ? #"{"Id":"u","Name":"Test"}"# : #"{"Items":[{"Id":"films","Name":"Films","Type":"CollectionFolder"}],"TotalRecordCount":1}"#)
        }
    }

    @MainActor private func account(_ url: URL, _ others: [URL], in name: String) throws -> UserDefaults {
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        let result = try JSONDecoder.jellyfin.decode(AuthResult.self, from: Data(#"{"AccessToken":"mine","User":{"Id":"u","Name":"Test"}}"#.utf8))
        let info = try JSONDecoder.jellyfin.decode(PublicInfo.self, from: Data(#"{"Id":"\#(serverID)","Version":"12.1.0"}"#.utf8))
        Accounts(defaults: defaults).add(result, info: info, url: url, others: others)
        return defaults
    }

    @MainActor func testACopyOfTheServerIsNotMistakenForIt() async throws {
        // The copy has the same ID and is quicker, but knows nothing of the sign-in.
        let copy = try server("Copy", takes: "other"), own = try server("Own", takes: "mine")
        let accounts = Accounts(defaults: try account(own.url, [copy.url], in: "tests.copy"))
        let gone = await accounts.refresh()
        XCTAssertEqual(gone, [copy.url])
        XCTAssertEqual(accounts.current?.serverURL, own.url)
        XCTAssertEqual(accounts.current?.otherURLs, [])
        accounts.signOut(accounts.current!)
    }

    @MainActor func testAnAccountStuckOnACopyOfItsServerFindsItsWayBack() async throws {
        let copy = try server("Copy", takes: "other"), own = try server("Own", takes: "mine")
        let model = AppModel(defaults: try account(copy.url, [own.url], in: "tests.stuck"))
        await model.loadLibraries()
        XCTAssertEqual(model.accounts.current?.serverURL, own.url)
        XCTAssertEqual(model.accounts.current?.serverName, "Own")
        XCTAssertEqual(model.accounts.current?.otherURLs, [])
        XCTAssertNil(model.accounts.expired)
        await model.loadLibraries()
        XCTAssertEqual(model.libraries.map(\.id), ["films"])
        model.accounts.signOut(try XCTUnwrap(model.accounts.current))
    }

    @MainActor func testASignInThatReallyExpiredAsksForThePasswordAndKeepsTheAddresses() async throws {
        let one = try server("One", takes: "new"), two = try server("Two", takes: "new")
        let model = AppModel(defaults: try account(one.url, [two.url], in: "tests.expired"))
        await model.loadLibraries()
        XCTAssertNil(model.accounts.current)
        XCTAssertEqual(model.accounts.expired?.userID, "u")
        let expired = try XCTUnwrap(model.accounts.expired)
        XCTAssertEqual(Set([expired.serverURL] + (expired.otherURLs ?? [])), [one.url, two.url])
        model.accounts.signOut(model.accounts.all[0])
    }

    func testMissingArtworkIsLookedUp() async throws {
        let film = try JSONDecoder.jellyfin.decode(Item.self, from: Data(#"{"Id":"film","Type":"Movie","ImageTags":{},"BackdropImageTags":[]}"#.utf8))
        let episode = try JSONDecoder.jellyfin.decode(Item.self, from: Data(#"{"Id":"episode","Type":"Episode","SeriesId":"show"}"#.utf8))
        let known = try JSONDecoder.jellyfin.decode(Item.self, from: Data(#"{"Id":"known","Type":"Movie","ImageTags":{"Primary":"tag"}}"#.utf8))
        let video = try JSONDecoder.jellyfin.decode(Item.self, from: Data(#"{"Id":"video","Type":"Video"}"#.utf8))
        let client = JellyfinClient(base: URL(string: "http://localhost")!, version: "10.8.10")
        func wanted(_ url: URL?) -> [String] { url.map { MissingArtwork.wanted($0).map { $0.id + " " + $0.kind } } ?? [] }

        XCTAssertEqual(wanted(Artwork.poster(film, client: client, width: 400)), ["film Primary"])
        XCTAssertEqual(wanted(Artwork.wide(film, client: client, width: 400)), ["film Backdrop"])
        XCTAssertEqual(wanted(Artwork.wide(episode, client: client, width: 400)), ["episode Primary", "show Backdrop"])
        XCTAssertEqual(wanted(Artwork.logo(episode, client: client)), ["show Logo"])
        // A title with a picture keeps to what the server has, and a home video can't be looked up.
        XCTAssertFalse(MissingArtwork.isMissing(Artwork.poster(known, client: client, width: 400)!))
        XCTAssertNil(Artwork.backdrop(known, client: client, width: 400))
        XCTAssertNil(Artwork.poster(video, client: client, width: 400))
    }

    func testTheBestMissingArtworkIsChosen() throws {
        let list = try JSONDecoder.jellyfin.decode([RemoteImage].self, from: Data(#"""
        [{"Type":"Primary","Url":"https://image.tmdb.org/t/p/original/plain.jpg"},{"Type":"Primary","Language":"en","Url":"https://image.tmdb.org/t/p/original/titled.jpg"},
        {"Type":"Backdrop","Language":"en","Url":"https://image.tmdb.org/t/p/original/titled-back.jpg"},{"Type":"Backdrop","Url":"https://image.tmdb.org/t/p/original/back.jpg"}]
        """#.utf8))
        let best = MissingArtwork.best(list)
        XCTAssertEqual(best["Primary"]?.lastPathComponent, "titled.jpg")
        XCTAssertEqual(best["Backdrop"]?.lastPathComponent, "back.jpg")
        XCTAssertNil(best["Logo"])
        XCTAssertEqual(MissingArtwork.sized(best["Primary"]!, width: 400).absoluteString, "https://image.tmdb.org/t/p/w500/titled.jpg")
        XCTAssertEqual(MissingArtwork.sized(best["Primary"]!, width: 3840), best["Primary"])
    }

    @MainActor func testAPictureTheServerLostIsFoundAgain() async throws {
        let pixel = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==")!
        let pictures = try FakeServer { $0.path == "/found.png" ? .data(pixel) : .status(404) }
        let address = pictures.url.absoluteString
        let server = try FakeServer { $0.path.hasSuffix("/RemoteImages") ? .json(#"{"Images":[{"Type":"Primary","Url":"\#(address)/found.png"}]}"#) : .status(404) }
        let client = JellyfinClient(base: server.url, token: "t", version: "10.8.10"), id = UUID().uuidString
        MissingArtwork.use(client)
        defer { MissingArtwork.use(nil) }
        let lost = await ImageLoader.shared.image(client.imageURL(id, .primary, tag: "gone", width: 400))
        XCTAssertNotNil(lost)
        let missing = await ImageLoader.shared.image(client.missingImageURL([("nothing" + id, .logo), (id, .primary)], width: 400))
        XCTAssertNotNil(missing)
        XCTAssertEqual(server.requests(to: "/Items/\(id)/RemoteImages").count, 1)
    }

    @MainActor func testEachAccountKeepsItsOwnLibraryChoices() {
        let defaults = UserDefaults(suiteName: "tests.choices")!
        defaults.removePersistentDomain(forName: "tests.choices")
        let preferences = Preferences(defaults: defaults)
        var options = LibraryOptions()
        options.unplayed = true
        preferences.setLibraryOptions(options, "movies", account: "one/me")
        XCTAssertEqual(preferences.libraryOptions("movies", account: "one/me"), options)
        XCTAssertNil(preferences.libraryOptions("movies", account: "two/me"))
    }
}

@MainActor
final class SettingsTests: XCTestCase {
    /// Settings saved by an older version keep what was chosen, and get the usual values for everything new.
    func testOlderSettingsStillLoad() throws {
        let old = try JSONDecoder().decode(Settings.self, from: Data(#"{"subtitleSize":75,"subtitlePosition":12,"skipBack":15,"homeSections":["latest","continueWatching"]}"#.utf8))
        XCTAssertEqual(old.subtitleSize, 75)
        XCTAssertEqual(old.subtitlePosition, 12)
        XCTAssertEqual(old.skipBack, 15)
        XCTAssertEqual(old.homeSections, [.latest, .continueWatching])
        XCTAssertEqual(old.cardSize, 100)
        XCTAssertTrue(old.showsNames)
    }

    func testEverythingChosenIsKept() throws {
        var settings = Settings()
        settings.cardSize = 130; settings.textSize = 90; settings.showsNames = false; settings.showsWatchedMarks = false; settings.showsLogos = false
        settings.controlsSeconds = 6; settings.slidesLevels = false; settings.holdSpeed = 3; settings.subtitleOpacity = 70; settings.subtitleSize = 40
        settings.lastLibrary = ["one": "films"]; settings.lastTab = ["one/music": "Artists", "one/tv": "Guide"]
        XCTAssertEqual(try JSONDecoder().decode(Settings.self, from: JSONEncoder().encode(settings)), settings)
    }

    func testSubtitlesGetSmallerAndStop() {
        var settings = Settings()
        for _ in 0 ..< 20 { settings.resizeSubtitles(by: -10) }
        XCTAssertEqual(settings.subtitleSize, 30)
        for _ in 0 ..< 60 { settings.resizeSubtitles(by: 10) }
        XCTAssertEqual(settings.subtitleSize, 300)
    }

    func testRowsMove() {
        var settings = Settings()
        settings.homeSections = [.continueWatching, .latest, .liveTV]
        settings.move(.liveTV, by: -1)
        settings.move(.continueWatching, by: -1)
        XCTAssertEqual(settings.homeSections, [.continueWatching, .liveTV, .latest])
    }

    /// Pressing a card in Continue watching plays it, so its menu has to lead to its page.
    @MainActor func testAMenuLeadsToThePageOfWhatPlays() {
        let model = AppModel(defaults: UserDefaults(suiteName: "tests.menu")!)
        let film = Item(id: "film", name: "Film", type: "Movie")
        let titles = { (item: Item, plays: Bool) in model.actions(for: item, plays: plays).map(\.title).filter { $0.hasPrefix("Go to") } }
        XCTAssertEqual(titles(film, true), ["Go to movie"])
        XCTAssertEqual(titles(film, false), [])
        XCTAssertEqual(titles(Item(id: "episode", name: "Episode", type: "Episode"), true), ["Go to episode"])
        model.actions(for: film, plays: true).first { $0.title == "Go to movie" }?.run()
        XCTAssertEqual(model.page.route, .detail(film))
    }
}
