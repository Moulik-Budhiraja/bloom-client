import Foundation
import Observation
import SwiftUI

/// How long things take, for measuring in a debug build started with BLOOM_TIMES set.
enum Stopwatch {
    #if DEBUG
    private static let isOn = ProcessInfo.processInfo.environment["BLOOM_TIMES"] != nil
    nonisolated(unsafe) private static var began = ContinuousClock.now
    static func begin(_ what: String) { if isOn { began = .now; NSLog("time: %@", what) } }
    static func note(_ what: String) { if isOn { NSLog("time: %d ms %@", Int(began.duration(to: .now) / .milliseconds(1)), what) } }
    /// Counts from when the system started the app, before any of its own code ran.
    static func launch(_ what: String) {
        guard isOn else { return }
        var info = kinfo_proc(), size = MemoryLayout<kinfo_proc>.stride, path = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        guard sysctl(&path, 4, &info, &size, nil, 0) == 0 else { return }
        let start = info.kp_proc.p_starttime
        NSLog("time: launch %d ms %@", Int((Date().timeIntervalSince1970 - Double(start.tv_sec) - Double(start.tv_usec) / 1e6) * 1000), what)
    }
    #else
    static func begin(_: String) {}
    static func note(_: String) {}
    static func launch(_: String) {}
    #endif
}

/// What pages were last seen to hold, so that one opened again or fetched ahead of time is complete in its first frame.
@MainActor
final class PageStore {
    static let shared = PageStore()
    /// Whose pages these are. Pages look for theirs before they know the account.
    var user = ""
    /// The account the home page belongs to.
    var account = ""
    private struct Entry { var value: Any; var date: Date; var used: Int }
    private var entries: [String: Entry] = [:]
    private var uses = 0
    private let limit = 160

    func value<Value>(_ key: String, as _: Value.Type = Value.self) -> Value? {
        guard var entry = entries[key], let value = entry.value as? Value else { return nil }
        uses += 1
        entry.used = uses
        entries[key] = entry
        return value
    }

    func set(_ value: Any, _ key: String, date: Date = .now) {
        uses += 1
        entries[key] = Entry(value: value, date: date, used: uses)
        guard entries.count > limit else { return }
        for (key, _) in entries.sorted(by: { $0.value.used < $1.value.used }).prefix(limit / 4) { entries[key] = nil }
    }

    func isFresh(_ key: String, within seconds: Double) -> Bool { entries[key].map { Date.now.timeIntervalSince($0.date) < seconds } ?? false }
    func has(_ key: String) -> Bool { entries[key] != nil }
    func expire(_ key: String) { entries[key]?.date = .distantPast }
    /// Something changed on the server, so everything is fetched again when it's next opened. Until that's in, the last copy still shows.
    func expire() { for key in entries.keys { expire(key) } }
    func clear() { entries = [:] }
}

/// Something a page shows: the last copy at once, then a fresh one.
@MainActor @Observable
final class Loaded<Value: Codable & Equatable & Sendable> {
    private(set) var value: Value?
    private(set) var failure: String?
    @ObservationIgnored private var key: String?

    init(_ key: String? = nil) {
        self.key = key
        value = key.flatMap { PageStore.shared.value($0) }
    }

    /// The last copy, from memory or from the disk.
    func recall(_ key: String) async {
        if self.key != key { self.key = key; value = PageStore.shared.value(key) }
        if value == nil, let saved: Value = await DiskCache.shared.read(key), self.key == key, value == nil {
            withAnimation(Motion.arrive) { value = saved }
            PageStore.shared.set(saved, key, date: .distantPast)
        }
    }

    /// - Parameters:
    ///   - age: how many seconds old a copy may be for it not to be fetched again.
    ///   - stays: keeps the copy that's shown, and the fresh one is for the next time. It's for lists the server makes up anew each time.
    func load(_ key: String, unlessYoungerThan age: Double = 0, stays: Bool = false, _ fetch: @MainActor () async throws -> Value) async {
        await recall(key)
        if value != nil, PageStore.shared.isFresh(key, within: age) { return }
        do {
            let fresh = try await fetch()
            guard !Task.isCancelled else { return }
            withAnimation(Motion.arrive) {
                failure = nil
                if fresh != value, !(stays && value != nil) { value = fresh }
            }
            PageStore.shared.set(fresh, key, date: Reach.isShort ? .distantPast : .now)
            await DiskCache.shared.write(fresh, key)
        } catch is CancellationError {
        } catch { if !Task.isCancelled { withAnimation(Motion.arrive) { failure = error.localizedDescription } } }
    }

