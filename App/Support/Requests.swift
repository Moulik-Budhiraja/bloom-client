import Foundation
import Observation
import SwiftUI

/// How far along something is that isn't in the library.
enum Standing: Codable, Hashable, Sendable {
    /// Nobody has asked for it.
    case missing
    /// Seerr has yet to accept the request.
    case sending
    /// Someone who may decide that has to allow it first.
    case waiting
    /// Being looked for, or not out yet.
    case requested
    /// From 0 to 1, and when it should be done.
    case downloading(Double, until: Date?)
    /// It couldn't be handed on to what fetches it.
    case failed
    /// In the library, with the server's ID for it.
    case there(String?)

    var isOnItsWay: Bool { switch self { case .waiting, .requested, .downloading: true; default: false } }
    var isAvailable: Bool { if case .there = self { true } else { false } }
    var isDownloading: Bool { if case .downloading = self { true } else { false } }
    /// Which one to go by when several things were asked for of one title.
    var rank: Int { switch self { case .downloading: 4; case .failed: 3; case .waiting: 2; default: 1 } }
}

extension SeerrMedia {
    var standing: Standing {
        switch status {
        case 5, 4: return .there(jellyfinMediaId)
        case 2: return .waiting
        case 3: return downloading ?? .requested
        default: return .missing
        }
    }

    /// Everything that's coming in for it, taken together.
    var downloading: Standing? {
        let all = arrivals
        return all.share.map { .downloading($0, until: all.until()) }
    }
}

extension SeerrRequest {
    var standing: Standing {
        switch status {
        case 1: .waiting
        case 4: .failed
        case 5: .there(media?.jellyfinMediaId)
        case 3: .missing
        // A film that's there needs nothing more. Of a show there can be more on the way.
        default: media?.downloading ?? (media?.status == 5 ? .there(media?.jellyfinMediaId) : .requested)
        }
    }
}

/// The seasons someone can choose from.
struct SeasonChoice: Identifiable, Equatable {
    struct Season: Identifiable, Equatable { var number: Int; var name: String; var episodes: Int; var state: String?; var isOut: Bool; var id: Int { number } }

    static let failed = "The request failed"

    let id = UUID()
    let item: Item
    let title: TitleID
    let seasons: [Season]
    var chosen: Set<Int>

    /// The ones that can still be asked for.
    var open: Set<Int> { Set(seasons.filter { $0.state == nil }.map(\.number)) }

    /// Starts with the first season that's neither there nor on its way, which is what's asked for most.
    init?(_ item: Item, _ details: SeerrDetails, withSpecials: Bool) {
        guard let title = item.titleID else { return nil }
        let there = Dictionary((details.mediaInfo?.seasons ?? []).map { ($0.seasonNumber ?? -1, $0.status ?? 1) }) { max($0, $1) }
        let requests = details.mediaInfo?.requests ?? []
        let asked = Set(requests.filter { [1, 2].contains($0.status ?? 0) }.flatMap(\.seasonNumbers))
        // Seerr doesn't take a season again while the request for it that failed is still there.
        let failed = Set(requests.filter { $0.status == 4 }.flatMap(\.seasonNumbers))
        let today = dayString()
        seasons = details.seasons(withSpecials: withSpecials).map { season in
            let number = season.seasonNumber ?? 0, status = there[number] ?? 1
            let state = status == 5 ? "In your library" : asked.contains(number) || status == 2 || status == 3 ? "Requested" : failed.contains(number) ? Self.failed : nil
            return Season(number: number, name: season.name.flatMap { $0.isEmpty ? nil : $0 } ?? (number == 0 ? "Specials" : "Season \(number)"), episodes: season.episodeCount ?? 0, state: state, isOut: season.airDate.map { !$0.isEmpty && $0 <= today } ?? false)
        }
        guard !seasons.isEmpty else { return nil }
        self.item = item
        self.title = title
        chosen = Set(seasons.first { $0.state == nil && $0.number > 0 }.map { [$0.number] } ?? [])
    }

    static func == (a: Self, b: Self) -> Bool { a.id == b.id && a.chosen == b.chosen }
}

/// Everything that has to do with Seerr: finding it, signing in, asking for things and following them, and which titles are in the library already.
@MainActor @Observable
final class Requests {
    enum Connection: Equatable {
        case looking
        case none
        /// Something that's likely theirs, though the address alone doesn't prove it.
        case suggested(URL)
        /// It's there, but doesn't let the app in without a password.
        case locked(URL)
        case on
    }

    private(set) var connection = Connection.looking
    private(set) var client: SeerrClient?
    private(set) var about: SeerrAbout?
    private(set) var user: SeerrUser?
    /// The library by what Seerr calls each title.
    private(set) var library: [TitleID: Item] = [:]
    /// All of it, with what's needed to compare titles.
    private(set) var catalog: [Item] = []
    /// The same by the server's own IDs.
    private(set) var copies: [String: Item] = [:]
    /// How far along every title is that Seerr said something about.
    @ObservationIgnored private var standings: [TitleID: Standing] = [:]
    /// UIKit updates visible cells together. SwiftUI can follow just the title each card shows.
    private(set) var statusRevision = 0

    private subscript(_ title: TitleID) -> Standing? {
        get {
            access(keyPath: \.[title])
            return standings[title]
        }
        set {
            guard standings[title] != newValue else { return }
            withMutation(keyPath: \.[title]) { standings[title] = newValue }
            statusRevision &+= 1
        }
    }

    private func replaceStandings(_ new: [TitleID: Standing]) {
        for title in standings.keys where new[title] == nil { self[title] = nil }
        for (title, state) in new { self[title] = state }
    }

    /// What isn't there yet, the newest first.
    private(set) var open: [SeerrRequest] = []
    private(set) var finished: [SeerrRequest] = []
    private(set) var failed: [SeerrRequest] = []
    /// What's coming in, whoever asked for it.
    private(set) var arrivals: [TitleID: [Arrival]] = [:]
    private(set) var transfers: [TitleID: [Transfer]] = [:]
    private(set) var transferError = false
    private(set) var changingPriority = Set<String>()
    @ObservationIgnored private var transferRevision = 0
    private(set) var hasLoaded = false
    /// Why the requests couldn't be fetched the last time.
    private(set) var trouble: String?
    /// Whether Seerr answered when it was last asked. It can be out of reach while Jellyfin isn't, and then nothing should wait for it.
    private(set) var isReached = false
    /// Names and covers of what was asked for, which the requests themselves don't have.
    private(set) var known: [TitleID: Item] = [:]
    /// Set while someone picks the seasons they want.
    var seasons: SeasonChoice?
    /// The show whose seasons are being looked up for that.
    private(set) var asking: TitleID?
    /// Whether the server has said what's in the library, even if that's nothing.
    private(set) var knowsLibrary = false
    /// What Seerr has just seen arrive, until the library has been asked for again.
    private var arrived: Set<TitleID> = []
    /// What to watch next from the library.
    private(set) var suggested: [Item] = []
    /// What there is beyond it.
    private(set) var rows: [TitleRow] = []
    /// What they like, going by what they watched and asked for.
    private(set) var tastes: [TasteTile] = []

