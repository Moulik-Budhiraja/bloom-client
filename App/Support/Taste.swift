import Foundation

/// Works out what someone would like next from what they've watched. Nothing here asks a server for anything, so all of it can be tested.
///
/// The numbers were settled by hiding every title that was already watched, one at a time, and seeing how far up it came back. These put
/// 66 of 78 back in the first thirty, where drawing from the same titles by chance would manage 20.
enum Taste {
    // MARK: Comparing titles

    /// The library with everything that's needed to compare its titles.
    struct Shelf: Sendable {
        let items: [Item]
        let places: [TitleID: Int]
        /// What each title is about, as the numbers of its features in order, with how much each counts.
        private let vectors: [[(feature: Int, weight: Double)]]

        init(_ all: [Item]) {
            let items = all.filter { $0.type == "Movie" || $0.type == "Series" }
            self.items = items
            places = Dictionary(items.enumerated().compactMap { index, item in item.titleID.map { ($0, index) } }) { a, _ in a }
            let features = items.map(Self.features)
            var counts: [String: Int] = [:]
            for list in features { for name in list.keys { counts[name, default: 0] += 1 } }
            // One that nothing else has says nothing about what's alike.
            let shared = counts.filter { $0.value > 1 }.keys.sorted(), numbers = Dictionary(uniqueKeysWithValues: shared.enumerated().map { ($1, $0) })
            vectors = features.map { list in
                let raw = list.compactMap { name, weight in numbers[name].map { (feature: $0, weight: weight * log(1 + Double(items.count) / Double(counts[name]!))) } }.sorted { $0.feature < $1.feature }
                let length = sqrt(raw.reduce(0) { $0 + $1.weight * $1.weight })
                return length > 0 ? raw.map { ($0.feature, $0.weight / length) } : []
            }
        }

        private static func features(_ item: Item) -> [String: Double] {
            var all: [String: Double] = [:]
            for genre in item.genres ?? [] { all["g:" + genre] = 1 }
            for tag in item.tags ?? [] { all["t:" + tag.lowercased()] = 1 }
            for studio in (item.studios ?? []).prefix(3) { if let name = studio.name { all["s:" + name] = 0.7 } }
            if let year = item.productionYear { all["y:\(year / 10)"] = 0.5 }
            return all
        }

        /// How much two titles have in common, from 0 to 1.
        func likeness(_ a: Int, _ b: Int) -> Double {
            let x = vectors[a], y = vectors[b]
            var i = 0, j = 0, sum = 0.0
            while i < x.count, j < y.count {
                if x[i].feature == y[j].feature { sum += x[i].weight * y[j].weight; i += 1; j += 1 } else if x[i].feature < y[j].feature { i += 1 } else { j += 1 }
            }
            return sum
        }
    }

    /// Watched, or far enough in to say that they wanted to see it.
    static func isWatched(_ item: Item) -> Bool {
        guard let data = item.userData else { return false }
        if data.played == true || (data.playCount ?? 0) > 1 || (data.playedPercentage ?? 0) > 30 { return true }
        return item.runtime > 0 && item.resumePosition / item.runtime > 0.3
    }

    /// When something was last watched, and how many times or how many episodes. It goes back only so far.
    struct Seen: Equatable, Sendable { var date = Date.distantPast; var count = 0 }

    /// What says something about someone's taste. One episode of a show can have been a try.
    static func isLiked(_ item: Item, _ seen: Seen? = nil) -> Bool { isWatched(item) || item.isFavorite || item.type == "Series" && max(seen?.count ?? 0, episodes(item)) > 2 }

    /// How many episodes of a show were watched. The server only says how many there are and how many are left.
    private static func episodes(_ item: Item) -> Int {
        guard let all = item.recursiveItemCount, let left = item.userData?.unplayedItemCount else { return 0 }
        return all - left
    }

    private static func isStarted(_ item: Item) -> Bool { item.isPlayed || (item.progress ?? 0) > 0 || (item.userData?.playCount ?? 0) > 1 || (item.userData?.playedPercentage ?? 0) > 0 }

    /// What a place in a list of recommendations is worth.
    static func worth(_ place: Int) -> Double { 1 / log2(Double(place) / 4 + 2) }

    /// The same for a whole day and different the next, from -1 to 1.
    static func chance(_ title: String, _ day: Int) -> Double {
        var hash: UInt64 = 0xCBF2_9CE4_8422_2325
        for byte in "\(day)/\(title)".utf8 { hash = (hash ^ UInt64(byte)) &* 0x100_0000_01B3 }
        hash ^= hash >> 33
        hash = hash &* 0xFF51_AFD7_ED55_8CCD
        hash ^= hash >> 33
        return Double(hash % 20_001) / 10_000 - 1
    }

