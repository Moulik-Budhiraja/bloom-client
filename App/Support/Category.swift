import Foundation

/// One kind of film and show that a row starts with and a page goes on with, such as what someone may like, a subject or the work of a director.
struct Category: Codable, Hashable, Identifiable, Sendable {
    enum Kind: String, Codable, Sendable {
        case forYou, new, popular, coming, missing, because
        /// What someone can have a taste for.
        case theme, genre, studio, person, decade, language
        /// A genre in one decade.
        case mix
    }

    let kind: Kind
    /// Which one of its kind: a title, a person's or a studio's number at TMDB, a year, or a name.
    var key = ""
    let name: String
    /// A person's portrait.
    var picture: String?

    var id: String { "\(kind.rawValue)/\(key)" }
    static func == (a: Self, b: Self) -> Bool { a.kind == b.kind && a.key == b.key }
    func hash(into hasher: inout Hasher) { hasher.combine(kind); hasher.combine(key) }

    static let forYou = Category(kind: .forYou, name: "For you")
    static let new = Category(kind: .new, name: "New")
    static let popular = Category(kind: .popular, name: "Popular")
    static let coming = Category(kind: .coming, name: "Coming soon")
    static let missing = Category(kind: .missing, name: "Missing from your collections")

    static func because(_ item: Item, _ title: TitleID) -> Category { Category(kind: .because, key: title.path, name: "Because you watched \(item.title)") }
    static func subject(_ subject: Subject) -> Category { Category(kind: .theme, key: subject.name, name: subject.name) }
    static func genre(_ genre: Genre) -> Category { Category(kind: .genre, key: genre.name, name: genre.name) }
    static func studio(_ studio: Studio) -> Category { Category(kind: .studio, key: "\(studio.id)", name: studio.name) }
    static func person(_ id: Int, _ name: String, _ picture: String?) -> Category { Category(kind: .person, key: "\(id)", name: name, picture: picture) }
    static func decade(_ year: Int) -> Category { Category(kind: .decade, key: "\(year)", name: "\(year)s") }
    static func language(_ code: String) -> Category? {
        // TMDB has a code of its own for Cantonese.
        Locale(identifier: "en").localizedString(forLanguageCode: code == "cn" ? "yue" : code).map { Category(kind: .language, key: code, name: "In \($0)") }
    }
    static func mix(_ genre: Genre, _ year: Int) -> Category { Category(kind: .mix, key: "\(genre.name)/\(year)", name: "\(year)s \(genre.name.lowercased())") }

    /// Whether someone can like or dislike it. The others are lists of all sorts of things.
    var isTaste: Bool { switch kind { case .theme, .genre, .studio, .person, .decade, .language: true; default: false } }
    /// Whether there are both films and shows in it to choose from.
    var hasBoth: Bool {
        switch kind {
        case .because: false
        case .person, .studio, .missing: false
        case .genre, .mix: Genre.named[String(key.prefix { $0 != "/" })].map { $0.film != nil && $0.show != nil } ?? false
        default: true
        }
    }
    /// Whether what's in the library already has a place in it. What's meant to be new to someone hasn't.
    var hasOwned: Bool { switch kind { case .forYou, .missing: false; default: true } }

    // MARK: Where it comes from

    /// A list at Seerr that has a page after page of titles.
    struct Source: Hashable, Sendable {
        var isShow: Bool?
        var path: String
        var query: [String: String] = [:]
    }

    /// The lists it's made of, films and shows apart. Nothing for those that aren't lists at Seerr.
    func sources(now: Date = .now) -> [Source] {
        func date(_ days: Double) -> String { dayString(now.addingTimeInterval(days * 86400)) }
        func both(films: [String: String]?, shows: [String: String]?, sort: String = "vote_count.desc") -> [Source] {
            [films.map { Source(isShow: false, path: "/discover/movies", query: $0.merging(["sortBy": sort]) { $1 }) }, shows.map { Source(isShow: true, path: "/discover/tv", query: $0.merging(["sortBy": sort]) { $1 }) }].compactMap { $0 }
        }
        func years(_ year: Int) -> (films: [String: String], shows: [String: String]) {
            let first = "\(year)-01-01", last = "\(year + 9)-12-31"
            return (["primaryReleaseDateGte": first, "primaryReleaseDateLte": last], ["firstAirDateGte": first, "firstAirDateLte": last])
        }
        switch kind {
        case .forYou, .missing, .because, .person: return []
        case .popular: return [Source(path: "/discover/trending")]
        case .new:
            return both(films: ["primaryReleaseDateGte": date(-150), "primaryReleaseDateLte": date(0), "voteCountGte": "20"], shows: ["firstAirDateGte": date(-150), "firstAirDateLte": date(0), "voteCountGte": "20"], sort: "popularity.desc")
        case .coming: return [Source(isShow: false, path: "/discover/movies/upcoming"), Source(isShow: true, path: "/discover/tv/upcoming")]
        case .theme:
            guard let theme = Subject.named[key] else { return [] }
            let words = ["keywords": theme.words.map(String.init).joined(separator: "|")]
            return both(films: words, shows: words)
        case .genre: return Genre.named[key].map { genre in both(films: genre.film.map { ["genre": "\($0)"] }, shows: genre.show.map { ["genre": "\($0)"] }) } ?? []
        case .studio: return both(films: ["studio": key], shows: nil)
        case .language: return both(films: ["language": key], shows: ["language": key])
        case .decade:
            guard let year = Int(key) else { return [] }
            let years = years(year)
            return both(films: years.films, shows: years.shows)
        case .mix:
            let parts = key.split(separator: "/")
            guard parts.count == 2, let genre = Genre.named[String(parts[0])], let year = Int(parts[1]) else { return [] }
            let years = years(year)
            return both(films: genre.film.map { years.films.merging(["genre": "\($0)"]) { $1 } }, shows: genre.show.map { years.shows.merging(["genre": "\($0)"]) { $1 } })
        }
    }

