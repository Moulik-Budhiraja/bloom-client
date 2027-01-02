import SwiftUI
import XCTest
@testable import Bloom

/// Pages that couldn't be loaded while the server was away.
@MainActor final class ReachTests: XCTestCase {
    /// What the server says, changed while the test goes on.
    private final class Mood: @unchecked Sendable {
        private let lock = NSLock()
        private var status: Int?
        private var broken: [String] = []
        private var once: [String] = []
        private var answers: [String: String] = [:]
        private var asked: [(address: String, time: ContinuousClock.Instant)] = []
        /// Answers everything with this status, or nothing out of the ordinary.
        func say(_ status: Int?) { lock.withLock { self.status = status } }
        /// Can't be reached for requests with one of these in their address.
        func lose(_ parts: [String]) { lock.withLock { broken = parts } }
        /// Can't be reached for the next request with each of these in its address.
        func loseOnce(_ parts: [String]) { lock.withLock { once = parts } }
        /// Says this to requests with a part in their address.
        func put(_ answers: [String: String]) { lock.withLock { self.answers = answers } }
        func reply(_ request: FakeServer.Request) -> FakeServer.Reply? {
            lock.withLock {
                let address = request.path + "?" + request.query.map { "\($0)=\($1)" }.joined(separator: "&")
                asked.append((address, .now))
                if let status { return .status(status) }
                if let place = once.firstIndex(where: { address.contains($0) }) { once.remove(at: place); return .status(503) }
                if broken.contains(where: { address.contains($0) }) { return .status(503) }
                return answers.first { address.contains($0.key) }.map { .json($0.value) }
            }
        }
        func times(_ part: String) -> [ContinuousClock.Instant] { lock.withLock { asked.filter { $0.address.contains(part) }.map(\.time) } }
        /// How long it was from one request for something to the next.
        func pauses(_ part: String) -> [Duration] { let all = times(part); return zip(all, all.dropFirst()).map { $1 - $0 } }
    }

    /// Which page is in front, for the tests to change.
    @Observable final class Front { var isActive = true; var isThere = true }

    private let mood = Mood()
    /// New ones each time, because pages are kept on the disk for each user.
    private let user = UUID().uuidString
    private var model: AppModel!
    private var server: FakeServer!
    #if os(macOS)
    private var windows: [NSWindow] = []
    #else
    private var windows: [UIWindow] = []
    #endif

