import Foundation

/// A row of titles with what they have in common.
struct TitleRow: Codable, Equatable, Identifiable, Sendable {
    var title: String
    var items: [Item]
    var id: String { title }
}

/// Collects what recommendations are made from and makes them, away from the main thread. Most of it changes slowly and is kept on the disk,
/// so that everything is there at once the next time.
actor Recommender {
    /// Lists from Seerr with every title in them kept once.
    private struct Pool: Codable {
        struct List: Codable { var date: Date; var titles: [TitleID] }
        var titles: [TitleID: SeerrTitle] = [:]
        var lists: [String: List] = [:]
    }

    private static let day = 86400.0
    private var account = ""
    private var shelf = Taste.Shelf([])
    private var library: [TitleID: Item] = [:]
    /// When something was last watched, by the ID of the film or show.
    private var history: [String: Date] = [:]
    private var pool = Pool()
    private var hasRead = false
    private var hasChanged = false
    private var gathering: Task<Void, Never>?
    /// Answers about subjects, which many titles share.
    private var subjects: [Int: (total: Int, titles: [SeerrTitle])] = [:]
    /// Tells whoever shows the recommendations that there's more to go by.
    private var changed: (@MainActor @Sendable () -> Void)?

    func whenChanged(_ run: @escaping @MainActor @Sendable () -> Void) { changed = run }

    func use(account: String) {
        guard self.account != account else { return }
        gathering?.cancel()
        gathering = nil
        self.account = account
        shelf = Taste.Shelf([]); library = [:]; history = [:]; pool = Pool(); subjects = [:]
        hasRead = false
        hasChanged = false
    }

    func use(library items: [Item]) {
        shelf = Taste.Shelf(items)
        library = Dictionary(shelf.items.compactMap { item in item.titleID.map { ($0, item) } }) { a, _ in a }
        tell()
    }

    /// What was played, the latest first.
    func use(history items: [Item]) {
        var dates: [String: Date] = [:]
        for item in items {
            guard let date = item.userData?.lastPlayedDate.flatMap(parseDate) else { continue }
            let id = item.seriesId ?? item.id
            dates[id] = max(dates[id] ?? .distantPast, date)
        }
        guard dates != history else { return }
        history = dates
        tell()
    }

    private func tell() { if let changed { Task { @MainActor in changed() } } }

    // MARK: The disk

    private func read() async {
        guard !hasRead else { return }
        hasRead = true
        let account = account
        if let saved: Pool = await DiskCache.shared.read("pool/" + account), self.account == account, pool.lists.isEmpty { pool = saved }
    }

    private func save() async {
        guard hasChanged else { return }
        hasChanged = false
        // What no list names any more goes.
        let named = Set(pool.lists.values.flatMap(\.titles))
        pool.titles = pool.titles.filter { named.contains($0.key) }
        await DiskCache.shared.write(pool, "pool/" + account)
    }

    // MARK: Collecting

    private struct Wanted { var key: String; var path: String; var query: [String: String] = [:]; var days: Double }

    private func isOld(_ wanted: Wanted) -> Bool { pool.lists[wanted.key].map { Date.now.timeIntervalSince($0.date) > wanted.days * Self.day } ?? true }

    private static func date(_ days: Double) -> String { String(isoString(Date.now.addingTimeInterval(days * day)).prefix(10)) }

    /// What's in the library and says something about someone, the most recent first.
    private var watched: [Item] {
        shelf.items.filter { Taste.isLiked($0) && $0.titleID != nil }
            .sorted { (history[$0.id] ?? .distantPast, $1.id) > (history[$1.id] ?? .distantPast, $0.id) }
    }

    private func recommended(with id: TitleID) -> Wanted { Wanted(key: "with" + id.path, path: id.path + "/recommendations", days: 21) }

    /// Fetches what's missing or old, what matters most first. What's on the screen can use it in between.
    func gather(_ client: SeerrClient) async {
        if let gathering { return await gathering.value }
        let task = Task { await collect(client) }
        gathering = task
        await task.value
        if !task.isCancelled { gathering = nil }
    }

    private func collect(_ client: SeerrClient) async {
        await read()
        guard !shelf.items.isEmpty else { return }
        let liked = watched.compactMap(\.titleID)
        let half = Self.date(-150), today = Self.date(0)
        var first = [
            Wanted(key: "trending/1", path: "/discover/trending", days: 0.5), Wanted(key: "trending/2", path: "/discover/trending", query: ["page": "2"], days: 0.5),
            Wanted(key: "new/movie", path: "/discover/movies", query: ["sortBy": "popularity.desc", "primaryReleaseDateGte": half, "primaryReleaseDateLte": today, "voteCountGte": "20"], days: 1),
            Wanted(key: "new/movie/2", path: "/discover/movies", query: ["sortBy": "popularity.desc", "primaryReleaseDateGte": half, "primaryReleaseDateLte": today, "voteCountGte": "20", "page": "2"], days: 1),
            Wanted(key: "new/tv", path: "/discover/tv", query: ["sortBy": "popularity.desc", "firstAirDateGte": half, "firstAirDateLte": today, "voteCountGte": "20"], days: 1),
            Wanted(key: "coming/movie", path: "/discover/movies/upcoming", days: 1), Wanted(key: "coming/movie/2", path: "/discover/movies/upcoming", query: ["page": "2"], days: 1),
            Wanted(key: "coming/tv", path: "/discover/tv/upcoming", days: 1),
        ]
        first += liked.prefix(24).map(recommended)
        await fetch(first, client, at: 6)
        guard !Task.isCancelled else { return }

        var then = (1 ... 5).map { Wanted(key: "voted/movie/\($0)", path: "/discover/movies", query: ["sortBy": "vote_count.desc", "page": "\($0)"], days: 21) }
        then += (1 ... 3).map { Wanted(key: "voted/tv/\($0)", path: "/discover/tv", query: ["sortBy": "vote_count.desc", "page": "\($0)"], days: 21) }
        for (genre, _) in profile([]).genres.sorted(by: { ($0.value, $1.key) > ($1.value, $0.key) }).prefix(6) {
            let isShow = genre > 10758 && genre < 10769
            for page in 1 ... 2 { then.append(Wanted(key: "voted/\(genre)/\(page)", path: isShow ? "/discover/tv" : "/discover/movies", query: ["sortBy": "vote_count.desc", "genre": "\(genre)", "page": "\(page)"], days: 21)) }
        }
        then += Set(shelf.items.compactMap { $0.providerIds?["TmdbCollection"].flatMap(Int.init) }).sorted().map { Wanted(key: "set/\($0)", path: "/collection/\($0)", days: 14) }
        then += liked.dropFirst(24).map(recommended)
        let others = shelf.items.compactMap(\.titleID).filter { !liked.contains($0) }
        then += others.map(recommended)
        await fetch(then, client, at: 4)
        await save()
    }

    /// Several at a time, so that a long list doesn't keep anyone else from using Seerr.
    private func fetch(_ all: [Wanted], _ client: SeerrClient, at once: Int) async {
        let old = all.filter(isOld)
        guard !old.isEmpty else { return }
        let account = account
        var failures = 0
        await withTaskGroup(of: (Wanted, [SeerrTitle]?).self) { group in
            func ask(_ wanted: Wanted) {
                group.addTask(priority: .utility) {
                    if wanted.key.hasPrefix("set/") { return (wanted, try? await client.parts(of: Int(wanted.key.dropFirst(4)) ?? 0)) }
                    return (wanted, try? await client.titles(wanted.path, wanted.query))
                }
            }
            var rest = old.makeIterator(), arrived = 0
            for _ in 0 ..< once { if let wanted = rest.next() { ask(wanted) } }
            while let (wanted, titles) = await group.next() {
                guard !Task.isCancelled, self.account == account else { group.cancelAll(); return }
                if let titles { keep(titles, wanted.key) } else {
                    failures += 1
                    // It's gone, so there's no use in asking for the rest.
                    if failures > 8 { group.cancelAll(); return }
                }
                arrived += 1
                if arrived % 60 == 0 { await save() }
                if let wanted = rest.next() { ask(wanted) }
            }
        }
        if !Task.isCancelled, self.account == account { tell() }
    }

    private func keep(_ titles: [SeerrTitle], _ key: String) {
        var ids: [TitleID] = []
        for title in titles {
            guard let id = title.titleID, title.adult != true else { continue }
            var slim = title
            slim.overview = nil
            slim.mediaInfo = nil
            slim.originalTitle = nil
            slim.originalName = nil
            pool.titles[id] = slim
            ids.append(id)
        }
        pool.lists[key] = Pool.List(date: .now, titles: ids)
        hasChanged = true
    }

    /// What's recommended with each title in the library.
    private var links: [TitleID: [TitleID]] {
        var all: [TitleID: [TitleID]] = [:]
        for id in library.keys { all[id] = pool.lists["with" + id.path]?.titles }
        return all
    }

    private func listed(_ keys: String...) -> [SeerrTitle] {
        var seen = Set<TitleID>()
        return keys.flatMap { pool.lists[$0]?.titles ?? [] }.filter { seen.insert($0).inserted }.compactMap { pool.titles[$0] }
    }

    // MARK: Recommending

    /// What to watch next from the library.
    func suggestions() async -> [Item] {
        await read()
        return Taste.suggestions(shelf, links: links)
    }

    private func profile(_ asked: [(TitleID, Date?)]) -> Taste.Profile {
        func liked(_ id: TitleID, _ item: Item?, _ weight: Double) -> Taste.Profile.Liked {
            let known = pool.titles[id], names = (item?.genres ?? []).compactMap { Taste.genreNumbers[$0.lowercased()] }
            return .init(id: id, name: item?.title ?? known?.called ?? "", weight: weight, genres: names.isEmpty ? known?.genreIds ?? [] : names, language: item?.originalLanguage ?? known?.originalLanguage)
        }
        var all: [TitleID: Taste.Profile.Liked] = [:]
        for item in watched { if let id = item.titleID { all[id] = liked(id, item, Taste.Profile.weight(history[item.id])) } }
        for (id, date) in asked where all[id] == nil { all[id] = liked(id, library[id], Taste.Profile.weight(date)) }
        // Someone who has just started hasn't said much yet, so what they keep has to do.
        if all.count < 8 { for (id, item) in library where all[id] == nil { all[id] = liked(id, item, 0.25) } }
        return Taste.Profile(all.values.sorted { ($0.weight, $1.id.id) > ($1.weight, $0.id.id) })
    }

    /// Rows of titles that aren't in the library, each title only once.
    /// - Parameters:
    ///   - asked: what they've requested themselves.
    ///   - skip: what anyone has requested, which needs no recommending.
    func rows(asked: [(TitleID, Date?)], skip: Set<TitleID>, dismissed: Set<String>, now: Date = .now) async -> [TitleRow] {
        await read()
        guard !pool.lists.isEmpty else { return [] }
        let profile = profile(asked), links = links, today = String(isoString(now).prefix(10)), day = Taste.day(now)
        var used = Set<TitleID>()
        func isNew(_ title: SeerrTitle) -> Bool {
            guard let id = title.titleID, title.posterPath != nil, !title.called.isEmpty else { return false }
            return library[id] == nil && !skip.contains(id) && !used.contains(id) && !dismissed.contains(Item.listedID(id.kind, id.id))
        }
        func isOut(_ title: SeerrTitle) -> Bool { title.date.map { $0 <= today } ?? false }
        func row(_ name: String, _ titles: [SeerrTitle], atLeast fewest: Int = 5, _ most: Int = 24) -> TitleRow? {
            let titles = Array(titles.prefix(most))
            guard titles.count >= fewest else { return nil }
            used.formUnion(titles.compactMap(\.titleID))
            return TitleRow(title: name, items: titles.compactMap { Item($0) })
        }

        // The other parts of what's there already, the series that was watched last first.
        var order: [String] = []
        for item in watched + shelf.items { if let set = item.providerIds?["TmdbCollection"], !order.contains(set) { order.append(set) } }
        let missing = row("Missing from your collections", order.flatMap { set in listed("set/" + set).filter { isNew($0) && isOut($0) } }, atLeast: 1)

        let ranked = Taste.ranked(pool.titles.values.filter { isNew($0) && isOut($0) && ($0.voteCount ?? 0) >= 40 }, links: links, profile: profile, now: now)
        let you = row("For you", Taste.oneOfEach(Array(ranked.prefix(90).map(\.title))))

        // The last thing they watched, and two from the days before that change from day to day.
        var because: [TitleRow] = []
        let recent = Array(watched.filter { history[$0.id] != nil }.prefix(9)), turns = recent.dropFirst().sorted { Taste.chance($0.id, day) > Taste.chance($1.id, day) }
        for item in recent.prefix(1) + turns where because.count < 3 {
            guard let id = item.titleID else { continue }
            let close = (links[id] ?? []).compactMap { pool.titles[$0] }.filter { isNew($0) && isOut($0) && Taste.quality($0) > 6 }
            if let row = row("Because you watched \(item.title)", Taste.oneOfEach(close), atLeast: 6) { because.append(row) }
        }

        func best(_ titles: [SeerrTitle]) -> [SeerrTitle] { Taste.oneOfEach(Taste.ranked(titles, links: links, profile: profile, now: now).map(\.title)) }
        let fresh = row("New", best(listed("new/movie", "new/movie/2", "new/tv").filter { isNew($0) && isOut($0) }))
        let popular = row("Popular", listed("trending/1", "trending/2").filter { isNew($0) && isOut($0) })
        let ahead = best(listed("coming/movie", "coming/movie/2", "coming/tv").filter { isNew($0) && !isOut($0) }).prefix(24)
        let coming = row("Coming soon", ahead.sorted { ($0.date ?? "") < ($1.date ?? "") })
        // The ones that are about what they watched stand between the others.
        var all = [you, missing].compactMap { $0 }
        all += because.prefix(1)
        if let fresh { all.append(fresh) }
        all += because.dropFirst().prefix(1)
        if let popular { all.append(popular) }
        all += because.dropFirst(2)
        if let coming { all.append(coming) }
        return all
    }

    // MARK: More like a title

    /// From everywhere when Seerr answers, and from the library alone when it doesn't.
    func related(to item: Item, _ client: SeerrClient?, dismissed: Set<String>) async -> (items: [Item], isWhole: Bool) {
        if let client, let id = item.titleID, let around = await surroundings(id, client) { return (Taste.related(around, library: library, dismissed: dismissed), true) }
        return (Taste.alike(item, in: shelf), false)
    }

    private func surroundings(_ id: TitleID, _ client: SeerrClient) async -> Taste.Surroundings? {
        guard let details = try? await client.details(id) else { return nil }
        let words = Array((details.keywords ?? []).filter { $0.id != nil && $0.name != nil }.prefix(14)), path = id.isShow ? "/discover/tv" : "/discover/movies"
        async let first = try? client.titles(id.path + "/recommendations")
        async let second = try? client.titles(id.path + "/recommendations", ["page": "2"])
        let set = details.collection?.id
        async let parts = set == nil ? [] : try? client.parts(of: set!)
        // Films and shows are counted apart.
        func key(_ word: Int) -> Int { id.isShow ? -word : word }
        let new = words.compactMap(\.id).filter { subjects[key($0)] == nil }
        let found = await withTaskGroup(of: (Int, SeerrList?).self) { group in
            for word in new { group.addTask { (word, try? await client.list(path, ["sortBy": "vote_count.desc", "keywords": "\(word)"])) } }
            var all: [(Int, SeerrList)] = []
            for await (word, list) in group { if let list { all.append((word, list)) } }
            return all
        }
        if subjects.count > 400 { subjects = [:] }
        for (word, list) in found { subjects[key(word)] = (list.totalResults ?? list.results.count, list.results) }
        guard !Task.isCancelled else { return nil }
        return await Taste.Surroundings(title: id, details: details, subjects: words.compactMap { word in subjects[key(word.id!)].map { .init(name: word.name!, total: $0.total, titles: $0.titles) } },
                                        recommended: (first ?? []) + (second ?? []), parts: (parts ?? []).filter { $0.titleID != id })
    }
}
