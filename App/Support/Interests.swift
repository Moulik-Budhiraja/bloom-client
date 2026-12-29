import Foundation

/// What a title is about and who made it, which lists don't say. It hardly ever changes.
struct Facts: Codable, Equatable, Sendable {
    struct Name: Codable, Equatable, Sendable { var id: Int; var name: String; var picture: String? }

    var name = ""
    /// TMDB's numbers for its subjects, only those that are part of a theme.
    var words: [Int] = []
    var genres: [Int] = []
    var makers: [Name] = []
    /// The leads.
    var cast: [Name] = []
    var studios: [Int] = []
    var language: String?
    var year: Int?
    /// The series it's part of.
    var set: Int?
    var backdrop: String?
    /// When it was fetched.
    var date = Date.now

    init() {}

    init(_ details: SeerrDetails, isShow: Bool) {
        name = details.title ?? details.name ?? ""
        words = (details.keywords ?? []).compactMap(\.id).filter { Subject.byWord[$0] != nil }
        genres = (details.genres ?? []).compactMap(\.id)
        let made = isShow ? (details.createdBy ?? []).compactMap { maker in maker.id.map { Name(id: $0, name: maker.name ?? "", picture: maker.profilePath ?? maker.profile_path) } }
            : (details.credits?.crew ?? []).filter { $0.job == "Director" }.compactMap { maker in maker.id.map { Name(id: $0, name: maker.name ?? "", picture: maker.profilePath) } }
        makers = made.filter { !$0.name.isEmpty }
        cast = (details.credits?.cast ?? []).prefix(4).compactMap { part in part.id.map { Name(id: $0, name: part.name ?? "", picture: part.profilePath) } }.filter { !$0.name.isEmpty }
        studios = (details.productionCompanies ?? []).compactMap(\.id).filter { Studio.named[$0] != nil }
        language = details.originalLanguage
        year = Int((details.releaseDate ?? details.firstAirDate ?? "").prefix(4))
        set = details.collection?.id
        backdrop = details.backdropPath
    }

    var themes: Set<String> { Set(words.flatMap { Subject.byWord[$0] ?? [] }) }
}

/// Something someone likes, and what they watched that says so.
struct Interest: Sendable {
    var category: Category
    /// How much more of it they watch than there is, from 0 on.
    var strength: Double
    /// How many separate things say so. The parts of a series are one.
    var count: Int
    /// The ones that say most, first.
    var titles: [TitleID]
    /// What each of them is worth, for telling how much two interests are the same one.
    var weights: [TitleID: Double]
}

/// An interest the way it's shown: over a picture, with what it's based on.
struct TasteTile: Codable, Equatable, Identifiable, Sendable {
    var category: Category
    var about: String
    var backdrop: String?
    var id: String { category.id }
}

