import Foundation

/// A row of titles with what they have in common.
struct TitleRow: Codable, Equatable, Identifiable, Sendable {
    var title: String
    var items: [Item]
    /// What it's the beginning of. A row without one has no more to it.
    var category: Category?
    var id: String { category?.id ?? title }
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
    /// What the titles that say something about someone are about.
    private var facts: [TitleID: Facts] = [:]
    /// What someone has said about their taste themselves.
    private var choices = Choices()
    private var hasRead = false
    private var reading: Task<(Pool?, [TitleID: Facts]?), Never>?
    private var hasChanged = false
    private var hasLearned = false
    private var gathering: Task<Void, Never>?
    /// Who the running collection asks.
    private var source: SeerrClient?
    /// Whether the very first lists are still on their way. What's popular comes before what goes with someone's own titles, and says nothing about them.
    private var isStarting = false
    /// Whether that has answered anything yet. One that can't get at TMDB refuses everything.
    private var hasAnswered = false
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
        shelf = Taste.Shelf([]); library = [:]; history = [:]; pool = Pool(); subjects = [:]; facts = [:]; choices = Choices()
        hasRead = false; isStarting = false
        hasChanged = false
        hasLearned = false
    }

    func use(library items: [Item]) {
        shelf = Taste.Shelf(items)
        library = Dictionary(shelf.items.compactMap { item in item.titleID.map { ($0, item) } }) { a, _ in a }
        tell()
    }

    func use(choices new: Choices) { choices = new }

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
        let task = reading ?? Task {
            async let pool: Pool? = DiskCache.shared.read("pool/" + account)
            async let facts: [TitleID: Facts]? = DiskCache.shared.read("facts/" + account)
            return await (pool, facts)
        }
        reading = task
        let (saved, known) = await task.value
        guard self.account == account, !hasRead else { return }
        hasRead = true
        reading = nil
        if let saved { pool = saved }
        if let known { facts = known }
    }

    private func save() async {
        if hasLearned {
            hasLearned = false
            await DiskCache.shared.write(facts, "facts/" + account)
        }
        guard hasChanged else { return }
        hasChanged = false
        // A taste changes, and the lists for what someone no longer watches would stay forever.
        pool.lists = pool.lists.filter { !$0.key.hasPrefix("in/") || Date.now.timeIntervalSince($0.value.date) < 45 * Self.day }
        // What no list names any more goes.
        let named = Set(pool.lists.values.flatMap(\.titles))
        pool.titles = pool.titles.filter { named.contains($0.key) }
        await DiskCache.shared.write(pool, "pool/" + account)
    }

    // MARK: Collecting

    private struct Wanted: Sendable {
        var key: String; var path: String; var query: [String: String] = [:]; var days: Double
        /// Set when it's what this title is about that's wanted, and not a list.
        var title: TitleID?
    }

    private enum Answer: Sendable { case titles([SeerrTitle]), facts(Facts) }

    private func isOld(_ wanted: Wanted) -> Bool {
        let date = if let title = wanted.title { facts[title]?.date } else { pool.lists[wanted.key]?.date }
        return date.map { Date.now.timeIntervalSince($0) > wanted.days * Self.day } ?? true
    }

    private static func date(_ days: Double) -> String { dayString(Date.now.addingTimeInterval(days * day)) }

    /// What's in the library and says something about someone, the most recent first.
    private var watched: [Item] {
        shelf.items.filter { Taste.isLiked($0, history[$0.id]) && $0.titleID != nil }
            .sorted { (lastWatched($0) ?? .distantPast, $1.id) > (lastWatched($1) ?? .distantPast, $0.id) }
    }

    private func lastWatched(_ item: Item) -> Date? { history[item.id].flatMap { $0.date == .distantPast ? nil : $0.date } }

    private func recommended(with id: TitleID) -> Wanted { Wanted(key: "with" + id.path, path: id.path + "/recommendations", days: 21) }

    /// The first pages of everything of one kind.
    private func lists(of category: Category) -> [Wanted] {
        if category.kind == .person { return [Wanted(key: "in/" + category.id, path: "/person/\(category.key)/combined_credits", days: 21)] }
        return category.sources().flatMap { source in
            // There are fewer shows about anything.
            (1 ... (source.isShow == true ? 1 : 2)).map { page in Wanted(key: "in/\(category.id)/\(source.isShow == true ? "tv" : "movie")/\(page)", path: source.path, query: source.query.merging(["page": "\(page)"]) { $1 }, days: 14) }
        }
    }

    /// Fetches what's missing or old, what matters most first. What's on the screen can use it in between.
    /// - Parameter asked: what they've requested themselves.
    func gather(_ client: SeerrClient, asked: [(TitleID, Date?)] = []) async {
        if let gathering, source === client { return await gathering.value }
        // One that asks at an address that's no longer in use wouldn't get far.
        stop()
        hasAnswered = false
        let task = Task { await collect(client, asked) }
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

    private func collect(_ client: SeerrClient, _ asked: [(TitleID, Date?)]) async {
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
        let close = liked.prefix(24).map(recommended)
        first += close
        // What someone's titles are about, and then what else is like that. The ones that say most come along with the first.
        let own = profile(asked).liked.prefix(260).map { Wanted(key: "", path: $0.id.path, days: 120, title: $0.id) }
        isStarting = pool.lists.isEmpty || close.count(where: { pool.lists[$0.key] == nil }) * 2 > close.count
        let isThere = await fetch(first + own.prefix(12), client, at: isStarting ? 9 : 6)
        // Another one may have taken over, such as after connecting again.
        if !Task.isCancelled { isStarting = false }
        guard isThere else { return await save() }
        guard await fetch(Array(own.dropFirst(12)), client, at: 6) else { return await save() }
        let interests = interests(profile(asked)), shown = Taste.apart(interests).filter { [.genre, .decade, .language].contains($0.category.kind) }.prefix(6)
        let made = interests.filter { $0.category.kind == .theme || $0.category.kind == .studio }.prefix(26), people = interests.filter { $0.category.kind == .person }.prefix(12)
        guard await fetch((made + people + shown).map(\.category).flatMap(lists) + choices.disliked.flatMap(lists), client, at: 6) else { return await save() }

        var then = (1 ... 5).map { Wanted(key: "voted/movie/\($0)", path: "/discover/movies", query: ["sortBy": "vote_count.desc", "page": "\($0)"], days: 21) }
        then += (1 ... 3).map { Wanted(key: "voted/tv/\($0)", path: "/discover/tv", query: ["sortBy": "vote_count.desc", "page": "\($0)"], days: 21) }
        for (genre, _) in profile(asked).genres.sorted(by: { ($0.value, $1.key) > ($1.value, $0.key) }).prefix(6) {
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
        var refused: [Wanted] = [], silent = 0, isGone = false
        await withTaskGroup(of: (Wanted, Result<Answer, any Error>).self) { group in
            func ask(_ wanted: Wanted) {
                group.addTask(priority: .utility) {
                    do {
                        if let title = wanted.title { return (wanted, .success(.facts(Facts(try await client.details(title), isShow: title.isShow)))) }
                        if wanted.key.hasPrefix("set/") { return (wanted, .success(.titles(try await client.parts(of: Int(wanted.key.dropFirst(4)) ?? 0)))) }
                        if wanted.key.hasPrefix("in/person/") { return (wanted, .success(.titles(Array(try await client.work(of: Int(wanted.key.dropFirst(10)) ?? 0).known.prefix(60))))) }
                        return (wanted, .success(.titles(try await client.titles(wanted.path, wanted.query))))
                    } catch { return (wanted, .failure(error)) }
                }
            }
            var rest = old.makeIterator(), arrived = 0
            for _ in 0 ..< once { if let wanted = rest.next() { ask(wanted) } }
            while let (wanted, answer) = await group.next() {
                guard !Task.isCancelled, self.account == account else { group.cancelAll(); return }
                switch answer {
                case let .success(answer):
                    switch answer {
                    case let .titles(titles): keep(titles, wanted.key)
                    case let .facts(new): if let title = wanted.title { facts[title] = new; hasLearned = true }
                    }
                    hasAnswered = true; silent = 0
                case let .failure(error):
                    if error as? SeerrError == .unreachable || error as? SeerrError == .signedOut { silent += 1 } else { refused.append(wanted) }
                    // It's gone or can't get at TMDB, so there's no use in asking for the rest.
                    if silent > 2 || !hasAnswered && refused.count > 7 { isGone = true; group.cancelAll(); return }
                }
                arrived += 1
                if arrived % 60 == 0 { await save() }
                if let wanted = rest.next() { ask(wanted) }
            }
        }
        guard !Task.isCancelled, self.account == account else { return false }
        if hasAnswered { for wanted in refused { giveUp(on: wanted) } }
        tell()
        return !isGone
    }

    /// Leaves a list that can't be had as it was, and tries again in a day.
    private func giveUp(on wanted: Wanted) {
        if let title = wanted.title {
            var none = facts[title] ?? Facts()
            none.date = .now.addingTimeInterval(-max(0, wanted.days - 7) * Self.day)
            facts[title] = none
            hasLearned = true
            return
        }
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

    private func interests(_ profile: Taste.Profile) -> [Interest] { Taste.interests(profile.liked, facts: facts, choices: choices) }

    /// What a list that someone may have a taste for has, as far as it's been fetched.
    private func collected(_ category: Category) -> [SeerrTitle] {
        var seen = Set<TitleID>()
        return lists(of: category).flatMap { pool.lists[$0.key]?.titles ?? [] }.filter { seen.insert($0).inserted }.compactMap { pool.titles[$0] }
    }

    /// Everything that's needed to put titles in order for someone.
    private struct Judge {
        let links: [TitleID: [TitleID]], profile: Taste.Profile, interests: [Interest], fondness: [TitleID: Double], avoided: Set<TitleID>, disliked: [Category], now: Date
        func ranked(_ titles: [SeerrTitle]) -> [SeerrTitle] { scored(titles).map(\.title) }
        func scored(_ titles: [SeerrTitle]) -> [(title: SeerrTitle, score: Double)] { Taste.ranked(titles, links: links, profile: profile, fondness: fondness, now: now) }
        /// Whether it's something they've said isn't for them.
        func avoids(_ title: SeerrTitle) -> Bool { title.titleID.map(avoided.contains) ?? false || disliked.contains { $0.holds(title) == true } }
    }

    private func judge(_ asked: [(TitleID, Date?)], now: Date) -> Judge {
        let profile = profile(asked, now: now), interests = interests(profile)
        let known = interests.filter { [.theme, .studio, .person].contains($0.category.kind) }.map { (strength: $0.strength, titles: Set(collected($0.category).compactMap(\.titleID))) }
        return Judge(links: links, profile: profile, interests: interests, fondness: Taste.fondness(known), avoided: Set(choices.disliked.flatMap(collected).compactMap(\.titleID)), disliked: choices.disliked, now: now)
    }

    /// Whether a title can be recommended at all: with a cover, not there yet and not on its way.
    private func isNew(_ title: SeerrTitle, _ skip: Set<TitleID>, _ dismissed: Set<String>) -> Bool {
        guard let id = title.titleID, title.posterPath != nil, title.adult != true, !title.called.isEmpty, !Taste.isTaken(title) else { return false }
        return library[id] == nil && !skip.contains(id) && !dismissed.contains(Item.listedID(id.kind, id.id))
    }

    /// The rows that everything starts with, with titles that aren't in the library, each only once.
    /// - Parameters:
    ///   - asked: what they've requested themselves.
    ///   - skip: what anyone has requested, which needs no recommending.
    func rows(asked: [(TitleID, Date?)], skip: Set<TitleID>, dismissed: Set<String>, now: Date = .now) async -> [TitleRow] {
        await read()
        guard !pool.lists.isEmpty, !isStarting else { return [] }
        let judge = judge(asked, now: now), links = judge.links, today = dayString(now), day = Taste.day(now)
        var used = Set<TitleID>()
        func isNew(_ title: SeerrTitle) -> Bool { self.isNew(title, skip, dismissed) && !(title.titleID.map(used.contains) ?? true) }
        func isOut(_ title: SeerrTitle) -> Bool { title.date.map { $0 <= today } ?? false }
        func row(_ category: Category, _ titles: [SeerrTitle], atLeast fewest: Int = 5, _ most: Int = 24) -> TitleRow? {
            let titles = Array(titles.prefix(most))
            guard titles.count >= fewest else { return nil }
            used.formUnion(titles.compactMap(\.titleID))
            return TitleRow(title: category.name, items: titles.compactMap { Item($0) }, category: category)
        }

        // The other parts of what's there already, the series that was watched last first.
        let missing = row(.missing, missing().filter { isNew($0) && isOut($0) }, atLeast: 1)

        let ranked = judge.scored(pool.titles.values.filter { isNew($0) && isOut($0) && ($0.voteCount ?? 0) >= 40 && !judge.avoids($0) })
        let you = row(.forYou, Taste.forYou(ranked))

        // The last thing they watched, and two from the days before that change from day to day.
        var because: [TitleRow] = [], featured: [Item] = []
        let recent = Array(watched.filter { lastWatched($0) != nil }.prefix(9)), turns = recent.dropFirst().sorted { Taste.chance($0.id, day) > Taste.chance($1.id, day) }
        for item in recent.prefix(1) + turns where because.count < 3 {
            guard let id = item.titleID, !featured.contains(where: { Taste.isSameSeries($0, item) }) else { continue }
            let titles = (links[id] ?? []).compactMap { pool.titles[$0] }
            let close = Taste.because(item, known: pool.titles[id], titles: titles).filter { isNew($0) && isOut($0) && Taste.quality($0) > 6 && !judge.avoids($0) }
            if let row = row(.because(item, id), Taste.oneOfEach(close), atLeast: 6) {
                featured.append(item)
                because.append(row)
            }
        }

        func best(_ titles: [SeerrTitle]) -> [SeerrTitle] { Taste.oneOfEach(judge.ranked(titles)) }
        let fresh = row(.new, best(listed("new/movie", "new/movie/2", "new/tv").filter { isNew($0) && isOut($0) }))
        let popular = row(.popular, listed("trending/1", "trending/2").filter { isNew($0) && isOut($0) })
        // Two of the things they like most. The rest come further down.
        var liked: [TitleRow] = []
        for interest in Taste.apart(judge.interests) where liked.count < 2 && interest.category.kind != .person {
            if let row = row(interest.category, best(collected(interest.category).filter { isNew($0) && isOut($0) }), atLeast: 8) { liked.append(row) }
        }
        let ahead = best(listed("coming/movie", "coming/movie/2", "coming/tv").filter { isNew($0) && !isOut($0) }).prefix(24)
        let coming = row(.coming, ahead.sorted { ($0.date ?? "") < ($1.date ?? "") })
        // The ones that are about what they watched stand between the others.
        return [[you], because.prefix(1).map(Optional.some), [fresh, liked.first], because.dropFirst().prefix(1).map(Optional.some), [popular, missing, liked.dropFirst().first], because.dropFirst(2).map(Optional.some), [coming]].flatMap { $0 }.compactMap { $0 }
    }

    /// The parts of what's in the library, the series that was watched last first.
    private func missing() -> [SeerrTitle] {
        var order: [String] = []
        for item in watched + shelf.items { if let set = item.providerIds?["TmdbCollection"], !order.contains(set) { order.append(set) } }
        return order.flatMap { listed("set/" + $0) }
    }

    /// What someone likes, the strongest first and each about something else than those before it.
    /// - Parameter shown: the ones that are on the screen already, which keep their pictures.
    func tastes(asked: [(TitleID, Date?)], shown: [TasteTile] = [], now: Date = .now) async -> [TasteTile] {
        await read()
        guard !isStarting else { return [] }
        let own = Dictionary(shown.compactMap { tile in tile.backdrop.map { (tile.category, $0) } }) { a, _ in a }
        var used = Set(shown.compactMap(\.backdrop))
        return Taste.apart(interests(profile(asked, now: now))).prefix(60).map { interest in
            // Every one has a picture of its own.
            let pictures = interest.titles.compactMap { facts[$0]?.backdrop } + collected(interest.category).compactMap(\.backdropPath)
            let backdrop = own[interest.category] ?? pictures.first { !used.contains($0) } ?? pictures.first
            if let backdrop { used.insert(backdrop) }
            return TasteTile(category: interest.category, about: Taste.names(interest.titles.compactMap { facts[$0]?.name }), backdrop: backdrop)
        }
    }

    // MARK: Without an end

    /// What rows come after the first ones, for as long as someone scrolls: what else they like, what else they watched, and then everything there is.
    func plan(asked: [(TitleID, Date?)], shown: Set<Category>, now: Date = .now) async -> [Category] {
        await read()
        let profile = profile(asked, now: now), day = Taste.day(now)
        var featured: [Item] = []
        let seen = watched.filter { item in
            guard let id = item.titleID, !(pool.lists["with" + id.path]?.titles.isEmpty ?? true), !featured.contains(where: { Taste.isSameSeries($0, item) }) else { return false }
            featured.append(item)
            return true
        }
        return Taste.plan(Taste.apart(interests(profile)), watched: seen.compactMap { item in item.titleID.map { Category.because(item, $0) } }, profile: profile, day: day).filter { !shown.contains($0) && !choices.disliked.contains($0) }
    }

    /// Titles as Seerr has just sent them, with whether there are any more after them.
    struct Batch: Sendable {
        var titles: [SeerrTitle] = []
        /// What Seerr has just said about titles, also those that were left out.
        var fresh: [SeerrTitle] = []
        var isLast = false
    }

    /// The beginning of a kind of titles, without what's there already.
    func row(_ category: Category, asked: [(TitleID, Date?)], skip: Set<TitleID>, dismissed: Set<String>, _ client: SeerrClient, now: Date = .now) async throws -> Batch {
        let today = dayString(now)
        var batch = try await page(1, of: category, asked: asked, skip: skip, dismissed: dismissed, client, now: now)
        let judge = judge(asked, now: now)
        batch.titles = Taste.oneOfEach(Array(batch.titles.filter { isNew($0, skip, dismissed) && $0.date.map { $0 <= today } ?? false && !judge.avoids($0) }.prefix(60)))
        return batch
    }

    /// One page of a kind of titles, in the order that suits someone best.
    /// - Parameter shows: whether it's only shows or only films that are wanted.
    func page(_ number: Int, of category: Category, shows: Bool? = nil, asked: [(TitleID, Date?)], skip: Set<TitleID>, dismissed: Set<String>, _ client: SeerrClient, now: Date = .now) async throws -> Batch {
        await read()
        func fits(_ title: SeerrTitle) -> Bool {
            guard let id = title.titleID, title.posterPath != nil, title.adult != true, !title.called.isEmpty, shows == nil || id.isShow == shows else { return false }
            return !dismissed.contains(Item.listedID(id.kind, id.id))
        }
        func pull(_ sources: [Category.Source], at page: Int) async throws -> Batch {
            try await withThrowingTaskGroup(of: (Int, [SeerrTitle]).self) { group in
                for (place, source) in sources.enumerated() where shows == nil || source.isShow == nil || source.isShow == shows {
                    group.addTask {
                        do { return (place, try await client.titles(source.path, source.query.merging(["page": "\(page)"]) { $1 })) }
                        // A list that ends has empty pages after that, but asking TMDB for more than five hundred of them is a mistake.
                        catch SeerrError.refused where page > 500 { return (place, []) }
                    }
                }
                var found: [Int: [SeerrTitle]] = [:]
                for try await (place, titles) in group { found[place] = titles }
                let all = found.sorted { $0.key < $1.key }.map(\.value)
                // One of each in turn, so that neither films nor shows are all at the end.
                let mixed = (0 ..< (all.map(\.count).max() ?? 0)).flatMap { place in all.compactMap { place < $0.count ? $0[place] : nil } }
                return Batch(titles: mixed.filter(fits), fresh: mixed, isLast: mixed.isEmpty)
            }
        }

        switch category.kind {
        case .missing: return Batch(titles: missing().filter { fits($0) && isNew($0, skip, dismissed) }, isLast: true)
        case .person:
            let work = try await client.work(of: Int(category.key) ?? 0).known
            return Batch(titles: work.filter(fits), fresh: work, isLast: true)
        case .because:
            let parts = category.key.split(separator: "/")
            guard parts.count == 2, let id = Int(parts[1]) else { return Batch(isLast: true) }
            let title = TitleID(isShow: parts[0] == "tv", id: id), item = library[title]
            func close(_ batch: Batch) -> Batch { var batch = batch; if let item { batch.titles = Taste.because(item, known: pool.titles[title], titles: batch.titles) }; return batch }
            // What goes with it comes to forty titles at most. After that it's whatever is about the same things.
            if number == 1 {
                var both = try await pull([Category.Source(isShow: title.isShow, path: title.path + "/recommendations")], at: 1)
                let more = try await pull([Category.Source(isShow: title.isShow, path: title.path + "/recommendations")], at: 2)
                both.titles += more.titles; both.fresh += more.fresh; both.isLast = false
                return close(both)
            }
            if facts[title] == nil { facts[title] = Facts(try await client.details(title), isShow: title.isShow) }
            let words = facts[title]?.words ?? [], genres = (facts[title]?.genres ?? []).prefix(2)
            let query = words.isEmpty ? ["genre": genres.map(String.init).joined(separator: ",")] : ["keywords": words.map(String.init).joined(separator: "|")]
            guard query.values.first?.isEmpty == false else { return Batch(isLast: true) }
            let same = Category.Source(isShow: title.isShow, path: title.isShow ? "/discover/tv" : "/discover/movies", query: query.merging(["sortBy": "vote_count.desc"]) { $1 })
            return close(try await pull([same], at: number - 1))
        case .forYou:
            let judge = judge(asked, now: now), today = dayString(now), size = 60, most = 8
            func suits(_ title: SeerrTitle) -> Bool { fits(title) && isNew(title, skip, dismissed) && !judge.avoids(title) && title.date.map { $0 <= today } ?? false }
            let known = judge.ranked(pool.titles.values.filter { suits($0) && ($0.voteCount ?? 0) >= 40 }), pages = min(most, (known.count + size - 1) / size)
            if number <= pages { return Batch(titles: Array(known.dropFirst((number - 1) * size).prefix(size))) }
            // What has been collected runs out, and what they like goes on.
            var likes = judge.interests.map(\.category).filter { $0.kind != .person }.prefix(6).flatMap { $0.sources(now: now) }
            if likes.isEmpty { likes = Category.popular.sources(now: now) + Category.genre(Genre.all[0]).sources(now: now) }
            var batch = try await pull(likes, at: number - pages)
            batch.titles = judge.ranked(once(batch.titles.filter(suits)))
            return batch
        case .new, .popular, .coming: return try await pull(category.sources(now: now), at: number)
        default:
            var batch = try await pull(category.sources(now: now), at: number)
            batch.titles = judge(asked, now: now).ranked(batch.titles)
            return batch
        }
    }

    private func once(_ titles: [SeerrTitle]) -> [SeerrTitle] { var seen = Set<TitleID>(); return titles.filter { $0.titleID.map { seen.insert($0).inserted } ?? false } }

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
