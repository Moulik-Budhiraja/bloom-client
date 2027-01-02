import XCTest
@testable import Bloom

private func title(_ id: Int, _ name: String? = nil, show: Bool = false, genres: [Int] = [18]) -> SeerrTitle {
    SeerrTitle(id: id, mediaType: show ? "tv" : "movie", title: show ? nil : name ?? "Film \(id)", name: show ? name ?? "Show \(id)" : nil, releaseDate: show ? nil : "2012-05-01", firstAirDate: show ? "2012-05-01" : nil,
               posterPath: "/\(id).jpg", genreIds: genres, voteAverage: 7.5, voteCount: 5000, popularity: 20, originalLanguage: "en")
}
private func list(_ titles: [SeerrTitle]) -> String { #"{"results":\#(String(decoding: try! JSONEncoder().encode(titles), as: UTF8.self))}"# }

/// What someone likes, the rows and pages that go on for as long as they scroll, and what's on its way.
@MainActor final class ExploreTests: XCTestCase {
    private func film(_ id: Int) -> TitleID { TitleID(isShow: false, id: id) }

    // MARK: Taste

    private func facts(_ name: String, words: [Int] = [], genres: [Int] = [], maker: (Int, String)? = nil, cast: [(Int, String)] = [], set: Int? = nil, language: String = "en", year: Int = 2015) -> Facts {
        var facts = Facts()
        facts.name = name
        facts.words = words
        facts.genres = genres
        facts.makers = [maker].compactMap { $0 }.map { .init(id: $0.0, name: $0.1) }
        facts.cast = cast.map { .init(id: $0.0, name: $0.1) }
        facts.set = set
        facts.language = language
        facts.year = year
        return facts
    }

    private func liked(_ ids: [Int]) -> [Taste.Profile.Liked] { ids.map { .init(id: film($0), name: "Film \($0)", weight: 1, genres: []) } }

    func testWhatComesUpAgainAndAgainIsATaste() throws {
        let heist = Subject.named["Heists"]!, robots = Subject.named["Robots"]!
        let known = [film(1): facts("One", words: heist.words, genres: [35], maker: (7, "Ada")), film(2): facts("Two", words: heist.words, genres: [18], maker: (7, "Ada")),
                     film(3): facts("Three", words: heist.words + robots.words, genres: [35], cast: [(8, "Bo")]), film(4): facts("Four", genres: [35], cast: [(8, "Bo")]), film(5): facts("Five", genres: [18])]
        let found = Taste.interests(liked([1, 2, 3, 4, 5]), facts: known)
        let heists = found.firstIndex { $0.category == .subject(heist) }, comedies = found.firstIndex { $0.category == .genre(Genre.all.first { $0.film == 35 }!) }
        XCTAssertLessThan(try XCTUnwrap(heists), try XCTUnwrap(comedies), "Three heists of five say more than three comedies")
        XCTAssertEqual(found[heists!].titles.count, 3)
        XCTAssertTrue(found.contains { $0.category == .person(7, "Ada", nil) }, "Two films by one director say something")
        XCTAssertFalse(found.contains { $0.category == .person(8, "Bo", nil) }, "Two with the same actor don't")
        XCTAssertFalse(found.contains { $0.category == .subject(robots) }, "One robot isn't a taste")

        // What they say themselves goes above all that.
        var choices = Choices()
        choices.set(.subject(heist), false)
        choices.set(.subject(robots), true)
        let told = Taste.interests(liked([1, 2, 3, 4, 5]), facts: known, choices: choices)
        XCTAssertFalse(told.contains { $0.category == .subject(heist) })
        XCTAssertEqual(told.first?.category, .subject(robots))
        // Also before they've watched anything at all.
        XCTAssertEqual(Taste.interests([], facts: [:], choices: choices).map(\.category), [.subject(robots)])
        XCTAssertTrue(Taste.interests([], facts: [:]).isEmpty)
    }

    func testALongSeriesIsntManyFilms() {
        let magic = Subject.named["Magic"]!, heist = Subject.named["Heists"]!
        var known: [TitleID: Facts] = [:]
        for id in 1 ... 8 { known[film(id)] = facts("Wizard \(id)", words: magic.words, set: 5) }
        XCTAssertFalse(Taste.interests(liked(Array(1 ... 8)), facts: known).contains { $0.category == .subject(magic) }, "It's one thing they like")
        for id in 11 ... 14 { known[film(id)] = facts("Job \(id)", words: heist.words) }
        known[film(20)] = facts("Another wizard", words: magic.words)
        let found = Taste.interests(liked(Array(1 ... 8) + Array(11 ... 14) + [20]), facts: known)
        XCTAssertEqual(found.first { $0.category == .subject(magic) }?.count, 2)
        XCTAssertTrue(found.contains { $0.category == .subject(heist) })
    }

    func testWhatNobodyWantsToReadAboutThemselvesIsntSaid() {
        for name in Subject.unsaid {
            let subject = Subject.named[name]!
            let known = Dictionary(uniqueKeysWithValues: (1 ... 4).map { (film($0), facts("Film \($0)", words: subject.words)) })
            XCTAssertFalse(Taste.interests(liked([1, 2, 3, 4]), facts: known).contains { $0.category == .subject(subject) }, name)
        }
    }

    func testTheSameFilmsUnderAnotherNameComeLater() {
        func interest(_ category: Bloom.Category, _ strength: Double, _ ids: [Int]) -> Interest { Interest(category: category, strength: strength, count: ids.count, titles: ids.map(film), weights: Dictionary(uniqueKeysWithValues: ids.map { (film($0), 1) })) }
        let heroes = Bloom.Category.subject(Subject.named["Superheroes"]!), mutants = Bloom.Category.subject(Subject.named["Mutants"]!), heists = Bloom.Category.subject(Subject.named["Heists"]!)
        XCTAssertEqual(Taste.apart([interest(heroes, 1, [1, 2, 3, 4]), interest(mutants, 0.9, [1, 2, 3]), interest(heists, 0.4, [7, 8])]).map(\.category), [heroes, heists, mutants])
    }

    func testATasteIsExplainedInAFewShortNames() {
        XCTAssertEqual(Taste.names(["Spider-Man: Homecoming", "Spider-Man: No Way Home", "Thor", "X-Men: First Class", "Logan"]), "Spider-Man, Thor and X-Men")
        XCTAssertEqual(Taste.names(["Dune", "Dune: Part Two"]), "Dune")
        XCTAssertEqual(Taste.names([]), "")
    }

    func testEverySubjectAndGenreCanBeAskedFor() {
        XCTAssertEqual(Set(Subject.all.map(\.name)).count, Subject.all.count)
        let all = Subject.all.map(Bloom.Category.subject) + Genre.all.map(Bloom.Category.genre) + Studio.all.map(Bloom.Category.studio) + [.decade(1990), .language("ja")!, .mix(Genre.all[0], 1980), .popular, .new, .coming]
        XCTAssertEqual(Set(all.map(\.id)).count, all.count)
        for category in all {
            XCTAssertFalse(category.sources().isEmpty, category.id)
            if category.hasBoth { XCTAssertTrue(category.sources().contains { $0.isShow != false }, category.id); XCTAssertTrue(category.sources().contains { $0.isShow != true }, category.id) }
        }
        XCTAssertEqual(Bloom.Category.language("cn")?.name, "In Cantonese")
        XCTAssertEqual(Bloom.Category.decade(1980).sources().first?.query["primaryReleaseDateLte"], "1989-12-31")
    }

    func testChoicesFromANewerVersionDontLoseTheOthers() throws {
        var choices = Choices()
        choices.set(.decade(1990), true)
        choices.set(.subject(Subject.all[0]), false)
        XCTAssertEqual(try JSONDecoder().decode(Choices.self, from: JSONEncoder().encode(choices)), choices)
        let newer = #"{"liked":[{"kind":"mood","key":"calm","name":"Calm"},{"kind":"decade","key":"1990","name":"1990s"}],"other":1}"#
        XCTAssertEqual(try JSONDecoder().decode(Choices.self, from: Data(newer.utf8)).liked, [.decade(1990)])
        choices.set(.decade(1990), nil)
        XCTAssertNil(choices.likes(.decade(1990)))
    }

    // MARK: Without an end

    /// A Seerr that has pages of everything, and a Jellyfin without a library.
    private func connected(_ name: String = #function, items: String = #"{"Items":[]}"#, _ answer: @escaping @Sendable (FakeServer.Request) -> FakeServer.Reply?) async throws -> (AppModel, FakeServer) {
        let server = try FakeServer { request in
            if let reply = answer(request) { return reply }
            switch request.path {
            case "/api/v1/settings/public": return .json(#"{"initialized":true,"applicationTitle":"Seerr","applicationUrl":"","mediaServerType":2,"partialRequestsEnabled":true}"#)
            case "/api/v1/auth/jellyfin/quickconnect/initiate": return .json(#"{"code":"123456","secret":"hidden"}"#)
            case "/QuickConnect/Authorize": return .json("true")
            case "/api/v1/auth/jellyfin/quickconnect/authenticate": return .signed(#"{"id":7,"permissions":2,"displayName":"Test"}"#, cookie: "connect.sid=s1")
            case "/api/v1/auth/me": return .json(#"{"id":7,"permissions":2,"displayName":"Test"}"#)
            case "/Items": return .json(items)
            case "/UserViews": return .json(#"{"Items":[]}"#)
            case let path where path.hasPrefix("/api/v1/request") || path.hasPrefix("/api/v1/media") || path.hasPrefix("/api/v1/discover"): return .json(#"{"results":[]}"#)
            case let path where path.hasPrefix("/api/v1/"): return .refusal(404, #"{"message":"Not there"}"#)
            default: return .json("{}")
            }
        }
        let defaults = UserDefaults(suiteName: "tests.explore." + name)!
        defaults.removePersistentDomain(forName: "tests.explore." + name)
        let model = AppModel(defaults: defaults, monitorsNetwork: false)
        model.requests.port = server.url.port!
        let result = try JSONDecoder.jellyfin.decode(AuthResult.self, from: Data(#"{"AccessToken":"t","User":{"Id":"x\#(UUID().uuidString)","Name":"Test"}}"#.utf8))
        model.accounts.add(result, info: try JSONDecoder.jellyfin.decode(PublicInfo.self, from: Data(#"{"Id":"explore","Version":"12.1.0"}"#.utf8)), url: server.url)
        model.user = User(id: "u", policy: UserPolicy(isAdministrator: true, enableAllFolders: true))
        addTeardownBlock { @MainActor in withExtendedLifetime(server) { model.requests.disconnect(); if let account = model.accounts.current { model.accounts.signOut(account) } } }
        model.requests.use(model.client, account: model.accounts.current)
        let isOn = await eventually { model.requests.isOn }
        XCTAssertTrue(isOn)
        return (model, server)
    }

    func testAKindGoesOnUntilThereIsNoMoreOfIt() async throws {
        let pages = 4
        let (model, server) = try await connected { request in
            guard request.path == "/api/v1/discover/movies" || request.path == "/api/v1/discover/tv", request.query["keywords"] != nil else { return nil }
            let page = Int(request.query["page"] ?? "1")!, isShow = request.path.hasSuffix("tv")
            if page > (isShow ? 1 : pages) { return .json(list([])) }
            // Every page starts with the last title of the one before.
            return .json(list((0 ..< 20).map { title((isShow ? 5000 : 0) + (page - 1) * 19 + $0, show: isShow) }))
        }
        let category = Bloom.Category.subject(Subject.named["Time travel"]!), requests = model.requests
        let first = Item(title(3))!, feed = CategoryFeed(category, start: [first])
        await feed.more(requests)
        XCTAssertEqual(feed.items.first?.id, first.id, "What the row had stays in front")
        XCTAssertFalse(feed.isDone)
        XCTAssertTrue(feed.items.contains { $0.type == "Series" } && feed.items.contains { $0.type == "Movie" })
        for _ in 0 ..< 10 where !feed.isDone { await feed.more(requests) }
        XCTAssertTrue(feed.isDone)
        XCTAssertEqual(feed.items.count, Set(feed.items.map(\.id)).count)
        XCTAssertEqual(feed.items.filter { $0.type == "Movie" }.count, (pages - 1) * 19 + 20)
        XCTAssertEqual(feed.items.filter { $0.type == "Series" }.count, 20)
        let asked = server.requests(to: "/api/v1/discover/movies").count
        await feed.more(requests)
        XCTAssertEqual(server.requests(to: "/api/v1/discover/movies").count, asked)

        let shows = CategoryFeed(category, shows: true, start: [first])
        for _ in 0 ..< 10 where !shows.isDone { await shows.more(requests) }
        XCTAssertEqual(shows.items.count, 20)
        XCTAssertTrue(shows.items.allSatisfy { $0.type == "Series" })
    }

    func testRowsKeepComingAndNoneComesTwice() async throws {
        let (model, _) = try await connected { request in
            guard request.path == "/api/v1/discover/movies" || request.path == "/api/v1/discover/tv" else { return nil }
            // Every list has titles of its own.
            let seed = abs(request.query.filter { $0.key != "page" }.map { "\($0.key)\($0.value)" }.sorted().joined().hashValue % 100_000) * 100
            return .json(list((0 ..< 20).map { title(seed + $0, show: request.path.hasSuffix("tv")) }))
        }
        let explorer = model.requests.explorer
        await explorer.more()
        let first = explorer.rows
        XCTAssertFalse(first.isEmpty)
        for _ in 0 ..< 12 { await explorer.more() }
        XCTAssertGreaterThan(explorer.rows.count, 30)
        XCTAssertFalse(explorer.isDone)
        XCTAssertEqual(Array(explorer.rows.prefix(first.count)), first, "What's there doesn't move")
        XCTAssertEqual(explorer.rows.count, Set(explorer.rows.map(\.id)).count)
        let all = explorer.rows.flatMap(\.items).map(\.id)
        XCTAssertEqual(all.count, Set(all).count)

        // One they don't want goes at once, and doesn't come back.
        let unwanted = try XCTUnwrap(explorer.rows.first?.category)
        model.requests.say(false, unwanted)
        XCTAssertFalse(explorer.rows.contains { $0.category == unwanted })
        XCTAssertEqual(model.requests.choices.value.likes(unwanted), false)
        XCTAssertEqual(model.notice?.answers.first?.title, "Undo")
        model.notice?.answers.first?.run()
        XCTAssertNil(model.requests.choices.value.likes(unwanted))
    }

    func testNothingIsSkippedWhileSeerrCantGetAnything() async throws {
        let mood = Mood()
        let (model, server) = try await connected { request in
            guard request.path.hasPrefix("/api/v1/discover/") else { return nil }
            if mood.isGone { return .refusal(500, #"{"message":"Unable to retrieve popular movies."}"#) }
            let seed = abs(request.query.filter { $0.key != "page" }.description.hashValue % 100_000) * 1000 + (Int(request.query["page"] ?? "1")! - 1) * 20
            return .json(list((0 ..< 20).map { title(seed + $0, show: request.path.hasSuffix("tv")) }))
        }
        let requests = model.requests, explorer = requests.explorer, feed = CategoryFeed(.popular)
        await feed.more(requests)
        let count = feed.items.count
        XCTAssertGreaterThan(count, 0)
        mood.isGone = true
        await feed.more(requests)
        XCTAssertNotNil(feed.failure)
        XCTAssertFalse(feed.isDone, "A list that can't be had for a moment isn't over")
        let before = server.requests(to: "/api/v1/discover/movies").count
        await explorer.more()
        XCTAssertTrue(explorer.isStuck)
        XCTAssertFalse(explorer.isDone)
        XCTAssertLessThan(server.requests(to: "/api/v1/discover/movies").count - before, 10, "It doesn't go through everything there is")
        mood.isGone = false
        await feed.more(requests)
        XCTAssertNil(feed.failure)
        XCTAssertGreaterThan(feed.items.count, count)
        await explorer.more()
        XCTAssertFalse(explorer.isStuck)
        XCTAssertFalse(explorer.rows.isEmpty)
    }

    func testSomethingThatNeverComesDoesntHoldUpTheRest() async throws {
        let (model, _) = try await connected { request in
            guard request.path.hasPrefix("/api/v1/discover/") else { return nil }
            return .refusal(500, #"{"message":"Unable to retrieve popular movies."}"#)
        }
        let explorer = model.requests.explorer
        for _ in 0 ..< 1000 where !explorer.isDone { await explorer.more() }
        XCTAssertTrue(explorer.isDone)
    }

    func testUndoLeavesTheNextAccountAlone() async throws {
        let (model, server) = try await connected { _ in nil }, requests = model.requests, magic = Bloom.Category.subject(Subject.named["Magic"]!)
        requests.say(true, magic)
        requests.say(false, magic)
        let undo = try XCTUnwrap(model.notice?.answers.first)
        let result = try JSONDecoder.jellyfin.decode(AuthResult.self, from: Data(#"{"AccessToken":"t2","User":{"Id":"y\#(UUID().uuidString)","Name":"Other"}}"#.utf8))
        model.accounts.add(result, info: try JSONDecoder.jellyfin.decode(PublicInfo.self, from: Data(#"{"Id":"explore","Version":"12.1.0"}"#.utf8)), url: server.url)
        requests.use(model.client, account: model.accounts.current)
        XCTAssertNil(requests.choices.value.likes(magic))
        undo.run()
        XCTAssertNil(requests.choices.value.likes(magic))
    }

    func testRowsWaitForSeerrToComeBack() async throws {
        let mood = Mood()
        let (model, _) = try await connected { request in
            guard request.path.hasPrefix("/api/v1/discover/") else { return nil }
            if mood.isGone { return .gone }
            return .json(list((0 ..< 20).map { title(abs(request.query.description.hashValue % 100_000) * 100 + $0, show: request.path.hasSuffix("tv")) }))
        }
        mood.isGone = true
        await model.requests.explorer.more()
        XCTAssertTrue(model.requests.explorer.rows.isEmpty)
        XCTAssertFalse(model.requests.explorer.isDone)
        let feed = CategoryFeed(.popular)
        await feed.more(model.requests)
        XCTAssertNotNil(feed.failure)
        XCTAssertFalse(feed.isDone)
        mood.isGone = false
        await model.requests.explorer.more()
        XCTAssertFalse(model.requests.explorer.rows.isEmpty)
        await feed.more(model.requests)
        XCTAssertNil(feed.failure)
        XCTAssertFalse(feed.items.isEmpty)
    }

    private final class Mood: @unchecked Sendable {
        private let lock = NSLock()
        private var gone = false
        var isGone: Bool { get { lock.withLock { gone } } set { lock.withLock { gone = newValue } } }
    }

    // MARK: Searching everything

    #if os(macOS)
    func testQuickSearchKeepsASelectedListingWhenItsLibraryCopyArrives() async throws {
        let (model, _) = try await connected { request in
            guard request.path == "/api/v1/search" else { return nil }
            return .json(list([title(1, "Alien"), title(2, "Aliens")]))
        }
        model.toggleQuickSearch()
        let search = try XCTUnwrap(model.quickSearch)
        search.text = "alien"
        await search.search(in: model)
        search.move(1)
        XCTAssertEqual(search.choice?.title, "Aliens")
        var catalog = [Item(id: "a", name: "Alien", type: "Movie"), Item(id: "b", name: "Aliens", type: "Movie")]
        catalog[0].providerIds = ["Tmdb": "1"]
        catalog[1].providerIds = ["Tmdb": "2"]
        await model.requests.use(catalog)
        await search.match(catalog, in: model)
        XCTAssertEqual(search.rows.map(\.id), ["a", "b"])
        XCTAssertEqual(search.choice?.id, "b")
    }
    #endif

    func testWhatIsInTheLibraryComesFirstAndOnlyOnce() {
        let own = Item(id: "own", name: "Alien", type: "Movie"), set = Item(id: "set", name: "Alien Collection", type: "BoxSet"), other = Item(id: "other", name: "Heat", type: "Movie"), foreign = Item(id: "foreign", name: "Le huitième passager", type: "Movie")
        let listed = Item(title(1, "Alien"))!, second = Item(title(2, "Aliens"))!, third = Item(title(3, "Alien 3"))!
        let found = SearchPage.everything("alien", titles: [other, own, set, foreign], beyond: [("Movies", [listed, second, third]), ("Shows", [Item(title(4, "Alien: Earth", show: true))!])]) { $0.id == listed.id ? own : $0.id == third.id ? foreign : $0 }
        XCTAssertEqual(found.map(\.title), ["In your library", "Movies", "Shows"])
        XCTAssertEqual(found[0].items.map(\.id), ["own", "set", "foreign"], "Seerr can know one by another name")
        XCTAssertEqual(found[1].items.map(\.id), [second.id])
        XCTAssertEqual(SearchPage.everything("nothing", titles: [own], beyond: [("Movies", [second])]) { $0 }.map(\.title), ["Movies"])
        XCTAssertEqual(SearchPage.everything("alien", titles: [own], beyond: [("Movies", [listed])]) { _ in own }.map(\.title), ["In your library"])
    }

    // MARK: On its way

    private func media(_ parts: [SeerrDownload], id: Int = 1, show: Bool = true) -> SeerrMedia { SeerrMedia(tmdbId: id, mediaType: show ? "tv" : "movie", status: 3, downloadStatus: parts) }
    private func part(_ episode: Int?, size: Double, left: Double, _ status: String? = "downloading", id: String? = nil, until: String? = nil) -> SeerrDownload {
        SeerrDownload(size: size, sizeLeft: left, status: status, estimatedCompletionTime: until, downloadId: id, episode: episode.map { .init(seasonNumber: 2, episodeNumber: $0) })
    }

    func testASeasonThatComesInOnePieceIsOneDownload() {
        let whole = media((1 ... 8).map { part($0, size: 1000, left: 600, id: "pack") } + [part(9, size: 1000, left: 1000, "queued", id: "nine")]).arrivals
        XCTAssertEqual(whole.count, 2)
        XCTAssertEqual(whole[0].name(withSeason: false), "Episodes 1 to 8")
        XCTAssertEqual(whole[0].name(withSeason: true), "Season 2")
        XCTAssertEqual(whole.share ?? 0, 0.2, accuracy: 0.001)
        XCTAssertEqual(whole.text(), "20%")
        XCTAssertEqual(whole[1].name(withSeason: true), "S2 E9")
    }

    func testEveryStateOfADownloadIsSaid() throws {
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-29T12:00:00Z"))
        func text(_ parts: [SeerrDownload]) -> String { media(parts).arrivals.text(now: now) }
        XCTAssertEqual(text([part(nil, size: 100, left: 62, until: "2026-12-29T14:48:00Z")]), "38%, 2 hr 48 min left")
        XCTAssertEqual(text([part(nil, size: 100, left: 62, until: "2026-12-29T11:00:00Z")]), "38%", "It should have been done by now")
        XCTAssertEqual(text([part(nil, size: 100, left: 62, "paused")]), "Paused at 38%")
        XCTAssertEqual(text([part(nil, size: 0, left: 0, "paused")]), "Paused")
        XCTAssertEqual(text([part(nil, size: 0, left: 0, "queued")]), "Queued")
        XCTAssertEqual(text([part(nil, size: 100, left: 62, "warning")]), "38%, stalled")
        XCTAssertEqual(text([part(nil, size: 100, left: 0, "completed")]), "Adding to your library")
        XCTAssertEqual(text([part(nil, size: 100, left: 0, nil)]), "Adding to your library")
        XCTAssertEqual(text([part(nil, size: 0, left: 0, nil)]), "Queued")
        // One that's there already doesn't hide what the others are doing.
        XCTAssertEqual(text([part(1, size: 100, left: 0, "completed", id: "a"), part(2, size: 100, left: 50, id: "b", until: "2026-12-29T12:10:00Z"), part(3, size: 100, left: 0, "completed", id: "c")]), "83%, 10 min left")
        XCTAssertEqual(text([part(1, size: 100, left: 0, "completed", id: "a"), part(2, size: 100, left: 100, "queued", id: "b")]), "50%, queued")
    }

    func testEpisodesThatHaventStartedCountToo() throws {
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-29T12:00:00Z")), ten = "2026-12-29T12:10:00Z"
        func text(_ parts: [SeerrDownload]) -> String { media(parts).arrivals.text(now: now) }
        XCTAssertEqual(text([part(1, size: 100, left: 0, "completed", id: "a"), part(2, size: 100, left: 50, id: "b", until: ten), part(3, size: 100, left: 100, "queued", id: "c")]), "50%, 30 min left")
        // Seerr doesn't always know how large those are.
        XCTAssertEqual(text([part(1, size: 100, left: 0, "completed", id: "a"), part(2, size: 100, left: 50, id: "b", until: ten), part(3, size: 0, left: 0, "queued", id: "c")]), "50%, 30 min left")
        XCTAssertEqual(text((1 ... 4).map { part($0, size: 400, left: 200, id: "pack", until: ten) } + [part(5, size: 0, left: 0, "queued", id: "five")]), "40%, 15 min left")
        // Two at once are twice as fast, and it's never sooner than the last one that's coming in now.
        XCTAssertEqual(text([part(1, size: 100, left: 50, id: "a", until: ten), part(2, size: 100, left: 50, id: "b", until: ten), part(3, size: 100, left: 100, "queued", id: "c")]), "33%, 20 min left")
        XCTAssertEqual(text([part(1, size: 100, left: 10, id: "a", until: "2026-12-29T13:00:00Z"), part(2, size: 100, left: 90, id: "b", until: "2026-12-29T12:01:00Z"), part(3, size: 100, left: 100, "queued", id: "c")]), "33%, 1 hr left")
        // A title's own page says the same.
        guard case let .downloading(share, until) = try XCTUnwrap(media([part(1, size: 100, left: 50, id: "a", until: ISO8601DateFormatter().string(from: .now.addingTimeInterval(600))), part(2, size: 0, left: 0, "queued", id: "b")]).downloading) else { return XCTFail() }
        XCTAssertEqual(share, 0.25, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(until).timeIntervalSinceNow, 1800, accuracy: 60)
    }

    func testWhatMovesIsAboveWhatWaits() {
        func request(_ id: Int, _ status: Int) -> SeerrRequest { SeerrRequest(id: id, status: status, type: "movie", media: SeerrMedia(tmdbId: id, status: 3)) }
        let moving = media([part(nil, size: 10, left: 5)]).arrivals, paused = media([part(nil, size: 10, left: 5, "paused")]).arrivals, soon = Date.now.addingTimeInterval(86400 * 9), later = Date.now.addingTimeInterval(86400 * 90)
        let all = Wish.all([request(1, 2), request(2, 2), request(3, 4), request(4, 1), request(5, 2), request(6, 2), request(7, 2)], [film(2): paused, film(6): moving, film(9): moving])
        XCTAssertEqual(Wish.coming(all).map(\.title.id), [6, 9, 2], "Also what nobody asked for here")
        let release: (TitleID) -> Date? = { [1: later, 5: soon][$0.id] }
        let waiting = Wish.waiting(all, release: release)
        XCTAssertEqual(waiting.map(\.title.id), [4, 3, 7, 5, 1])
        XCTAssertEqual(waiting.prefix(3).map { $0.reason(release: release($0.title)) }, ["Waiting for approval", "The request failed", "No download found yet"])
        XCTAssertTrue(waiting[3].reason(release: soon).hasPrefix("Out "))
        XCTAssertEqual(Wish.name([1, 2, 3, 4]), "Seasons 1 to 4")
        XCTAssertEqual(Wish.name([1, 3]), "Seasons 1 and 3")
        XCTAssertEqual(Wish.name([0]), "Specials")
    }

    func testTheEpisodesOfAShowComeTogetherToThisDevice() {
        func entry(_ id: String, show: String? = nil, isComplete: Bool = false, failed: String? = nil, isInterrupted: Bool? = nil) -> Downloads.Entry {
            var item = Item(id: id, name: id, type: show == nil ? "Movie" : "Episode")
            item.seriesId = show
            item.seriesName = show
            return Downloads.Entry(item: item, fileName: id, bytes: 100, isComplete: isComplete, failed: failed, isInterrupted: isInterrupted)
        }
        let all = Load.all([entry("a", show: "S"), entry("film"), entry("b", show: "S", failed: "No"), entry("c", show: "S", isComplete: true), entry("gone", failed: "No"), entry("cut", failed: "No", isInterrupted: true)])
        XCTAssertEqual(all.map { $0.entries.map(\.item.id) }, [["a", "b"], ["film"], ["gone"], ["cut"]])
        XCTAssertEqual(all.map(\.hasFailed), [false, false, true, false], "What was cut off goes on by itself")
        XCTAssertEqual(DownloadWords.part(0.63, of: 8_200_000_000), "5.2 of 8.2 GB")
        XCTAssertEqual(DownloadWords.part(0.5, of: 400_000_000), "200 of 400 MB")
    }

    func testServerActivityStaysOutOfDeviceDownloads() async throws {
        let requested = #"{"id":5,"status":2,"type":"movie","requestedBy":{"id":7},"media":{"id":3,"tmdbId":1,"mediaType":"movie","status":3,"downloadStatus":[{"size":1000,"sizeLeft":620,"status":"downloading","downloadId":"A"}]}}"#
        let waiting = #"{"id":6,"status":1,"type":"tv","requestedBy":{"id":9,"displayName":"Anna"},"seasons":[{"seasonNumber":2}],"media":{"id":4,"tmdbId":2,"mediaType":"tv","status":2}}"#
        let (model, _) = try await connected { request in
            switch (request.path, request.query["filter"]) {
            case ("/api/v1/request", "unavailable"): .json(#"{"results":[\#(waiting),\#(requested)]}"#)
            // Seerr can have a title twice, and one of the two knows nothing.
            case ("/api/v1/media", "processing"): .json(#"{"results":[{"id":3,"tmdbId":1,"mediaType":"movie","status":3,"downloadStatus":[{"size":1000,"sizeLeft":620,"status":"downloading","downloadId":"A"}]},{"id":8,"tmdbId":1,"mediaType":"movie","status":3},{"id":9,"tmdbId":3,"mediaType":"movie","status":3,"downloadStatus":[{"size":0,"sizeLeft":0,"status":"queued"}]}]}"#)
            case ("/api/v1/movie/1", _): .json(#"{"id":1,"title":"One","releaseDate":"2010-01-01"}"#)
            case ("/api/v1/movie/3", _): .json(#"{"id":3,"title":"Three","releaseDate":"2010-01-01"}"#)
            case ("/api/v1/tv/2", _): .json(#"{"id":2,"name":"Two","firstAirDate":"2010-01-01"}"#)
            default: nil
            }
        }
        await model.requests.refresh(now: true)
        let isNamed = await eventually { model.requests.known.count == 3 }
        XCTAssertTrue(isNamed)
        let parts = model.parts(of: .downloads)
        XCTAssertEqual(parts.map { $0.entries.map(\.title) }, [["Nothing is downloading"], ["All downloads"]])
        XCTAssertNil(model.downloadShare)
        XCTAssertNil(model.lookUp(for: .downloads))
        XCTAssertEqual(Wish.coming(model.requests.wished).count, 2)
        model.open(.settings)
        model.open(.serverDownloads)
        XCTAssertEqual(model.page.route, .serverDownloads)
        model.back()
        XCTAssertEqual(model.page.route, .settings)
        XCTAssertEqual(CardMark(model.requests.standing(try XCTUnwrap(Item(title(1, "One"))))), .downloading(19))
        // Cancelling takes it off at once.
        model.requests.cancel(model.requests.requests(for: film(1)))
        XCTAssertNil(model.requests.arrivals[film(1)])
    }

    func testOnlyEligibleLiveTransfersCanChangePriority() async throws {
        let id = "1234567890abcdef1234567890abcdef"
        let path = "/bloom/transfers/" + id + "/priority/"
        let (model, server) = try await connected { request in
            switch request.path {
            case "/bloom/transfers": .json(#"[{"id":"\#(id)","mediaType":"movie","tmdbId":1,"stage":"queued","size":10,"left":10,"priority":false}]"#)
            case path + "1": .status(204)
            case path + "0": .status(403)
            default: nil
            }
        }
        let requests = model.requests
        let poll = Task { await requests.followTransfers() }
        defer { poll.cancel() }
        let loaded = await eventually { requests.transfers[film(1)] != nil }
        XCTAssertTrue(loaded)
        let row = try XCTUnwrap(requests.transfers[film(1)]?.first)
        model.user = User(id: "u", policy: UserPolicy(enableAllFolders: false))
        await requests.togglePriority(row)
        XCTAssertTrue(server.requests(to: path + "1").isEmpty)
        model.user = User(id: "u", policy: UserPolicy(enableAllFolders: true))
        await requests.togglePriority(row)
        let changed = try XCTUnwrap(requests.transfers[film(1)]?.first)
        XCTAssertEqual(changed.priority, true)
        await requests.togglePriority(row)
        let writes = server.requests(to: path + "1")
        XCTAssertEqual(writes.count, 1)
        XCTAssertEqual(writes.first?.method, "PUT")
        XCTAssertNotNil(writes.first?.authorization)
        await requests.togglePriority(changed)
        XCTAssertEqual(requests.transfers[film(1)]?.first?.priority, true)
        XCTAssertTrue(requests.changingPriority.isEmpty)
        requests.stopTransfers()
        await requests.togglePriority(changed)
        XCTAssertEqual(server.requests(to: path + "0").count, 1)
    }
}