extension Taste {
    /// Finds what someone watches more of than there is. What's rare and comes up again and again says most: a few heists say more than a few comedies.
    static func interests(_ liked: [Profile.Liked], facts: [TitleID: Facts], choices: Choices = Choices()) -> [Interest] {
        // Twenty films of one series are only somewhat more than one.
        func strength(_ titles: [(id: TitleID, weight: Double)]) -> (sum: Double, count: Int) {
            var sets: [Int: (best: Double, sum: Double)] = [:], sum = 0.0, count = 0
            for title in titles {
                guard let set = facts[title.id]?.set else { sum += title.weight; count += 1; continue }
                let known = sets[set] ?? (0, 0)
                sets[set] = (max(known.best, title.weight), known.sum + title.weight)
            }
            for set in sets.values { sum += set.best + 0.35 * (set.sum - set.best) }
            return (sum, count + sets.count)
        }
        let known = liked.filter { facts[$0.id].map { !$0.name.isEmpty } ?? false }.map { (id: $0.id, weight: $0.weight) }
        let total = strength(known).sum
        guard total > 0 || !choices.liked.isEmpty else { return [] }

        var titles: [Category: [(id: TitleID, weight: Double)]] = [:], shares: [Category: Double] = [:], least: [Category: Int] = [:]
        for title in known {
            guard let facts = facts[title.id] else { continue }
            var own: [Category: (share: Double, least: Int)] = [:]
            for name in facts.themes where !Subject.unsaid.contains(name) { if let theme = Subject.named[name] { own[.subject(theme)] = (theme.share, 2) } }
            for genre in Genre.all where facts.genres.contains(where: { $0 == (title.id.isShow ? genre.show : genre.film) }) { own[.genre(genre)] = (genre.share, 3) }
            for studio in facts.studios { if let studio = Studio.named[studio] { own[.studio(studio)] = (0.01, 2) } }
            // Whoever directs decides what a film is like. An actor has to come up more often.
            for name in facts.makers { own[.person(name.id, name.name, name.picture)] = (0.001, 2) }
            for name in facts.cast { let person = Category.person(name.id, name.name, name.picture); if own[person] == nil { own[person] = (0.001, 3) } }
            if let year = facts.year, let share = decades[year / 10 * 10] { own[.decade(year / 10 * 10)] = (share, 3) }
            if let code = facts.language, code != "en", let language = Category.language(code) { own[language] = (languages[code] ?? 0.001, 3) }
            for (category, rule) in own {
                titles[category, default: []].append(title)
                shares[category] = rule.share
                least[category] = min(least[category] ?? 9, rule.least)
            }
        }
        var all = titles.compactMap { category, titles -> Interest? in
            let (sum, count) = strength(titles), share = sum / total, likes = choices.likes(category)
            guard likes != false, count >= least[category]! || likes == true else { return nil }
            let value = sqrt(share) * max(0, log((share + 0.004) / (shares[category]! + 0.004)))
            guard value > 0.02 || likes == true else { return nil }
            let ordered = titles.sorted { ($0.weight, $1.id.id) > ($1.weight, $0.id.id) }
            return Interest(category: category, strength: value, count: count, titles: ordered.map(\.id), weights: Dictionary(ordered.map { ($0.id, $0.weight) }) { a, _ in a })
        }
        // What someone says they like goes above what they only watched, and counts before they've watched any of it.
        let most = all.map(\.strength).max().flatMap { $0 > 0.02 ? $0 : nil } ?? 0.8
        for place in all.indices where choices.likes(all[place].category) == true { all[place].strength = max(all[place].strength, 0.6 * most) + 0.45 * most }
        for category in choices.liked where !all.contains(where: { $0.category == category }) { all.append(Interest(category: category, strength: 1.05 * most, count: 0, titles: [], weights: [:])) }
        return all.sorted { ($0.strength, $1.category.id) > ($1.strength, $0.category.id) }
    }

    /// How many of a thousand well-known titles are in a language or from a decade.
    private static let languages: [String: Double] = ["ja": 0.064, "ko": 0.024, "es": 0.040, "fr": 0.053, "hi": 0.005, "cn": 0.004, "it": 0.027, "zh": 0.007, "de": 0.011, "sv": 0.004, "da": 0.003, "no": 0.003, "ru": 0.005, "pt": 0.004, "tr": 0.003, "pl": 0.002]
    private static let decades: [Int: Double] = [1920: 0.002, 1930: 0.004, 1940: 0.006, 1950: 0.012, 1960: 0.020, 1970: 0.030, 1980: 0.058, 1990: 0.098, 2000: 0.191, 2010: 0.355, 2020: 0.222]

