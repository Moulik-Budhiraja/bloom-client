import Foundation
import os

/// A film or show by its number at TMDB, which is how Seerr keeps them. A film and a show can have the same number.
struct TitleID: Codable, Hashable, Sendable {
    var isShow: Bool
    var id: Int

    var path: String { "/\(kind)/\(id)" }
    var kind: String { isShow ? "tv" : "movie" }
}

enum SeerrError: LocalizedError, Equatable {
    case unreachable
    case notSeerr
    /// It doesn't know this account, or doesn't take new ones.
    case signedOut
    case refused(String)
    case badResponse

    var errorDescription: String? {
        switch self {
        case .unreachable: "Can't reach Seerr."
        case .notSeerr: "There's no Seerr at that address."
        case .signedOut: "Seerr didn't accept your sign-in."
        case let .refused(message): message.isEmpty ? "Seerr refused that." : message
        case .badResponse: "Seerr sent a reply Bloom can't read."
        }
    }
}

/// Talks to one Seerr as one user. Seerr knows its users by a cookie.
final class SeerrClient: Sendable {
    /// What a failed session is replaced with. Several requests can find out at the same time that it has run out, and share one new one.
    private actor Renewal {
        private var running: Task<[String: String], any Error>?
        func cookies(_ make: @escaping @Sendable () async throws -> [String: String]) async throws -> [String: String] {
            if let running { return try await running.value }
            let task = Task { try await make() }
            running = task
            defer { running = nil }
            return try await task.value
        }
    }

    let base: URL
    private let session: URLSession
    private let jar: OSAllocatedUnfairLock<[String: String]>
    private let renewal = Renewal()
    private let renew: (@Sendable () async throws -> [String: String])?

    init(base: URL, cookies: [String: String] = [:], timeout: Double = 20, renew: (@Sendable () async throws -> [String: String])? = nil) {
        self.base = base
        self.renew = renew
        jar = .init(initialState: cookies)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = timeout
        configuration.httpMaximumConnectionsPerHost = 8
        configuration.urlCache = nil
        // Two people on this device have their own sessions with the same server.
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.httpAdditionalHeaders = ["Accept": "application/json"]
        session = URLSession(configuration: configuration)
    }

    var cookies: [String: String] { jar.withLock { $0 } }