    static func day(_ date: Date = .now) -> Int { Int((date.timeIntervalSince1970 + Double(TimeZone.current.secondsFromGMT(for: date))) / 86400) }

    // MARK: From the library

    /// The titles nobody has started, the likeliest first.
    /// - Parameters:
    ///   - links: what TMDB recommends with each title. Without any, titles are compared by what they're about.
    ///   - history: what was watched, by the ID of the film or show.
    static func suggestions(_ shelf: Shelf, links: [TitleID: [TitleID]], history: [String: Seen] = [:], day: Int = day(), limit: Int = 48) -> [Item] {
        let watched = shelf.items.indices.filter { isLiked(shelf.items[$0], history[shelf.items[$0].id]) }
        var known = [Double](repeating: 0, count: shelf.items.count)
        for list in links.values { for id in list { if let place = shelf.places[id] { known[place] += 1 } } }
        // One that's recommended with everything says less.
        let fame = known.map { sqrt(max(1, $0)) }
        var linked = [Double](repeating: 0, count: shelf.items.count)
        let counts = Set(watched)
        for (index, item) in shelf.items.enumerated() {
            guard let id = item.titleID, let list = links[id] else { continue }
            for (place, other) in list.enumerated() {
                guard let target = shelf.places[other], target != index else { continue }
                if counts.contains(index) { linked[target] += worth(place) / fame[target] }
                if counts.contains(target) { linked[index] += worth(place) / fame[target] }
            }
        }
        func isOld(_ item: Item) -> Bool { isWatched(item) || isStarted(item) || history[item.id] != nil }
        // A film can be there twice, and then it has only been watched in one of the places.
        let old = Set(shelf.items.filter(isOld).compactMap(\.titleID))
        let ranked = shelf.items.indices.filter { !isOld(shelf.items[$0]) && !(shelf.items[$0].titleID.map(old.contains) ?? false) }.map { index -> (index: Int, score: Double) in
            let closest = watched.map { shelf.likeness(index, $0) }.sorted(by: >).prefix(6)
            let content = closest.isEmpty ? 0 : closest.reduce(0, +) / Double(closest.count), item = shelf.items[index]
            let score = 0.6 * log1p(linked[index]) + 5 * content + 0.08 * ((item.communityRating ?? 6.5) - 6.5)
            return (index, score + 0.05 * chance(item.id, day))
        }.sorted { ($0.score, $1.index) > ($1.score, $0.index) }.map { shelf.items[$0.index] }
        // Nobody looks for something to watch and wants three minutes of it, so the shorts that come with a film are last.
        let all = once(ranked), short = all.filter(isShort)
        return Array((inOrder(all.filter { !isShort($0) }) + short).prefix(limit))
    }

    private static func isShort(_ item: Item) -> Bool { item.type == "Movie" && item.runtime > 0 && item.runtime < 35 * 60 }

    /// A film can be in two libraries, such as one for 4K.
    private static func once(_ items: [Item]) -> [Item] {
        var seen = Set<TitleID>()
        return items.filter { $0.titleID.map { seen.insert($0).inserted } ?? true }
    }

    /// Of films that belong together only the first one that hasn't been seen, in the best place that any of them had. The others come last.
    static func inOrder(_ items: [Item]) -> [Item] {
        let sets = Dictionary(grouping: items.filter { $0.providerIds?["TmdbCollection"] != nil }) { $0.providerIds!["TmdbCollection"]! }.mapValues { $0.sorted { ($0.premiereDate ?? "9") < ($1.premiereDate ?? "9") } }
        var seen = Set<String>(), first: [Item] = [], later: [Item] = []
        for item in items {
            guard let set = item.providerIds?["TmdbCollection"], let parts = sets[set] else { first.append(item); continue }
            if seen.insert(set).inserted { first.append(parts[0]); later += parts.dropFirst() }
        }
        return first + later
    }

