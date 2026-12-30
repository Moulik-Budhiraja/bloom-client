import Foundation

/// Works out what "Play" means for each kind of item.
struct QueueBuilder: Sendable {
    let client: JellyfinClient

    /// Fails when the server doesn't say what goes with an item. There may be another address to ask before it plays alone.
    func build(for item: Item, shuffled: Bool = false) async throws -> ([Item], Int) {
        switch item.type {
        case "Episode":
            guard !shuffled, let series = item.seriesId else { return ([item], 0) }
            let episodes = try await client.episodes(of: series).filter { !$0.isMissing }
            guard let index = episodes.firstIndex(where: { $0.id == item.id }) else { return ([item], 0) }
            // Specials come first in the list, and shouldn't follow the last regular episode or be reached from the first.
            if item.parentIndexNumber != 0 {
                let regular = episodes.filter { $0.parentIndexNumber != 0 }
                return Self.withoutCopies(regular, start: regular.firstIndex { $0.id == item.id } ?? 0)
            }
            return Self.withoutCopies(episodes, start: index)
        case "Series":
            async let episodesTask = client.episodes(of: item.id)
            async let nextTask = shuffled ? nil : (try? await client.nextUp(series: item.id, limit: 1).first)
            let episodes = try await episodesTask.filter { !$0.isMissing && $0.parentIndexNumber != 0 }
            if shuffled { return (Self.withoutCopies(episodes, start: 0).0.shuffled(), 0) }
            let next = await nextTask
            let resuming = episodes.firstIndex { $0.resumePosition > 0 }
            let start = resuming ?? next.flatMap { next in episodes.firstIndex { $0.id == next.id } } ?? episodes.firstIndex { !$0.isPlayed } ?? 0
            return Self.withoutCopies(episodes, start: start)
        case "Season":
            let episodes = try await client.episodes(of: item.seriesId ?? item.parentId ?? "", season: item.id).filter { !$0.isMissing }
            if shuffled { return (Self.withoutCopies(episodes, start: 0).0.shuffled(), 0) }
            return Self.withoutCopies(episodes, start: episodes.firstIndex { $0.resumePosition > 0 } ?? episodes.firstIndex { !$0.isPlayed } ?? 0)
        case "TvChannel", "LiveTvChannel":
            // The other channels come along so that next and previous change channel.
            let channels = try await client.channels()
            guard let index = channels.firstIndex(where: { $0.id == item.id }) else { return ([item], 0) }
            return (channels, index)
        default:
            if item.isFolder == true || item.isPlayableFolder {
                let items = try await contents(of: item)
                return (shuffled ? items.shuffled() : items, 0)
            }
            if item.type == "Movie" || item.type == "Video", (item.partCount ?? 1) > 1 {
                return ([item] + (try await client.additionalParts(item.id)), 0)
            }
            if let channel = Self.channel(of: item) { return try await build(for: channel) }
            return ([item], 0)
        }
    }

    /// What plays when nobody can say what goes with it. Nothing for a folder, because only the server knows what's inside.
    static func alone(_ item: Item) -> ([Item], Int)? { item.isFolder == true || item.isPlayableFolder ? nil : ([channel(of: item) ?? item], 0) }

    /// The channel a programme is on.
    private static func channel(of item: Item) -> Item? { item.isProgram ? item.channelId.map { Item(id: $0, name: item.channelName, type: "TvChannel") } : nil }

    /// A library can hold the same episode twice, say in 1080p and 4K. Plays each one once, staying with the copy that was started.
    static func withoutCopies(_ episodes: [Item], start: Int) -> ([Item], Int) {
        guard episodes.indices.contains(start) else { return (episodes, 0) }
        func number(_ item: Item) -> String { item.indexNumber.map { "\(item.parentIndexNumber ?? -1)/\($0)" } ?? item.id }
        let copies = Dictionary(grouping: episodes, by: number), first = episodes[start]
        let place = copies[number(first)]?.firstIndex { $0.id == first.id } ?? 0
        let kept = episodes.filter { episode in
            let same = copies[number(episode)] ?? []
            return same[min(place, same.count - 1)].id == episode.id
        }
        return (kept, kept.firstIndex { $0.id == first.id } ?? 0)
    }

    /// A list another device asked for. For an episode the server sends the rest of the show along, copies included.
    static func sent(_ items: [Item], start: Int) -> ([Item], Int) {
        guard let show = items.first?.seriesId, items.allSatisfy({ $0.type == "Episode" && $0.seriesId == show }) else { return (items, start) }
        return withoutCopies(items, start: start)
    }

    /// Everything playable inside a folder, in its natural order.
    func contents(of item: Item) async throws -> [Item] {
        switch item.type {
        case "Series": return try await client.episodes(of: item.id).filter { !$0.isMissing }
        case "Season": return try await client.episodes(of: item.seriesId ?? item.parentId ?? "", season: item.id).filter { !$0.isMissing }
        case "Playlist": return try await client.playlistItems(item.id)
        case "MusicAlbum":
            return try await client.items(["parentId": item.id, "recursive": "true", "includeItemTypes": "Audio",
                                           "sortBy": "ParentIndexNumber,IndexNumber,SortName"]).items
        case "MusicArtist":
            return try await client.items(["artistIds": item.id, "recursive": "true", "includeItemTypes": "Audio",
                                           "sortBy": "PremiereDate,ProductionYear,Album,ParentIndexNumber,IndexNumber", "limit": "1000"]).items
        case "MusicGenre", "Genre":
            return try await client.items(["genreIds": item.id, "recursive": "true", "limit": "300", "sortBy": "Random",
                                           "includeItemTypes": item.type == "MusicGenre" ? "Audio" : "Movie,Episode"]).items
        case "BoxSet":
            let children = try await client.items(["parentId": item.id, "sortBy": "PremiereDate,ProductionYear,SortName"]).items
            var result: [Item] = []
            for child in children { result += child.isFolder == true ? try await contents(of: child) : [child] }
            return result
        default:
            return try await client.items(["parentId": item.id, "recursive": "true", "filters": "IsNotFolder", "limit": "1000",
                                           "sortBy": "SortName"]).items.filter { !$0.isMissing && ($0.isAudio || $0.isVideo) }
        }
    }
}