    private func request(_ method: String, _ path: String, _ query: [String: String], _ body: Data?) -> URLRequest {
        var root = base.absoluteString
        while root.hasSuffix("/") { root.removeLast() }
        // Seerr turns down anything in a query that could mean something else in an address.
        let plain = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        let items = query.sorted { $0.key < $1.key }.map { $0.key + "=" + ($0.value.addingPercentEncoding(withAllowedCharacters: plain) ?? "") }
        var request = URLRequest(url: URL(string: root + "/api/v1" + path + (items.isEmpty ? "" : "?" + items.joined(separator: "&"))) ?? base)
        request.httpMethod = method
        let cookies = cookies
        if !cookies.isEmpty { request.setValue(cookies.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: "; "), forHTTPHeaderField: "Cookie") }
        if method != "GET", let token = cookies["XSRF-TOKEN"] { request.setValue(token.removingPercentEncoding ?? token, forHTTPHeaderField: "X-XSRF-TOKEN") }
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        return request
    }

    private func send(_ request: URLRequest) async throws -> (code: Int, data: Data) {
        let (data, response): (Data, URLResponse)
        do { (data, response) = try await session.data(for: request) } catch let error as URLError where error.code == .cancelled { throw CancellationError() } catch is CancellationError { throw CancellationError() } catch { throw SeerrError.unreachable }
        guard let http = response as? HTTPURLResponse else { throw SeerrError.badResponse }
        let fields = Dictionary(http.allHeaderFields.compactMap { key, value in (key as? String).flatMap { name in (value as? String).map { (name, $0) } } }) { a, _ in a }
        for cookie in HTTPCookie.cookies(withResponseHeaderFields: fields, for: base) { jar.withLock { $0[cookie.name] = cookie.value } }
        return (http.statusCode, data)
    }

    @discardableResult
    func data(_ method: String = "GET", _ path: String, _ query: [String: String] = [:], body: Data? = nil) async throws -> Data {
        let session = cookies["connect.sid"]
        var (code, data) = try await send(request(method, path, query, body))
        // Another request may have had the session renewed while this one was under way.
        if code == 401 || code == 403, session != cookies["connect.sid"] { (code, data) = try await send(request(method, path, query, body)) }
        // It says the same to someone who isn't signed in as to someone who isn't allowed.
        if code == 401 || code == 403, !path.hasPrefix("/auth/"), let renew, try await send(request("GET", "/auth/me", [:], nil)).code != 200 {
            let fresh = try await renewal.cookies(renew)
            jar.withLock { $0 = fresh }
            (code, data) = try await send(request(method, path, query, body))
        }
        switch code {
        // It takes a request it won't do anything with, and only the message says so.
        case 202: if let message = Self.message(data) { throw SeerrError.refused(message) } else { return data }
        case 200 ..< 300: return data
        case 401, 403: throw path.hasPrefix("/auth/") ? SeerrError.signedOut : .refused(Self.message(data) ?? "Your account isn't allowed to do that.")
        default:
            // That's what something in between says while Seerr is away.
            if (502 ... 504).contains(code) { Reach.note(SeerrError.unreachable); throw SeerrError.unreachable }
            throw SeerrError.refused(Self.message(data) ?? "Seerr returned error \(code).")
        }
    }

    private static func message(_ data: Data) -> String? {
        struct Failure: Decodable { var message: String? }
        guard let text = (try? JSONDecoder().decode(Failure.self, from: data))?.message, !text.isEmpty else { return nil }
        return text.hasSuffix(".") ? text : text + "."
    }

    func get<Value: Decodable>(_ path: String, _ query: [String: String] = [:], as _: Value.Type = Value.self) async throws -> Value {
        do { return try Self.decode(await data("GET", path, query)) } catch { Reach.note(error); throw error }
    }

    func post<Value: Decodable>(_ path: String, _ body: (any Encodable & Sendable)? = nil, as _: Value.Type = Value.self) async throws -> Value {
        try Self.decode(await data("POST", path, body: body.map { try JSONEncoder().encode($0) }))
    }

    private static func decode<Value: Decodable>(_ data: Data) throws -> Value {
        do { return try JSONDecoder().decode(Value.self, from: data) } catch {
            NSLog("Bloom: couldn't decode %@ from Seerr: %@", String(describing: Value.self), String(describing: error))
            throw SeerrError.badResponse
        }
    }

    // MARK: Signing in

    func about() async throws -> SeerrAbout {
        guard let about = try? Self.decode(await data("GET", "/settings/public")) as SeerrAbout, about.initialized == true else { throw SeerrError.notSeerr }
        return about
    }

    func me() async throws -> SeerrUser { try await get("/auth/me") }

    /// Signs in as whoever uses the app, without asking for anything: Seerr shows a Quick Connect code, and the app approves it.
    func signIn(through jellyfin: JellyfinClient) async throws -> SeerrUser {
        struct Start: Decodable { var code: String; var secret: String }
        let start: Start
        do {
            // With its protection against forged requests on, Seerr only takes something from who has asked for something before.
            try await data("GET", "/settings/public")
            start = try await post("/auth/jellyfin/quickconnect/initiate")
        } catch SeerrError.unreachable { throw SeerrError.unreachable } catch { throw SeerrError.signedOut }
        do { try await jellyfin.approveQuickConnect(code: start.code) } catch { throw SeerrError.signedOut }
        return try await post("/auth/jellyfin/quickconnect/authenticate", ["secret": start.secret])
    }

    func signIn(name: String, password: String) async throws -> SeerrUser { try await post("/auth/jellyfin", ["username": name, "password": password]) }

    func signOut() async { _ = try? await data("POST", "/auth/logout") }

    // MARK: Finding

    func search(_ text: String, page: Int = 1) async throws -> [SeerrTitle] { try await titles("/search", ["query": text, "page": "\(page)"]) }

    func titles(_ path: String, _ query: [String: String] = [:]) async throws -> [SeerrTitle] { try await list(path, query).results }

    func list(_ path: String, _ query: [String: String] = [:]) async throws -> SeerrList {
        var list: SeerrList = try await get(path, query)
        // Only the searches that can find both say which it is.
        let kind = path.hasPrefix("/discover/tv") || path.hasPrefix("/tv/") ? "tv" : "movie"
        for index in list.results.indices where list.results[index].mediaType == nil { list.results[index].mediaType = kind }
        return list
    }

    func details(_ title: TitleID) async throws -> SeerrDetails { try await get(title.path) }

    /// The films of a series, in the order they came out.
    func parts(of collection: Int) async throws -> [SeerrTitle] {
        struct Parts: Decodable { var parts: [SeerrTitle]? }
        let found: Parts = try await get("/collection/\(collection)")
        return (found.parts ?? []).map { var part = $0; part.mediaType = "movie"; return part }.sorted { ($0.date ?? "9") < ($1.date ?? "9") }
    }

    func person(_ id: Int) async throws -> SeerrPerson { try await get("/person/\(id)") }
    func work(of person: Int) async throws -> SeerrWork { try await get("/person/\(person)/combined_credits") }

    // MARK: Requests

    enum RequestFilter: String { case unavailable, available, failed }

    func requests(_ filter: RequestFilter, count: Int) async throws -> [SeerrRequest] {
        struct Page: Decodable { var results: [SeerrRequest] }
        let page: Page = try await get("/request", ["take": "\(count)", "skip": "0", "sort": filter == .available ? "modified" : "added", "filter": filter.rawValue])
        return page.results
    }

    /// Everything that's wanted and isn't there yet, also what others asked for or what was added without a request. Says whether that's all of it.
    func underway() async throws -> (media: [SeerrMedia], isWhole: Bool) {
        struct Page: Decodable { var results: [SeerrMedia] }
        let most = (coming: 300, waiting: 100)
        async let first: Page = get("/media", ["filter": "processing", "sort": "modified", "take": "\(most.coming)"])
        async let second: Page = get("/media", ["filter": "pending", "sort": "modified", "take": "\(most.waiting)"])
        let (coming, waiting) = try await (first.results, second.results)
        return (coming + waiting, coming.count < most.coming && waiting.count < most.waiting)
    }

    func request(_ title: TitleID, seasons: [Int]) async throws -> SeerrRequest {
        struct Order: Encodable { var mediaType: String; var mediaId: Int; var is4k = false; var seasons: [Int]? }
        return try await post("/request", Order(mediaType: title.kind, mediaId: title.id, seasons: title.isShow ? seasons : nil))
    }

    func cancel(_ request: Int) async throws { try await data("DELETE", "/request/\(request)") }
    /// Takes a title out of Radarr or Sonarr, with whatever it has of it.
    func removeFiles(of media: Int) async throws { try await data("DELETE", "/media/\(media)/file") }
    /// Has Seerr start over with a title, as if it had never been there. Nothing is deleted anywhere else.
    func forget(_ media: Int) async throws { try await data("DELETE", "/media/\(media)") }
    func answer(_ request: Int, approves: Bool) async throws { try await data("POST", "/request/\(request)/\(approves ? "approve" : "decline")") }
    func retry(_ request: Int) async throws { try await data("POST", "/request/\(request)/retry") }
}