    /// Titles in the library that are about the same things, for when Seerr can't be asked.
    static func alike(_ item: Item, in shelf: Shelf, limit: Int = 20) -> [Item] {
        guard let own = shelf.items.firstIndex(where: { $0.id == item.id || $0.titleID != nil && $0.titleID == item.titleID }) else { return [] }
        let title = shelf.items[own].titleID
        let ranked = shelf.items.indices.filter { $0 != own && (title == nil || shelf.items[$0].titleID != title) }.map { index in (index: index, score: shelf.likeness(own, index) + 0.02 * ((shelf.items[index].communityRating ?? 6.5) - 6.5)) }
        return Array(once(ranked.filter { $0.score > 0.06 }.sorted { ($0.score, $1.index) > ($1.score, $0.index) }.map { shelf.items[$0.index] }).prefix(limit))
    }

    // MARK: What isn't in the library

    /// Jellyfin's names for the genres, by TMDB's numbers. Films and shows have different ones for some of the same things.
    static let genres: [Int: String] = [
        28: "Action", 12: "Adventure", 16: "Animation", 35: "Comedy", 80: "Crime", 99: "Documentary", 18: "Drama", 10751: "Family", 14: "Fantasy", 36: "History", 27: "Horror", 10402: "Music",
        9648: "Mystery", 10749: "Romance", 878: "Science Fiction", 53: "Thriller", 10752: "War", 37: "Western", 10770: "TV Movie",
        10759: "Action & Adventure", 10762: "Kids", 10763: "News", 10764: "Reality", 10765: "Sci-Fi & Fantasy", 10766: "Soap", 10767: "Talk", 10768: "War & Politics",
    ]
    static let genreNumbers = Dictionary(genres.map { ($1.lowercased(), $0) }) { a, _ in a }

    /// How good a title is, with few votes counting for little.
    static func quality(_ title: SeerrTitle) -> Double { quality(title.voteAverage, votes: title.voteCount) }
    static func quality(_ rating: Double?, votes: Int?) -> Double { let votes = Double(votes ?? 0); return ((rating ?? 0) * votes + 6.3 * 300) / (votes + 300) }

    /// What someone likes, summed up from titles that count for more the more recent they are.
    struct Profile: Sendable {
        struct Liked: Sendable { var id: TitleID; var name: String; var weight: Double; var genres: [Int]; var language: String? }

        let liked: [Liked]
        let genres: [Int: Double]
        let languages: [String: Double]
        let shows: Double

        init(_ liked: [Liked]) {
            self.liked = liked
            let total = max(0.001, liked.reduce(0) { $0 + $1.weight })
            var genres: [Int: Double] = [:], languages: [String: Double] = [:], shows = 0.0
            for title in liked {
                for genre in title.genres { genres[genre, default: 0] += title.weight / Double(title.genres.count) / total }
                languages[title.language ?? "en", default: 0] += title.weight / total
                if title.id.isShow { shows += title.weight / total }
            }
            self.genres = genres
            self.languages = languages
            self.shows = shows
        }

        /// Something from yesterday says a good deal more than something from last year.
        static func weight(_ date: Date?, now: Date = .now) -> Double {
            guard let date else { return 0.4 }
            return 0.4 + 0.6 * pow(0.5, max(0, now.timeIntervalSince(date)) / 86400 / 30)
        }
    }

    /// Puts titles that aren't in the library in the order someone would most likely ask for them.
    static func ranked(_ pool: [SeerrTitle], links: [TitleID: [TitleID]], profile: Profile, now: Date = .now) -> [(title: SeerrTitle, score: Double)] {
        var linked: [TitleID: Double] = [:]
        for title in profile.liked { for (place, id) in (links[title.id] ?? []).enumerated() { linked[id, default: 0] += title.weight * worth(place) } }
        // A genre counts for how much more of it there is than in what's offered.
        var usual: [Int: Double] = [:], total = 0.0
        for title in pool { if let genres = title.genreIds, !genres.isEmpty { total += 1; for genre in genres { usual[genre, default: 0] += 1 / Double(genres.count) } } }
        let year = Calendar.current.component(.year, from: now), day = day(now)
        return pool.map { title in
            let id = title.titleID ?? TitleID(isShow: false, id: title.id)
            var score = log1p(linked[id] ?? 0) + log10(1 + Double(title.voteCount ?? 0)) + 0.5 * (quality(title) - 6.3)
            if let genres = title.genreIds, !genres.isEmpty {
                score += 0.35 * genres.reduce(0) { $0 + log(((profile.genres[$1] ?? 0) + 0.01) / ((usual[$1] ?? 0) / max(1, total) + 0.01)) } / Double(genres.count)
            }
            if (title.year ?? 0) >= year - 1 { score += 0.6 * min(3, log1p((title.popularity ?? 0) / 10)) }
            score += 0.3 * log((profile.languages[title.originalLanguage ?? "en"] ?? 0) + 0.02)
            if id.isShow { score += 0.2 * log(profile.shows + 0.03) }
            return (title, score + 0.12 * chance("\(id.path)", day))
        }.sorted { ($0.score, $1.title.id) > ($1.score, $0.title.id) }
    }

