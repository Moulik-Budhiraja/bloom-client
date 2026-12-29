import Foundation

/// Jellyfin keeps one last play per item. A play count includes other years, too.
struct WrappedYear: Sendable {
    struct Show: Sendable {
        var item: Item
        var count = 0
    }

    let year: Int
    private(set) var movies = 0
    private(set) var episodes = 0
    private(set) var seconds = 0.0
    private(set) var films: [Item] = []
    private var series: [String: Show] = [:]
    private var genres: [String: Int] = [:]
    private var months = Array(repeating: 0, count: 12)

    var month: String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "en")
        let index = months.indices.max { months[$0] < months[$1] } ?? 0
        return calendar.monthSymbols[index]
    }
    var genre: String? {
        genres.min { a, b in a.value == b.value ? a.key.localizedCompare(b.key) == .orderedAscending : a.value > b.value }?.key
    }
    private(set) var shows: [Show] = []

    private mutating func finish() {
        shows = Array(series.values.sorted { a, b in
            a.count == b.count ? Self.before(a.item, b.item) : a.count > b.count
        }.prefix(3))
        series.removeAll()
    }

    private static func before(_ a: Item, _ b: Item) -> Bool {
        let order = a.title.localizedCompare(b.title)
        return order == .orderedSame ? a.id < b.id : order == .orderedAscending
    }

    private mutating func add(_ item: Item, month: Int) {
        months[month - 1] += 1
        seconds += max(0, item.runtime)
        for name in Set((item.genres ?? []).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }) where !name.isEmpty {
            genres[name, default: 0] += 1
        }
        if item.type == "Movie" {
            movies += 1
            guard item.runtime > 0 else { return }
            films.append(item)
            films.sort { $0.runtime == $1.runtime ? Self.before($0, $1) : $0.runtime > $1.runtime }
            if films.count > 3 { films.removeLast() }
        } else {
            episodes += 1
            guard let id = item.seriesId, !id.isEmpty, let name = item.seriesName, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            series[id, default: Show(item: Item(id: id, name: name, type: "Series"))].count += 1
            if let tag = item.seriesPrimaryImageTag { series[id]?.item.imageTags = ["Primary": tag] }
        }
    }

    /// ISO8601DateFormatter rolls February 30 into March. Check the written
    /// date before converting the timestamp to the viewer’s time zone.
    private static func lastPlay(_ stamp: String) -> Date? {
        let parts = stamp.prefix(10).split(separator: "-")
        guard parts.count == 3, let year = Int(parts[0]), year > 1, let month = Int(parts[1]), let day = Int(parts[2]),
              DateComponents(year: year, month: month, day: day).isValidDate(in: Calendar(identifier: .gregorian)) else { return nil }
        return parseDate(stamp.count == 10 ? stamp + "T00:00:00Z" : stamp)
    }

    static func load(from client: JellyfinClient, now: Date = .now, timeZone: TimeZone = .current) async throws -> [Self] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        var years: [Int: Self] = [:], seen = Set<String>()
        var offset = 0, total: Int?
        repeat {
            try Task.checkCancellation()
            let page = try await client.items([
                "includeItemTypes": "Movie,Episode", "recursive": "true", "isPlayed": "true", "collapseBoxSetItems": "false",
                "fields": "Genres", "enableImageTypes": "Primary", "sortBy": "DatePlayed,SortName", "sortOrder": "Descending,Ascending",
                "startIndex": String(offset), "limit": "500", "enableTotalRecordCount": "true",
            ])
            try Task.checkCancellation()
            total = page.totalRecordCount ?? total
            if page.items.isEmpty, offset >= (total ?? 0) { break }
            let before = seen.count
            for item in page.items where !item.id.isEmpty && seen.insert(item.id).inserted {
                guard item.type == "Movie" || item.type == "Episode", item.userData?.played == true,
                      let stamp = item.userData?.lastPlayedDate, let date = lastPlay(stamp), date <= now else { continue }
                let year = calendar.component(.year, from: date)
                years[year, default: Self(year: year)].add(item, month: calendar.component(.month, from: date))
            }
            // A server that ignores the offset would otherwise repeat the same page forever.
            guard seen.count > before else { throw JellyfinError.badResponse }
            offset += page.items.count
        } while offset < (total ?? .max)
        for key in years.keys { years[key]?.finish() }
        return years.values.sorted { $0.year > $1.year }
    }
}