// MARK: - What Seerr sends

struct SeerrAbout: Codable, Equatable, Sendable {
    var initialized: Bool?
    var applicationTitle: String?
    /// Where it's reached from outside.
    var applicationUrl: String?
    /// 2 is Jellyfin.
    var mediaServerType: Int?
    var partialRequestsEnabled: Bool?
    var enableSpecialEpisodes: Bool?
}

struct SeerrUser: Codable, Hashable, Sendable {
    var id: Int
    var permissions: Int?
    var displayName: String?
    var jellyfinUserId: String?

    private func has(_ any: Int...) -> Bool { any.contains { (permissions ?? 0) & $0 != 0 } }
    /// Whether they answer other people's requests.
    var manages: Bool { has(2, 16) }
    func canRequest(show: Bool) -> Bool { has(2, 16, 32, show ? 524_288 : 262_144) }
    /// Seerr lets the people who answer requests take back any, and everyone else only their own and only until it's approved.
    func canCancel(_ request: SeerrRequest) -> Bool { manages || request.status == 1 && request.requestedBy?.id == id }
}

struct SeerrList: Decodable, Sendable {
    var totalResults: Int?
    var results: [SeerrTitle]
}

/// A film, a show or a person in a list.
struct SeerrTitle: Codable, Hashable, Sendable {
    var id: Int
    var mediaType: String?
    var title: String?
    var name: String?
    var originalTitle: String?
    var originalName: String?
    var releaseDate: String?
    var firstAirDate: String?
    var posterPath: String?
    var backdropPath: String?
    var profilePath: String?
    var overview: String?
    var genreIds: [Int]?
    var voteAverage: Double?
    var voteCount: Int?
    var popularity: Double?
    var originalLanguage: String?
    var adult: Bool?
    var character: String?
    var job: String?
    var mediaInfo: SeerrMedia?

