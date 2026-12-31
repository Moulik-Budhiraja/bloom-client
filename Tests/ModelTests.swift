import os
import SwiftUI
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
        // An ordinary picture that kept the name of what it was made from.
        let former = try stream(#"{"Type":"Video","DvProfile":8,"VideoRange":"HDR","VideoRangeType":"DOVIWithHDR10","ColorTransfer":"bt709"}"#)
        XCTAssertNil(former.rangeLabel)
        XCTAssertFalse(former.isHDR)
        // These have it, over an ordinary picture and over none.
        XCTAssertEqual(try stream(#"{"Type":"Video","DvProfile":8,"VideoRangeType":"DOVIWithSDR","ColorTransfer":"bt709"}"#).rangeLabel, "Dolby Vision")
        XCTAssertEqual(try stream(#"{"Type":"Video","DvProfile":5,"VideoRangeType":"DOVI"}"#).rangeLabel, "Dolby Vision")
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
        let both = try await client.segments("both"), old = try await client.segments("old"), none = try await client.segments("none")
        XCTAssertEqual(both.map(\.type), ["Intro"])
        XCTAssertEqual(both.first?.start, 10.5)
        XCTAssertEqual(old.first?.end, 35)
        XCTAssertTrue(none.isEmpty)
        // A server that can't be reached hasn't said that there are none.
        for version in ["10.8.10", "12.4.0"] {
            do { _ = try await JellyfinClient(base: URL(string: "http://127.0.0.1:1")!, version: version).segments("both"); XCTFail("expected an error") } catch { XCTAssertEqual(error as? JellyfinError, .unreachable) }
        }
    }

    func testIntrosFromTheServer() async throws {
        let server = try FakeServer { request in
            request.path == "/MediaSegments/1" ? .json(#"{"Items":[{"Id":"a","Type":"Recap","StartTicks":0,"EndTicks":300000000}],"TotalRecordCount":1}"#) : .status(404)
        }
        let found = try await JellyfinClient(base: server.url, version: "12.4.0").segments("1")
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
        // If the current address is silent, the other addresses still go by their order when close.
        XCTAssertEqual(Discovery.preferred([(2, other, 0.020), (1, current, 0.029)])?.index, 1)
        XCTAssertEqual(Discovery.preferred([(2, other, 0.020), (1, current, 0.030)])?.index, 2)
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

    private let isA: @Sendable (PublicInfo) -> Bool = { $0.id == "a" }

    func testAnAddressInUseThatSaysNothingIsLeftSoon() async throws {
        let silent = URL(string: "http://192.0.2.1:8096")!, away = try publicServer("a"), other = try publicServer("a"), start = Date()
        let found = try await Discovery.quickest([silent, away.url], accepts: isA)
        XCTAssertEqual(found.url, away.url)
        XCTAssertFalse(found.isCompared)
        XCTAssertEqual(found.strangers, [], "Silence says nothing about whose server it is")
        XCTAssertLessThan(Date().timeIntervalSince(start), 1.4, "It doesn't wait as long as for a comparison")
        // Another one that's silent as well doesn't hold it up either.
        let again = Date(), three = try await Discovery.quickest([silent, URL(string: "http://192.0.2.2:8096")!, other.url], accepts: isA)
        XCTAssertEqual(three.url, other.url)
        XCTAssertLessThan(Date().timeIntervalSince(again), 1.4)
    }

    func testAnAddressIsOnlyLeftForOneThatTakesTheSignIn() async throws {
        // The one that doesn't is quicker.
        let silent = URL(string: "http://192.0.2.1:8096")!, copy = try publicServer("a"), own = try FakeServer { _ in .late(#"{"Id":"a","Version":"12.1.0"}"#, seconds: 0.1) }, stranger = copy.url
        let found = try await Discovery.quickest([silent, stranger, own.url], accepts: isA, knows: { $0 != stranger })
        XCTAssertEqual(found.url, own.url)
    }

    func testOneLostAnswerDoesNotLoseTheAddressInUse() async throws {
        // Longer than it may say nothing, so only the second question can save it.
        let home = try server(first: 1, 3, then: 0), away = try server(first: 0, 0, then: 0.03)
        let found = try await Discovery.quickest([home.url, away.url], patience: 4, shortest: 2, accepts: isA)
        XCTAssertEqual(found.url, home.url)
        XCTAssertTrue(found.isCompared)
    }

    func testASlowLineGetsMoreTimeToAnswer() async throws {
        // The one in use takes a little longer to answer, both times it's asked.
        let home = try server(first: 2, 2.4, then: 0), away = try server(first: 1, 2, then: 0.03)
        let found = try await Discovery.quickest([home.url, away.url], accepts: isA)
        XCTAssertEqual(found.url, home.url)
        XCTAssertTrue(found.isCompared)
    }

    func testTheQuickestIsTakenWhenTheAddressInUseIsSilent() async throws {
        // One takes long to connect and is quick after that.
        let silent = URL(string: "http://192.0.2.1:8096")!, quick = try server(first: 1, 0.3, then: 0), slow = try server(first: 0, 0, then: 0.15)
        let found = try await Discovery.quickest([silent, slow.url, quick.url], shortest: 1.5, accepts: isA)
        XCTAssertEqual(found.url, quick.url)
        XCTAssertFalse(found.isCompared)
    }

    func testAQuickerReplyCountsWhileTheLastOneIsStillOnTheWay() async throws {
        let hold = FakeServer.Hold(), info = #"{"Id":"a","Version":"12.1.0"}"#
        defer { hold.release() }
        let silent = try FakeServer { _ in .held(.json(info), by: hold) }
        let other = try server(first: 0, 0, then: 0.08)
        let asked = OSAllocatedUnfairLock(initialState: 0)
        let quick = try FakeServer { _ in
            // Slow to connect, quick on the second request, then slower again.
            switch asked.withLock({ $0 += 1; return $0 }) {
            case 1: return .late(info, seconds: 0.2)
            case 2: return .json(info)
            case 3: return .late(info, seconds: 0.2)
            default: return .held(.json(info), by: hold)
            }
        }
        let found = try await Discovery.quickest([silent.url, other.url, quick.url], shortest: 1, accepts: isA)
        XCTAssertEqual(other.requests.count, 4)
        XCTAssertEqual(quick.requests.count, 4)
        XCTAssertEqual(found.url, quick.url)
        XCTAssertFalse(found.isCompared)
    }

    /// Takes so many seconds for each of its first answers, and so many for the ones after them.
    private func server(first count: Int, _ seconds: Double, then later: Double, id: String = "a") throws -> FakeServer {
        let asked = OSAllocatedUnfairLock(initialState: 0)
        return try FakeServer { _ in .late(#"{"Id":"\#(id)","Version":"12.1.0"}"#, seconds: asked.withLock { $0 += 1; return $0 } <= count ? seconds : later) }
    }

    func testAnAddressInUseThatAnswersIsAskedNoMoreThanBefore() async throws {
        // Whichever of them answers first, and in a look that goes on for longer than one that's silent has to wait for its second question.
        for (used, other) in [(try server(first: 1, 0, then: 0.15), try server(first: 1, 0.1, then: 0.15)), (try server(first: 1, 0.05, then: 0.15), try server(first: 1, 0, then: 0.15))] {
            _ = try await Discovery.quickest([used.url, other.url], accepts: isA)
            XCTAssertEqual(used.requests.count, 4)
            XCTAssertEqual(other.requests.count, 4)
        }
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

    /// Its downloads go on while the phone is locked, but nobody gets to see it without the passcode.
    @MainActor func testAnAccountBehindAPasscodeStaysClosed() async throws {
        let own = try server("Own", takes: "mine"), gone = URL(string: "http://192.0.2.1:8096")!, defaults = try account(gone, [own.url], in: "tests.locked")
        Accounts(defaults: defaults).setPasscode("1234")
        let accounts = Accounts(defaults: defaults), locked = try XCTUnwrap(accounts.locked)
        XCTAssertNil(accounts.current)
        let strangers = await accounts.refresh()
        XCTAssertEqual(strangers, [])
        XCTAssertEqual(accounts.locked?.serverURL, own.url, "it's found wherever the phone is now")
        let client = try XCTUnwrap(accounts.client(for: locked.id))
        XCTAssertEqual(client.base, own.url)
        let isSignedIn = await client.isSignedIn()
        XCTAssertEqual(isSignedIn, true)
        XCTAssertNil(accounts.current)
        XCTAssertNil(accounts.client)
        XCTAssertNil(accounts.client(for: "someone"))
        XCTAssertFalse(accounts.unlock("4321"))
        XCTAssertTrue(accounts.unlock("1234"))
        XCTAssertEqual(accounts.current?.serverURL, own.url)
        accounts.signOut(try XCTUnwrap(accounts.current))
    }

    /// Someone else's downloads go on with their own sign-in, which has to know where the server is now.
    @MainActor func testEveryoneOnTheServerMovesAlong() async throws {
        let own = try server("Own", takes: "mine"), gone = URL(string: "http://192.0.2.1:8096")!, defaults = try account(gone, [own.url], in: "tests.others"), accounts = Accounts(defaults: defaults)
        let first = try XCTUnwrap(accounts.current), info = try JSONDecoder.jellyfin.decode(PublicInfo.self, from: Data(#"{"Id":"\#(serverID)","Version":"12.1.0"}"#.utf8))
        accounts.add(try JSONDecoder.jellyfin.decode(AuthResult.self, from: Data(#"{"AccessToken":"mine","User":{"Id":"v","Name":"Other"}}"#.utf8)), info: info, url: gone, others: [own.url])
        XCTAssertEqual(accounts.client(for: first.id)?.base, gone)
        await accounts.refresh()
        XCTAssertEqual(accounts.current?.serverURL, own.url)
        XCTAssertNotEqual(accounts.current?.id, first.id)
        XCTAssertEqual(accounts.client(for: first.id)?.base, own.url)
        XCTAssertEqual(accounts.all.first { $0.id == first.id }?.otherURLs, [gone])
        for account in accounts.all { accounts.signOut(account) }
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

    /// Its server at home, which says nothing until it's awake, and the way round through the internet.
    @MainActor private func modelAway(from isAwake: OSAllocatedUnfairLock<Bool>, taking seconds: Double = 0.03, in name: String) throws -> (AppModel, home: FakeServer, away: FakeServer) {
        let id = serverID, info = #"{"Id":"\#(id)","Version":"12.1.0","ServerName":"Home"}"#, me = #"{"Id":"u","Name":"Test"}"#
        let home = try FakeServer { request in isAwake.withLock { $0 } ? .json(request.path == "/Users/Me" ? me : info) : .late(info, seconds: 60) }
        let away = try FakeServer { request in .late(request.path == "/Users/Me" ? me : info, seconds: seconds) }
        let model = AppModel(defaults: try account(home.url, [away.url], in: name))
        model.secondLook = 1.5
        // A change of this Mac's own network would have it look once more.
        model.network.cancel()
        return (model, home, away)
    }

    @MainActor func testAnAddressThatOnlyWokeUpSlowlyIsUsedAgain() async throws {
        let isAwake = OSAllocatedUnfairLock(initialState: false)
        let (model, home, away) = try modelAway(from: isAwake, in: "tests.waking")
        await model.refreshAddress()
        XCTAssertEqual(model.accounts.current?.serverURL, away.url)
        XCTAssertEqual(model.accounts.current?.otherURLs, [home.url], "It's kept, because it only said nothing")
        // The look that comes with the start is over by then.
        try await Task.sleep(for: .seconds(3))
        XCTAssertEqual(model.accounts.current?.serverURL, away.url)
        isAwake.withLock { $0 = true }
        let isBack = await eventually { model.accounts.current?.serverURL == home.url }
        XCTAssertTrue(isBack)
        model.accounts.signOut(try XCTUnwrap(model.accounts.current))
    }

    @MainActor func testAnAddressLeftInDoubtIsNotForgottenWhenTheNetworkChanges() async throws {
        let isAwake = OSAllocatedUnfairLock(initialState: false)
        let (model, home, away) = try modelAway(from: isAwake, in: "tests.interrupted")
        await model.refreshAddress()
        XCTAssertEqual(model.accounts.current?.serverURL, away.url)
        // The network changes in the middle of the next look.
        let before = home.requests.count, isLooking = await eventually { home.requests.count > before }
        XCTAssertTrue(isLooking)
        model.returned()
        // It's asked twice in every look, and only wakes up after the first one that follows.
        let cut = home.requests.count, isAsked = await eventually { home.requests.count >= cut + 2 }
        XCTAssertTrue(isAsked)
        isAwake.withLock { $0 = true }
        let isBack = await eventually { model.accounts.current?.serverURL == home.url }
        XCTAssertTrue(isBack)
        model.accounts.signOut(try XCTUnwrap(model.accounts.current))
    }

    @MainActor func testAnAddressLeftAfterANetworkChangeIsAskedAgain() async throws {
        let isAwake = OSAllocatedUnfairLock(initialState: true)
        let (model, home, away) = try modelAway(from: isAwake, in: "tests.changed")
        await model.refreshAddress()
        XCTAssertEqual(model.accounts.current?.serverURL, home.url)
        isAwake.withLock { $0 = false }
        model.returned()
        let isAway = await eventually { model.accounts.current?.serverURL == away.url }
        XCTAssertTrue(isAway)
        isAwake.withLock { $0 = true }
        let isBack = await eventually { model.accounts.current?.serverURL == home.url }
        XCTAssertTrue(isBack)
        model.accounts.signOut(try XCTUnwrap(model.accounts.current))
    }

    @MainActor func testAnAddressLeftInDoubtIsTakenBackWhenBothAreAlike() async throws {
        let isAwake = OSAllocatedUnfairLock(initialState: false)
        let (model, home, away) = try modelAway(from: isAwake, taking: 0, in: "tests.alike")
        let start = model.accounts.connection
        await model.refreshAddress()
        XCTAssertEqual(model.accounts.current?.serverURL, away.url)
        isAwake.withLock { $0 = true }
        let isBack = await eventually { model.accounts.current?.serverURL == home.url }
        XCTAssertTrue(isBack)
        // From then on it's the one in use, and stays.
        await model.refreshAddress()
        XCTAssertEqual(model.accounts.current?.serverURL, home.url)
        XCTAssertEqual(model.accounts.connection, start + 2)
        model.accounts.signOut(try XCTUnwrap(model.accounts.current))
    }

    @MainActor func testAnAddressLeftInDoubtGetsMoreTimeToAnswer() async throws {
        // Longer than one in use may say nothing.
        let home = try server(first: 2, 1, then: 0, id: serverID), away = try server(first: 0, 0, then: 0.03, id: serverID)
        let accounts = Accounts(defaults: try account(away.url, [home.url], in: "tests.patient"))
        accounts.leftInDoubt = home.url
        await accounts.refresh()
        XCTAssertEqual(accounts.current?.serverURL, home.url)
        XCTAssertNil(accounts.leftInDoubt)
        accounts.signOut(try XCTUnwrap(accounts.current))
    }

    @MainActor func testTwoThatAreAlikeDoNotTakeTurnsWhileAnotherIsSilent() async throws {
        // Both addresses answer and take the sign-in. Give them fixed times so scheduling can't change which is preferred.
        let hold = FakeServer.Hold()
        defer { hold.release() }
        let silent = try FakeServer { _ in .held(.gone, by: hold) }
        let used = try server("Used", takes: "mine"), other = try server("Other", takes: "mine")
        let probe: Discovery.Probe = { client in
            (try await client.publicInfo(), client.base == used.url ? 0.1 : 0.08)
        }
        let accounts = Accounts(defaults: try account(silent.url, [used.url, other.url], in: "tests.turns"))
        await accounts.refresh(probe: probe)
        XCTAssertEqual(accounts.current?.serverURL, used.url)
        XCTAssertEqual(accounts.leftInDoubt, silent.url)
        let connection = accounts.connection
        await accounts.refresh(probe: probe)
        XCTAssertEqual(accounts.current?.serverURL, used.url)
        XCTAssertEqual(accounts.connection, connection)
        XCTAssertEqual(other.requests(to: "/Users/Me").count, 2)
        accounts.signOut(try XCTUnwrap(accounts.current))
    }

    @MainActor func testALookThatIsCutShortChangesNothing() async throws {
        // The one in use has answered, but isn't done yet when the other is.
        let me = #"{"Id":"u","Name":"Test"}"#, info = #"{"Id":"\#(serverID)","Version":"12.1.0"}"#
        func server(_ seconds: Double) throws -> FakeServer { try FakeServer { .late($0.path == "/Users/Me" ? me : info, seconds: seconds) } }
        let home = try server(0.2), away = try server(0), accounts = Accounts(defaults: try account(home.url, [away.url], in: "tests.cut"))
        let look = Task { await accounts.refresh() }
        let isUnderway = await eventually { home.requests.count >= 3 && away.requests.count == 5 }
        XCTAssertTrue(isUnderway)
        look.cancel()
        _ = await look.value
        XCTAssertEqual(accounts.current?.serverURL, home.url)
        accounts.signOut(try XCTUnwrap(accounts.current))
    }

    @MainActor func testAnAddressThatStaysSilentIsNotAskedForever() async throws {
        let (model, home, away) = try modelAway(from: OSAllocatedUnfairLock(initialState: false), in: "tests.silent")
        await model.refreshAddress()
        let moved = model.accounts.connection
        try await Task.sleep(for: .seconds(6.5))
        let asked = (home.requests.count, away.requests.count)
        // What the app asks for once a look is over, like the list of wishes, isn't part of it.
        let looks = away.requests(to: "/System/Info/Public").count + away.requests(to: "/Users/Me").count
        XCTAssertLessThanOrEqual(looks, 15, "Three looks at most, with five questions each")
        try await Task.sleep(for: .seconds(4))
        XCTAssertEqual(home.requests.count, asked.0)
        XCTAssertEqual(away.requests.count, asked.1)
        XCTAssertEqual(model.accounts.current?.serverURL, away.url)
        XCTAssertEqual(model.accounts.connection, moved, "Asking again changes nothing when it's still silent")
        XCTAssertNil(model.accounts.leftInDoubt)
        model.accounts.signOut(try XCTUnwrap(model.accounts.current))
    }

    @MainActor func testTheOpenPageIsReloadedFirstWhenTheAddressChanges() async throws {
        let me = OSAllocatedUnfairLock(initialState: #"{"Id":"u","Name":"Test"}"#), id = serverID
        func server(_ delay: Double) throws -> FakeServer {
            try FakeServer { request in
                if request.path == "/System/Info/Public" { return .json(#"{"Id":"\#(id)","Version":"12.1.0","ServerName":"Home"}"#) }
                return .late(request.path == "/Users/Me" ? me.withLock { $0 } : #"{"Items":[{"Id":"films","Name":"Films","Type":"CollectionFolder"}],"TotalRecordCount":1}"#, seconds: delay)
            }
        }
        let home = try server(0), away = try server(0.8), further = try server(0)
        let model = AppModel(defaults: try account(home.url, [], in: "tests.reload"))
        func move(to url: URL) throws {
            var moved = try XCTUnwrap(model.accounts.current)
            moved.serverURL = url
            model.accounts.update(moved)
            model.accounts.open(moved)
        }
        await model.connectionChanged()
        XCTAssertEqual(model.revision, 0)
        // A reload that hadn't begun yet comes with the move, so pages don't ask twice.
        model.libraryChanged()
        try move(to: away.url)
        let loading = Task { await model.connectionChanged() }
        let isFirst = await eventually(within: 0.6) { model.revision == 1 }
        XCTAssertTrue(isFirst, "The page waited for the account")
        await loading.value
        XCTAssertEqual(model.revision, 1)
        XCTAssertEqual(away.requests(to: "/UserViews").count, 1)
        XCTAssertEqual(model.libraries.map(\.id), ["films"])
        // What someone keeps out of the lists changes them, so then they're asked for once more.
        me.withLock { $0 = #"{"Id":"u","Name":"Test","Configuration":{"LatestItemsExcludes":["films"]}}"# }
        try move(to: further.url)
        await model.connectionChanged()
        XCTAssertEqual(model.revision, 3)
        model.accounts.signOut(try XCTUnwrap(model.accounts.current))
    }

    @MainActor func testThePageIsReloadedOnceItIsKnownWhatSomeoneKeepsOutOfIt() async throws {
        let server = try FakeServer { request in
            switch request.path {
            case "/UserViews": .json(#"{"Items":[{"Id":"films","Name":"Films","Type":"CollectionFolder"}],"TotalRecordCount":1}"#)
            case "/Users/Me": .json(#"{"Id":"u","Name":"Test","Configuration":{"LatestItemsExcludes":["films"]}}"#)
            default: .late(#"{"Items":[],"TotalRecordCount":0}"#, seconds: 3)
            }
        }
        let model = AppModel(defaults: try account(server.url, [], in: "tests.excludes")), start = Task { await model.connectionChanged() }
        let isSoon = await eventually(within: 2) { model.revision == 1 }
        XCTAssertTrue(isSoon, "It doesn't wait for the playlists and collections")
        await start.value
        XCTAssertEqual(model.revision, 1)
        // The next address doesn't say who this is.
        let failing = try FakeServer { $0.path == "/Users/Me" ? .status(500) : .json(#"{"Items":[],"TotalRecordCount":0}"#) }
        var moved = try XCTUnwrap(model.accounts.current)
        moved.serverURL = failing.url
        model.accounts.update(moved)
        model.accounts.open(moved)
        await model.connectionChanged()
        XCTAssertEqual(failing.requests(to: "/Users/Me").count, 1)
        XCTAssertEqual(model.user?.configuration?.latestItemsExcludes, ["films"])
        XCTAssertEqual(model.revision, 2)
        model.accounts.signOut(try XCTUnwrap(model.accounts.current))
    }

    #if os(macOS)
    @MainActor func testTheHomePageIsLoadedOnceWhenNothingHasChangedSinceTheLastStart() async throws {
        let server = try FakeServer { request in
            switch request.path {
            case "/UserViews": .json(#"{"Items":[{"Id":"films","Name":"Films","Type":"CollectionFolder","CollectionType":"movies"},{"Id":"kids","Name":"Kids","Type":"CollectionFolder","CollectionType":"movies"}],"TotalRecordCount":2}"#)
            case "/Users/Me": .late(#"{"Id":"u","Name":"Test","Configuration":{"LatestItemsExcludes":["films"],"DisplayMissingEpisodes":true}}"#, seconds: 0.4)
            default: .json(#"{"Items":[],"TotalRecordCount":0}"#)
            }
        }
        let defaults = try account(server.url, [], in: "tests.again")
        /// How often the latest titles of each library are asked for.
        func start() async throws -> [String: Int] {
            let before = server.requests.count, model = AppModel(defaults: defaults)
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 700), styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: HomePage().environment(model))
            window.layoutIfNeeded()
            await model.connectionChanged()
            try await Task.sleep(for: .seconds(0.5))
            window.contentView = nil
            return Dictionary(server.requests.dropFirst(before).filter { $0.query["sortBy"] == "DateCreated,SortName" }.map { ($0.query["parentId"] ?? "", 1) }) { $0 + $1 }
        }
        let first = try await start(), second = try await start()
        XCTAssertEqual(first["kids"], 2, "What this person set isn't known yet")
        XCTAssertEqual(second, ["kids": 1])
        // A page that's opened before the server has said who this is doesn't know about the missing episodes.
        let model = AppModel(defaults: defaults), loading = Task { await model.connectionChanged() }
        let isStarted = await eventually { !model.libraries.isEmpty }
        XCTAssertTrue(isStarted)
        model.open(.detail(Item(id: "show", name: "Show", type: "Series")))
        await loading.value
        XCTAssertEqual(model.revision, 1)
        let accounts = Accounts(defaults: defaults)
        accounts.signOut(try XCTUnwrap(accounts.current))
    }
    #endif

    @MainActor func testALateAnswerAboutTheUserUndoesNothing() async throws {
        func server(_ name: String) throws -> FakeServer {
            try FakeServer { [serverID] request in
                switch request.path {
                case "/System/Info/Public": .json(#"{"Id":"\#(serverID)","Version":"12.1.0"}"#)
                case "/Users/Me": .late(#"{"Id":"u","Name":"\#(name)"}"#, seconds: 0.5)
                default: .json(#"{"Items":[],"TotalRecordCount":0}"#)
                }
            }
        }
        let old = try server("Old"), new = try server("New"), defaults = try account(old.url, [new.url], in: "tests.undone")
        let model = AppModel(defaults: defaults), accounts = model.accounts
        var saved: Account? { Accounts(defaults: defaults).all.first }
        // The account moves while the old address is still being asked who this is.
        let before = Task { await model.connectionChanged() }, isAsked = await eventually { !old.requests(to: "/Users/Me").isEmpty }
        XCTAssertTrue(isAsked)
        var moved = try XCTUnwrap(accounts.current)
        moved.serverURL = new.url
        moved.otherURLs = [old.url]
        accounts.update(moved)
        accounts.open(moved)
        await before.value
        XCTAssertEqual(saved?.serverURL, new.url)
        XCTAssertEqual(saved?.userName, "Test")
        // A passcode is set while the new one is.
        let after = Task { await model.connectionChanged() }, isAskedAgain = await eventually { !new.requests(to: "/Users/Me").isEmpty }
        XCTAssertTrue(isAskedAgain)
        var locked = try XCTUnwrap(accounts.current)
        locked.hasPasscode = true
        accounts.update(locked)
        await after.value
        XCTAssertEqual(saved?.userName, "New")
        XCTAssertEqual(saved?.hasPasscode, true)
        XCTAssertEqual(saved?.serverURL, new.url)
        accounts.signOut(try XCTUnwrap(accounts.current))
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