    /// Words that say nothing about which series a title is from.
    private static let small: Set<Substring> = ["a", "an", "the", "of", "and", "in", "on", "to", "for", "with", "my", "is"]

    private static let numerals: Set<Substring> = ["1", "2", "3", "4", "5", "6", "7", "8", "9", "i", "ii", "iii", "iv", "v", "vi", "vii", "viii", "ix"]

    /// Whether two titles are parts of one thing, going by their names alone: the same words before a colon or a number, one that starts with all of the other, or the same name before an "and", such as Harry Potter's.
    static func isSameSeries(_ a: String, _ b: String) -> Bool {
        func stem(_ name: String) -> String {
            let end = [":", "–", " - "].compactMap { name.range(of: $0)?.lowerBound }.min() ?? name.endIndex
            return name[..<end].trimmingCharacters(in: .whitespaces)
        }
        // Toy Story 2 and 3, or The Godfather Part II and III.
        func unnumbered(_ name: String) -> String {
            var words = name.split(separator: " ")
            guard words.count > 1, let last = words.last, numerals.contains(last) else { return name }
            words.removeLast()
            if words.count > 1, let last = words.last, ["part", "vol.", "vol", "volume", "chapter"].contains(last) { words.removeLast() }
            return words.joined(separator: " ").trimmingCharacters(in: [","])
        }
        let a = a.lowercased(), b = b.lowercased(), first = stem(a), second = stem(b)
        if first == second { return true }
        let name = unnumbered(first)
        if name.count > 3, name == unnumbered(second) { return true }
        let shared = zip(a.split(separator: " "), b.split(separator: " ")).prefix { $0 == $1 }.map(\.0)
        if let end = shared.firstIndex(where: { $0 == "and" || $0 == "&" }) {
            let name = shared[..<end].filter { !small.contains($0) }
            if name.count > 1, name.reduce(0, { $0 + $1.count }) > 7 { return true }
        }
        let (short, long) = a.count < b.count ? (a, b) : (b, a)
        guard short.count > 3, long.hasPrefix(short) else { return false }
        return long.dropFirst(short.count).first.map { !$0.isLetter && !$0.isNumber } ?? true
    }

    /// One title of each series, so that a row isn't full of the same thing.
    static func oneOfEach(_ titles: [SeerrTitle]) -> [SeerrTitle] {
        var kept: [SeerrTitle] = []
        for title in titles where !kept.contains(where: { isSameSeries($0.called, title.called) }) { kept.append(title) }
        return kept
    }

    /// Whether someone has asked for it, it's there already, or nobody may have it. 7 has been deleted and can be asked for again.
    static func isTaken(_ title: SeerrTitle) -> Bool { (2 ... 6).contains(title.mediaInfo?.status ?? 1) }

    // MARK: More like a title

    /// What Seerr says around a title.
    struct Surroundings: Sendable {
        struct Subject: Sendable { var name: String; var total: Int; var titles: [SeerrTitle] }
        var title: TitleID
        var details: SeerrDetails
        /// For each thing it's about, the best known titles that are about it too.
        var subjects: [Subject]
        var recommended: [SeerrTitle]
        /// The other films of its series.
        var parts: [SeerrTitle]
    }