    var titleID: TitleID? { mediaType == "movie" || mediaType == "tv" ? TitleID(isShow: mediaType == "tv", id: id) : nil }
    var called: String { title ?? name ?? originalTitle ?? originalName ?? "" }
    var date: String? { [releaseDate, firstAirDate].compactMap { $0 }.first { !$0.isEmpty } }
    var year: Int? { date.flatMap { Int($0.prefix(4)) } }
}

struct SeerrMedia: Codable, Hashable, Sendable {
    struct Season: Codable, Hashable, Sendable { var seasonNumber: Int?; var status: Int? }

    var id: Int?
    var tmdbId: Int?
    var mediaType: String?
    var status: Int?
    var jellyfinMediaId: String?
    /// Which Radarr or Sonarr has it. Nothing until that has taken it.
    var serviceId: Int?
    var downloadStatus: [SeerrDownload]?
    var seasons: [Season]?
    var requests: [SeerrRequest]?

    var titleID: TitleID? { tmdbId.map { TitleID(isShow: mediaType == "tv", id: $0) } }
}

struct SeerrDownload: Codable, Hashable, Sendable {
    struct Episode: Codable, Hashable, Sendable { var seasonNumber: Int?; var episodeNumber: Int? }

    var size: Double?
    var sizeLeft: Double?
    var status: String?
    var estimatedCompletionTime: String?
    var title: String?
    /// The same for everything that comes in one piece, such as the episodes of a season.
    var downloadId: String?
    var episode: Episode?
}

struct SeerrRequest: Codable, Hashable, Sendable {
    struct Season: Codable, Hashable, Sendable { var seasonNumber: Int?; var status: Int? }

    var id: Int
    /// 1 waits for approval, 2 is approved, 3 declined, 4 failed, 5 done.
    var status: Int?
    var type: String?
    var createdAt: String?
    var updatedAt: String?
    var media: SeerrMedia?
    var seasons: [Season]?
    var requestedBy: SeerrUser?

    var titleID: TitleID? { media?.tmdbId.map { TitleID(isShow: (type ?? media?.mediaType) == "tv", id: $0) } }
    var seasonNumbers: [Int] { (seasons ?? []).compactMap(\.seasonNumber).sorted() }
}

struct SeerrDetails: Codable, Hashable, Sendable {
    struct Named: Codable, Hashable, Sendable { var id: Int?; var name: String?; var profilePath: String?; var profile_path: String? }
    struct Video: Codable, Hashable, Sendable { var site: String?; var key: String?; var name: String?; var type: String?; var url: String? }
    struct Credit: Codable, Hashable, Sendable { var id: Int?; var name: String?; var character: String?; var job: String?; var profilePath: String? }
    struct Credits: Codable, Hashable, Sendable { var cast: [Credit]?; var crew: [Credit]? }
    struct Release: Codable, Hashable, Sendable { var certification: String?; var release_date: String?; var type: Int? }
    struct Country: Codable, Hashable, Sendable { var iso_3166_1: String?; var release_dates: [Release]?; var rating: String? }
    struct Countries: Codable, Hashable, Sendable { var results: [Country]? }
    struct Season: Codable, Hashable, Sendable { var seasonNumber: Int?; var name: String?; var airDate: String?; var episodeCount: Int? }
    struct External: Codable, Hashable, Sendable { var imdbId: String?; var tvdbId: Int? }