    /// The ones worth showing, each about something else than those before it. Superheroes, mutants and secret identities can be the same twenty films.
    static func apart(_ interests: [Interest]) -> [Interest] {
        var rest = interests, chosen: [Interest] = []
        func alike(_ a: Interest, _ b: Interest) -> Double {
            let whole = a.weights.values.reduce(0, +)
            return whole > 0 ? a.weights.reduce(0) { $0 + (b.weights[$1.key] == nil ? 0 : $1.value) } / whole : 0
        }
        var covered = [Double](repeating: 0, count: rest.count)
        while !rest.isEmpty {
            let place = rest.indices.max { rest[$0].strength * (1 - 0.85 * covered[$0]) < rest[$1].strength * (1 - 0.85 * covered[$1]) }!
            let pick = rest.remove(at: place)
            covered.remove(at: place)
            chosen.append(pick)
            // A studio's films are never about only one thing, so what they're like and who made them stand side by side.
            for index in rest.indices where rest[index].category.kind == pick.category.kind || rest[index].category.kind == .theme { covered[index] = max(covered[index], alike(rest[index], pick)) }
        }
        return chosen
    }

    /// How much of what someone likes there is in each title, going by the lists it's in.
    static func fondness(_ interests: [(strength: Double, titles: Set<TitleID>)]) -> [TitleID: Double] {
        var found: [TitleID: [Double]] = [:]
        for interest in interests { for title in interest.titles { found[title, default: []].append(interest.strength) } }
        // Having everything at once isn't worth as much as having each of it.
        return found.mapValues { $0.sorted(by: >).enumerated().reduce(0) { $0 + $1.element * pow(0.6, Double($1.offset)) } }
    }

    /// Two or three things they watched, by names short enough for one line, and only one of each series.
    static func names(_ titles: [String], most: Int = 3) -> String {
        var short: [String] = []
        for title in titles {
            let end = [":", " – ", " - ", " & "].compactMap { title.range(of: $0)?.lowerBound }.min() ?? title.endIndex
            let name = title[..<end].trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty, !short.contains(where: { isSameSeries($0, name) }) else { continue }
            short.append(name)
            if short.count == most { break }
        }
        return short.formatted(.list(type: .and).locale(Locale(identifier: "en_GB")))
    }
}

extension Taste {
    /// The order of the rows someone comes to when they keep scrolling. What they like and what they watched come first, and after that everything else there is, in another order every day.
    static func plan(_ interests: [Interest], watched: [Category], profile: Profile, day: Int) -> [Category] {
        var result: [Category] = []
        func add(_ category: Category?) { if let category, !result.contains(category) { result.append(category) } }
        var liked = interests.map(\.category)[...], seen = watched.sorted { chance($0.id, day) > chance($1.id, day) }[...]
        while !liked.isEmpty || !seen.isEmpty { add(liked.popFirst()); add(liked.popFirst()); add(seen.popFirst()) }

        // The rest suits them more or less, going by the genres.
        func fit(_ genre: Genre) -> Double { [genre.film, genre.show].compactMap { $0.flatMap { profile.genres[$0] } }.reduce(0, +) }
        func shuffled(_ all: [(category: Category, fit: Double)]) -> [Category] { all.sorted { $0.fit + 0.35 * chance($0.category.id, day) > $1.fit + 0.35 * chance($1.category.id, day) }.map(\.category) }
        let mixed = Genre.all.filter { !["Kids", "Reality", "Documentaries", "Music", "Family"].contains($0.name) }
        var themes = shuffled(Subject.all.map { (.subject($0), 0) })[...], genres = shuffled(Genre.all.map { (.genre($0), fit($0)) })[...]
        var mixes = shuffled(mixed.flatMap { genre in stride(from: 1960, through: 2020, by: 10).map { (.mix(genre, $0), fit(genre)) } })[...]
        var others = shuffled(stride(from: 1950, through: 2020, by: 10).map { (.decade($0), 0) } + ["ja", "ko", "fr", "hi", "es", "it", "de", "sv", "da", "zh"].compactMap { Category.language($0).map { ($0, 0) } })[...]
        while !themes.isEmpty || !genres.isEmpty || !mixes.isEmpty || !others.isEmpty {
            add(themes.popFirst()); add(genres.popFirst()); add(themes.popFirst()); add(mixes.popFirst()); add(themes.popFirst()); add(others.popFirst())
        }
        return result
    }
}
