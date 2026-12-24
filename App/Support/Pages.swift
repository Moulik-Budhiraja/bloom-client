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
    /// Something changed on the server, so everything is fetched again when it's next opened. Until that's in, the last copy still shows.
    func expire() { for key in entries.keys { entries[key]?.date = .distantPast } }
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
            PageStore.shared.set(fresh, key)
            await DiskCache.shared.write(fresh, key)
        } catch is CancellationError {
        } catch { if !Task.isCancelled { withAnimation(Motion.arrive) { failure = error.localizedDescription } } }
    }

    func edit(_ change: (inout Value) -> Void) {
        guard var copy = value else { return }
        change(&copy)
        withAnimation(Motion.arrive) { value = copy }
        if let key { PageStore.shared.set(copy, key, date: .distantPast) }
    }
}

/// What each kind of page fetches. A page and the prefetcher ask in the same way, so that what one of them has serves the other.
struct PageRequest<Value: Codable & Equatable & Sendable>: Sendable {
    let key: String
    let fetch: @Sendable (JellyfinClient) async throws -> Value
}

extension PageRequest where Value == DetailData {
    static func detail(_ id: String, user: String, missing: Bool = false) -> Self {
        let key = "detail/" + user + id
        return .init(key: key) { client in
            let previous: DetailData? = await PageStore.shared.value(key)
            let item = try await client.item(id)
            var result = previous ?? DetailData(item: item)
            result.item = item
            let show = item.type == "Series" ? item.id : item.type == "Episode" ? item.seriesId : nil
            async let similar = item.type == "Episode" ? [] : try? client.similar(to: item)
            async let extras = (item.specialFeatureCount ?? 0) > 0 ? try? client.extras(id) : []
            async let trailers = (item.localTrailerCount ?? 0) > 0 ? try? client.trailers(id) : []
            async let sets = item.type == "Movie" || item.type == "Series" ? try? client.collections(containing: id) : []
            async let seasons = show == nil ? [] : try? client.seasons(of: show!, missing: missing)
            async let next = item.type == "Series" ? DetailPage.upNext(client, series: item.id) : nil
            result.seasons = await seasons ?? result.seasons
            result.upNext = await next
            if let show, let season = result.openingSeason, let episodes = try? await client.episodes(of: show, season: season.id, missing: missing) { result.episodes = [season.id: episodes] }
            result.similar = await similar ?? result.similar
            result.extras = await extras ?? result.extras
            result.trailer = await trailers?.first
            result.collections = await sets ?? result.collections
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
        .init(key: "person/" + user + id) { client in
            @Sendable func work(_ type: String) async -> [Item] {
                (try? await client.items(["personIds": id, "recursive": "true", "includeItemTypes": type, "sortBy": "PremiereDate,ProductionYear", "sortOrder": "Descending", "limit": "100"]).items) ?? []
            }
            async let movies = work("Movie")
            async let shows = work("Series")
            async let episodes = work("Episode")
            return try await Value(item: client.item(id), movies: movies, shows: shows, episodes: episodes)
        }
    }
}

extension PageRequest where Value == ArtistPage.Music {
    static func artist(_ initial: Item, user: String) -> Self {
        .init(key: "artist/" + user + initial.id) { client in
            async let item = client.item(initial.id)
            async let albums = client.items(["albumArtistIds": initial.id, "recursive": "true", "includeItemTypes": "MusicAlbum", "sortBy": "PremiereDate,ProductionYear,SortName", "sortOrder": "Descending"]).items
            async let songs = client.items(["artistIds": initial.id, "recursive": "true", "includeItemTypes": "Audio", "sortBy": "PlayCount,SortName", "sortOrder": "Descending,Ascending", "limit": "5"]).items
            async let similar = try? client.similar(to: initial)
            return try await Value(item: item, albums: albums, songs: songs, similar: similar ?? [])
        }
    }
}

extension PageRequest where Value == [Item] {
    static func suggestions(user: String) -> Self { .init(key: "suggestions/" + user) { try await $0.suggestions(types: "Movie,Series") } }

    /// Every film, show and collection, for searching without waiting.
    static func titles(user: String) -> Self {
        .init(key: "titles/" + user) { try await $0.items(["includeItemTypes": "Movie,Series,BoxSet", "recursive": "true", "sortBy": "SortName", "limit": "4000", "enableTotalRecordCount": "false", "fields": "PrimaryImageAspectRatio,OriginalTitle"]).items }
    }
}

extension Loaded {
    /// Shows the last copy and gets a new one, unless it was fetched just now.
    func load(_ request: PageRequest<Value>, from client: JellyfinClient) async {
        await load(request.key, unlessYoungerThan: 60) { try await request.fetch(client) }
    }
}