    var id: Int
    var title: String?
    var name: String?
    var originalTitle: String?
    var originalName: String?
    var originalLanguage: String?
    var overview: String?
    var tagline: String?
    var releaseDate: String?
    var firstAirDate: String?
    var lastAirDate: String?
    var status: String?
    var runtime: Int?
    var episodeRunTime: [Int]?
    var posterPath: String?
    var backdropPath: String?
    var voteAverage: Double?
    var voteCount: Int?
    var popularity: Double?
    var genres: [Named]?
    var keywords: [Named]?
    var createdBy: [Named]?
    var networks: [Named]?
    var productionCompanies: [Named]?
    var relatedVideos: [Video]?
    var credits: Credits?
    var releases: Countries?
    var contentRatings: Countries?
    var seasons: [Season]?
    var collection: Named?
    var externalIds: External?
    var mediaInfo: SeerrMedia?

    /// The same title as lists have it.
    func listed(isShow: Bool) -> SeerrTitle {
        SeerrTitle(id: id, mediaType: isShow ? "tv" : "movie", title: title, name: name, originalTitle: originalTitle, originalName: originalName, releaseDate: releaseDate, firstAirDate: firstAirDate,
                   posterPath: posterPath, backdropPath: backdropPath, overview: overview, genreIds: genres?.compactMap(\.id), voteAverage: voteAverage, voteCount: voteCount, popularity: popularity, originalLanguage: originalLanguage)
    }
}

struct SeerrPerson: Codable, Hashable, Sendable {
    var id: Int
    var name: String?
    var birthday: String?
    var deathday: String?
    var biography: String?
    var profilePath: String?
}

struct SeerrWork: Codable, Sendable {
    var cast: [SeerrTitle]?
    var crew: [SeerrTitle]?

    /// What someone made or was in that people know them for, the best known first.
    var known: [SeerrTitle] {
        let parts = (cast ?? []).filter { title in
            // Being a guest somewhere says nothing about an actor.
            !(title.genreIds ?? []).contains { [10767, 10763, 10764].contains($0) } && !["self", "himself", "herself", "themselves"].contains { (title.character ?? "").lowercased().hasPrefix($0) }
        }
        let made = (crew ?? []).filter { ["Director", "Writer", "Screenplay", "Creator", "Novel"].contains($0.job ?? "") }
        var seen = Set<TitleID>()
        return (parts + made).filter { $0.adult != true && $0.posterPath != nil }.sorted { ($0.voteCount ?? 0) > ($1.voteCount ?? 0) }.filter { $0.titleID.map { seen.insert($0).inserted } ?? false }
    }
}

// MARK: - Days

/// Seerr says on which day something comes out, and that's a day wherever someone is. Taken as a moment it would be the evening before in America.
func startOfDay(_ text: String) -> String? {
    let parts = text.prefix(10).split(separator: "-").compactMap { Int($0) }
    guard parts.count == 3 else { return nil }
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = .current
    return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2])).map(isoString)
}

/// The day it is here, the way Seerr writes them.
func dayString(_ date: Date = .now) -> String {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = .current
    let parts = calendar.dateComponents([.year, .month, .day], from: date)
    return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
}

// MARK: - As items

extension Item {
    /// A title or a person from one of Seerr's lists.
    init?(_ found: SeerrTitle) {
        guard let kind = found.mediaType, let type = ["movie": "Movie", "tv": "Series", "person": "Person"][kind] else { return nil }
        self.init(id: Self.listedID(kind, found.id), name: found.called, type: type)
        listing = Listing(id: found.id, poster: found.posterPath ?? found.profilePath, backdrop: found.backdropPath, votes: found.voteCount, popularity: found.popularity, genres: found.genreIds, language: found.originalLanguage)
        guard type != "Person" else { return }
        originalTitle = found.originalTitle ?? found.originalName
        originalLanguage = found.originalLanguage
        overview = found.overview
        productionYear = found.year
        premiereDate = found.date.flatMap(startOfDay)
        if (found.voteCount ?? 0) > 0 { communityRating = found.voteAverage }
    }

    static func listedID(_ kind: String, _ number: Int) -> String { "tmdb/\(kind)/\(number)" }

