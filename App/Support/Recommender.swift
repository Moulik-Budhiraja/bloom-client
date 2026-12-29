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
    /// What was watched, by the ID of the film or show.
    private var history: [String: Taste.Seen] = [:]
    private var pool = Pool()
    private var hasRead = false
    private var reading: Task<Pool?, Never>?
    private var hasChanged = false
    private var gathering: Task<Void, Never>?
    /// Who the running collection asks.
    private var source: SeerrClient?
    /// Answers about subjects, which many titles share.
    private var subjects: [Int: (total: Int, titles: [SeerrTitle])] = [:]
    /// Tells whoever shows the recommendations that there's more to go by.
    private var changed: (@MainActor @Sendable () -> Void)?

    func whenChanged(_ run: @escaping @MainActor @Sendable () -> Void) { changed = run }

    func use(account: String) {
        guard self.account != account else { return }
        stop()
        reading?.cancel()
        reading = nil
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
        var seen: [String: Taste.Seen] = [:]
        for item in items {
            let date = item.userData?.lastPlayedDate.flatMap(parseDate) ?? .distantPast, id = item.seriesId ?? item.id
            seen[id, default: .init()].count += 1
            seen[id]!.date = max(seen[id]!.date, date)
        }
        guard seen != history else { return }
        history = seen
        tell()
    }

    private func tell() { if let changed { Task { @MainActor in changed() } } }

    // MARK: The disk

    private func read() async {
        guard !hasRead else { return }
        let account = account
        // Whoever comes while it's being read waits for it too. Without it everything would look as if it had never been fetched.
        let task = reading ?? Task { await DiskCache.shared.read("pool/" + account) }
        reading = task
        let saved = await task.value
        guard self.account == account, !hasRead else { return }
        hasRead = true
        reading = nil
        if let saved { pool = saved }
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

    private static func date(_ days: Double) -> String { dayString(Date.now.addingTimeInterval(days * day)) }

    /// What's in the library and says something about someone, the most recent first.
    private var watched: [Item] {
        shelf.items.filter { Taste.isLiked($0, history[$0.id]) && $0.titleID != nil }
            .sorted { (lastWatched($0) ?? .distantPast, $1.id) > (lastWatched($1) ?? .distantPast, $0.id) }
    }

    private func lastWatched(_ item: Item) -> Date? { history[item.id].flatMap { $0.date == .distantPast ? nil : $0.date } }

    private func recommended(with id: TitleID) -> Wanted { Wanted(key: "with" + id.path, path: id.path + "/recommendations", days: 21) }

    /// Fetches what's missing or old, what matters most first. What's on the screen can use it in between.
    func gather(_ client: SeerrClient) async {
        if let gathering, source === client { return await gathering.value }
        // One that asks at an address that's no longer in use wouldn't get far.
        stop()
        let task = Task { await collect(client) }
        gathering = task
        source = client
        await task.value
        if gathering == task { gathering = nil; source = nil }
    }

    func stop() {
        gathering?.cancel()
        gathering = nil
        source = nil
    }

    private func collect(_ client: SeerrClient) async {
        await read()
        guard !Task.isCancelled else { return }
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
        guard await fetch(first, client, at: 6) else { return await save() }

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
        _ = await fetch(then, client, at: 4)
        if !Task.isCancelled { await save() }
    }

    /// Several at a time, so that a long list doesn't keep anyone else from using Seerr. Says whether it's worth going on.
    private func fetch(_ all: [Wanted], _ client: SeerrClient, at once: Int) async -> Bool {
        let old = all.filter(isOld)
        guard !old.isEmpty else { return !Task.isCancelled }
        let account = account
        // A list that Seerr can't give, such as that of a film TMDB no longer has, only counts as one when others arrive.
        var refused: [Wanted] = [], silent = 0, hasAny = false, isGone = false
        await withTaskGroup(of: (Wanted, Result<[SeerrTitle], any Error>).self) { group in
            func ask(_ wanted: Wanted) {
                group.addTask(priority: .utility) {
                    do {
                        if wanted.key.hasPrefix("set/") { return (wanted, .success(try await client.parts(of: Int(wanted.key.dropFirst(4)) ?? 0))) }
                        return (wanted, .success(try await client.titles(wanted.path, wanted.query)))
                    } catch { return (wanted, .failure(error)) }
                }
            }
            var rest = old.makeIterator(), arrived = 0
            for _ in 0 ..< once { if let wanted = rest.next() { ask(wanted) } }
            while let (wanted, answer) = await group.next() {
                guard !Task.isCancelled, self.account == account else { group.cancelAll(); return }
                switch answer {
                case let .success(titles):
                    keep(titles, wanted.key)
                    hasAny = true; silent = 0
                case let .failure(error):
                    if error as? SeerrError == .unreachable || error as? SeerrError == .signedOut { silent += 1 } else { refused.append(wanted) }
                    // It's gone or can't get at TMDB, so there's no use in asking for the rest.
                    if silent > 2 || !hasAny && refused.count > 7 { isGone = true; group.cancelAll(); return }
                }
                arrived += 1
                if arrived % 60 == 0 { await save() }
                if let wanted = rest.next() { ask(wanted) }
            }
        }
        guard !Task.isCancelled, self.account == account else { return false }
        if hasAny { for wanted in refused { giveUp(on: wanted) } }
        tell()
        return !isGone
    }

    /// Leaves a list that can't be had as it was, and tries again in a day.
    private func giveUp(on wanted: Wanted) {
        pool.lists[wanted.key] = Pool.List(date: .now.addingTimeInterval(-max(0, wanted.days - 1) * Self.day), titles: pool.lists[wanted.key]?.titles ?? [])
        hasChanged = true
    }

    private func keep(_ titles: [SeerrTitle], _ key: String) {
        var ids: [TitleID] = []
        for title in titles {
            guard let id = title.titleID, title.adult != true else { continue }
            var slim = title
            slim.overview = nil
            // Someone else may have asked for it, and not everyone may see other people's requests.
            slim.mediaInfo = title.mediaInfo.flatMap(\.status).map { SeerrMedia(status: $0) }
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
        return Taste.suggestions(shelf, links: links, history: history)
    }

    private func profile(_ asked: [(TitleID, Date?)], now: Date = .now) -> Taste.Profile {
        func liked(_ id: TitleID, _ item: Item?, _ weight: Double) -> Taste.Profile.Liked {
            let known = pool.titles[id], names = (item?.genres ?? []).compactMap { Taste.genreNumbers[$0.lowercased()] }
            return .init(id: id, name: item?.title ?? known?.called ?? "", weight: weight, genres: names.isEmpty ? known?.genreIds ?? [] : names, language: item?.originalLanguage ?? known?.originalLanguage, year: item?.productionYear ?? known?.year)
        }
        var all: [TitleID: Taste.Profile.Liked] = [:]
        let watched = watched, weights = Taste.weights(watched, history: history, now: now)
        for item in watched {
            guard let id = item.titleID, let weight = weights[item.id], weight > (all[id]?.weight ?? 0) else { continue }
            all[id] = liked(id, item, weight)
        }
        for (id, date) in asked where all[id] == nil { all[id] = liked(id, library[id], Taste.Profile.weight(date, now: now)) }
        // Someone who has just started hasn't said much yet, so what they keep has to do.
        if all.count < 8 {
            // A few actual choices should still outweigh hundreds of titles on a shared server.
            let weight = all.isEmpty ? 0.25 : min(0.1, 0.5 / Double(max(1, library.count)))
            for (id, item) in library where all[id] == nil { all[id] = liked(id, item, weight) }
        }
        return Taste.Profile(all.values.sorted { ($0.weight, $1.id.id) > ($1.weight, $0.id.id) })
    }

    /// Rows of titles that aren't in the library, each title only once.
    /// - Parameters:
    ///   - asked: what they've requested themselves.
    ///   - skip: what anyone has requested, which needs no recommending.
    func rows(asked: [(TitleID, Date?)], skip: Set<TitleID>, dismissed: Set<String>, now: Date = .now) async -> [TitleRow] {
        await read()
        guard !pool.lists.isEmpty else { return [] }
        let profile = profile(asked, now: now), links = links, today = dayString(now), day = Taste.day(now)
        var used = Set<TitleID>()
        func isNew(_ title: SeerrTitle) -> Bool {
            guard let id = title.titleID, title.posterPath != nil, !title.called.isEmpty, !Taste.isTaken(title) else { return false }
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
        let you = row("For you", Taste.forYou(ranked))

        // The last thing they watched, and two from the days before that change from day to day.
        var because: [TitleRow] = [], featured: [Item] = []
        let recent = Array(watched.filter { lastWatched($0) != nil }.prefix(9)), turns = recent.dropFirst().sorted { Taste.chance($0.id, day) > Taste.chance($1.id, day) }
        for item in recent.prefix(1) + turns where because.count < 3 {
            guard let id = item.titleID, !featured.contains(where: { Taste.isSameSeries($0, item) }) else { continue }
            let titles = (links[id] ?? []).compactMap { pool.titles[$0] }
            let close = Taste.because(item, known: pool.titles[id], titles: titles).filter { isNew($0) && isOut($0) && Taste.quality($0) > 6 }
            if let row = row("Because you watched \(item.title)", Taste.oneOfEach(close), atLeast: 6) {
                featured.append(item)
                because.append(row)
            }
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
    struct Related: Sendable {
        var items: [Item]
        /// What Seerr has just said about titles. What it said earlier may no longer be so.
        var fresh: [SeerrTitle] = []
        /// Whether it's from everywhere, and not from the library alone.
        var isMixed = false
        /// Whether everything that was asked for has arrived.
        var isWhole = false
    }

    func related(to item: Item, _ client: SeerrClient?, dismissed: Set<String>) async -> Related {
        guard let client, let id = item.titleID, let found = await surroundings(id, client) else { return Related(items: alike(item)) }
        return Related(items: Taste.related(found.around, library: library, dismissed: dismissed), fresh: found.fresh, isMixed: true, isWhole: found.isWhole)
    }

    func alike(_ item: Item) -> [Item] { Taste.alike(item, in: shelf) }

    private func surroundings(_ id: TitleID, _ client: SeerrClient) async -> (around: Taste.Surroundings, fresh: [SeerrTitle], isWhole: Bool)? {
        guard let details = try? await client.details(id) else { return nil }
        let words = Array((details.keywords ?? []).filter { $0.id != nil && $0.name != nil }.prefix(14)), path = id.isShow ? "/discover/tv" : "/discover/movies"
        async let first = try? client.titles(id.path + "/recommendations")
        async let second = try? client.titles(id.path + "/recommendations", ["page": "2"])
        let set = details.collection?.id
        async let parts = set == nil ? [] : try? client.parts(of: set!)
        // Films and shows are counted apart.
        func key(_ word: Int) -> Int { id.isShow ? -word : word }
        // Other titles use the same store while this one waits, and it may be emptied for them.
        var known: [Int: (total: Int, titles: [SeerrTitle])] = [:]
        for word in words.compactMap(\.id) { known[word] = subjects[key(word)] }
        let new = Set(words.compactMap(\.id).filter { known[$0] == nil })
        let found = await withTaskGroup(of: (Int, SeerrList?).self) { group in
            for word in new { group.addTask { (word, try? await client.list(path, ["sortBy": "vote_count.desc", "keywords": "\(word)"])) } }
            var all: [(Int, SeerrList)] = []
            for await (word, list) in group { if let list { all.append((word, list)) } }
            return all
        }
        if subjects.count > 400 { subjects = [:] }
        for (word, list) in found {
            known[word] = (list.totalResults ?? list.results.count, list.results)
            subjects[key(word)] = known[word]
        }
        let (start, more, others) = await (first, second, parts)
        guard !Task.isCancelled else { return nil }
        let around = Taste.Surroundings(title: id, details: details, subjects: words.compactMap { word in known[word.id!].map { .init(name: word.name!, total: $0.total, titles: $0.titles) } },
                                        recommended: (start ?? []) + (more ?? []), parts: (others ?? []).filter { $0.titleID != id })
        return (around, around.recommended + around.parts + found.flatMap(\.1.results), start != nil && more != nil && others != nil && found.count == new.count)
    }
}
