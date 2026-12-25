import Foundation
import Observation
import SwiftUI

/// How far along something is that isn't in the library.
enum Standing: Codable, Hashable, Sendable {
    /// Nobody has asked for it.
    case missing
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
        let all = (downloadStatus ?? []).filter { ($0.size ?? 0) > 0 }
        guard !all.isEmpty else { return nil }
        let size = all.reduce(0) { $0 + ($1.size ?? 0) }, left = all.reduce(0) { $0 + min($1.size ?? 0, max(0, $1.sizeLeft ?? 0)) }
        return .downloading(1 - left / size, until: all.compactMap { $0.estimatedCompletionTime.flatMap(parseDate) }.max())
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
    private(set) var standings: [TitleID: Standing] = [:]
    /// What isn't there yet, the newest first.
    private(set) var open: [SeerrRequest] = []
    private(set) var finished: [SeerrRequest] = []
    private(set) var failed: [SeerrRequest] = []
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

    @ObservationIgnored let wishes: Shared<Wishes>
    @ObservationIgnored weak var model: AppModel?
    @ObservationIgnored let recommender = Recommender()
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var jellyfin: JellyfinClient?
    @ObservationIgnored private var account: Account?
    @ObservationIgnored private var connecting: Task<Void, Never>?
    @ObservationIgnored private var refreshing: Task<Void, Never>?
    @ObservationIgnored private var refreshed = Date.distantPast
    @ObservationIgnored private var lost = Date.distantPast
    @ObservationIgnored private var recommending: Task<Void, Never>?
    /// Newer recommendations than the ones that are being looked at.
    @ObservationIgnored private var fresh: Recommended?
    @ObservationIgnored private var isLookedAt = false
    /// Whether anyone wants recommendations yet. They take a lot of asking, so it doesn't happen while the app starts.
    @ObservationIgnored private var isWanted = false
    /// Requests that are being made right now.
    @ObservationIgnored private var sending: Set<TitleID> = []
    /// Whether the full lists have been fetched, and don't only come from the last time.
    @ObservationIgnored private var hasAll = false
    /// Titles that were looked up again since the app started, because their day can change.
    @ObservationIgnored private var lookedUp: Set<TitleID> = []
    /// Whether everything that can be recommended is there, even if that's nothing.
    private(set) var hasGathered = false
    /// Where to look on the same machine as Jellyfin.
    @ObservationIgnored var port = 5055

    private struct Saved: Codable { var addresses: [URL] = []; var about: SeerrAbout?; var user: SeerrUser?; var isOff: Bool? }
    private var saved: Saved {
        get { account.flatMap { defaults.data(forKey: "seerr/" + $0.id) }.flatMap { try? JSONDecoder().decode(Saved.self, from: $0) } ?? Saved() }
        set { if let account, let data = try? JSONEncoder().encode(newValue) { defaults.set(data, forKey: "seerr/" + account.id) } }
    }

    init(defaults: UserDefaults) {
        self.defaults = defaults
        wishes = Shared(Wishes(), shelf: "bloomrequests", prefix: "wishes/", defaults: defaults)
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
        if isNew {
            connecting?.cancel()
            refreshing?.cancel()
            refreshing = nil
            connection = .looking
            client = nil; about = nil; user = nil
            library = [:]; catalog = []; copies = [:]; standings = [:]
            open = []; finished = []; failed = []; known = [:]
            seasons = nil
            recommending?.cancel()
            suggested = []; rows = []; fresh = nil
            hasLoaded = false; hasAll = false; hasGathered = false
            trouble = nil; isReached = false; knowsLibrary = false
            asking = nil; arrived = []; sending = []; lookedUp = []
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
            if error != .unreachable { self.client = nil; self.user = nil; connection = .locked(url) }
            throw error
        }
    }

    private func settle(_ client: SeerrClient, _ url: URL, _ about: SeerrAbout, _ user: SeerrUser) {
        let isNew = self.user?.id != user.id || connection != .on
        // What was asked at the address from before may never answer, and nobody should wait for it.
        refreshing?.cancel()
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
        if isNew { refreshed = .distantPast }
        Task { await refresh(); if isWanted { await prepare() } }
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
        standings = [:]; open = []; finished = []; failed = []
        rows = []; fresh = nil
        hasLoaded = false; hasAll = false; hasGathered = false
        trouble = nil; isReached = false; asking = nil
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
        await titles.load(request, from: jellyfin)
        guard let items = titles.value, self.jellyfin === jellyfin else { return }
        // One that was given up on has only the copy from the last time.
        let isFresh = titles.failure == nil && !Task.isCancelled
        if items != catalog { await use(items) }
        if isFresh, self.jellyfin === jellyfin { knowsLibrary = true; arrived.subtract(new) }
    }