    @ObservationIgnored let wishes: Shared<Wishes>
    @ObservationIgnored let choices: Shared<Choices>
    /// The rows below the first ones.
    @ObservationIgnored private(set) lazy var explorer = Explorer(self)
    @ObservationIgnored weak var model: AppModel?
    @ObservationIgnored let recommender = Recommender()
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var jellyfin: JellyfinClient?
    @ObservationIgnored private var account: Account?
    @ObservationIgnored private var connecting: Task<Void, Never>?
    @ObservationIgnored private var refreshing: Task<Void, Never>?
    @ObservationIgnored private var refreshed = Date.distantPast
    @ObservationIgnored private var lost = Date.distantPast
    @ObservationIgnored private(set) var recommending: Task<Void, Never>?
    /// Newer recommendations than the ones that are being looked at.
    @ObservationIgnored private var fresh: Recommended?
    /// Whether the ones that are shown are the very first, from before everything was there that says what someone likes.
    @ObservationIgnored private var areEarly = false
    @ObservationIgnored private var isLookedAt = false
    @ObservationIgnored private var lastLook = Date.distantPast
    /// Whether anyone wants recommendations yet. They take a lot of asking, so it doesn't happen while the app starts.
    @ObservationIgnored private var isWanted = false
    /// Requests that are being made right now, and ones that are being taken back. What Seerr says about them in between is already out of date.
    @ObservationIgnored private var sending: [TitleID: UUID] = [:]
    @ObservationIgnored private var retrying: Set<Int> = []
    @ObservationIgnored private var cancelling: [SeerrRequest] = []
    /// Requests that are off the list, until Seerr has said what became of them.
    @ObservationIgnored private var left: [TitleID: [SeerrRequest]] = [:]
    /// What was on its way when the recommendations were last worked out.
    @ObservationIgnored private var skipped: Set<TitleID> = []
    /// Whether the full lists have been fetched, and don't only come from the last time.
    @ObservationIgnored private var hasAll = false
    /// Titles that were looked up again since the app started, because their day can change.
    @ObservationIgnored private var lookedUp: Set<TitleID> = []
    /// Whether everything that can be recommended is there, even if that's nothing.
    private(set) var hasGathered = false
    /// Where to look on the same machine as Jellyfin.
    @ObservationIgnored var port = 5055
    /// How long to wait, in seconds, before asking again whether Radarr has taken a request.
    @ObservationIgnored var handover = 1.5

    private struct Saved: Codable { var addresses: [URL] = []; var about: SeerrAbout?; var user: SeerrUser?; var isOff: Bool? }
    private var saved: Saved {
        get { account.flatMap { defaults.data(forKey: "seerr/" + $0.id) }.flatMap { try? JSONDecoder().decode(Saved.self, from: $0) } ?? Saved() }
        set { if let account, let data = try? JSONEncoder().encode(newValue) { defaults.set(data, forKey: "seerr/" + account.id) } }
    }

    init(defaults: UserDefaults) {
        self.defaults = defaults
        wishes = Shared(Wishes(), shelf: "bloomrequests", prefix: "wishes/", defaults: defaults)
        choices = Shared(Choices(), shelf: "bloomtaste", prefix: "taste/", defaults: defaults)
        Task { [recommender] in await recommender.whenChanged { [weak self] in self?.recommend() } }
    }

    var isOn: Bool { connection == .on }
    var takesSpecials: Bool { about?.enableSpecialEpisodes == true }

    // MARK: Finding it

    func use(_ jellyfin: JellyfinClient?, account: Account?) {
        let isNew = account?.id != self.account?.id
        self.jellyfin = jellyfin
        self.account = account
        wishes.use(jellyfin, account: account?.id)
        choices.use(jellyfin, account: account?.id)
        if isNew {
            connecting?.cancel()
            refreshing?.cancel()
            refreshing = nil
            connection = .looking
            client = nil; about = nil; user = nil
            library = [:]; catalog = []; copies = [:]; replaceStandings([:])
            open = []; finished = []; failed = []; arrivals = [:]; stopTransfers(); known = [:]
            seasons = nil
            recommending?.cancel()
            suggested = []; rows = []; tastes = []; fresh = nil; areEarly = false
            explorer.reset()
            hasLoaded = false; hasAll = false; hasGathered = false
            trouble = nil; isReached = false; knowsLibrary = false
            asking = nil; arrived = []; sending = [:]; cancelling = []; left = [:]; lookedUp = []
            refreshed = .distantPast
            Task { [recommender] in await recommender.use(account: account?.id ?? "") }
            // The way it was last time, so that nothing has to wait for the network.
            let saved = saved
            if let address = saved.addresses.first, saved.isOff != true, let user = saved.user, let cookies = cookies() {
                client = make(address, cookies)
                about = saved.about
                self.user = user
                connection = .on
            }
            if let account { Task { await recall(account) } }
        }
        guard jellyfin != nil, account != nil else { return }
        connect()
    }