    /// Most of it is in, which will do for a page that has nothing yet. It isn't kept for the next time.
    func fill(_ part: Value) {
        guard value == nil, !Task.isCancelled else { return }
        withAnimation(Motion.arrive) { value = part }
    }

    func edit(_ change: (inout Value) -> Void) {
        guard var copy = value else { return }
        change(&copy)
        withAnimation(Motion.arrive) { value = copy }
        if let key { PageStore.shared.set(copy, key, date: .distantPast) }
    }

    /// What's in so far, while the rest is still being fetched. It counts as old, and isn't written to the disk.
    func show(_ part: Value, _ animation: Animation? = Motion.arrive) {
        guard let key else { return }
        withAnimation(animation) { if part != value { value = part } }
        PageStore.shared.set(part, key, date: .distantPast)
    }
}

/// What each kind of page fetches. A page and the prefetcher ask in the same way, so that what one of them has serves the other.
struct PageRequest<Value: Codable & Equatable & Sendable>: Sendable {
    let key: String
    let fetch: @Sendable (JellyfinClient) async throws -> Value
}

extension PageRequest where Value == DetailData {
    /// - Parameters:
    ///   - known: the title as a list had it. What kind it is says what else to ask for, so that doesn't wait for the title itself.
    ///   - shown: what the page has already. Whatever fails this time stays as it is there.
    ///   - early: gets the page without the rows it can do without, when those take long.
    static func detail(_ id: String, user: String, missing: Bool = false, known: Item? = nil, shown: DetailData? = nil, early: @escaping @MainActor @Sendable (DetailData) -> Void = { _ in }) -> Self {
        let key = "detail/" + user + id
        return .init(key: key) { client in
            let previous = await PageStore.shared.value(key, as: DetailData.self) ?? shown
            async let title = client.item(id)
            let kind: Item
            if let known, known.type != nil, known.type != "Episode" || known.seriesId != nil { kind = known } else { kind = try await title }
            let show = kind.type == "Series" ? id : kind.type == "Episode" ? kind.seriesId : nil
            // Films and shows have a better list, which the page gets by itself.
            async let similar = ["Episode", "Movie", "Series"].contains(kind.type ?? "") ? [] : try? client.similar(to: kind)
            async let sets = kind.type == "Movie" || kind.type == "Series" ? try? client.collections(containing: id) : []
            async let seasons = show == nil ? [] : try? client.seasons(of: show!, missing: missing)
            async let next = kind.type == "Series" ? DetailPage.upNext(client, series: id, before: previous) : nil
            let item = try await title
            async let extras = (item.specialFeatureCount ?? 0) > 0 ? try? client.extras(id) : []
            async let trailers = (item.localTrailerCount ?? 0) > 0 ? try? client.trailers(id) : []
            var result = previous ?? DetailData(item: item)
            result.item = item
            result.seasons = await seasons ?? result.seasons
            let episode = await next
            result.upNext = episode?.episode
            result.isGuess = episode?.isGuess == true ? true : nil
            if let show, let season = result.openingSeason, let episodes = try? await client.episodes(of: show, season: season.id, missing: missing) { result.episodes = [season.id: episodes] }
            // The rest is waited for a little, so that it all comes at once.
            let most = result
            async let _: Void = {
                try await Task.sleep(for: .seconds(1))
                await early(most)
            }()
            result.similar = await similar ?? result.similar
            result.extras = await extras ?? result.extras
            if let found = await trailers { result.trailer = found.first }
            result.collections = await sets ?? result.collections
            // Whatever was given up on the way is missing.
            try Task.checkCancellation()
            return result
        }
    }
}

extension PageRequest where Value == DetailData {
    /// The page of a title that only Seerr knows.
    static func listed(_ title: TitleID, _ requests: Requests, user: String) -> Self {
        let key = "detail/" + user + Item.listedID(title.kind, title.id)
        return .init(key: key) { _ in
            guard let seerr = await requests.client else { throw SeerrError.unreachable }
            let details = try await seerr.details(title)
            var known = details.listed(isShow: title.isShow)
            known.mediaInfo = details.mediaInfo
            var result = DetailData(item: Item(details, isShow: title.isShow))
            if title.isShow { result.item.childCount = details.seasons(withSpecials: false).count } else { result.release = details.homeRelease() }
            if let set = details.collection, let id = set.id, let name = set.name {
                let parts = try? await seerr.parts(of: id)
                if let parts, parts.count > 1 {
                    result.set = TitleRow(title: name, items: parts.compactMap { Item($0) })
                    await requests.learn(parts)
                } else if parts == nil { result.set = await PageStore.shared.value(key, as: DetailData.self)?.set }
            }
            await requests.learn([known])
            return result
        }
    }
}

