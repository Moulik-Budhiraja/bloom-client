import SwiftUI
import XCTest
@testable import Bloom

/// What a film's or show's page asks the server for, and when it's shown.
@MainActor final class TitleTests: XCTestCase {
    /// Its own for every test, because a sign-in left in the keychain by a run that was stopped makes macOS ask about it.
    private let user = UUID().uuidString
    private let film = Item(id: "film", name: "Film", type: "Movie"), show = Item(id: "show", name: "Show", type: "Series")

    override func setUp() async throws {
        PageStore.shared.clear()
        await DiskCache.shared.clear()
    }

    /// A film with extras, or a show whose next episode is in its second season. What's in `odd` answers in its own way.
    private func server(_ odd: [String: FakeServer.Reply] = [:]) throws -> FakeServer {
        try FakeServer { request in
            let name = request.query["filters"] != nil ? "half" : request.query["limit"] == "40" ? "first" : String(request.path.split(separator: "/").last ?? "")
            if let reply = odd[name] { return reply }
            func list(_ ids: String...) -> FakeServer.Reply { .json(#"{"Items":[\#(ids.map { #"{"Id":"\#($0)","Name":"\#($0)"}"# }.joined(separator: ","))]}"#) }
            switch name {
            case "film": return .json(#"{"Id":"film","Name":"Film","Type":"Movie","Overview":"Words","SpecialFeatureCount":1,"LocalTrailerCount":1}"#)
            case "episode": return .json(#"{"Id":"episode","Name":"Five","Type":"Episode","SeriesId":"show","SeasonId":"s2"}"#)
            case "video": return .json(#"{"Id":"video","Name":"Video","Type":"Video"}"#)
            case "show": return .json(#"{"Id":"show","Name":"Show","Type":"Series","Overview":"Words"}"#)
            case "Seasons": return .json(#"{"Items":[{"Id":"s1","Name":"Season 1","IndexNumber":1},{"Id":"s2","Name":"Season 2","IndexNumber":2}]}"#)
            case "NextUp": return .json(#"{"Items":[{"Id":"e5","Name":"Five","Type":"Episode","SeasonId":"s2","ParentIndexNumber":2,"IndexNumber":5}]}"#)
            case "Episodes": return list("e4 of \(request.query["seasonId"] ?? "")", "e5")
            case "SpecialFeatures": return list("extra")
            case "LocalTrailers": return list("trailer")
            case "Collections": return list("set")
            case "Similar": return list("similar")
            default: return list()
            }
        }
    }
    private func client(_ server: FakeServer, _ version: String = "10.10.7") -> JellyfinClient { JellyfinClient(base: server.url, token: "token", userID: user, version: version) }
    private func asked(_ server: FakeServer) -> [String] { server.requests.map { ($0.path.split(separator: "/").last.map(String.init) ?? "") + ($0.query["filters"] == nil ? "" : " half") }.sorted() }

    // MARK: Asking

    func testOnlyWhatNeedsTheTitleWaitsForIt() async throws {
        for (title, others) in [(film, ["Collections"]), (show, ["Collections", "Items half", "NextUp", "Seasons"])] {
            // The next episode doesn't wait for a half-watched one either.
            let hold = FakeServer.Hold(), server = try server([title.id: .held(.json(#"{"Id":"\#(title.id)","Type":"\#(title.type!)"}"#), by: hold), "half": .held(.json(#"{"Items":[]}"#), by: hold)])
            let page = Loaded<DetailData>(), task = Task { await page.load(.detail(title.id, user: user, known: title), from: client(server)) }
            let areAsked = await eventually { Set(asked(server)).isSuperset(of: others) }
            XCTAssertTrue(areAsked, title.id)
            hold.release()
            await task.value
        }
    }

    /// One of each, whether or not the kind of title was known.
    func testNothingIsAskedTwice() async throws {
        let ofFilm = ["Collections", "LocalTrailers", "SpecialFeatures", "film"], ofShow = ["Collections", "Episodes", "Items half", "NextUp", "Seasons", "show"]
        // Only what isn't a film or a show has the server's own list of what's like it.
        let video = Item(id: "video", name: "Video", type: "Video")
        var episode = Item(id: "episode", name: "Five", type: "Episode")
        episode.seriesId = "show"
        for version in ["10.8.13", "10.10.7", "12.0.0"] {
            for (title, expected) in [(film, ofFilm), (show, ofShow), (episode, ["Episodes", "Seasons", "episode"]), (video, ["Similar", "video"])] {
                // Some links to an episode don't say which show it's from.
                for known in [title, Item(id: title.id, name: title.name, type: title.type), nil] {
                    let server = try server()
                    let page = try await PageRequest.detail(title.id, user: user, known: known).fetch(client(server, version))
                    // An older server can't say what collections a title is in.
                    XCTAssertEqual(asked(server), expected.filter { version != "10.8.13" || $0 != "Collections" }, "\(title.id) \(version)")
                    XCTAssertEqual(page.similar.map(\.id), title.type == "Video" ? ["similar"] : [])
                    XCTAssertEqual(page.episodes?.keys.first, ["Series", "Episode"].contains(title.type) ? "s2" : nil)
                }
            }
        }
        // The first episodes are only asked for when there's no other to carry on with.
        let server = try server(["NextUp": .json(#"{"Items":[]}"#)])
        _ = try await PageRequest.detail("show", user: user, known: show).fetch(client(server))
        XCTAssertEqual(asked(server), (ofShow + ["Items"]).sorted())
    }

    func testAHalfWatchedEpisodeDoesntWaitForTheNextOne() async throws {
        let hold = FakeServer.Hold()
        let server = try server(["half": .json(#"{"Items":[{"Id":"e3","Type":"Episode","SeasonId":"s1"}]}"#), "NextUp": .held(.json(#"{"Items":[{"Id":"e5","Type":"Episode","SeasonId":"s2"}]}"#), by: hold)])
        let page = Loaded<DetailData>(), task = Task { await page.load(.detail("show", user: user, known: show), from: client(server)) }
        let isThere = await eventually { page.value != nil }
        XCTAssertTrue(isThere)
        XCTAssertEqual(page.value?.upNext?.id, "e3")
        XCTAssertEqual(page.value?.episodes?.keys.first, "s1")
        hold.release()
        await task.value
    }

    // MARK: Rows that don't come

    func testARowThatHangsHoldsNothingElseUp() async throws {
        let hold = FakeServer.Hold(), server = try server(["Collections": .held(.json(#"{"Items":[{"Id":"set"}]}"#), by: hold)]), page = Loaded<DetailData>()
        let request = PageRequest.detail("show", user: user, known: show) { page.fill($0) }
        let task = Task { await page.load(request, from: client(server)) }
        let isThere = await eventually { page.value != nil }
        XCTAssertTrue(isThere)
        XCTAssertEqual(page.value?.item.overview, "Words")
        XCTAssertEqual(page.value?.upNext?.id, "e5")
        XCTAssertEqual(page.value?.episodes?["s2"]?.map(\.id), ["e4 of s2", "e5"])
        XCTAssertEqual(page.value?.collections, [])
        // Only a complete page is kept.
        XCTAssertFalse(PageStore.shared.has(request.key))
        hold.release()
        await task.value
        XCTAssertEqual(page.value?.collections.map(\.id), ["set"])
        XCTAssertEqual(PageStore.shared.value(request.key, as: DetailData.self), page.value)
    }

    /// One that's only a little late comes with the rest. A slow Mac only makes the second longer.
    func testARowGetsASecondToComeWithTheRest() async throws {
        let hold = FakeServer.Hold(), server = try server(["Collections": .held(.json(#"{"Items":[{"Id":"set"}]}"#), by: hold)])
        defer { hold.release() }
        let early = Loaded<ContinuousClock.Instant>(), began = ContinuousClock.now
        let request = PageRequest.detail("film", user: user, known: film) { _ in early.fill(.now) }, whole = Task { try await request.fetch(client(server)) }
        let isEarly = await eventually { early.value != nil }
        XCTAssertTrue(isEarly)
        XCTAssertGreaterThanOrEqual(began.duration(to: early.value ?? began), .seconds(1))
        hold.release()
        let page = try await whole.value
        XCTAssertEqual(page.collections.map(\.id), ["set"])
    }

    /// Someone looking at the last copy sees it change once.
    func testAPageWithACopyWaitsForAllOfIt() {
        let page = Loaded<DetailData>()
        var copy = DetailData(item: film)
        copy.collections = [Item(id: "set")]
        page.fill(copy)
        page.fill(DetailData(item: film))
        XCTAssertEqual(page.value, copy)
    }

    func testAPageThatWasLeftKeepsNothing() async throws {
        let hold = FakeServer.Hold(), server = try server(["Collections": .held(.json(#"{"Items":[]}"#), by: hold)])
        defer { hold.release() }
        // The extras are asked for once the film itself is in.
        let request = PageRequest.detail("film", user: user, known: film), ahead = Task { try await request.fetch(client(server)) }
        let isUnderWay = await eventually { asked(server).contains("SpecialFeatures") }
        XCTAssertTrue(isUnderWay)
        ahead.cancel()
        let half = try? await ahead.value
        XCTAssertNil(half)
    }

    func testWhatFailsLeavesTheLastCopy() async throws {
        let full = try server(), request = PageRequest.detail("film", user: user, known: film)
        let last = try await request.fetch(client(full))
        PageStore.shared.set(last, request.key)
        let broken = try server(["SpecialFeatures": .status(500), "LocalTrailers": .status(500), "Collections": .status(500)]), page = try await request.fetch(client(broken))
        XCTAssertEqual(asked(broken), asked(full))
        XCTAssertEqual(page.extras.map(\.id), ["extra"])
        XCTAssertEqual(page.trailer?.id, "trailer")
        XCTAssertEqual(page.collections.map(\.id), ["set"])
        // Without the film itself there's no page.
        let empty = try server(["film": .status(500)]), none = try? await request.fetch(client(empty))
        XCTAssertNil(none)
        XCTAssertTrue(asked(empty).contains("film"))
    }

    /// A page that was shown early isn't kept, but it's what someone is looking at.
    func testWhatFailsLeavesWhatThePageShows() async throws {
        let full = try server(), shown = try await PageRequest.detail("show", user: user, known: show).fetch(client(full))
        let broken = try server(["Seasons": .status(500), "half": .status(500), "NextUp": .status(500), "first": .status(500), "Episodes": .status(500)])
        let page = try await PageRequest.detail("show", user: user, known: show, shown: shown).fetch(client(broken))
        XCTAssertEqual(asked(broken), (asked(full) + ["Items"]).sorted())
        XCTAssertEqual(page.seasons.count, 2)
        XCTAssertEqual(page.upNext?.id, "e5")
        XCTAssertEqual(page.episodes, shown.episodes)
    }

    func testAnEmptyShowClearsTheSavedEpisode() async throws {
        let full = try server(), page = Loaded<DetailData>(), request = PageRequest.detail("show", user: user, known: show)
        await page.load(request, from: client(full))
        XCTAssertEqual(page.value?.upNext?.id, "e5")
        PageStore.shared.expire(request.key)
        let empty = FakeServer.Reply.json(#"{"Items":[]}"#)
        let refreshed = try server(["NextUp": empty, "Episodes": empty])
        await page.load(request, from: client(refreshed))
        XCTAssertNil(page.failure)
        XCTAssertNil(page.value?.upNext)
        XCTAssertEqual(page.value?.openingSeason?.id, "s1")
        XCTAssertEqual(PageStore.shared.value(request.key, as: DetailData.self), page.value)
        PageStore.shared.clear()
        let reopened = Loaded<DetailData>()
        await reopened.recall(request.key)
        XCTAssertEqual(reopened.value, page.value)
    }

    func testOneFailedEpisodeLookupKeepsTheLastEpisodeWhenTheOthersAreEmpty() async throws {
        let full = try server(), shown = try await PageRequest.detail("show", user: user, known: show).fetch(client(full))
        for lookup in ["half", "NextUp", "first"] {
            var replies = ["NextUp": FakeServer.Reply.json(#"{"Items":[]}"#)]
            replies[lookup] = .status(500)
            let partial = try server(replies)
            let page = try await PageRequest.detail("show", user: user, known: show, shown: shown).fetch(client(partial))
            XCTAssertEqual(page.upNext?.id, "e5", lookup)
        }
    }

    func testTheFirstAvailableEpisodeReplacesTheSavedEpisode() async throws {
        let full = try server(), shown = try await PageRequest.detail("show", user: user, known: show).fetch(client(full))
        let changed = try server(["NextUp": .json(#"{"Items":[]}"#), "first": .json(#"{"Items":[{"Id":"special","ParentIndexNumber":0},{"Id":"e1","ParentIndexNumber":1,"SeasonId":"s1"}]}"#)])
        let page = try await PageRequest.detail("show", user: user, known: show, shown: shown).fetch(client(changed))
        XCTAssertEqual(page.upNext?.id, "e1")
        XCTAssertEqual(page.openingSeason?.id, "s1")
    }

    /// The app with someone signed in, who's to be signed out again.
    private func signedIn(_ server: FakeServer, monitorsNetwork: Bool = true) async throws -> AppModel {
        let defaults = UserDefaults(suiteName: "tests.title")!
        defaults.removePersistentDomain(forName: "tests.title")
        let model = AppModel(defaults: defaults, monitorsNetwork: monitorsNetwork)
        model.requests.port = 9
        let result = try JSONDecoder.jellyfin.decode(AuthResult.self, from: Data(#"{"AccessToken":"t","User":{"Id":"\#(user)","Name":"Test"}}"#.utf8))
        model.accounts.add(result, info: try JSONDecoder.jellyfin.decode(PublicInfo.self, from: Data(#"{"Id":"title","Version":"12.4.0"}"#.utf8)), url: server.url, others: [])
        model.playback.use(model.client)
        // The app's own look at the network comes first.
        if monitorsNetwork { try await Task.sleep(for: .milliseconds(300)) }
        return model
    }

    /// The pointer is over a film. What goes with it doesn't wait for the film itself there either.
    func testAPageFetchedAheadIsAskedForAtOnce() async throws {
        let hold = FakeServer.Hold(), server = try server(["film": .held(.status(500), by: hold)]), model = try await signedIn(server)
        defer { hold.release(); model.accounts.all.forEach(model.accounts.signOut) }
        model.prefetcher.point(at: film, true)
        let isAsked = await eventually { asked(server).contains("Collections") }
        XCTAssertTrue(isAsked)
        model.prefetcher.point(at: film, false)
    }

    #if os(macOS)
    /// Everything on a page that has words, as it's read out.
    private func elements(_ element: Any) -> [(words: String, element: NSObject)] {
        guard let element = element as? NSObject else { return [] }
        func ask(_ what: String) -> Any? { element.responds(to: NSSelectorFromString(what)) ? element.value(forKey: what) : nil }
        return [ask("accessibilityLabel"), ask("accessibilityValue")].compactMap { $0 as? String }.map { ($0, element) } + (ask("accessibilityChildren") as? [Any] ?? []).flatMap(elements)
    }

    /// A page in a window of its own. Someone has it read out, or else SwiftUI doesn't say what's on it.
    private func opened(_ title: Item, _ model: AppModel, _ look: (NSView) async throws -> Void) async rethrows {
        func readsOut(_ on: Bool) { _ = NSApp.perform(NSSelectorFromString("accessibilitySetValue:forAttribute:"), with: on as NSNumber, with: "AXEnhancedUserInterface") }
        readsOut(true)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1440, height: 900), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let page = NSHostingView(rootView: DetailPage(initial: title).environment(model))
        window.contentView = page
        defer { window.contentView = nil; readsOut(false) }
        try await look(page)
    }

    func testTheDetailsAndRatingsShareOneButton() async throws {
        let server = try server([
            "film": .json(#"{"Id":"film","Name":"Film","Type":"Movie","ProductionYear":2026,"CommunityRating":3,"ProviderIds":{"Tmdb":"7"},"MediaStreams":[{"Type":"Video","Width":3840,"Height":1600,"VideoRangeType":"HDR10"},{"Type":"Audio","Channels":6}]}"#),
            "public": .json(#"{"initialized":true,"applicationTitle":"Seerr","mediaServerType":2}"#),
            "initiate": .json(#"{"code":"123456","secret":"test"}"#),
            "Authorize": .json("true"),
            "authenticate": .signed(#"{"id":7,"permissions":32,"displayName":"Test"}"#, cookie: "connect.sid=title"),
            "me": .json(#"{"id":7,"permissions":32,"displayName":"Test"}"#),
            "request": .json(#"{"results":[]}"#),
            "media": .json(#"{"results":[]}"#),
            "ratingscombined": .json(#"{"rt":{"criticsScore":73,"audienceScore":92},"imdb":{"criticsScore":8.2}}"#)
        ]), model = try await signedIn(server, monitorsNetwork: false)
        defer { model.requests.disconnect(); model.accounts.all.forEach(model.accounts.signOut) }
        model.requests.port = try XCTUnwrap(server.url.port)
        model.requests.use(model.client, account: model.accounts.current)
        try await opened(film, model) { page in
            @MainActor func button(_ words: String) -> NSObject? { elements(page).first { $0.words.contains(words) }?.element }
            let formats = "4K, HDR10, 5.1"
            let ready = await eventually { button(formats) != nil && asked(server).contains("ratingscombined") }
            XCTAssertTrue(ready)
            _ = try XCTUnwrap(button(formats)).perform(NSSelectorFromString("accessibilityPerformPress"))
            let visible = await eventually { button("Popcornmeter 92") != nil }
            XCTAssertTrue(visible, "\(elements(page).map(\.words))")
            XCTAssertNil(button(formats))
            XCTAssertNotNil(button("Tomatometer 73"))
            XCTAssertNotNil(button("IMDb 8"))
            _ = try XCTUnwrap(button("Popcornmeter 92")).perform(NSSelectorFromString("accessibilityPerformPress"))
            let back = await eventually { button(formats) != nil && button("Tomatometer") == nil }
            XCTAssertTrue(back)
            XCTAssertEqual(asked(server).filter { $0 == "ratingscombined" }.count, 1)
        }
    }

    /// The page of a show whose collections never come still has its next episodes.
    func testAShowOpensItsSeasonWithoutWaitingForARow() async throws {
        let title = FakeServer.Hold(), row = FakeServer.Hold()
        let server = try server(["show": .held(.json(#"{"Id":"show","Name":"Show","Type":"Series"}"#), by: title), "Collections": .held(.json(#"{"Items":[]}"#), by: row)]), model = try await signedIn(server)
        defer { title.release(); row.release(); model.accounts.all.forEach(model.accounts.signOut) }
        await opened(show, model) { page in
            let isAsked = await eventually { asked(server).contains("Seasons") }
            XCTAssertTrue(isAsked, "while the show itself isn't in")
            title.release()
            let isThere = await eventually { elements(page).contains { $0.words.contains("e4 of s2") } }
            XCTAssertTrue(isThere, "\(elements(page).map(\.words))")
        }
    }

    /// The page brings the film's number, which the list didn't say. "More like this" is under way by then and doesn't start again.
    func testWhatsLikeATitleIsAskedForOnce() async throws {
        let title = FakeServer.Hold(), library = FakeServer.Hold()
        let server = try server([
            "film": .held(.json(#"{"Id":"film","Name":"Film","Type":"Movie","Overview":"Words","ProviderIds":{"Tmdb":"7"}}"#), by: title),
            "Items": .held(.json(#"{"Items":[{"Id":"film","Name":"Film","Type":"Movie","ProviderIds":{"Tmdb":"7"}}]}"#), by: library),
        ]), model = try await signedIn(server)
        defer { title.release(); library.release(); model.accounts.all.forEach(model.accounts.signOut) }
        model.requests.use(model.client, account: model.accounts.current)
        func asks() -> Int { server.requests.filter { $0.query["includeItemTypes"] == "Movie,Series,BoxSet" }.count }
        await opened(film, model) { page in
            let isAsked = await eventually { asks() == 1 }
            XCTAssertTrue(isAsked)
            title.release()
            let isThere = await eventually { elements(page).contains { $0.words == "Words" } }
            XCTAssertTrue(isThere)
            library.release()
            let isKnown = await eventually { model.requests.copies["film"] != nil }
            XCTAssertTrue(isKnown)
            XCTAssertEqual(asks(), 1)
        }
    }

    func testMoreLikeThisUsesThePageNumberWhenTheLibraryMissesTheFilm() async throws {
        try await recommendations(with: #"{"Items":[]}"#, titleFirst: false)
    }

    func testMoreLikeThisUsesThePageNumberWhenTheLibraryHasNone() async throws {
        try await recommendations(with: #"{"Items":[{"Id":"film","Name":"Film","Type":"Movie"}]}"#, titleFirst: true)
    }

    private func recommendations(with catalog: String, titleFirst: Bool) async throws {
        let title = FakeServer.Hold(), library = FakeServer.Hold()
        let server = try server([
            "film": .held(.json(#"{"Id":"film","Name":"Film","Type":"Movie","Overview":"Words","ProviderIds":{"Tmdb":"7"}}"#), by: title),
            "Items": .held(.json(catalog), by: library),
            "public": .json(#"{"initialized":true,"applicationTitle":"Seerr","mediaServerType":2}"#),
            "initiate": .json(#"{"code":"123456","secret":"test"}"#),
            "Authorize": .json("true"),
            "authenticate": .signed(#"{"id":7,"permissions":32,"displayName":"Test"}"#, cookie: "connect.sid=title"),
            "me": .json(#"{"id":7,"permissions":32,"displayName":"Test"}"#),
            "request": .json(#"{"results":[]}"#),
            "media": .json(#"{"results":[]}"#),
            "7": .json(#"{"id":7,"title":"Film","genres":[]}"#),
            "recommendations": .json(#"{"results":[]}"#)
        ]), model = try await signedIn(server, monitorsNetwork: false)
        defer { title.release(); library.release(); model.requests.disconnect(); model.accounts.all.forEach(model.accounts.signOut) }
        model.requests.port = try XCTUnwrap(server.url.port)
        model.requests.use(model.client, account: model.accounts.current)
        let connected = await eventually { model.requests.isOn && model.requests.isReached }
        XCTAssertTrue(connected)
        func asks() -> Int { server.requests.filter { $0.query["includeItemTypes"] == "Movie,Series,BoxSet" }.count }
        await opened(film, model) { page in
            let started = await eventually { asks() == 1 }
            XCTAssertTrue(started)
            if titleFirst {
                title.release()
                let shown = await eventually { elements(page).contains { $0.words == "Words" } }
                XCTAssertTrue(shown)
                library.release()
            } else {
                library.release()
                let loaded = await eventually { model.requests.knowsLibrary }
                XCTAssertTrue(loaded)
                title.release()
            }
            let asked = await eventually { !server.requests(to: "/api/v1/movie/7/recommendations").isEmpty }
            XCTAssertTrue(asked, "The page has a number for Seerr even when the library has none")
            XCTAssertEqual(asks(), 1)
        }
    }

    /// The film has a trailer on the web too, which is there before the server's own.
    func testTheServersOwnTrailerIsPlayedBeforeItsIn() async throws {
        let hold = FakeServer.Hold()
        let server = try server([
            "film": .json(#"{"Id":"film","Name":"Film","Type":"Movie","LocalTrailerCount":1,"RemoteTrailers":[{"Url":"https://example.com/web"}]}"#),
            "LocalTrailers": .held(.json(#"{"Items":[{"Id":"trailer","Name":"Trailer","Type":"Trailer"}]}"#), by: hold),
        ]), model = try await signedIn(server)
        defer { hold.release(); model.playback.stop(); model.accounts.all.forEach(model.accounts.signOut) }
        await opened(film, model) { page in
            let isThere = await eventually { elements(page).contains { $0.words == "Trailer" } }
            XCTAssertTrue(isThere)
            let count = asked(server).filter { $0 == "LocalTrailers" }.count
            _ = elements(page).first { $0.words == "Trailer" }?.element.perform(NSSelectorFromString("accessibilityPerformPress"))
            let isAsked = await eventually { asked(server).filter { $0 == "LocalTrailers" }.count > count }
            XCTAssertTrue(isAsked)
            hold.release()
            let plays = await eventually { server.requests.contains { $0.path.contains("/trailer") } }
            XCTAssertTrue(plays)
            XCTAssertNil(model.trailer)
        }
    }
    #endif
}