    /// The addresses it's likely at, the closest first, and others that would have to be asked about.
    static func addresses(near servers: [URL], port: Int = 5055, known: [URL] = []) -> (likely: [URL], possible: [URL]) {
        var likely: [URL] = [], possible: [URL] = []
        func new(_ text: String) -> URL? { URL(string: text).flatMap { likely.contains($0) || possible.contains($0) ? nil : $0 } }
        for server in servers {
            guard let host = server.host() else { continue }
            let isNumber = host.range(of: #"^[\d.]+$"#, options: .regularExpression) != nil || host.contains(":")
            let shown = host.contains(":") ? "[\(host)]" : host
            // Over the internet only the way Jellyfin itself is reached.
            if let url = new("\(server.scheme == "https" ? "https" : "http")://\(shown):\(port)") { likely.append(url) }
            let names = host.split(separator: ".")
            if !isNumber, names.count > 2, server.scheme == "https" {
                let domain = names.dropFirst().joined(separator: ".")
                for name in ["requests", "request", "seerr", "jellyseerr", "overseerr"] where !host.hasPrefix(name + ".") { if let url = new("https://\(name).\(domain)") { possible.append(url) } }
            }
        }
        for url in known where !likely.contains(url) { likely.append(url); possible.removeAll { $0 == url } }
        return (likely, possible)
    }

    private func connect() {
        connecting?.cancel()
        guard let jellyfin, let account else { return }
        if saved.isOff == true { connection = last; return }
        connecting = Task { await connect(jellyfin, account) }
    }

    private func connect(_ jellyfin: JellyfinClient, _ account: Account) async {
        let known = saved.addresses + wishes.value.addresses.compactMap { URL(string: $0) }
        let (likely, possible) = Self.addresses(near: [jellyfin.base] + (account.otherURLs ?? []) + [account.serverURL], port: port, known: known)
        let near = try? await Discovery.first(of: likely) { try await SeerrClient(base: $0, timeout: 8).about() }
        guard !Task.isCancelled else { return }
        if let (about, url) = near {
            // Whatever goes wrong here has been noted there.
            try? await enter(url, about)
            if !Task.isCancelled, connection == .looking { connection = .none }
            return
        }
        // One that's known and can't be reached now stays, with what was last seen of it.
        if connection == .on { isReached = false; return }
        if known.isEmpty {
            // Another device may have found it, but where is only just being fetched from the server.
            for _ in 0 ..< 30 where wishes.isRefreshing && wishes.value.addresses.isEmpty { try? await Task.sleep(for: .milliseconds(100)) }
            let told = wishes.value.addresses.compactMap { URL(string: $0) }
            if !Task.isCancelled, let (about, url) = try? await Discovery.first(of: told, ask: { try await SeerrClient(base: $0, timeout: 8).about() }) {
                try? await enter(url, about)
                if !Task.isCancelled, connection == .looking { connection = .none }
                return
            }
        }
        guard !Task.isCancelled else { return }
        let further = known.isEmpty ? try? await Discovery.first(of: possible) { try await SeerrClient(base: $0, timeout: 8).about() } : nil
        if !Task.isCancelled { connection = further.map { .suggested($0.url) } ?? .none }
    }

    /// Connects to an address someone typed or agreed to.
    func connect(to text: String) async throws {
        var typed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        while typed.hasSuffix("/") { typed.removeLast() }
        guard !typed.isEmpty else { throw SeerrError.notSeerr }
        let hasScheme = typed.lowercased().hasPrefix("http://") || typed.lowercased().hasPrefix("https://")
        let host = URL(string: hasScheme ? typed : "http://" + typed)
        let isLocal = host?.host().map { !$0.contains(".") || $0.hasSuffix(".local") || $0.range(of: #"^[\d.]+$"#, options: .regularExpression) != nil } ?? true
        let options = hasScheme ? [typed] + (host?.port == nil && isLocal ? [typed + ":\(port)"] : [])
            : isLocal ? (host?.port == nil ? ["http://\(typed):\(port)"] : []) + ["http://" + typed, "https://" + typed] : ["https://" + typed, "http://" + typed]
        let id = account?.id
        connecting?.cancel()
        do {
            let (about, url) = try await Discovery.first(of: options.compactMap { URL(string: $0) }) { try await SeerrClient(base: $0, timeout: 10).about() }
            // Whoever is here by now didn't ask for this.
            guard account?.id == id else { throw CancellationError() }
            saved.isOff = nil
            try await enter(url, about)
        } catch {
            // The search that was stopped for this one may still find it.
            if account?.id == id, connection == .looking { connect() }
            throw error
        }
    }

    func connect(to url: URL, name: String, password: String) async throws {
        let id = account?.id
        let client = SeerrClient(base: url), about = try await client.about()
        let user = try await client.signIn(name: name, password: password)
        guard account?.id == id else { throw CancellationError() }
        write(client.cookies)
        settle(make(url, client.cookies), url, about, user)
    }

    /// Signs in at an address, with the session that's left from last time if it's still good.
    private func enter(_ url: URL, _ about: SeerrAbout) async throws {
        guard let jellyfin, let account else { return }
        if let cookies = cookies() {
            let client = make(url, cookies)
            if let user = try? await client.me(), user.jellyfinUserId.map({ $0.replacingOccurrences(of: "-", with: "") == account.userID.replacingOccurrences(of: "-", with: "") }) ?? true {
                guard !Task.isCancelled, self.account?.id == account.id else { return }
                return settle(client, url, about, user)
            }
        }
        let client = SeerrClient(base: url)
        do {
            let user = try await client.signIn(through: jellyfin)
            guard !Task.isCancelled, self.account?.id == account.id else { return }
            write(client.cookies)
            settle(make(url, client.cookies), url, about, user)
        } catch let error as SeerrError {
            guard !Task.isCancelled, self.account?.id == account.id else { return }
            if error != .unreachable { self.client = nil; self.user = nil; connection = .locked(url); dropSending() }
            throw error
        }
    }

    private func settle(_ client: SeerrClient, _ url: URL, _ about: SeerrAbout, _ user: SeerrUser) {
        let isNew = self.user?.id != user.id || connection != .on
        if self.user != user { stopTransfers(); arrivals = [:] }
        else if self.client !== client { changingPriority = [] }
        // What was asked at the address from before may never answer, and nobody should wait for it. All of it is asked again here.
        if let refreshing { refreshing.cancel(); refreshed = .distantPast; hasAll = false }
        refreshing = nil
        self.client = client
        self.about = about
        self.user = user
        connection = .on
        isReached = true; trouble = nil
        // The address in use first, then the one for outside, then whatever worked before.
        let outside = about.applicationUrl.flatMap { URL(string: $0) }.flatMap { $0.host() == nil ? nil : $0 }
        var all = [url]
        for next in [outside].compactMap({ $0 }) + saved.addresses where !all.contains(next) { all.append(next) }
        saved = Saved(addresses: Array(all.prefix(4)), about: about, user: user)
        // Another device may know a way to it that this one doesn't.
        let shared = saved.addresses.map(\.absoluteString)
        if !Set(shared).isSubset(of: wishes.value.addresses) { wishes.change { $0.addresses = Array((shared + $0.addresses.filter { !shared.contains($0) }).prefix(6)) } }
        if isNew { refreshed = .distantPast; left = [:]; dropSending() }
        Task { await refresh(); if isWanted { await prepare() } }
    }

    /// Requests that were made in a session that's over may not have got through. The list says which did.
    private func dropSending() {
        for title in sending.keys where self[title] == .sending { self[title] = nil }
        sending = [:]
    }

    /// Where it was before someone disconnected it, so that connecting again takes one tap.
    private var last: Connection { wishes.value.addresses.first.flatMap { URL(string: $0) }.map { .suggested($0) } ?? .none }

    /// Leaves Seerr alone on this device until someone connects it again.
    func disconnect() {
        connecting?.cancel()
        let old = client
        Task { [recommender] in
            await recommender.stop()
            await old?.signOut()
        }
        write(nil)
        saved = Saved(isOff: true)
        client = nil; user = nil; about = nil
        replaceStandings([:]); open = []; finished = []; failed = []; arrivals = [:]; stopTransfers()
        rows = []; tastes = []; fresh = nil; areEarly = false
        explorer.reset()
        hasLoaded = false; hasAll = false; hasGathered = false
        trouble = nil; isReached = false; asking = nil
        sending = [:]; cancelling = []; left = [:]
        connection = last
    }

    private var place: String? { account.map { "seerr/" + $0.id } }
    private func cookies() -> [String: String]? { place.flatMap(Keychain.read).flatMap { try? JSONDecoder().decode([String: String].self, from: Data($0.utf8)) } }
    private func write(_ cookies: [String: String]?) {
        guard let place else { return }
        Keychain.write(cookies.flatMap { try? JSONEncoder().encode($0) }.map { String(decoding: $0, as: UTF8.self) }, place)
    }

    private func make(_ url: URL, _ cookies: [String: String]) -> SeerrClient {
        let id = account?.id
        return SeerrClient(base: url, cookies: cookies) { [weak self] in
            guard let jellyfin = await self?.renews(id) else { throw SeerrError.signedOut }
            let fresh = SeerrClient(base: url)
            _ = try await fresh.signIn(through: jellyfin)
            guard await self?.keep(fresh.cookies, for: id) == true else { throw SeerrError.signedOut }
            return fresh.cookies
        }
    }

    /// Who to sign in again with. Nobody when someone has disconnected, or has gone on to another account, while something was still under way.
    private func renews(_ id: String?) -> JellyfinClient? { isOn && account?.id == id ? jellyfin : nil }

    private func keep(_ cookies: [String: String], for id: String?) -> Bool {
        guard isOn, account?.id == id else { return false }
        write(cookies)
        return true
    }

    // MARK: The library

    /// What the library has now. It's asked for again whenever something changes on the server.
    func loadLibrary() async {
        guard let jellyfin else { return }
        let request = PageRequest.titles(user: jellyfin.userID), titles = Loaded<[Item]>(request.key), new = arrived
        if catalog.isEmpty { await titles.recall(request.key); if let items = titles.value, self.jellyfin === jellyfin { await use(items) } }
        // It's Seerr that a page asks again for, unless something has changed here as well.
        await titles.load(request.key, unlessYoungerThan: Reach.isAgain ? 3600 : 60) { try await request.fetch(jellyfin) }
        guard let items = titles.value, self.jellyfin === jellyfin else { return }
        // One that was given up on has only the copy from the last time.
        let isFresh = titles.failure == nil && !Task.isCancelled
        if items != catalog { await use(items) }
        if isFresh, self.jellyfin === jellyfin { knowsLibrary = true; arrived.subtract(new) }
    }

    /// Asks the server itself what it has, for when what's remembered isn't good enough.
    /// - Parameter id: the account it's about. Another one can have a library of its own.
    private func askLibrary(for id: String?) async throws -> [Item] {
        guard account?.id == id else { throw CancellationError() }
        guard let jellyfin else { throw SeerrError.unreachable }
        let request = PageRequest.titles(user: jellyfin.userID), items = try await request.fetch(jellyfin)
        guard account?.id == id else { throw CancellationError() }
        // Otherwise whoever loads the library next goes by the list from before.
        PageStore.shared.set(items, request.key)
        Task { await DiskCache.shared.write(items, request.key) }
        if items != catalog { await use(items) }
        guard account?.id == id else { throw CancellationError() }
        knowsLibrary = true
        return items
    }

    /// Whether one of these could be a film although the server has no number for it, or the wrong one.
    static func mayHave(_ film: SeerrDetails, in items: [Item]) -> Bool {
        func plain(_ name: String?) -> String { (name ?? "").folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).filter { $0.isLetter || $0.isNumber } }
        let names = Set([film.title, film.originalTitle].map(plain)).subtracting([""]), year = Int((film.releaseDate ?? "").prefix(4))
        return items.contains { item in
            guard item.type == "Movie" else { return false }
            if let number = film.externalIds?.imdbId, !number.isEmpty, item.providerIds?["Imdb"] == number { return true }
            // One that the server couldn't make out is called what its file is, which can go on after the name.
            let isNamed = [item.name, item.originalTitle].map(plain).contains { own in names.contains(own) || item.titleID == nil && names.contains { own.hasPrefix($0) } }
            guard isNamed else { return false }
            guard let year, let own = item.productionYear else { return true }
            return abs(own - year) < 2
        }
    }

    /// Titles came or went, so what's here has to be asked for again. Not before anyone needed it, though.
    func libraryChanged() async { if knowsLibrary || !catalog.isEmpty { await loadLibrary() } }

    func use(_ items: [Item]) async {
        catalog = items
        library = Dictionary(items.compactMap { item in item.titleID.map { ($0, item) } }) { a, _ in a }
        copies = Dictionary(items.map { ($0.id, $0) }) { a, _ in a }
        await recommender.use(library: items)
    }

    /// What was watched and when, which says more about someone than the titles alone.
    private func loadHistory() async {
        guard let jellyfin else { return }
        let request = PageRequest.history(user: jellyfin.userID), history = Loaded<[Item]>(request.key)
        await history.recall(request.key)
        if let items = history.value, self.jellyfin === jellyfin { await recommender.use(history: items) }
        await history.load(request, from: jellyfin)
        if let items = history.value, self.jellyfin === jellyfin { await recommender.use(history: items) }
    }

    /// The one that's in the library. Seerr also knows some that the server has no number for.
    private func copy(of title: TitleID) -> Item? {
        if let own = library[title] { return own }
        if case let .there(id?) = self[title] { return copies[id] }
        return nil
    }

    /// The copy that's in the library, for a title that came from Seerr and has arrived since.
    func resolve(_ item: Item) -> Item { item.isListed ? item.titleID.flatMap(copy) ?? item : item }

    /// Where Seerr says that a title is in the library, for as long as the list of what's there may be older than that.
    func place(of item: Item) -> String? {
        guard case let .there(id?) = standing(item), let title = item.titleID, !knowsLibrary || arrived.contains(title) else { return nil }
        return id
    }

    /// The library's own copy of a title that Seerr says is there.
    func ownCopy(of item: Item) async throws -> Item {
        let before = standing(item)
        _ = try await askLibrary(for: account?.id)
        let own = resolve(item)
        if !own.isListed { return own }
        if case let .there(id?) = before, let jellyfin { do { return try await jellyfin.item(id) } catch JellyfinError.server {} }
        // Someone may keep it from them, or it's gone and Seerr hasn't noticed.
        throw SeerrError.refused(seesAll ? "\(item.title) isn't in your library yet." : "Your account can't see \(item.title) on the server.")
    }

    /// How far along a title is that can't be played. Nothing for what's in the library, and for what isn't a film or a show.
    func standing(_ item: Item) -> Standing? {
        guard item.isListed, let title = item.titleID, copy(of: title) == nil else { return nil }
        return hasGone(title) ? .missing : self[title] ?? .missing
    }

    /// Whether Seerr thinks that something is there and it isn't. It only looks once a day.
    private func hasGone(_ title: TitleID) -> Bool {
        guard case .there = self[title] else { return false }
        return knowsLibrary && seesAll && !arrived.contains(title) && copy(of: title) == nil
    }

    /// Whether this account gets to see everything the server has. For anyone else what's missing from the library may only be kept from them.
    var seesAll: Bool { model?.user?.policy?.seesAll == true }

    /// A list that was made a while ago as it would be now: with what has arrived since, and without what has gone.
    func current(_ items: [Item]) -> [Item] {
        items.compactMap { item in
            let now = resolve(item)
            guard now.isListed else { return knowsLibrary || !catalog.isEmpty ? copies[now.id] : now }
            return isOn && !isDismissed(now) ? now : nil
        }
    }

    // MARK: Following requests

    /// Every list that Seerr sends says how far along its titles are.
    func learn(_ titles: [SeerrTitle]) {
        var new = standings
        // Seerr knows which one it is in the library, also when the server has no number for it.
        for request in finished { if let title = request.titleID, new[title] == nil, let id = request.media?.jellyfinMediaId { new[title] = .there(id) } }
        let unsettled = unsettled
        for found in titles { if let title = found.titleID, !unsettled.contains(title) { new[title] = found.mediaInfo.flatMap { $0.standing == .missing ? nil : $0.standing } } }
        // Seasons of a show can be asked for one by one.
        for (title, requests) in Dictionary(grouping: currentRequests, by: \.titleID) {
            guard let title, sending[title] == nil else { continue }
            let best = requests.map(\.standing).max { $0.rank < $1.rank }
            if !title.isShow, best == .failed, case .there = new[title], !hasGone(title) { continue }
            new[title] = best
        }
        replaceStandings(new)
        // What someone has asked for needs no recommending any more, and what was taken back does again.
        // Without knowing the library it would recommend what is there already.
        if isWanted, knowsLibrary || !catalog.isEmpty, wantedTitles != skipped { recommend() }
    }

    /// A failed copy of a film mustn't hide a live request or offer to retry it.
    /// Different seasons of a show can succeed and fail independently.
    var currentRequests: [SeerrRequest] {
        guard !failed.isEmpty else { return open }
        let active = Set(open.compactMap(\.titleID))
        return failed.filter { request in
            guard let title = request.titleID else { return false }
            if title.isShow { return true }
            if case .there = self[title], !hasGone(title) { return false }
            return !active.contains(title) && library[title] == nil
        } + open
    }

    /// Titles about which Seerr's answers are out of date before they're here.
    private var unsettled: Set<TitleID> { Set(sending.keys).union(cancelling.compactMap(\.titleID)) }
    /// What anyone has asked for and isn't there yet.
    var wantedTitles: Set<TitleID> { Set((open + failed).compactMap(\.titleID)) }

    private var pause: Double { standings.values.contains(where: \.isDownloading) ? 8 : 25 }

    /// Keeps what's on the screen up to date for as long as it's there.
    func follow(all: Bool = false) async {
        while !Task.isCancelled {
            await refresh(all: all)
            await Reach.rest(pause)
        }
    }

    func refresh(all: Bool = false, now: Bool = false) async {
        while let running = refreshing { await running.value; if refreshing == running { refreshing = nil } }
        guard let client, connection == .on, now || (all && !hasAll) || Date.now.timeIntervalSince(refreshed) > 4 else { return }
        let task = Task { await load(client, all: all) }
        refreshing = task
        await task.value
        if refreshing == task { refreshing = nil }
        // Seerr was found anew in the meantime, and that broke this off somewhere.
        if task.isCancelled, !Task.isCancelled { await refresh(all: all) }
    }

    private func load(_ client: SeerrClient, all isAll: Bool) async {
        do {
            async let missing = client.requests(.unavailable, count: 60)
            async let done = isAll ? client.requests(.available, count: 40) : nil
            async let broken = isAll ? client.requests(.failed, count: 20) : nil
            // Not everyone may see what others asked for, and some things come without a request. It can do without this list.
            async let coming = try? client.underway()
            let (all, ready, some, underway) = try await (missing, done, broken, coming)
            guard self.client === client else { return }
            var new = all, bad = some
            func hasLeft(_ request: SeerrRequest) -> Bool { !new.contains { $0.id == request.id } }
            // What's gone from the list has arrived or has failed.
            if bad == nil, open.contains(where: hasLeft) { bad = try await client.requests(.failed, count: 20) }
            guard self.client === client else { return }
            for request in open.filter(hasLeft) where bad?.contains(where: { $0.id == request.id }) != true { if let title = request.titleID { left[title, default: []].append(request) } }
            // Someone may be taking one back while Seerr still has it.
            func isStaying(_ request: SeerrRequest) -> Bool { !cancelling.contains { $0.id == request.id } }
            new = new.filter(isStaying); bad = bad?.filter(isStaying)
            var gone = Set<TitleID>()
            // From a list that was cut short nothing can be missing.
            if let underway, underway.isWhole {
                let still = Set(underway.media.compactMap(\.titleID) + new.compactMap(\.titleID) + (bad ?? failed).compactMap(\.titleID)).union(sending.keys)
                gone = Set(standings.filter { $0.value.isOnItsWay && !still.contains($0.key) }.keys)
            }
            gone.formUnion(left.keys)
            refreshed = .now
            isReached = true; trouble = nil
            // Not into the place of someone who has come in the meantime.
            defer { if self.client === client { keep() } }
            withAnimation(Motion.arrive) {
                let coming = arrivals(new, underway?.media ?? [])
                if arrivals != coming { arrivals = coming }
                if open != new { open = new }
                if let ready, finished != ready { finished = ready }
                if let bad, failed != bad { failed = bad }
                if isAll { hasLoaded = true; hasAll = true }
                if let underway { learn(underway: underway.media) }
                learn([])
            }
            await name((new + (ready ?? []) + (bad ?? [])).compactMap(\.titleID) + arrivals.keys, client)
            if !gone.isEmpty { await arrive(gone, coming: Set((underway?.media ?? []).compactMap(\.titleID)), client) }
        } catch SeerrError.unreachable {
            guard self.client === client else { return }
            isReached = false; trouble = SeerrError.unreachable.localizedDescription
            // At home and outside it has different addresses.
            if Date.now.timeIntervalSince(lost) > 30 { lost = .now; connect() }
        } catch is CancellationError {
        } catch { if self.client === client { trouble = error.localizedDescription } }
    }

    private func learn(underway: [SeerrMedia]) {
        var new = standings, seen = Set<TitleID>()
        let unsettled = unsettled
        for media in underway {
            guard let title = media.titleID, !unsettled.contains(title) else { continue }
            // Seerr can have a title twice, and only one of them knows what comes in.
            if seen.insert(title).inserted || media.standing.rank > new[title]?.rank ?? 0 { new[title] = media.standing }
        }
        replaceStandings(new)
    }

    private func arrivals(_ requests: [SeerrRequest], _ underway: [SeerrMedia]) -> [TitleID: [Arrival]] {
        var found: [TitleID: [Arrival]] = [:]
        let all = user?.manages == true && seesAll
        let own = visible(requests).filter { all || $0.status == 2 }
        let seasons = Dictionary(grouping: own, by: \.titleID).mapValues { Set($0.flatMap(\.seasonNumbers)) }
        for (title, media) in own.map({ ($0.titleID, $0.media) }) + (all ? underway : []).map({ ($0.titleID, $0) }) {
            guard let title, let media, !cancelling.contains(where: { $0.titleID == title }) else { continue }
            let coming = media.arrivals.filter { part in
                all || !title.isShow || (!part.episodes.isEmpty && part.episodes.allSatisfy { seasons[title]?.contains($0.season) == true })
            }
            if !coming.isEmpty { found[title] = coming }
        }
        return found
    }

    /// Everything that was asked for and isn't there, and everything that comes in.
    var wished: [Wish] {
        let active = transfers.mapValues { $0.map(\.arrival) }
        return Wish.all(visible(currentRequests), arrivals.merging(active) { _, fresh in fresh })
    }

    func visible(_ requests: [SeerrRequest]) -> [SeerrRequest] {
        guard let user else { return [] }
        return user.manages && seesAll ? requests : requests.filter { $0.requestedBy?.id == user.id }
    }

    func togglePriority(_ row: Transfer) async {
        guard let jellyfin, let client, isOn, seesAll, user?.manages == true,
              row.canPrioritize, let high = row.priority,
              transfers[row.title]?.contains(where: { $0.id == row.id && $0.priority == high }) == true,
              changingPriority.insert(row.id).inserted else { return }
        defer {
            if self.client === client {
                changingPriority.remove(row.id)
                // A sample taken before the write completed can arrive after its acknowledgement.
                transferRevision += 1
            }
        }
        do {
            try await jellyfin.data("PUT", "/bloom/transfers/\(row.id)/priority/\(high ? 0 : 1)")
            guard self.client === client, self.jellyfin === jellyfin,
                  let index = transfers[row.title]?.firstIndex(where: { $0.id == row.id && $0.priority != nil }) else { return }
            transfers[row.title]?[index].priority = !high
        } catch {
            if self.client === client, self.jellyfin === jellyfin {
                model?.show("Couldn’t change download priority. Try again.")
            }
        }
    }

    /// Only poll the optional companion while Server downloads is on screen. Do not persist these results.
    func followTransfers() async {
        guard let jellyfin, let client else { return }
        defer { if !Task.isCancelled && self.client === client { stopTransfers() } }
        var supported = false
        while !Task.isCancelled, isOn, self.jellyfin === jellyfin, self.client === client {
            let revision = transferRevision
            do {
                let rows: [Transfer] = try await jellyfin.get("/bloom/transfers")
                guard revision == transferRevision, self.jellyfin === jellyfin, self.client === client, !Task.isCancelled else { continue }
                supported = true
                let next = Transfer.group(rows)
                transferError = false
                let ready = next.filter { $0.value.contains { $0.stage == .ready } }.keys
                let reload = ready.contains { title in transfers[title]?.contains { $0.stage == .ready } != true }
                if transfers != next { transfers = next }
                if reload { _ = try? await askLibrary(for: account?.id) }
                guard self.jellyfin === jellyfin, self.client === client, !Task.isCancelled else { return }
                await name(Array(next.keys), client)
            } catch {
                guard revision == transferRevision, self.jellyfin === jellyfin, self.client === client, !Task.isCancelled else { continue }
                transfers = [:]
                transferError = supported
                if !supported, case JellyfinError.server(404, _) = error { return }
            }
            await Reach.rest(transfers.values.contains { $0.contains { $0.stage != .ready } } ? 3 : 12)
        }
    }

    func stopTransfers() {
        transferRevision += 1
        transfers = [:]
        transferError = false
        changingPriority = []
    }

    /// When a title can first be had.
    func release(of title: TitleID) -> Date? { item(title)?.premiereDate.flatMap(parseDate) }

    /// Keeps up with what's coming in while nobody looks at a page that does.
    func watch() async {
        while !Task.isCancelled {
            await refresh()
            await Reach.rest(!arrivals.isEmpty ? 15 : open.isEmpty ? 300 : 60)
        }
    }

    /// What was asked for and isn't on the list any more is there now, or was turned down.
    /// - Parameter coming: what's on its way whoever asked for it.
    private func arrive(_ titles: Set<TitleID>, coming: Set<TitleID>, _ client: SeerrClient) async {
        var isThere = false
        for title in titles {
            let media: SeerrMedia
            do { media = try await client.details(title).mediaInfo ?? SeerrMedia() } catch {
                guard self.client === client else { return }
                // One that Seerr can't say anything about is given up on. When it couldn't be asked, the next time will do.
                guard let error = error as? SeerrError, error != .unreachable, error != .signedOut else { continue }
                left[title] = nil
                if !unsettled.contains(title), !wantedTitles.contains(title), !coming.contains(title) { self[title] = nil }
                continue
            }
            guard self.client === client else { return }
            let own = left.removeValue(forKey: title) ?? []
            // More seasons of a show can still be on their way, and then that's how far along it is.
            let state = media.standing
            if !unsettled.contains(title), !wantedTitles.contains(title) || !title.isShow && state.isAvailable {
                self[title] = state == .missing ? nil : state
            }
            guard state.isAvailable else { continue }
            isThere = true
            arrived.insert(title)
            guard !own.isEmpty, let name = item(title)?.title else { continue }
            guard title.isShow else { model?.show("\(name) is in your library now."); continue }
            // Some of a show can have been there all along, while what was asked for was turned down.
            let there = Set((media.seasons ?? []).filter { $0.status == 5 }.compactMap(\.seasonNumber)), new = Set(own.flatMap(\.seasonNumbers)).intersection(there)
            if new.count == 1 { model?.show("Season \(new.first!) of \(name) is in your library now.") } else if !new.isEmpty { model?.show("\(name) is in your library now.") }
        }
        if isThere { model?.libraryChanged(titles: true) }
    }

    /// What was asked for the last time the app looked, so that it says so before Seerr has answered.
    private struct Asked: Codable { var known: [Item]; var open: [SeerrRequest]; var finished: [SeerrRequest]; var failed: [SeerrRequest] }

    private func recall(_ account: Account) async {
        async let asked: Asked? = DiskCache.shared.read("asked/" + account.id)
        async let recommended: Recommended? = DiskCache.shared.read(Recommended.key(account))
        let (before, liked) = await (asked, recommended)
        guard self.account?.id == account.id else { return }
        if let before, isOn {
            for item in before.known { if let title = item.titleID, known[title] == nil { known[title] = item } }
            if refreshed == .distantPast { open = before.open; finished = before.finished; failed = before.failed; arrivals = arrivals(before.open, []); hasLoaded = true; learn([]) }
        }
        if let liked {
            if suggested.isEmpty { suggested = liked.suggested }
            if rows.isEmpty, isOn { rows = liked.rows; tastes = liked.tastes }
        }
    }

    private func keep() {
        guard let account else { return }
        let asked = Asked(known: Array(known.values), open: open, finished: finished, failed: failed)
        Task { await DiskCache.shared.write(asked, "asked/" + account.id) }
    }

    private func name(_ titles: [TitleID], _ client: SeerrClient) async {
        // The day a film comes out is moved often enough.
        func canMove(_ title: TitleID) -> Bool { !lookedUp.contains(title) && known[title]?.premiereDate.flatMap(parseDate).map { $0 > .now } ?? true }
        let unknown = Array(Set(titles.filter { library[$0] == nil && (known[$0] == nil || canMove($0)) }))
        guard !unknown.isEmpty else { return }
        let found = await withTaskGroup(of: (TitleID, Item)?.self) { group in
            for title in unknown { group.addTask { (try? await client.details(title)).map { (title, Item($0, isShow: title.isShow).brief) } } }
            var all: [(TitleID, Item)] = []
            for await entry in group { if let entry { all.append(entry) } }
            return all
        }
        guard self.client === client else { return }
        lookedUp.formUnion(found.map(\.0))
        withAnimation(Motion.arrive) { for (title, item) in found where known[title] != item { known[title] = item } }
    }

    /// The title a request is for, as far as it's known.
    func item(_ title: TitleID) -> Item? { copy(of: title) ?? known[title] }

    // MARK: Asking

    /// Asks for a film right away, and for which seasons of a show.
    func request(_ item: Item) {
        guard let client else { return offerToConnect() }
        guard let title = item.titleID, sending[title] == nil else { return }
        guard title.isShow else {
            // A second click can already be queued when the button changes.
            guard standing(item) == .missing else { return }
            return send(item, title, seasons: [])
        }
        guard asking != title else { return }
        let id = account?.id, page = model?.page.id
        // By the time Seerr answers, someone may be looking at something else, or be someone else.
        func isStillWanted() -> Bool { asking == title && account?.id == id && model?.page.id == page && model?.accounts.locked == nil }
        asking = title
        Task {
            defer { if asking == title { asking = nil } }
            do {
                var details = try await client.details(title)
                guard isStillWanted() else { return }
                if hasGone(title) { details.mediaInfo = nil }
                guard let choice = SeasonChoice(item, details, withSpecials: takesSpecials) else { model?.show("Seerr doesn't know of any seasons yet."); return }
                guard !choice.open.isEmpty else {
                    let failed = choice.seasons.filter { $0.state == SeasonChoice.failed }
                    guard !failed.isEmpty else { model?.show("Every season is there or on its way."); return }
                    model?.show(failed.count == 1 ? "The request for season \(failed[0].number) failed." : "The requests for \(failed.count) seasons failed.", answers: [.init(title: "Server downloads") { [weak self] in self?.model?.open(.serverDownloads) }], for: 6)
                    return
                }
                model?.dismissNotice()
                withAnimation(.easeOut(duration: 0.25)) { seasons = choice }
            } catch { if isStillWanted() { model?.show(error.localizedDescription) } }
        }
    }

    /// A page from before someone disconnected can still be open.
    private func offerToConnect() {
        model?.show("Seerr isn't connected.", answers: [.init(title: "Connect") { [weak self] in
            guard let self, let model else { return }
            switch connection {
            case let .locked(url): model.unlockSeerr(url)
            case let .suggested(url): Task { await model.connect(seerr: url.absoluteString) }
            default: model.connectSeerr()
            }
        }], for: 6)
    }

    func send(_ choice: SeasonChoice) {
        guard seasons?.id == choice.id else { return }
        closeSeasons()
        if !choice.chosen.isEmpty { send(choice.item, choice.title, seasons: choice.chosen.sorted()) }
    }

    func closeSeasons() { withAnimation(.easeOut(duration: 0.2)) { seasons = nil } }

    private func send(_ item: Item, _ title: TitleID, seasons: [Int]) {
        guard let client else { return offerToConnect() }
        guard sending[title] == nil else { return }
        let before = self[title], isBack = hasGone(title), id = account?.id, attempt = UUID()
        sending[title] = attempt
        if copy(of: title) == nil { self[title] = .sending }
        Task {
            do {
                if isBack { try await startOver(title, client, for: id) }
                guard sending[title] == attempt else { return }
                let made = try await client.request(title, seasons: seasons)
                guard sending[title] == attempt else { return }
                guard made.titleID == title, let status = made.status, (1 ... 5).contains(status) else { throw SeerrError.badResponse }
                if status == 3 { throw SeerrError.refused("The request was declined.") }
                sending[title] = nil
                if copy(of: title) == nil { known[title] = item.brief }
                if status == 4 {
                    failed.removeAll { $0.id == made.id }
                    failed.insert(made, at: 0)
                    model?.show("The request failed.")
                } else {
                    open.removeAll { $0.id == made.id }
                    open.insert(made, at: 0)
                    if copy(of: title) != nil { model?.show(seasons.count == 1 ? "Requested season \(seasons[0])" : "Requested \(seasons.count) seasons") }
                }
                learn([])
                await refresh(now: true)
            } catch {
                guard sending[title] == attempt else { return }
                sending[title] = nil
                if self[title] == .sending { self[title] = before }
                model?.show(error.localizedDescription)
                // Someone else may have asked for it in the meantime.
                if error as? SeerrError != .unreachable { await refresh(now: true) }
            }
        }
    }

    /// Seerr takes a request for something it thinks is there, but doesn't have it fetched. So it has to forget about it first.
    private func startOver(_ title: TitleID, _ client: SeerrClient, for id: String?) async throws {
        guard let media = try await client.details(title).mediaInfo, let number = media.id, case .there = media.standing else { return }
        guard user?.manages == true else { throw SeerrError.refused("Seerr hasn't noticed yet that it's gone. It looks once a day.") }
        _ = try await askLibrary(for: id)
        guard copy(of: title) == nil else { throw SeerrError.refused("It's in your library.") }
        try await client.forget(number)
    }

    /// The requests for a title that can still be taken back.
    func requests(for title: TitleID) -> [SeerrRequest] { currentRequests.filter { $0.titleID == title && canCancel($0) } }
    func canCancel(_ request: SeerrRequest) -> Bool { user?.canCancel(request) == true }

    /// The one that failed, for whoever may have it tried again.
    func failure(of title: TitleID?) -> SeerrRequest? { user?.manages == true ? currentRequests.first { $0.titleID == title && $0.status == 4 } : nil }

    /// Whether what's being fetched for a request can be stopped with it. A show comes as a whole, so with it would go the seasons that are there already.
    /// And someone who doesn't get to see everything can't know whether the film is there.
    private func canStop(_ request: SeerrRequest) -> Bool {
        guard seesAll, let title = request.titleID, !title.isShow, user?.manages == true, request.status == 2, request.media?.id != nil else { return false }
        return copy(of: title) == nil
    }

    /// Stopping a film deletes what there is of it. What's on the screen can be from before it arrived, so both servers are asked again right before.
    /// Nothing is deleted once someone has gone on to another account, because its library says nothing about this one.
    /// - Returns: whether nothing more is coming.
    private func stop(_ request: SeerrRequest, _ client: SeerrClient, for id: String?) async throws -> Bool {
        guard let title = request.titleID, let number = request.media?.id else { return false }
        var film = try await client.details(title)
        // Right after a request Radarr is still being told about it, and until then there's nothing to stop.
        for _ in 0 ..< 4 where film.mediaInfo?.status == 3 && film.mediaInfo?.serviceId == nil {
            try await Task.sleep(for: .seconds(handover))
            film = try await client.details(title)
        }
        guard let now = film.mediaInfo else { return false }
        if case .there = now.standing { return true }
        guard now.id == number, now.status == 3, now.serviceId != nil else { return false }
        let items = try await askLibrary(for: id)
        if copy(of: title) != nil { return true }
        guard !Self.mayHave(film, in: items), isOn, account?.id == id else { return false }
        try await client.removeFiles(of: number)
        return true
    }

    func cancel(_ requests: [SeerrRequest]) {
        let requests = requests.filter { request in !cancelling.contains { $0.id == request.id } }
        guard let client, !requests.isEmpty else { return }
        let gone = Set(requests.map(\.id)), titles = Set(requests.compactMap(\.titleID)), id = account?.id, name = user?.id
        func isSame() -> Bool { isOn && account?.id == id && user?.id == name }
        // Only what was approved can be on its way.
        let stoppable = requests.filter(canStop), comesAnyway = requests.contains { $0.status == 2 && !canStop($0) }
        let before = (open: open.filter { gone.contains($0.id) }, failed: failed.filter { gone.contains($0.id) })
        cancelling += requests
        withAnimation(Motion.arrive) {
            open.removeAll { gone.contains($0.id) }
            failed.removeAll { gone.contains($0.id) }
            for title in titles { self[title] = nil; arrivals[title] = nil }
            learn([])
        }
        Task {
            var isStopped = !comesAnyway, done: Set<Int> = [], problem: (any Error)?
            do {
                for request in stoppable { do { if try await !stop(request, client, for: id) { isStopped = false } } catch SeerrError.unreachable { throw SeerrError.unreachable } catch { isStopped = false } }
                for request in requests { try await client.cancel(request.id); done.insert(request.id) }
                if isSame() { model?.show(isStopped ? "Request cancelled" : "Request cancelled. What's already downloading may still arrive.") }
                // A list that Seerr has sent before that would bring them back.
                await refreshing?.value
            } catch { problem = error }
            cancelling.removeAll { gone.contains($0.id) }
            guard isSame() else { return }
            if let problem {
                withAnimation(Motion.arrive) {
                    open = (open + before.open.filter { !done.contains($0.id) }).sorted { $0.id > $1.id }
                    failed = (failed + before.failed.filter { !done.contains($0.id) }).sorted { $0.id > $1.id }
                    learn([])
                }
                model?.show(problem.localizedDescription)
            }
            await refresh(all: hasLoaded, now: true)
        }
    }

    func answer(_ requests: [SeerrRequest], approves: Bool) {
        guard let client else { return }
        Task {
            do { for request in requests { try await client.answer(request.id, approves: approves) } } catch { if self.client === client { model?.show(error.localizedDescription) } }
            if self.client === client { await refresh(all: hasLoaded, now: true) }
        }
    }

    func retry(_ request: SeerrRequest) {
        guard let client, currentRequests.contains(where: { $0.id == request.id && $0.status == 4 }), retrying.insert(request.id).inserted else { return }
        Task {
            defer { retrying.remove(request.id) }
            do { try await client.retry(request.id) } catch { if self.client === client { model?.show(error.localizedDescription) } }
            if self.client === client { await refresh(all: true, now: true) }
        }
    }

    // MARK: Recommendations

    private struct Recommended: Codable {
        var suggested: [Item]
        var rows: [TitleRow]
        var tastes: [TasteTile]

        // Reuse the collected titles, but rank them again before showing the first page after an update.
        static func key(_ account: Account) -> String { "recommended/v3/" + account.id }
    }

    /// What this account has asked for itself, and when.
    var mine: [(TitleID, Date?)] { (open + failed + finished).filter { $0.requestedBy?.id == user?.id }.compactMap { request in request.titleID.map { ($0, request.createdAt.flatMap(parseDate)) } } }

    /// Gets what the recommendations are made from, a little at a time.
    func prepare() async {
        isWanted = true
        await loadLibrary()
        await loadHistory()
        guard let client, isOn else { return }
        // What was collected before can do for now, such as after connecting again.
        if rows.isEmpty { recommend() }
        await refresh(all: true)
        // Seerr was found again meanwhile, or someone else signed in. That has it start over.
        guard self.client === client else { return }
        if knowsLibrary { await recommender.gather(client, asked: mine) } else if Task.isCancelled { return }
        guard self.client === client else { return }
        if rows.isEmpty {
            recommend()
            // Something else may have it start again meanwhile.
            while let last = recommending { await last.value; if recommending == last { break } }
        }
        guard self.client === client else { return }
        hasGathered = true
    }

    /// Someone opened the page they're on, or left it. That's when it may change: titles that move while a finger is on its way to them get in the way.
    func look(_ on: Bool) {
        // Whoever has scrolled down past the first rows and opened something there wants to find the same rows when they come back.
        let isBack = !explorer.rows.isEmpty && Date.now.timeIntervalSince(lastLook) < 1800
        if isLookedAt || on { lastLook = .now }
        isLookedAt = on
        if let new = fresh, !isBack || areEarly && hasGathered {
            fresh = nil; areEarly = false
            if new.suggested != suggested { suggested = new.suggested }
            if new.tastes != tastes { tastes = new.tastes }
            if new.rows != rows { rows = new.rows; explorer.reset() }
        }
        // A film that was watched just now needs no suggesting, and the next list isn't there yet.
        if on, let model, suggested.contains(where: model.isPlayed) { suggested.removeAll(where: model.isPlayed) }
    }

    /// Works them out again, once whatever changed has settled.
    private func recommend() {
        recommending?.cancel()
        recommending = Task {
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled, let account else { return }
            let mine = mine, anyone = wantedTitles, dismissed = Set(wishes.value.dismissed)
            skipped = anyone
            await recommender.use(choices: choices.value)
            let next = await recommender.suggestions(), beyond = isOn ? await recommender.rows(asked: mine, skip: anyone, dismissed: dismissed) : []
            let likes = isOn ? await recommender.tastes(asked: mine, shown: areEarly ? tastes : []) : []
            guard !Task.isCancelled, self.account?.id == account.id else { return }
            let new = Recommended(suggested: next.isEmpty && catalog.isEmpty && !knowsLibrary ? suggested : next, rows: beyond.isEmpty && isOn ? rows : beyond, tastes: likes.isEmpty && isOn ? tastes : likes)
            if rows.isEmpty { areEarly = !hasGathered }
            // The rows further down go on from the first ones, so those stay for as long as there are any.
            let stays = isLookedAt || !explorer.rows.isEmpty, hasTile = Set(tastes.map(\.category))
            withAnimation(Motion.arrive) {
                if suggested.isEmpty || !stays { suggested = new.suggested }
                // What someone has just said they like shows at once.
                if tastes.isEmpty || !stays || choices.value.liked.contains(where: { !hasTile.contains($0) }) { tastes = new.tastes }
                // The first time there are only a few to begin with. The others go after those, so that nothing moves.
                else if areEarly { tastes += new.tastes.filter { !hasTile.contains($0.category) } }
                if rows.isEmpty || !stays { rows = new.rows }
            }
            if !stays, hasGathered { areEarly = false }
            fresh = stays ? new : nil
            await DiskCache.shared.write(new, Recommended.key(account))
        }
    }

    private struct Related: Codable { var date: Date; var items: [Item]; var isWhole: Bool }
    private func relatedKey(_ item: Item) -> String { "related/" + (jellyfin?.userID ?? PageStore.shared.user) + item.id }

    /// What was last found to be like a title, without waiting for anything.
    func knownRelated(to item: Item) -> [Item] { isOn ? (PageStore.shared.value(relatedKey(item)) as Related?)?.items ?? [] : [] }

    /// What's like a title, from the library and beyond it. It hardly changes, so it's only worked out again after two weeks.
    /// - Parameter meanwhile: gets what the library alone has when Seerr takes long to answer.
    func related(to item: Item, meanwhile: @escaping @MainActor ([Item]) -> Void = { _ in }) async -> [Item] {
        // It may have been added since the library was last asked for.
        func findLibrary() async { if catalog.isEmpty || !item.isListed && copies[item.id] == nil { await loadLibrary() } }
        // Without Seerr the library is all there is, and that takes no time. A list from before would have holes where the others were.
        guard isOn else {
            await findLibrary()
            return await recommender.alike(copies[item.id] ?? item)
        }
        let key = relatedKey(item)
        var kept: Related? = PageStore.shared.value(key)
        if kept == nil { kept = await DiskCache.shared.read(key); if let kept { PageStore.shared.set(kept, key) } }
        if let kept, kept.isWhole, Date.now.timeIntervalSince(kept.date) < 14 * 86400 { return kept.items }
        await findLibrary()
        let copy = copies[item.id] ?? item, client = isOn && isReached ? client : nil
        let own = copy.titleID == nil && item.titleID != nil ? item : copy
        let waiting = kept == nil && client != nil ? Task {
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            let some = await recommender.alike(own)
            if !Task.isCancelled { meanwhile(some) }
        } : nil
        let found = await recommender.related(to: own, client, dismissed: Set(wishes.value.dismissed))
        waiting?.cancel()
        // Others may have asked for some of them.
        if !found.fresh.isEmpty, self.client === client { learn(found.fresh) }
        guard !Task.isCancelled else { return kept?.items ?? [] }
        // One with something lacking is still better than one from the library alone, which is made anew each time.
        guard found.isMixed else { return kept?.items ?? found.items }
        if let kept, found.items.isEmpty || kept.isWhole && !found.isWhole { return kept.items }
        // What Seerr has just said about them is forgotten when the app closes, so the library's own copies are what's kept.
        let new = Related(date: .now, items: found.items.map(resolve), isWhole: found.isWhole)
        PageStore.shared.set(new, key)
        if found.isWhole { await DiskCache.shared.write(new, key) }
        return new.items
    }

    /// What someone made or was in that people know them for, the best known first.
    static func known(for work: SeerrWork) -> [Item] { work.known.compactMap { Item($0) } }

    // MARK: Taste

    /// What's already there of a kind of titles, for the page that has all of it.
    func items(of category: Category) -> [Item] { (rows + explorer.rows).first { $0.category == category }?.items ?? [] }

    /// Has more or nothing of a kind of titles recommended from now on. Nothing takes back what was said before.
    func say(_ likes: Bool?, _ category: Category) {
        let before = choices.value.likes(category)
        withAnimation(Motion.arrive) {
            choices.change { $0.set(category, likes) }
            if likes == false {
                tastes.removeAll { $0.category == category }
                rows.removeAll { $0.category == category }
                explorer.drop(category)
            }
        }
        recommend()
        // The library doesn't say which picture TMDB has of someone.
        if likes == true, category.kind == .person, category.picture == nil, let client, let number = Int(category.key) {
            Task {
                guard let picture = try? await client.person(number).profilePath, choices.value.likes(category) == true else { return }
                choices.change { $0.set(.person(number, category.name, picture), true) }
                recommend()
            }
        }
        guard likes == false else { return }
        let account = account?.id
        model?.show("You'll see less of \(category.name)", answers: [.init(title: "Undo") { [weak self] in
            self?.model?.dismissNotice()
            // Someone else may be signed in by now.
            if let self, self.account?.id == account { say(before, category) }
        }], for: 6)
    }

    func isDismissed(_ item: Item) -> Bool { wishes.value.dismissed.contains(item.id) }

    func dismiss(_ item: Item) {
        withAnimation(Motion.arrive) { wishes.change { $0.dismiss(item.id) } }
        let account = account?.id
        model?.show("You won't be recommended \(item.title) again", answers: [.init(title: "Undo") { [weak self] in
            self?.model?.dismissNotice()
            if let self, self.account?.id == account { withAnimation(Motion.arrive) { self.wishes.change { $0.dismissed.removeAll { $0 == item.id } } } }
        }], for: 6)
    }

    /// Seerr's own page for a title.
    func page(_ title: TitleID) -> URL? {
        let base = client?.base ?? about?.applicationUrl.flatMap { URL(string: $0) }
        return base?.appending(path: title.path)
    }
}

extension Item {
    /// Only what a card needs.
    var brief: Item {
        var item = Item(id: id, name: name, type: type)
        item.listing = listing
        item.productionYear = productionYear
        item.premiereDate = premiereDate
        item.communityRating = communityRating
        item.overview = overview
        return item
    }
}