extension PageRequest where Value == CollectionPage.Contents {
    static func collection(_ id: String, user: String) -> Self {
        .init(key: "set/" + user + id) { client in
            async let item = client.item(id)
            async let items = client.items(["parentId": id, "sortBy": "PremiereDate,ProductionYear,SortName"]).items
            return try await Value(item: item, items: items)
        }
    }

    static func album(_ initial: Item, user: String) -> Self {
        .init(key: "album/" + user + initial.id) { client in
            async let item = client.item(initial.id)
            async let songs = QueueBuilder(client: client).contents(of: initial)
            return try await Value(item: item, items: songs)
        }
    }
}

extension PageRequest where Value == PersonPage.Work {
    static func person(_ id: String, user: String) -> Self {
        let key = "person/" + user + id
        return .init(key: key) { client in
            // What the server can't be asked for stays as it was.
            let before: Value? = await PageStore.shared.value(key)
            @Sendable func work(_ type: String, _ old: [Item]?) async -> [Item] {
                (try? await client.items(["personIds": id, "recursive": "true", "includeItemTypes": type, "sortBy": "PremiereDate,ProductionYear", "sortOrder": "Descending", "limit": "100"]).items) ?? old ?? []
            }
            async let movies = work("Movie", before?.movies)
            async let shows = work("Series", before?.shows)
            async let episodes = work("Episode", before?.episodes)
            return try await Value(item: client.item(id), movies: movies, shows: shows, episodes: episodes)
        }
    }
}

extension PageRequest where Value == PersonPage.Work {
    /// Someone from the cast of a title that isn't in the library.
    static func listedPerson(_ number: Int, _ requests: Requests, user: String) -> Self {
        .init(key: "person/" + user + Item.listedID("person", number)) { _ in
            guard let seerr = await requests.client else { throw SeerrError.unreachable }
            async let person = seerr.person(number)
            async let work = seerr.work(of: number)
            let all = try await work, known = await Requests.known(for: all)
            await requests.learn((all.cast ?? []) + (all.crew ?? []))
            return try await Value(item: Item(person), movies: known.filter { $0.type == "Movie" }, shows: known.filter { $0.type == "Series" }, episodes: [])
        }
    }
}

extension PageRequest where Value == ArtistPage.Music {
    static func artist(_ initial: Item, user: String) -> Self {
        let key = "artist/" + user + initial.id
        return .init(key: key) { client in
            let before: Value? = await PageStore.shared.value(key)
            async let item = client.item(initial.id)
            async let albums = client.items(["albumArtistIds": initial.id, "recursive": "true", "includeItemTypes": "MusicAlbum", "sortBy": "PremiereDate,ProductionYear,SortName", "sortOrder": "Descending"]).items
            async let songs = client.items(["artistIds": initial.id, "recursive": "true", "includeItemTypes": "Audio", "sortBy": "PlayCount,SortName", "sortOrder": "Descending,Ascending", "limit": "5"]).items
            async let similar = try? client.similar(to: initial)
            return try await Value(item: item, albums: albums, songs: songs, similar: similar ?? before?.similar ?? [])
        }
    }
}

extension PageRequest where Value == [Item] {
    /// Every film, show and collection there is, also the films a server shows as one collection, for searching without waiting, for knowing what's there already and for working out what someone might like.
    static func titles(user: String) -> Self {
        .init(key: "catalog/" + user) { try await $0.items(["includeItemTypes": "Movie,Series,BoxSet", "recursive": "true", "sortBy": "SortName", "collapseBoxSetItems": "false", "enableTotalRecordCount": "false", "fields": "PrimaryImageAspectRatio,OriginalTitle,ProviderIds,Genres,Tags,Studios,DateCreated,RecursiveItemCount"]).items }
    }

    /// What was played, the latest first.
    static func history(user: String) -> Self {
        .init(key: "history/" + user) { try await $0.items(["includeItemTypes": "Movie,Episode", "recursive": "true", "isPlayed": "true", "sortBy": "DatePlayed", "sortOrder": "Descending", "limit": "300", "enableTotalRecordCount": "false", "fields": "", "enableImages": "false"]).items }
    }
}

extension Loaded {
    /// Shows the last copy and gets a new one, unless it was fetched just now. A page that asks again lacks something, so that copy won't do.
    func load(_ request: PageRequest<Value>, from client: JellyfinClient) async {
        await load(request.key, unlessYoungerThan: Reach.isAgain ? 0 : 60) { try await request.fetch(client) }
    }
}