    /// Asks the server itself whether it has a title, for when what's remembered isn't good enough.
    private func isInLibrary(_ title: TitleID) async throws -> Bool {
        guard let jellyfin else { throw SeerrError.unreachable }
        let items = try await PageRequest.titles(user: jellyfin.userID).fetch(jellyfin)
        guard self.jellyfin === jellyfin else { throw CancellationError() }
        if items != catalog { await use(items) }
        knowsLibrary = true
        return copy(of: title) != nil
    }

    /// Titles came or went, so what's here has to be asked for again. Not before anyone needed it, though.
    func libraryChanged() async { if !catalog.isEmpty { await loadLibrary() } }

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
        if case let .there(id?) = standings[title] { return copies[id] }
        return nil
    }

    /// The copy that's in the library, for a title that came from Seerr and has arrived since.
    func resolve(_ item: Item) -> Item { item.isListed ? item.titleID.flatMap(copy) ?? item : item }

    /// How far along a title is that can't be played. Nothing for what's in the library, and for what isn't a film or a show.
    func standing(_ item: Item) -> Standing? {
        guard item.isListed, let title = item.titleID, copy(of: title) == nil else { return nil }
        return hasGone(title) ? .missing : standings[title] ?? .missing
    }

    /// Whether Seerr thinks that something is there and it isn't. It only looks once a day.
    private func hasGone(_ title: TitleID) -> Bool {
        guard case .there = standings[title] else { return false }
        return knowsLibrary && !arrived.contains(title) && copy(of: title) == nil
    }

    /// A list that was made a while ago as it would be now: with what has arrived since, and without what has gone.
    func current(_ items: [Item]) -> [Item] {
        items.compactMap { item in
            let now = resolve(item)
            guard now.isListed else { return catalog.isEmpty ? now : copies[now.id] }
            return isOn && !isDismissed(now) ? now : nil
        }
    }

    // MARK: Following requests

    /// Every list that Seerr sends says how far along its titles are.
    func learn(_ titles: [SeerrTitle]) {
        var new = standings
        for found in titles { if let title = found.titleID { new[title] = found.mediaInfo.flatMap { $0.standing == .missing ? nil : $0.standing } } }
        // Seasons of a show can be asked for one by one.
        for (title, requests) in Dictionary(grouping: open + failed, by: \.titleID) { if let title { new[title] = requests.map(\.standing).max { $0.rank < $1.rank } } }
        if new != standings { standings = new }
    }

    private var pause: Double { standings.values.contains(where: \.isDownloading) ? 8 : 25 }

    /// Keeps what's on the screen up to date for as long as it's there.
    func follow(all: Bool = false) async {
        while !Task.isCancelled {
            await refresh(all: all)
            try? await Task.sleep(for: .seconds(pause))
        }
    }

    func refresh(all: Bool = false, now: Bool = false) async {
        while let running = refreshing { await running.value; if refreshing == running { refreshing = nil } }
        guard let client, connection == .on, now || (all && !hasAll) || Date.now.timeIntervalSince(refreshed) > 4 else { return }
        let task = Task { await load(client, all: all) }
        refreshing = task
        await task.value
        if refreshing == task { refreshing = nil }
    }

    private func load(_ client: SeerrClient, all: Bool) async {
        do {
            async let missing = client.requests(.unavailable, count: 60)
            async let done = all ? client.requests(.available, count: 40) : nil
            async let broken = all ? client.requests(.failed, count: 20) : nil
            // Not everyone may see what others asked for, and some things come without a request. It can do without this list.
            async let coming = try? client.underway()
            let (new, ready, some, underway) = try await (missing, done, broken, coming)
            guard self.client === client else { return }
            let before = open
            var bad = some, gone = Set(before.compactMap(\.titleID)).subtracting(new.compactMap(\.titleID))
            // What's gone from the list has arrived or has failed.
            if bad == nil, !gone.isEmpty { bad = try await client.requests(.failed, count: 20) }
            guard self.client === client else { return }
            if let underway {
                let still = Set((underway.compactMap(\.titleID)) + new.compactMap(\.titleID)).union(sending)
                gone.formUnion(standings.filter { $0.value.isOnItsWay && !still.contains($0.key) }.keys)
            }
            gone.subtract((bad ?? []).compactMap(\.titleID))
            refreshed = .now
            isReached = true; trouble = nil
            defer { keep() }
            withAnimation(Motion.arrive) {
                if open != new { open = new }
                if let ready, finished != ready { finished = ready }
                if let bad, failed != bad { failed = bad }
                if all { hasLoaded = true; hasAll = true }
                if let underway { learn(underway: underway) }
                learn([])
            }
            await name((new + (ready ?? []) + (bad ?? [])).compactMap(\.titleID), client)
            if !gone.isEmpty { await arrive(gone, before, client) }
        } catch SeerrError.unreachable {
            guard self.client === client else { return }
            isReached = false; trouble = SeerrError.unreachable.localizedDescription
            // At home and outside it has different addresses.
            if Date.now.timeIntervalSince(lost) > 30 { lost = .now; connect() }
        } catch is CancellationError {
        } catch { if self.client === client { trouble = error.localizedDescription } }
    }

    private func learn(underway: [SeerrMedia]) {
        var new = standings
        for media in underway { if let title = media.titleID { new[title] = media.standing } }
        if new != standings { standings = new }
    }

    /// What was asked for and isn't on the list any more is there now, or was turned down.
    /// - Parameter before: the requests there were until now.
    private func arrive(_ titles: Set<TitleID>, _ before: [SeerrRequest], _ client: SeerrClient) async {
        var isThere = false
        for title in titles {
            guard let media = try? await client.details(title).mediaInfo ?? SeerrMedia() else { continue }
            guard self.client === client else { return }
            standings[title] = media.standing == .missing ? nil : media.standing
            guard case .there = media.standing else { continue }
            isThere = true
            arrived.insert(title)
            let own = before.filter { $0.titleID == title }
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
        async let recommended: Recommended? = DiskCache.shared.read("recommended/" + account.id)
        let (before, liked) = await (asked, recommended)
        guard self.account?.id == account.id else { return }
        if let before, isOn {
            for item in before.known { if let title = item.titleID, known[title] == nil { known[title] = item } }
            if refreshed == .distantPast { open = before.open; finished = before.finished; failed = before.failed; hasLoaded = true; learn([]) }
        }
        if let liked {
            if suggested.isEmpty { suggested = liked.suggested }
            if rows.isEmpty, isOn { rows = liked.rows }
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
        guard let title = item.titleID else { return }
        guard title.isShow else { return send(item, title, seasons: []) }
        guard asking == nil else { return }
        let id = account?.id, page = model?.page.id
        // By the time Seerr answers, someone may be looking at something else, or be someone else.
        func isStillWanted() -> Bool { account?.id == id && model?.page.id == page && model?.accounts.locked == nil }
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
                    model?.show(failed.count == 1 ? "The request for season \(failed[0].number) failed." : "The requests for \(failed.count) seasons failed.", answers: [.init(title: "Requests") { [weak self] in self?.model?.open(.requests) }], for: 6)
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
        closeSeasons()
        if !choice.chosen.isEmpty { send(choice.item, choice.title, seasons: choice.chosen.sorted()) }
    }

    func closeSeasons() { withAnimation(.easeOut(duration: 0.2)) { seasons = nil } }

    private func send(_ item: Item, _ title: TitleID, seasons: [Int]) {
        guard let client else { return offerToConnect() }
        let before = standings[title], isBack = hasGone(title), id = account?.id, name = user?.id
        // The app may have connected anew in the meantime, and that changes nothing about the request.
        func isSame() -> Bool { isOn && account?.id == id && user?.id == name }
        withAnimation(Motion.arrive) {
            if copy(of: title) == nil { standings[title] = .requested; known[title] = item.brief }
        }
        sending.insert(title)
        Task {
            do {
                if isBack { try await startOver(title, client) }
                let made = try await client.request(title, seasons: seasons)
                guard isSame() else { return }
                withAnimation(Motion.arrive) { open.removeAll { $0.id == made.id }; open.insert(made, at: 0); learn([]) }
                sending.remove(title)
                if copy(of: title) != nil { model?.show(seasons.count == 1 ? "Requested season \(seasons[0])" : "Requested \(seasons.count) seasons") }
                await refresh(now: true)
            } catch {
                guard isSame() else { return }
                sending.remove(title)
                withAnimation(Motion.arrive) { standings[title] = before }
                model?.show(error.localizedDescription)
                // Someone else may have asked for it in the meantime.
                if error as? SeerrError != .unreachable { await refresh(now: true) }
            }
        }
    }

    /// Seerr takes a request for something it thinks is there, but doesn't have it fetched. So it has to forget about it first.
    private func startOver(_ title: TitleID, _ client: SeerrClient) async throws {
        guard let media = try await client.details(title).mediaInfo, let number = media.id, case .there = media.standing else { return }
        guard user?.manages == true else { throw SeerrError.refused("Seerr hasn't noticed yet that it's gone. It looks once a day.") }
        guard try await !isInLibrary(title) else { throw SeerrError.refused("It's in your library.") }
        try await client.forget(number)
    }

    /// The requests for a title that can still be taken back.
    func requests(for title: TitleID) -> [SeerrRequest] { (open + failed).filter { $0.titleID == title && canCancel($0) } }
    func canCancel(_ request: SeerrRequest) -> Bool { user?.canCancel(request) == true }

    /// The one that failed, for whoever may have it tried again.
    func failure(of title: TitleID?) -> SeerrRequest? { user?.manages == true ? failed.first { $0.titleID == title } : nil }

    /// Whether what's being fetched for a request can be stopped with it. A show comes as a whole, so with it would go the seasons that are there already.
    private func canStop(_ request: SeerrRequest) -> Bool {
        guard let title = request.titleID, !title.isShow, user?.manages == true, request.canRemove == true, request.media?.status == 3, request.media?.id != nil else { return false }
        return copy(of: title) == nil
    }

    /// Stopping a film deletes what there is of it. What's on the screen can be from before it arrived, so both servers are asked again right before.
    /// - Returns: whether nothing more is coming.
    private func stop(_ request: SeerrRequest, _ client: SeerrClient) async throws -> Bool {
        guard let title = request.titleID, let number = request.media?.id, let now = try await client.details(title).mediaInfo else { return false }
        if case .there = now.standing { return true }
        guard now.id == number, now.status == 3 else { return false }
        if try await isInLibrary(title) { return true }
        try await client.removeFiles(of: number)
        return true
    }

    func cancel(_ requests: [SeerrRequest]) {
        guard let client, !requests.isEmpty else { return }
        let gone = Set(requests.map(\.id)), titles = Set(requests.compactMap(\.titleID))
        // Only what was approved can be on its way.
        let stoppable = requests.filter(canStop), comesAnyway = requests.contains { $0.status == 2 && $0.canRemove == true && !canStop($0) }
        withAnimation(Motion.arrive) {
            open.removeAll { gone.contains($0.id) }
            failed.removeAll { gone.contains($0.id) }
            for title in titles where !open.contains(where: { $0.titleID == title }) { standings[title] = nil }
        }
        Task {
            do {
                var isStopped = !comesAnyway
                for request in stoppable { do { if try await !stop(request, client) { isStopped = false } } catch SeerrError.unreachable { throw SeerrError.unreachable } catch { isStopped = false } }
                for request in requests { try await client.cancel(request.id) }
                model?.show(isStopped ? "Request cancelled" : "Request cancelled. What's already downloading may still arrive.")
            } catch { model?.show(error.localizedDescription) }
            await refresh(all: hasLoaded, now: true)
        }
    }

    func answer(_ request: SeerrRequest, approves: Bool) {
        guard let client else { return }
        Task {
            do { try await client.answer(request.id, approves: approves) } catch { model?.show(error.localizedDescription) }
            await refresh(all: hasLoaded, now: true)
        }
    }

    func retry(_ request: SeerrRequest) {
        guard let client else { return }
        Task {
            do { try await client.retry(request.id) } catch { model?.show(error.localizedDescription) }
            await refresh(all: hasLoaded, now: true)
        }
    }

    // MARK: Recommendations

    private struct Recommended: Codable { var suggested: [Item]; var rows: [TitleRow] }

    /// Gets what the recommendations are made from, a little at a time.
    func prepare() async {
        isWanted = true
        await loadLibrary()
        await loadHistory()
        guard let client, isOn else { return }
        // What was collected before can do for now, such as after connecting again.
        if rows.isEmpty { recommend() }
        await refresh(all: true)
        if knowsLibrary { await recommender.gather(client) }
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
        isLookedAt = on
        guard let new = fresh else { return }
        fresh = nil
        if new.suggested != suggested { suggested = new.suggested }
        if new.rows != rows { rows = new.rows }
    }

    /// Works them out again, once whatever changed has settled.
    private func recommend() {
        recommending?.cancel()
        recommending = Task {
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled, let account else { return }
            let mine = (open + failed + finished).filter { $0.requestedBy?.id == user?.id }.compactMap { request in request.titleID.map { ($0, request.createdAt.flatMap(parseDate)) } }
            let anyone = Set((open + failed).compactMap(\.titleID)), dismissed = Set(wishes.value.dismissed)
            let next = await recommender.suggestions(), beyond = isOn ? await recommender.rows(asked: mine, skip: anyone, dismissed: dismissed) : []
            guard !Task.isCancelled, self.account?.id == account.id else { return }
            let new = Recommended(suggested: next.isEmpty && catalog.isEmpty ? suggested : next, rows: beyond.isEmpty && isOn ? rows : beyond)
            withAnimation(Motion.arrive) {
                if suggested.isEmpty || !isLookedAt { suggested = new.suggested }
                if rows.isEmpty || !isLookedAt { rows = new.rows }
            }
            fresh = isLookedAt ? new : nil
            await DiskCache.shared.write(new, "recommended/" + account.id)
        }
    }

    private struct Related: Codable { var date: Date; var items: [Item]; var isWhole: Bool }
    private func relatedKey(_ item: Item) -> String { "related/" + (jellyfin?.userID ?? PageStore.shared.user) + item.id }

    /// What was last found to be like a title, without waiting for anything.
    func knownRelated(to item: Item) -> [Item] { (PageStore.shared.value(relatedKey(item)) as Related?)?.items ?? [] }

    /// What's like a title, from the library and beyond it. It hardly changes, so it's only worked out again after two weeks.
    /// - Parameter meanwhile: gets what the library alone has when Seerr takes long to answer.
    func related(to item: Item, meanwhile: @escaping @MainActor ([Item]) -> Void = { _ in }) async -> [Item] {
        let key = relatedKey(item)
        var kept: Related? = PageStore.shared.value(key)
        if kept == nil { kept = await DiskCache.shared.read(key); if let kept { PageStore.shared.set(kept, key) } }
        if let kept, kept.isWhole, Date.now.timeIntervalSince(kept.date) < 14 * 86400 { return kept.items }
        // It may have been added since the library was last asked for.
        if catalog.isEmpty || !item.isListed && copies[item.id] == nil { await loadLibrary() }
        let own = copies[item.id] ?? item, client = isOn && isReached ? client : nil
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
        // One with something lacking is still better than one from the library alone.
        if let kept, found.items.isEmpty || !found.isWhole && (kept.isWhole || !found.isMixed) { return kept.items }
        let new = Related(date: .now, items: found.items, isWhole: found.isWhole)
        PageStore.shared.set(new, key)
        if found.isWhole { await DiskCache.shared.write(new, key) }
        return found.items
    }

    /// What someone made or was in that people know them for, the best known first.
    static func known(for work: SeerrWork) -> [Item] {
        let parts = (work.cast ?? []).filter { title in
            // Being a guest somewhere says nothing about an actor.
            !(title.genreIds ?? []).contains { [10767, 10763, 10764].contains($0) } && !["self", "himself", "herself", "themselves"].contains { (title.character ?? "").lowercased().hasPrefix($0) }
        }
        let made = (work.crew ?? []).filter { ["Director", "Writer", "Screenplay", "Creator", "Novel"].contains($0.job ?? "") }
        var seen = Set<TitleID>()
        return (parts + made).filter { $0.adult != true && $0.posterPath != nil }.sorted { ($0.voteCount ?? 0) > ($1.voteCount ?? 0) }
            .filter { $0.titleID.map { seen.insert($0).inserted } ?? false }.compactMap { Item($0) }
    }

    // MARK: Taste

    func isDismissed(_ item: Item) -> Bool { wishes.value.dismissed.contains(item.id) }

    func dismiss(_ item: Item) {
        withAnimation(Motion.arrive) { wishes.change { $0.dismiss(item.id) } }
        model?.show("You won't be recommended \(item.title) again", answers: [.init(title: "Undo") { [weak self] in
            withAnimation(Motion.arrive) { self?.wishes.change { $0.dismissed.removeAll { $0 == item.id } } }
            self?.model?.dismissNotice()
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