    /// Titles that are most like one, from the library and from everywhere else. What's in the library is judged by the same subjects, because Jellyfin has TMDB's as tags.
    static func related(_ around: Surroundings, library: [TitleID: Item], dismissed: Set<String> = [], limit: Int = 20) -> [Item] {
        let details = around.details, isShow = around.title.isShow
        let own = Set((details.genres ?? []).compactMap(\.id)), language = details.originalLanguage
        let year = Int((details.releaseDate ?? details.firstAirDate ?? "").prefix(4)) ?? 0, name = details.title ?? details.name ?? ""
        // What few titles are about says more than what thousands are.
        let top = isShow ? 6000.0 : 12000
        let weights = Dictionary(around.subjects.map { ($0.name.lowercased(), max(0, log(top / Double(max(20, $0.total))))) }) { max($0, $1) }
        let most = max(0.001, weights.values.reduce(0, +))
        var shares: [TitleID: Double] = [:], found: [TitleID: SeerrTitle] = [:], places: [TitleID: Int] = [:]
        for subject in around.subjects { for title in subject.titles { if let id = title.titleID { shares[id, default: 0] += weights[subject.name.lowercased()] ?? 0; found[id] = title } } }
        for (place, title) in around.recommended.enumerated() { if let id = title.titleID { found[id] = title; places[id] = places[id] ?? place } }
        for title in around.parts { if let id = title.titleID { found[id] = title } }
        let series = Set(around.parts.compactMap(\.titleID))

        struct Pick { var item: Item; var score: Double; let quality: Double; let isOwned: Bool; let isPart: Bool }
        var picks: [Pick] = []
        for id in Set(found.keys).union(library.keys.filter { $0.isShow == isShow }) where id != around.title && id.isShow == isShow {
            let title = found[id], item = library[id]
            var share = shares[id] ?? 0
            if let item {
                let tags = Set((item.tags ?? []).map { $0.lowercased() })
                // One with dozens of tags has something in common with everything.
                share = tags.reduce(0) { $0 + (weights[$1] ?? 0) } * min(1, pow(14 / Double(max(14, tags.count)), 0.7))
            }
            let genres: Set<Int>, votes: Double, good: Double, when: Int, speaks: String?
            if let title {
                genres = Set(title.genreIds ?? []); votes = Double(title.voteCount ?? 0); good = quality(title); when = title.year ?? 0; speaks = title.originalLanguage
            } else if let item {
                genres = Set((item.genres ?? []).compactMap { genreNumbers[$0.lowercased()] }); votes = 8000; good = quality(item.communityRating ?? 6.3, votes: 2000); when = item.productionYear ?? year; speaks = item.originalLanguage ?? language
            } else { continue }
            let common = own.isEmpty && genres.isEmpty ? 0 : Double(own.intersection(genres).count) / Double(own.union(genres).count)
            if title == nil, share == 0, common < 0.5 { continue }
            // 6 is one that nobody may ask for.
            if item == nil, title?.posterPath == nil || title?.adult == true || title?.mediaInfo?.status == 6 || dismissed.contains(Item.listedID(id.kind, id.id)) { continue }
            var score = 2.2 * sqrt(min(1, share / most)) + common
            if let place = places[id] { score += 1 / (1 + Double(place) / 10) }
            score += 0.3 * min(1.5, log10(1 + votes) - 2.5) + 0.25 * (good - 6.3) - 0.012 * Double(min(40, abs(when - year)))
            if series.contains(id) { score += 1.2 }
            if speaks != language { score -= 0.3 }
            guard let shown = item ?? title.flatMap({ Item($0) }) else { continue }
            picks.append(Pick(item: shown, score: score, quality: 0.25 * (good - 6.3), isOwned: item != nil, isPart: series.contains(id)))
        }
        picks.sort { ($0.score, $1.item.id) > ($1.score, $0.item.id) }

        // What comes far down isn't shown anyway, and in a library of thousands comparing all the names would take seconds.
        picks = Array(picks.filter(\.isOwned).prefix(150) + picks.filter { !$0.isOwned }.prefix(150)).sorted { ($0.score, $1.item.id) > ($1.score, $0.item.id) }

        // One of every series but its own, and the better one if it's nearly as close.
        var kept: [Pick] = []
        for pick in picks {
            if !pick.isPart, !isSameSeries(pick.item.title, name), let place = kept.firstIndex(where: { !$0.isPart && isSameSeries($0.item.title, pick.item.title) }) {
                if pick.score > kept[place].score - 0.5, pick.quality > kept[place].quality + 0.02 { var better = pick; better.score = kept[place].score; kept[place] = better }
            } else { kept.append(pick) }
        }

        // Some of both, as long as they fit.
        var here = kept.filter(\.isOwned)[...], elsewhere = kept.filter { !$0.isOwned }[...], mix: [Pick] = []
        let best = kept.first?.score ?? 0
        while mix.count < limit, let next = [here.first, elsewhere.first].compactMap({ $0 }).max(by: { $0.score < $1.score }) {
            var isOwned = next.isOwned
            let last = mix.suffix(3)
            if last.count == 3, last.allSatisfy({ !$0.isOwned }), let other = here.first, other.score >= 0.45 * best { isOwned = true }
            if last.count == 3, last.allSatisfy(\.isOwned), let other = elsewhere.first, other.score >= 0.45 * best { isOwned = false }
            mix.append(isOwned ? here.removeFirst() : elsewhere.removeFirst())
        }
        return mix.map(\.item)
    }
}