    /// Whether a title is of this kind, as far as a list says so. Nothing when only the list for it knows.
    func holds(_ title: SeerrTitle) -> Bool? {
        switch kind {
        case .genre: (title.genreIds ?? []).contains { [Genre.named[key]?.film, Genre.named[key]?.show].contains($0) }
        case .decade: title.year.map { $0 / 10 * 10 == Int(key) } ?? false
        case .language: title.originalLanguage == key
        default: nil
        }
    }
}

/// A genre by the name people know it by. TMDB numbers those of films and shows apart, and has some only for one of the two.
struct Genre: Sendable {
    let name: String
    var film: Int?
    var show: Int?
    /// How many of a thousand well-known titles are in it.
    let share: Double

    static let all: [Genre] = [
        Genre(name: "Action", film: 28, show: 10759, share: 0.234), Genre(name: "Adventure", film: 12, show: 10759, share: 0.187), Genre(name: "Animation", film: 16, show: 16, share: 0.135),
        Genre(name: "Comedy", film: 35, show: 35, share: 0.355), Genre(name: "Crime", film: 80, show: 80, share: 0.164), Genre(name: "Documentaries", film: 99, show: 99, share: 0.022),
        Genre(name: "Drama", film: 18, show: 18, share: 0.484), Genre(name: "Family", film: 10751, show: 10751, share: 0.101), Genre(name: "Fantasy", film: 14, show: 10765, share: 0.166),
        Genre(name: "History", film: 36, share: 0.036), Genre(name: "Horror", film: 27, share: 0.110), Genre(name: "Kids", show: 10762, share: 0.019), Genre(name: "Music", film: 10402, share: 0.020),
        Genre(name: "Mystery", film: 9648, show: 9648, share: 0.113), Genre(name: "Reality", show: 10764, share: 0.005), Genre(name: "Romance", film: 10749, share: 0.116),
        Genre(name: "Science fiction", film: 878, show: 10765, share: 0.174), Genre(name: "Thrillers", film: 53, share: 0.190), Genre(name: "War", film: 10752, show: 10768, share: 0.030),
        Genre(name: "Westerns", film: 37, show: 37, share: 0.013),
    ]
    static let named = Dictionary(uniqueKeysWithValues: all.map { ($0.name, $0) })
}

/// Studios whose films have something in common. Most only pay for whatever comes along.
struct Studio: Sendable {
    let id: Int
    let name: String

    static let all: [Studio] = [
        Studio(id: 420, name: "Marvel Studios"), Studio(id: 3, name: "Pixar"), Studio(id: 6125, name: "Disney Animation"), Studio(id: 10342, name: "Studio Ghibli"), Studio(id: 521, name: "DreamWorks Animation"),
        Studio(id: 6704, name: "Illumination"), Studio(id: 2251, name: "Sony Pictures Animation"), Studio(id: 41077, name: "A24"), Studio(id: 3172, name: "Blumhouse"), Studio(id: 1, name: "Lucasfilm"),
        Studio(id: 297, name: "Aardman"), Studio(id: 11537, name: "Laika"), Studio(id: 9383, name: "Blue Sky Studios"),
    ]
    static let named = Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0) })
}

/// What someone has said about their taste themselves. It has a place of its own on the server, because older versions write back only what they know.
struct Choices: Codable, Equatable, Sendable {
    var liked: [Category] = []
    var disliked: [Category] = []

    init() {}
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        // One of a kind that only a newer version knows mustn't take the others with it.
        func all(_ key: CodingKeys) -> [Category] { ((try? values.decode([Maybe].self, forKey: key)) ?? []).compactMap(\.value) }
        liked = all(.liked)
        disliked = all(.disliked)
    }

    private struct Maybe: Decodable { let value: Category?; init(from decoder: Decoder) throws { value = try? Category(from: decoder) } }

    static let most = 100

    /// Nothing takes back what was said before.
    mutating func set(_ category: Category, _ likes: Bool?) {
        liked.removeAll { $0 == category }
        disliked.removeAll { $0 == category }
        if likes == true { liked = Array(([category] + liked).prefix(Self.most)) }
        if likes == false { disliked = Array(([category] + disliked).prefix(Self.most)) }
    }

    func likes(_ category: Category) -> Bool? { liked.contains(category) ? true : disliked.contains(category) ? false : nil }
}