    override func setUp() async throws {
        server = try FakeServer { [mood] request in
            if let reply = mood.reply(request) { return reply }
            if request.path == "/QuickConnect/Authorize" { return .json("true") }
            let types = ["film": "Movie", "show": "Series", "set": "BoxSet", "person": "Person", "album": "MusicAlbum", "artist": "MusicArtist", "clip": "Video"], last = String(request.path.split(separator: "/").last ?? "")
            if let type = types[last] { return .json(#"{"Id":"\#(last)","Name":"\#(last)","Type":"\#(type)"}"#) }
            if request.query["nameLessThan"] != nil { return .json(#"{"Items":[],"TotalRecordCount":7}"#) }
            if last == "UserViews" { return .json(#"{"Items":[{"Id":"films","Name":"Films","Type":"CollectionFolder","CollectionType":"movies"}]}"#) }
            if last == "NextUp" { return .json(#"{"Items":[{"Id":"next","Name":"Next","Type":"Episode"}],"TotalRecordCount":1}"#) }
            // One list is so long that only what's looked at is fetched.
            let start = Int(request.query["startIndex"] ?? "") ?? 0, count = ["films": 2500, "few": 250, "many": 1100][request.query["parentId"] ?? ""] ?? 1
            let items = (start ..< min(count, start + 100)).map { #"{"Id":"title-\#($0)","Name":"Title \#($0)","Type":"Movie"}"# }.joined(separator: ",")
            let reply = FakeServer.Reply.json(#"{"Items":[\#(items)],"TotalRecordCount":\#(count)}"#)
            // Long enough for everything else to be there before it.
            return count == 250 && start == 100 ? .after(1, reply) : reply
        }
        let defaults = UserDefaults(suiteName: "tests.reach")!
        defaults.removePersistentDomain(forName: "tests.reach")
        PageStore.shared.clear()
        PageStore.shared.user = user
        model = AppModel(defaults: defaults)
        // Nowhere, except for the test that has one.
        model.requests.port = 1
        let result = try JSONDecoder.jellyfin.decode(AuthResult.self, from: Data(#"{"AccessToken":"t","User":{"Id":"\#(user)","Name":"Test"}}"#.utf8))
        model.accounts.add(result, info: try JSONDecoder.jellyfin.decode(PublicInfo.self, from: Data(#"{"Id":"\#(UUID().uuidString)","Version":"12.4.0"}"#.utf8)), url: server.url, others: [])
        PageStore.shared.account = model.accounts.current!.id
        model.libraries = [films]
        model.prefetcher.rest(true)
        // The network is looked at a second after the start, which counts as a connection that's back.
        _ = await eventually(within: 5) { self.model.reconnections > 0 }
    }

    override func tearDown() async throws {
        for window in windows { close(window) }
        windows = []
        model.requests.disconnect()
        model.accounts.signOut(model.accounts.current!)
        // The pictures are shared with the tests that follow.
        model.prefetcher.rest(false)
        Reach.patience = 15
        model = nil
        server = nil
    }

    private let films: Item = { var item = Item(id: "films", name: "Films", type: "CollectionFolder"); item.collectionType = "movies"; return item }()

    /// Puts views in a window that nobody sees.
    private func show(_ content: some View) {
        let root = content.environment(model).environment(\.metrics, Metrics(width: 1000, height: 700)).frame(width: 1000, height: 700)
        #if os(macOS)
        let window = NSWindow(contentRect: NSRect(x: -4000, y: 0, width: 1000, height: 700), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: root)
        window.contentView?.layoutSubtreeIfNeeded()
        #else
        let window = UIWindow(windowScene: UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first!)
        window.rootViewController = UIHostingController(rootView: root)
        window.isHidden = false
        #endif
        windows.append(window)
    }

    #if os(macOS)
    private func close(_ window: NSWindow) { window.contentView = nil; window.close() }
    #else
    private func close(_ window: UIWindow) { window.isHidden = true; window.rootViewController = nil }
    #endif

    private func asked(_ path: String) -> Int { server.requests(to: path).count }
    private func has(_ key: String) -> Bool { PageStore.shared.isFresh(key, within: 600) }

    func testEveryPageIsThereOnceTheServerIsBack() async throws {
        let account = model.accounts.current!.id, listed = LibraryQuery(library: films, options: .usual(for: films)).key(model.client!)
        let live = Item(id: "live", name: "Live TV", type: "CollectionFolder")
        let pages: [(route: Route, key: String)] = [
            (.home, "home/" + account), (.search, "catalog/" + user), (.library(films), listed), (.library(films), "letters/" + listed), (.favorites, "favorites/" + user),
            (.detail(Item(id: "film", name: "Film", type: "Movie")), "detail/\(user)film"), (.detail(Item(id: "show", name: "Show", type: "Series")), "detail/\(user)show"),
            (.collection(Item(id: "set", name: "Set", type: "BoxSet")), "set/\(user)set"), (.person(Item(id: "person", name: "Person", type: "Person")), "person/\(user)person"),
            (.album(Item(id: "album", name: "Album", type: "MusicAlbum")), "album/\(user)album"), (.artist(Item(id: "artist", name: "Artist", type: "MusicArtist")), "artist/\(user)artist"), (.liveTV(live), "live/" + user),
        ]
        mood.say(503)
        var routes: [Route] = []
        for page in pages where !routes.contains(page.route) { routes.append(page.route) }
        show(ZStack { ForEach(routes, id: \.self) { PageView(page: Page(route: $0)) }; GuideView() })
        // All of them have tried in vain, and at least once more by themselves.
        let ids = ["film", "show", "set", "person", "album", "artist"]
        let haveTried = await eventually(within: 60) { (ids + ["Filters"]).allSatisfy { self.asked("/Items/" + $0) > 1 } && self.server.requests.filter { $0.query["parentId"] == "films" && $0.query["startIndex"] == "0" }.count > 1 }
        XCTAssertTrue(haveTried, "\(server.requests.map(\.path))")
        XCTAssertEqual(pages.filter { PageStore.shared.has($0.key) }.map(\.key), [])
        XCTAssertFalse(server.requests.contains { $0.query["nameLessThan"] != nil }, "The letters have to wait for the list")
        // The guide asks for what's on once it has the channels, in a way of its own.
        func guides() -> Int { server.requests(to: "/LiveTv/Programs").filter { $0.method == "POST" }.count }
        XCTAssertEqual(guides(), 0)
        let filters = asked("/Items/Filters")
        mood.say(nil)
        let areThere = await eventually(within: 60) { pages.allSatisfy { self.has($0.key) } && guides() > 0 && self.asked("/Items/Filters") > filters }
        XCTAssertTrue(areThere, "Missing: \(pages.filter { !has($0.key) }.map(\.key)), \(guides()) guides, \(asked("/Items/Filters") - filters) filters")
    }

    /// A server that answers like Seerr, with someone signed in there. Something in between answers for one of the pages while it's away, and for the others nobody does.
    private func seerr(_ away: Mood, _ answers: [String: String]) async throws -> FakeServer {
        let seerr = try FakeServer { request in
            switch request.path {
            case "/api/v1/settings/public": return .json(#"{"initialized":true,"applicationTitle":"Seerr"}"#)
            case "/api/v1/auth/jellyfin/quickconnect/initiate": return .json(#"{"code":"123456","secret":"hidden"}"#)
            case "/api/v1/auth/jellyfin/quickconnect/authenticate", "/api/v1/auth/me": return .signed(#"{"id":7,"permissions":32}"#, cookie: "connect.sid=s1")
            default: break
            }
            if let reply = away.reply(request) { return request.path == "/api/v1/movie/1" ? reply : .gone }
            return .json(answers[request.path] ?? #"{"totalResults":1,"results":[]}"#)
        }
        model.requests.port = seerr.url.port!
        model.requests.use(model.client, account: model.accounts.current)
        let isOn = await eventually(within: 60) { self.model.requests.isOn }
        XCTAssertTrue(isOn)
        return seerr
    }

    func testWhatSeerrHasIsThereOnceItIsBack() async throws {
        let away = Mood(), dune = #"{"id":1,"mediaType":"movie","title":"Dune","posterPath":"/1.jpg","collection":{"id":5,"name":"Dunes"}}"#
        away.say(503)
        let seerr = try await seerr(away, [
            "/api/v1/movie/1": dune, "/api/v1/search": #"{"totalResults":1,"results":[\#(dune)]}"#, "/api/v1/collection/5": #"{"parts":[\#(dune),{"id":3,"title":"Dune: Part Two","posterPath":"/3.jpg"}]}"#,
            "/api/v1/person/2": #"{"id":2,"name":"Someone"}"#, "/api/v1/person/2/combined_credits": #"{"cast":[\#(dune)],"crew":[]}"#,
        ])
        let film = Item(try JSONDecoder().decode(SeerrTitle.self, from: Data(dune.utf8)))!, someone = Item(try JSONDecoder().decode(SeerrPerson.self, from: Data(#"{"id":2,"name":"Someone"}"#.utf8)))
        var found = 0
        show(ZStack {
            ForEach([Route.detail(film), .person(someone), .downloads, .serverDownloads], id: \.self) { PageView(page: Page(route: $0)) }
            Probe(name: "search") { [requests = model.requests] _ in found = (try? await requests.client?.everything("dune"))?.found.count ?? 0 }
        })
        func asked(_ path: String) -> Int { seerr.requests(to: "/api/v1/" + path).count }
        func library() -> Int { server.requests.filter { $0.query["includeItemTypes"] == "Movie,Series,BoxSet" }.count }
        let isLibraryThere = await eventually(within: 60) { self.has("catalog/" + self.user) }
        XCTAssertTrue(isLibraryThere)
        // Old enough for a page that's opened now.
        let titles = PageStore.shared.value("catalog/" + user, as: [Item].self)
        PageStore.shared.set(try XCTUnwrap(titles), "catalog/" + user, date: .now.addingTimeInterval(-120))
        // On a slow machine a page can still be opening here.
        let before = await settled(library), tries = asked("movie/1")
        let haveTried = await eventually(within: 60) { asked("movie/1") > tries + 1 && asked("person/2") > 3 && asked("search") > 3 && self.model.requests.trouble != nil }
        XCTAssertTrue(haveTried, "\(seerr.requests.map(\.path))")
        XCTAssertEqual([film, someone].filter { has("detail/" + user + $0.id) || has("person/" + user + $0.id) }, [])
        // The server itself was there all along.
        XCTAssertFalse(model.isOffline)
        XCTAssertEqual(library(), before, "What the library has doesn't depend on Seerr")
        // The film itself comes back before the others of its series.
        away.lose(["/collection/5"])
        away.say(nil)
        let areThere = await eventually(within: 60) { self.has("detail/" + self.user + film.id) && self.has("person/" + self.user + someone.id) && found == 1 && self.model.requests.hasLoaded && self.model.requests.trouble == nil }
        XCTAssertTrue(areThere, "\(found) found, \(model.requests.trouble ?? "no trouble")")
        func series() -> [Item]? { PageStore.shared.value("detail/" + user + film.id, as: DetailData.self)?.set?.items }
        XCTAssertNil(series())
        away.lose([])
        model.reconnections += 1
        let isWhole = await eventually(within: 60) { series()?.count == 2 }
        XCTAssertTrue(isWhole, "Asked \(asked("collection/5")) times")
    }

    func testWhatSeerrAddsToAPageIsAskedForAgain() async throws {
        let away = Mood(), film = Item(id: "film", name: "Film", type: "Movie")
        let others = (10 ..< 20).map { #"{"id":\#($0),"mediaType":"movie","title":"Name\#($0)","posterPath":"/\#($0).jpg","releaseDate":"2012-05-01","genreIds":[18],"voteAverage":7.5,"voteCount":5000,"originalLanguage":"en"}"# }.joined(separator: ",")
        // A list doesn't say what number a title has elsewhere. The list of all of them does.
        mood.put(["includeItemTypes=Movie,Series,BoxSet": #"{"Items":[{"Id":"film","Name":"Film","Type":"Movie","ProviderIds":{"Tmdb":"7"}}]}"#, "/person?": #"{"Id":"person","Name":"Person","Type":"Person","ProviderIds":{"Tmdb":"8"}}"#])
        let seerr = try await seerr(away, [
            "/api/v1/movie/7": #"{"id":7,"title":"Film","releaseDate":"2010-01-01","genres":[{"id":18,"name":"Drama"}]}"#,
            "/api/v1/movie/7/recommendations": #"{"totalResults":10,"results":[\#(others)]}"#, "/api/v1/person/8/combined_credits": #"{"cast":[\#(others)],"crew":[]}"#,
        ])
        away.loseOnce(["/movie/7?", "/combined_credits"])
        show(ZStack { ForEach([Route.detail(film), .person(Item(id: "person", name: "Person", type: "Person"))], id: \.self) { PageView(page: Page(route: $0)) } })
        let areThere = await eventually(within: 60) { self.model.requests.knownRelated(to: film).contains { $0.isListed } && self.has("work/8") }
        XCTAssertTrue(areThere, "\(seerr.requests.map(\.path))")
        // Once in vain and once more, and that's it.
        try await Task.sleep(for: .seconds(3))
        XCTAssertEqual(["movie/7", "person/8/combined_credits"].map { seerr.requests(to: "/api/v1/" + $0).count }, [2, 2])
    }

    func testAShowGoesToTheNextEpisodesSeason() async throws { try await goToTheNextSeason(losing: ["/NextUp", "IsResumable", "ParentIndexNumber,IndexNumber"], guess: nil) }

    /// The first episode of all has to do then, and says nothing about the season.
    func testAGuessDoesntDecideOnTheSeason() async throws { try await goToTheNextSeason(losing: ["/NextUp"], guess: "first") }

    /// Opens a show while some of what says how it goes on is lost, and expects the season of its next episode once that's back.
    private func goToTheNextSeason(losing lost: [String], guess: String?) async throws {
        let show = Item(id: "show", name: "Show", type: "Series"), key = "detail/\(user)show"
        mood.put(seasons)
        mood.lose(lost)
        self.show(PageView(page: Page(route: .detail(show))))
        let isOpen = await eventually(within: 60) { self.mood.times("seasonId=s1").count > 0 && PageStore.shared.has(key) }
        XCTAssertTrue(isOpen)
        XCTAssertEqual(PageStore.shared.value(key, as: DetailData.self)?.upNext?.id, guess)
        // The second time there's a copy with the guess in it.
        let isAgain = await eventually(within: 60) { self.mood.times("/NextUp").count > 1 && self.mood.times("seasonId=s1").count > 1 }
        XCTAssertTrue(isAgain)
        _ = await settled { self.mood.times("seasonId=s1").count }
        mood.lose([])
        model.reconnections += 1
        let isKnown = await eventually(within: 60) { PageStore.shared.value(key, as: DetailData.self)?.upNext?.id == "next" }
        XCTAssertTrue(isKnown)
        // The episodes of another season that's open are fetched along with the page.
        let first = await settled { self.mood.times("seasonId=s1").count }, third = mood.times("seasonId=s3").count
        model.libraryChanged()
        let isAsked = await eventually(within: 60) { self.mood.times("seasonId=s3").count > third }
        XCTAssertTrue(isAsked)
        let after = await settled { self.mood.times("seasonId=s1").count }
        XCTAssertEqual(after, first, "The page still has the first season open")
    }

    /// A show whose next episode is in the last of its seasons.
    private let seasons = ["/show/Seasons": #"{"Items":[{"Id":"s1","Name":"Season 1","Type":"Season","IndexNumber":1},{"Id":"s2","Name":"Season 2","Type":"Season","IndexNumber":2},{"Id":"s3","Name":"Season 3","Type":"Season","IndexNumber":3}]}"#,
                           "/NextUp": #"{"Items":[{"Id":"next","Name":"Next","Type":"Episode","SeriesId":"show","SeasonId":"s3"}]}"#, "IsResumable": #"{"Items":[]}"#,
                           "ParentIndexNumber,IndexNumber": #"{"Items":[{"Id":"first","Name":"First","Type":"Episode","SeriesId":"show","SeasonId":"s1","ParentIndexNumber":1,"IndexNumber":1}]}"#,
                           "seasonId=s2": #"{"Items":[{"Id":"other","Name":"Another one","Type":"Episode","IndexNumber":1}]}"#]

    func testWhatHasEndedIsNotPlayingNow() async throws {
        func program(_ name: String, endsIn seconds: Double) -> Item { var item = Item(id: name, name: name, type: "Program"); item.endDate = isoString(.now.addingTimeInterval(seconds)); return item }
        let key = "live/" + user
        // From the last time, and now only what's on can't be had.
        PageStore.shared.set([HomeData.Shelf(library: Item(id: "Playing now", name: "Playing now"), items: [program("last night", endsIn: -3600), program("still on", endsIn: 3600)])], key, date: .distantPast)
        mood.lose(["isAiring=true"])
        show(PageView(page: Page(route: .liveTV(Item(id: "live", name: "Live TV", type: "CollectionFolder")))))
        func shelves() -> [HomeData.Shelf] { PageStore.shared.value(key) ?? [] }
        let isThere = await eventually(within: 60) { shelves().contains { $0.id == "channels" } }
        XCTAssertTrue(isThere)
        XCTAssertEqual(shelves().first { $0.id == "Playing now" }?.items.map(\.id), ["still on"])
    }

    #if os(macOS)
    /// Everything that has words, as it's read out.
    private func elements(_ element: Any?) -> [(words: String, element: NSObject)] {
        guard let element = element as? NSObject else { return [] }
        func ask(_ what: String) -> Any? { element.responds(to: NSSelectorFromString(what)) ? element.value(forKey: what) : nil }
        return [ask("accessibilityLabel"), ask("accessibilityValue")].compactMap { $0 as? String }.map { ($0, element) } + (ask("accessibilityChildren") as? [Any] ?? []).flatMap { elements($0) }
    }
    private func says(_ words: String) -> Bool { elements(windows.last?.contentView).contains { $0.words.contains(words) } }
    /// Someone has the pages read out, or else SwiftUI doesn't say what's on them.
    private func readsOut(_ on: Bool) { _ = NSApp.perform(NSSelectorFromString("accessibilitySetValue:forAttribute:"), with: on as NSNumber, with: "AXEnhancedUserInterface") }

    func testASeasonThatSomeoneOpensStaysAndGetsItsEpisodes() async throws {
        readsOut(true)
        defer { readsOut(false) }
        let key = "detail/\(user)show"
        func episodes(_ season: String) -> Int { mood.times("seasonId=" + season).count }
        mood.put(seasons)
        mood.lose(["/NextUp", "IsResumable", "ParentIndexNumber,IndexNumber", "seasonId=s2"])
        show(PageView(page: Page(route: .detail(Item(id: "show", name: "Show", type: "Series")))))
        let isOpen = await eventually(within: 60) { self.says("Season 2") }
        XCTAssertTrue(isOpen)
        _ = elements(windows[0].contentView).first { $0.words == "Season 2" }?.element.perform(NSSelectorFromString("accessibilityPerformPress"))
        // The page itself gives up after the second time, because everything else is there.
        let areMissed = await eventually(within: 60) { episodes("s2") > 3 }
        XCTAssertTrue(areMissed)
        mood.lose([])
        let areThere = await eventually(within: 60) { self.says("Another one") }
        XCTAssertTrue(areThere, "\(elements(windows[0].contentView).map(\.words))")
        model.reconnections += 1
        let isKnown = await eventually(within: 60) { PageStore.shared.value(key, as: DetailData.self)?.upNext?.id == "next" }
        XCTAssertTrue(isKnown)
        // The episodes of another season than the next episode's are fetched along with the page.
        let before = await settled { episodes("s2") }
        model.libraryChanged()
        let isAsked = await eventually(within: 60) { episodes("s2") > before }
        XCTAssertTrue(isAsked, "Another season has taken its place")
    }

    func testOnlyTheServerSaysThatNothingIsSetToRecord() async throws {
        readsOut(true)
        defer { readsOut(false) }
        let live = Item(id: "live", name: "Live TV", type: "CollectionFolder"), nothing = "Nothing is set to record"
        model.preferences.lastTab[model.accounts.current!.id + "/live"] = "Scheduled"
        mood.lose(["/LiveTv/"])
        show(PageView(page: Page(route: .liveTV(live))))
        func asks() -> Int { asked("/LiveTv/Timers") }
        let isAsked = await eventually(within: 60) { asks() > 0 && self.says("Scheduled") }
        XCTAssertTrue(isAsked)
        try await Task.sleep(for: .seconds(1))
        XCTAssertFalse(says(nothing))
        mood.lose([])
        model.libraryChanged()
        let isThere = await eventually(within: 60) { self.says("Title 0") }
        XCTAssertTrue(isThere)
        // What was there stays while the server is away.
        mood.lose(["/LiveTv/"])
        let before = asks()
        model.libraryChanged()
        let isMissed = await eventually(within: 60) { asks() > before }
        XCTAssertTrue(isMissed)
        try await Task.sleep(for: .seconds(1))
        XCTAssertTrue(says("Title 0"))
        mood.lose([])
        mood.put(["/LiveTv/": #"{"Items":[]}"#])
        model.libraryChanged()
        let isSaid = await eventually(within: 60) { self.says(nothing) }
        XCTAssertTrue(isSaid)
    }

    func testASearchIsMadeAgain() async throws {
        show(PageView(page: Page(route: .search)))
        func field(in view: NSView?) -> NSTextField? { view.flatMap { view in (view as? NSTextField) ?? view.subviews.lazy.compactMap { field(in: $0) }.first } }
        let isThere = await eventually(within: 60) { field(in: self.windows[0].contentView) != nil }
        XCTAssertTrue(isThere)
        mood.lose(["searchTerm"])
        windows[0].makeFirstResponder(field(in: windows[0].contentView))
        let editor = try XCTUnwrap(field(in: windows[0].contentView)?.currentEditor() as? NSTextView)
        editor.insertText("away", replacementRange: NSRange(location: NSNotFound, length: 0))
        func searches() -> Int { server.requests.filter { $0.query["searchTerm"] == "away" && $0.query["includeItemTypes"] == "Movie" }.count }
        let hasTried = await eventually(within: 60) { searches() > 1 }
        XCTAssertTrue(hasTried)
        mood.lose([])
        let tries = searches()
        let isBack = await eventually(within: 60) { searches() > tries }
        XCTAssertTrue(isBack)
        // One that was under way just then can still lack something. Once everything has been found, it's not made any more.
        try await Task.sleep(for: .seconds(3))
        let all = searches()
        try await Task.sleep(for: .seconds(5))
        XCTAssertEqual(searches(), all)

        // What was found stays when it's made again and gets less. Some of it was missing the first time.
        mood.lose(["includeItemTypes=Episode"])
        editor.insertText(" too", replacementRange: NSRange(location: NSNotFound, length: 0))
        func parts() -> Int { server.requests.filter { $0.query["searchTerm"] == "away too" }.count }
        let isFound = await eventually(within: 60) { parts() == 13 }
        XCTAssertTrue(isFound)
        mood.say(503)
        let hasTriedAgain = await eventually(within: 60) { parts() > 26 }
        XCTAssertTrue(hasTriedAgain)
        XCTAssertEqual(model.page.route, .home)
        // Return opens the first one.
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        guard case let .detail(first) = model.page.route else { return XCTFail("Nothing's there any more") }
        XCTAssertEqual(first.id, "title-0")
    }
    #endif

    func testWhatWasThereStays() async throws {
        let live = Item(id: "live", name: "Live TV", type: "CollectionFolder"), account = model.accounts.current!.id
        let routes: [Route] = [.home, .favorites, .liveTV(live), .detail(Item(id: "show", name: "Show", type: "Series")), .person(Item(id: "person", name: "Person", type: "Person")), .artist(Item(id: "artist", name: "Artist", type: "MusicArtist"))]
        show(ZStack { ForEach(routes, id: \.self) { PageView(page: Page(route: $0)) } })
        struct Pages: Equatable { var home: HomeData?, favorites: [HomeData.Shelf]?, live: [HomeData.Shelf]?, show: DetailData?, person: PersonPage.Work?, artist: ArtistPage.Music? }
        func pages() -> Pages {
            let store = PageStore.shared
            return Pages(home: store.value("home/" + account), favorites: store.value("favorites/" + user), live: store.value("live/" + user), show: store.value("detail/\(user)show"), person: store.value("person/\(user)person"), artist: store.value("artist/\(user)artist"))
        }
        let areThere = await eventually(within: 60) { ["home/" + account, "favorites/" + self.user, "live/" + self.user, "detail/\(self.user)show", "person/\(self.user)person", "artist/\(self.user)artist"].allSatisfy { self.has($0) } }
        XCTAssertTrue(areThere)
        let before = pages()
        XCTAssertEqual(before.home?.latest.map(\.id), ["films"])
        XCTAssertEqual(before.show?.upNext?.id, "title-0")
        // Each page gets its beginning, and not the rest of it.
        let lost = ["DateCreated,SortName", "/Persons", "isMovie=true", "IsResumable", "personIds=person", "/artist/Similar"]
        mood.lose(lost)
        let counts = lost.map { mood.times($0).count }
        model.libraryChanged()
        // Each of them asks once more, and by then the first answer is on the page. A person's page asks for three at a time.
        let haveTried = await eventually(within: 60) { zip(lost, counts).allSatisfy { self.mood.times($0).count > $1 + ($0.hasPrefix("personIds") ? 3 : 1) } }
        XCTAssertTrue(haveTried, "\(zip(lost, counts).map { (mood.times($0).count, $1) })")
        XCTAssertEqual(pages(), before)
    }

    // Measure the same clock as Task.sleep, once the server has recorded all four request times.
    private func checkRetryDelays() async {
        let recorded = await eventually(within: 60) { self.mood.times("/Items/film?").count >= 4 }
        guard recorded else { return XCTFail("Expected four attempts to load the film") }
        let pauses = mood.pauses("/Items/film?")
        for (pause, least) in zip(pauses, [1, 2, 4]) { XCTAssertGreaterThanOrEqual(pause, .seconds(least)) }
    }

    func testWithoutLibrariesTheWaitsGrowAsWell() async throws {
        model.libraries = []
        mood.say(503)
        // The libraries are asked for along with the page, and that has every page load again.
        show(Probe(name: "film", follows: true))
        await checkRetryDelays()
        mood.say(nil)
        model.reconnections += 1
        let areThere = await eventually(within: 60) { !self.model.libraries.isEmpty }
        XCTAssertTrue(areThere)
    }

    func testWhatIsFetchedAheadKnowsWhatItLacks() async throws {
        mood.lose(["Similar"])
        model.prefetcher.rest(false)
        let artist = Item(id: "artist", name: "Artist", type: "MusicArtist")
        model.prefetcher.point(at: artist, true)
        let isThere = await eventually(within: 60) { PageStore.shared.has("artist/\(self.user)artist") }
        XCTAssertTrue(isThere)
        XCTAssertFalse(has("artist/\(user)artist"))
        model.prefetcher.point(at: artist, false)
    }

    /// Loads something from the server for as long as it's there.
    private struct Probe: View {
        @Environment(AppModel.self) private var model
        let name: String
        var follows = false
        var work: (@MainActor (JellyfinClient) async -> Void)?
        var body: some View {
            Color.clear.loads(id: follows ? model.revision : 0) {
                guard let client = model.client else { return }
                if let work { await work(client) } else { _ = try? await client.item(name) }
            }
        }
    }

    func testOnlyAServerThatIsAwayIsAskedAgain() async throws {
        mood.lose(["away"])
        // The server says no, and it says what doesn't make sense.
        show(ZStack { Probe(name: "away", follows: true); Probe(name: "refused") { do { _ = try await $0.item("nothing"); XCTFail() } catch { XCTAssertFalse(Reach.isPassing(error)) } } })
        let isAsked = await eventually(within: 60) { self.asked("/Items/away") > 3 }
        XCTAssertTrue(isAsked)
        XCTAssertEqual(asked("/Items/nothing"), 1)
        // Something else is wanted now, and the first tries for that are close together again. The next one would have been sixteen seconds later.
        model.libraryChanged()
        let startsOver = await eventually(within: 10) { self.asked("/Items/away") > 5 }
        XCTAssertTrue(startsOver)
        for error: JellyfinError in [.unauthorized, .notJellyfin, .badResponse, .server(400, ""), .server(403, ""), .server(404, ""), .server(500, ""), .server(501, "")] { XCTAssertFalse(Reach.isPassing(error)) }
        for error: JellyfinError in [.unreachable, .blocked, .server(502, ""), .server(503, ""), .server(504, "")] { XCTAssertTrue(Reach.isPassing(error)) }
        XCTAssertFalse(Reach.isPassing(CancellationError()))
        XCTAssertTrue(Reach.isPassing(SeerrError.unreachable))
        for error: SeerrError in [.notSeerr, .signedOut, .refused(""), .badResponse] { XCTAssertFalse(Reach.isPassing(error)) }
    }

    func testOnlyThePageInFrontAsksAgain() async throws {
        struct Pages: View {
            let front: Front
            var body: some View {
                ZStack {
                    Probe(name: "front").environment(\.isActivePage, front.isActive)
                    Probe(name: "behind").environment(\.isActivePage, !front.isActive)
                    if front.isThere { Probe(name: "left") }
                }
            }
        }
        let front = Front()
        mood.say(503)
        show(Pages(front: front))
        let isWaiting = await eventually(within: 60) { self.asked("/Items/left") > 1 && self.asked("/Items/front") > 1 }
        XCTAssertTrue(isWaiting)
        front.isThere = false
        let isGone = await eventually(within: 60) { self.asked("/Items/front") > 2 }
        XCTAssertTrue(isGone)
        let left = asked("/Items/left")
        XCTAssertEqual(asked("/Items/behind"), 1)
        // Someone goes back, and the one that was in front waits in its turn.
        front.isActive = false
        let isBack = await eventually(within: 60) { self.asked("/Items/behind") > 3 }
        XCTAssertTrue(isBack)
        XCTAssertEqual(asked("/Items/front"), 3)
        XCTAssertLessThanOrEqual(left, 3)
        XCTAssertEqual(asked("/Items/left"), left)
    }

    func testAPageLoadsOnceWhenSomeoneTriesAgainAsWell() async throws {
        var running = 0, most = 0, loads = 0
        mood.say(503)
        show(Probe(name: "film", follows: true) { client in
            loads += 1
            running += 1
            most = max(most, running)
            _ = try? await client.item("film")
            running -= 1
        })
        let isAsked = await eventually(within: 60) { self.asked("/Items/film") == 2 }
        XCTAssertTrue(isAsked)
        // The next one would be two seconds after this one, just when the button does its part.
        try await Task.sleep(for: .seconds(1.7))
        guard loads == 2 else { return }
        mood.say(nil)
        model.libraryChanged()
        let isThere = await eventually(within: 60) { self.asked("/Items/film") > 2 }
        XCTAssertTrue(isThere)
        try await Task.sleep(for: .seconds(1.5))
        XCTAssertEqual(loads, 3)
        XCTAssertEqual(most, 1)
    }

    func testAMissingPartIsFetchedAgain() async throws {
        mood.lose(["Similar"])
        let page = Loaded<DetailData>(), request = PageRequest.detail("clip", user: user)
        show(Probe(name: "clip") { await page.load(request, from: $0) })
        let isShown = await eventually(within: 60) { page.value != nil }
        XCTAssertTrue(isShown)
        XCTAssertEqual(page.value?.similar, [])
        XCTAssertFalse(has(request.key))
        mood.lose([])
        let isWhole = await eventually(within: 60) { page.value?.similar.isEmpty == false }
        XCTAssertTrue(isWhole)
        XCTAssertTrue(has(request.key))
    }

    func testHomeAsksAgainOnlyForTheRowsItLacks() async throws {
        let key = "home/" + model.accounts.current!.id, films = "DateCreated,SortName", watching = "mediaTypes=Video", next = "/Shows/NextUp"
        func home() -> HomeData? { PageStore.shared.value(key) }
        func count(_ part: String) -> Int { mood.times(part).count }
        mood.lose([films])
        show(PageView(page: Page(route: .home)))
        let isGivenUp = await eventually(within: 60) { count(films) == 2 }
        XCTAssertTrue(isGivenUp)
        // The server is there, so this row may never come. The next try would be two seconds later.
        try await Task.sleep(for: .seconds(4))
        XCTAssertEqual([films, watching, next].map(count), [2, 1, 1])
        XCTAssertEqual(home()?.next.map(\.id), ["next"])
        XCTAssertEqual(home()?.latest, [])
        mood.lose([])
        model.reconnections += 1
        let isWhole = await eventually(within: 60) { home()?.latest.map(\.id) == ["films"] && self.has(key) }
        XCTAssertTrue(isWhole)
        XCTAssertEqual([films, watching, next].map(count), [3, 1, 1])

        // What's in the first row is left out of the second, so that one goes with it.
        mood.lose([watching])
        model.libraryChanged()
        let isMissed = await eventually(within: 60) { count(watching) > 1 }
        XCTAssertTrue(isMissed)
        mood.lose([])
        model.reconnections += 1
        let isBack = await eventually(within: 60) { count(watching) > 2 && self.has(key) }
        XCTAssertTrue(isBack)
        XCTAssertEqual(home()?.resume.map(\.id), ["title-0"])
        XCTAssertEqual(count(next), count(watching))
        XCTAssertEqual(count(films), 4)

        // While the server is away it goes on asking, and still only for that.
        let earlier = [watching, next].map(count)
        mood.lose([films])
        model.libraryChanged()
        let isMissedAgain = await eventually(within: 60) { count(films) > 4 && count(watching) > earlier[0] && count(next) > earlier[1] }
        XCTAssertTrue(isMissedAgain)
        mood.say(503)
        model.reconnections += 1
        let before = count(next), goesOn = await eventually(within: 60) { count(films) > 8 }
        XCTAssertTrue(goesOn)
        XCTAssertEqual(count(next), before)
    }

    func testOnePartThatNeverComesIsGivenUp() async throws {
        mood.lose(["away"])
        // As if the one that asks for nothing else had waited as long as the app waits.
        Reach.patience = 0
        show(ZStack {
            Probe(name: "film") { client in
                _ = try? await client.item("film")
                _ = try? await client.item("away")
            }
            Probe(name: "away-alone")
            // This one looks for news by itself, so it's never done.
            Probe(name: "away-news") { client in
                while !Task.isCancelled {
                    _ = try? await client.item("away-news")
                    await Reach.rest(60)
                }
            }
        })
        let names = ["away", "away-alone", "away-news"]
        func times() -> [Int] { names.map { self.asked("/Items/" + $0) } }
        let isAsked = await eventually(within: 60) { times() == [2, 2, 2] }
        XCTAssertTrue(isAsked)
        // The next one would be two seconds later.
        try await Task.sleep(for: .seconds(4))
        XCTAssertEqual(times(), [2, 2, 2])
        // The connection was gone after all.
        model.reconnections += 1
        let isAskedAgain = await eventually(within: 60) { times() == [3, 3, 3] }
        XCTAssertTrue(isAskedAgain)
    }

    func testWhatIsMissingIsCounted() async {
        let reach = Reach()
        for time in 1 ... 3 {
            await reach.follow { Reach.note(JellyfinError.server(503, "")); Reach.note(nil) }
            XCTAssertEqual(reach.misses, time)
            XCTAssertEqual(reach.patches, time)
        }
        await reach.follow { Reach.note(JellyfinError.unreachable) }
        XCTAssertEqual(reach.misses, 4)
        XCTAssertEqual(reach.patches, 0, "With nothing at all, the server is away")
        await reach.follow { Reach.note(nil); Reach.note(JellyfinError.server(404, "")) }
        XCTAssertEqual(reach.misses, 0)
        // Seerr is gone, and the server isn't.
        for time in 1 ... 3 {
            await reach.follow { Reach.note(nil); Reach.note(SeerrError.unreachable); XCTAssertFalse(Reach.isShort) }
            XCTAssertEqual(reach.misses, time)
            XCTAssertEqual(reach.patches, 0)
        }
        await reach.follow { Reach.note(nil) }
        XCTAssertEqual(reach.misses, 0)
        // What someone scrolls to once the page is there makes the waits grow as well, until some of it comes.
        for time in 1 ... 3 {
            try? await reach.later { throw JellyfinError.server(503, "") }
            XCTAssertEqual(reach.misses, time)
            XCTAssertEqual(reach.patches, 1)
            await reach.follow { Reach.note(nil) }
            XCTAssertEqual(reach.misses, 0)
        }
        try? await reach.later {}
        try? await reach.later { throw JellyfinError.server(404, "") }
        XCTAssertEqual(reach.misses, 0)
        // One that only ever takes too long is given up after the second time.
        Reach.patience = 0
        for time in 1 ... 2 {
            await reach.follow {}
            try? await reach.later { throw JellyfinError.unreachable }
            XCTAssertEqual(reach.misses, time)
            XCTAssertEqual(reach.patches, time)
        }
        try? await reach.later { throw JellyfinError.unreachable }
        XCTAssertGreaterThan(reach.patches, 1, "It stays given up")
        Reach.patience = 15
        await reach.follow {}
        try? await reach.later {}
        // One that has given up on something still asks for what's missing after that.
        for _ in 1 ... 2 { await reach.follow { Reach.note(JellyfinError.server(503, "")); Reach.note(nil) } }
        XCTAssertEqual(reach.patches, 2)
        let marks = reach.marks
        try? await reach.later { throw JellyfinError.server(503, "") }
        XCTAssertEqual([reach.misses, reach.patches, reach.marks], [1, 1, marks + 1])
        // While it's waiting for something, one thing more changes nothing.
        try? await reach.later { throw JellyfinError.server(503, "") }
        XCTAssertEqual([reach.misses, reach.patches, reach.marks], [1, 1, marks + 1])
        await reach.follow {}
        // One that was called off says nothing.
        let task = Task { await reach.follow { Reach.note(JellyfinError.unreachable) } }
        task.cancel()
        await task.value
        XCTAssertEqual(reach.misses, 0)
    }

    func testAGapInALongListIsFilled() async throws {
        let list = PagedItems(), films = films
        let query = LibraryQuery(library: films, options: .usual(for: films))
        var loads = 0
        show(Probe(name: "list") { client in
            loads += 1
            await list.reset(key: query.key(client)) { try await query.fetch(client, $0, $1) }
            await list.needRest()
        })
        func asked(_ start: Int) -> Int { server.requests.filter { $0.query["startIndex"] == "\(start)" }.count }
        let isThere = await eventually(within: 60) { list.count == 2500 }
        XCTAssertTrue(isThere)
        mood.say(503)
        list.look(at: 290 ..< 330)
        let isMissed = await eventually(within: 60) { self.mood.times("startIndex=300").count > 2 }
        guard isMissed else { return XCTFail("Expected three attempts to fill the gap") }
        // The wait starts with whichever of the two pages in view fails first, and the other one can be much later on a busy Mac.
        let third = mood.times("startIndex=300"), both = (mood.times("startIndex=200") + third).sorted()
        func pause(_ time: Int) -> Duration { third[time + 1] - both.first { time == 0 || $0 > third[time - 1] }! }
        XCTAssertGreaterThan(pause(0), .milliseconds(900))
        XCTAssertGreaterThan(pause(1), .milliseconds(1900), "The waits grow")
        XCTAssertNil(list.items[310])
        XCTAssertNotNil(list.items[0], "What's there stays")
        mood.say(nil)
        let isFilled = await eventually(within: 60) { list.items[290] != nil && list.items[310] != nil }
        XCTAssertTrue(isFilled)
        XCTAssertEqual(asked(0), 1, "The beginning was there all along")
        XCTAssertEqual(asked(500), 0, "Nobody looked there")

        // Someone comes back to a gap before the page does. A song that ended has made every copy old by then, which is no reason to start again.
        PageStore.shared.expire()
        mood.say(503)
        let before = loads
        list.look(at: 700 ..< 730)
        let isMissedAgain = await eventually(within: 60) { asked(700) > 0 && loads > before }
        XCTAssertTrue(isMissedAgain)
        mood.say(nil)
        let isBack = await eventually(within: 60) { list.need(710); return list.items[710] != nil }
        XCTAssertTrue(isBack)
        model.reconnections += 1
        try await Task.sleep(for: .seconds(1.5))
        XCTAssertEqual(asked(0), 1)
        XCTAssertEqual([290, 310, 710].filter { list.items[$0] == nil }, [])
    }

    func testOneGapAfterAnotherIsFilled() async throws {
        var many = Item(id: "many", name: "Many", type: "CollectionFolder")
        many.collectionType = "movies"
        let list = PagedItems(), query = LibraryQuery(library: many, options: .usual(for: many)), connections = model.reconnections
        // Only one thing is missing each time while everything else is there, but it isn't the same one.
        mood.loseOnce(["startIndex=300", "startIndex=1000"])
        show(Probe(name: "list") { client in
            await list.reset(key: query.key(client)) { try await query.fetch(client, $0, $1) }
            await list.needRest()
        })
        let isWhole = await eventually(within: 30) { list.loaded.count == 1100 }
        XCTAssertTrue(isWhole, "\(list.loaded.count) of 1,100")
        XCTAssertEqual(["200", "300", "1000"].map { start in server.requests.filter { $0.query["startIndex"] == start }.count }, [1, 2, 2])
        XCTAssertEqual(model.reconnections, connections)
    }

    func testAMissingLetterDoesNotHoldUpTheRest() async throws {
        var few = Item(id: "few", name: "Few", type: "CollectionFolder")
        few.collectionType = "movies"
        mood.lose(["nameLessThan=Q"])
        show(PageView(page: Page(route: .library(few))))
        let isWhole = await eventually(within: 60) { self.server.requests.contains { $0.query["startIndex"] == "200" } }
        XCTAssertTrue(isWhole)
        let requests = server.requests, last = requests.firstIndex { $0.query["startIndex"] == "200" }!
        XCTAssertEqual(requests[..<last].filter { $0.query["nameLessThan"] == "Q" }.count, 1, "It only came once the letters were asked for again")
    }

    func testAConnectionThatIsBackEndsTheWait() async throws {
        mood.say(503)
        show(Probe(name: "film"))
        // Eight seconds until the next one.
        await checkRetryDelays()
        mood.say(nil)
        let start = ContinuousClock.now
        model.reconnections += 1
        let isThere = await eventually(within: 60) { self.asked("/Items/film") == 5 }
        XCTAssertTrue(isThere)
        XCTAssertLessThan(start.duration(to: .now), .seconds(7))
        // And once it's there, another one changes nothing.
        model.reconnections += 1
        try await Task.sleep(for: .seconds(1))
        XCTAssertEqual(asked("/Items/film"), 5)
    }
}