    init(_ person: SeerrPerson) {
        self.init(id: Self.listedID("person", person.id), name: person.name, type: "Person")
        listing = Listing(id: person.id, poster: person.profilePath)
        overview = person.biography
        premiereDate = person.birthday.flatMap(startOfDay)
        endDate = person.deathday.flatMap(startOfDay)
    }

    /// Everything Seerr says about a title, in the places Jellyfin has for it.
    init(_ details: SeerrDetails, isShow: Bool, region: String = Locale.current.region?.identifier ?? "US") {
        self = Item(details.listed(isShow: isShow))!
        taglines = details.tagline.flatMap { $0.isEmpty ? nil : [$0] }
        genres = details.genres?.compactMap(\.name)
        studios = (isShow ? details.networks : details.productionCompanies)?.prefix(4).map { NamedID(name: $0.name) }
        let minutes = details.runtime ?? details.episodeRunTime?.first ?? 0
        if minutes > 0 { runTimeTicks = Int64(Double(minutes * 60) * ticksPerSecond) }
        status = isShow ? (details.status == "Returning Series" || details.status == "In Production" ? "Continuing" : "Ended") : details.status
        if isShow, status == "Ended" { endDate = details.lastAirDate.flatMap(startOfDay) }
        officialRating = details.ageRating(region) ?? details.ageRating("US")
        let makers = isShow ? (details.createdBy ?? []).map { Person(id: $0.id.map { Self.listedID("person", $0) }, name: $0.name, type: "Creator", primaryImageTag: $0.profilePath ?? $0.profile_path) }
            : (details.credits?.crew ?? []).filter { ["Director", "Writer", "Screenplay"].contains($0.job ?? "") }.sorted { ($0.job == "Director" ? 0 : 1) < ($1.job == "Director" ? 0 : 1) }
                .map { Person(id: $0.id.map { Self.listedID("person", $0) }, name: $0.name, type: $0.job == "Director" ? "Director" : "Writer", primaryImageTag: $0.profilePath) }
        people = makers + (details.credits?.cast ?? []).prefix(30).map { Person(id: $0.id.map { Self.listedID("person", $0) }, name: $0.name, role: $0.character, type: "Actor", primaryImageTag: $0.profilePath) }
        remoteTrailers = details.trailer.map { [MediaURL(name: $0.name, url: $0.url)] }
        providerIds = ["Tmdb": "\(details.id)"]
        if let imdb = details.externalIds?.imdbId { providerIds?["Imdb"] = imdb }
    }
}

extension SeerrDetails {
    func ageRating(_ region: String) -> String? {
        if let rating = contentRatings?.results?.first(where: { $0.iso_3166_1 == region })?.rating, !rating.isEmpty { return rating }
        return releases?.results?.first { $0.iso_3166_1 == region }?.release_dates?.compactMap(\.certification).first { !$0.isEmpty }
    }

    var trailer: Video? {
        let videos = (relatedVideos ?? []).filter { $0.site == "YouTube" && $0.url != nil }
        // The newest come first, and the first ones are usually teasers and the like.
        return videos.last { $0.type == "Trailer" && $0.name?.localizedCaseInsensitiveContains("official") == true } ?? videos.last { $0.type == "Trailer" } ?? videos.last { $0.type == "Teaser" }
    }

    /// When it can first be had at home, for a film that's still in cinemas or not out at all. 4 and 5 are digital and disc.
    func homeRelease(_ region: String = Locale.current.region?.identifier ?? "US") -> Date? {
        let all = releases?.results ?? []
        func dates(_ countries: [Country]) -> [Date] { countries.flatMap { $0.release_dates ?? [] }.filter { [4, 5].contains($0.type ?? 0) }.compactMap { $0.release_date.flatMap(startOfDay).flatMap(parseDate) } }
        return dates(all).min() ?? dates(all.filter { $0.iso_3166_1 == region }).min()
    }

    /// The seasons that can be asked for. Specials are left out unless Seerr takes them.
    func seasons(withSpecials: Bool) -> [Season] { (seasons ?? []).filter { ($0.seasonNumber ?? 0) > 0 || withSpecials && $0.seasonNumber == 0 }.sorted { ($0.seasonNumber ?? 0, 0) < ($1.seasonNumber ?? 0, 0) } }
}
