import Foundation

/// One download that's on its way into the library: a film, an episode or a whole season in one piece.
struct Arrival: Hashable, Identifiable, Sendable {
    /// The one that says most about how it's going comes first.
    enum State: Int, Sendable { case moving, adding, stalled, paused, queued }
    struct Episode: Hashable, Comparable, Sendable {
        let season: Int, number: Int
        static func < (a: Self, b: Self) -> Bool { (a.season, a.number) < (b.season, b.number) }
    }

    let id: String
    var episodes: [Episode] = []
    var size = 0.0, left = 0.0
    var state = State.queued
    var until: Date?
    var transfer: Transfer?
    /// From 0 to 1.
    var share: Double { size > 0 ? 1 - left / size : 0 }

    /// What's in it, for a show. The season is only named where there's more than one.
    func name(withSeason: Bool) -> String {
        guard let first = episodes.min(), let last = episodes.max() else { return "Download" }
        if first.season != last.season { return "Seasons \(first.season) to \(last.season)" }
        if episodes.count == 1 { return withSeason ? "S\(first.season) E\(first.number)" : "Episode \(first.number)" }
        return withSeason ? "Season \(first.season)" : "Episodes \(first.number) to \(last.number)"
    }
}

extension SeerrMedia {
    /// What's coming in for it. Every episode of a season that comes in one piece is on Seerr's list with the size of the whole.
    var arrivals: [Arrival] {
        var found: [Arrival] = []
        for (place, part) in (downloadStatus ?? []).enumerated() {
            let id = part.downloadId ?? "\(place)", episode = part.episode.flatMap { episode in episode.seasonNumber.flatMap { season in episode.episodeNumber.map { Arrival.Episode(season: season, number: $0) } } }
            if let known = found.firstIndex(where: { $0.id == id }) { if let episode, !found[known].episodes.contains(episode) { found[known].episodes.append(episode) }; continue }
            let size = max(0, part.size ?? 0), left = min(size, max(0, part.sizeLeft ?? size))
            let state: Arrival.State = switch part.status?.lowercased() {
            case "completed", "importpending", "importing", "imported": .adding
            case "paused": .paused
            case "queued", "delay": .queued
            case "warning", "failed", "downloadclientunavailable": .stalled
            default: size == 0 ? .queued : left == 0 ? .adding : .moving
            }
            found.append(Arrival(id: id, episodes: [episode].compactMap { $0 }, size: size, left: left, state: state, until: part.estimatedCompletionTime.flatMap(parseDate)))
        }
        return found.sorted { ($0.episodes.min() ?? .init(season: 0, number: 0)) < ($1.episodes.min() ?? .init(season: 0, number: 0)) }
    }
}

extension [Arrival] {
    /// With a size for each one: Seerr doesn't know it for some that haven't started, and those count as much as the others do on average.
    private var sized: [Arrival] {
        let known = filter { $0.size > 0 }, episodes = known.reduce(0) { $0 + Swift.max(1, $1.episodes.count) }
        guard episodes > 0, known.count < count else { return self }
        let usual = known.reduce(0) { $0 + $1.size } / Double(episodes)
        return map { part in
            guard part.size == 0 else { return part }
            var part = part
            part.size = usual * Double(Swift.max(1, part.episodes.count))
            part.left = part.state == .adding ? 0 : part.size
            return part
        }
    }

    var share: Double? {
        let all = sized, size = all.reduce(0) { $0 + $1.size }
        return size > 0 ? 1 - all.reduce(0) { $0 + $1.left } / size : nil
    }

    /// When all of it should be there. What's queued comes after what's coming in now, at the same speed.
    func until(now: Date = .now) -> Date? {
        let all = sized, moving = all.compactMap { part in part.state == .moving ? part.until.map { (left: part.left, until: $0) } : nil }.filter { $0.until > now }
        guard let last = moving.map(\.until).max() else { return nil }
        let speed = moving.reduce(0) { $0 + $1.left / $1.until.timeIntervalSince(now) }, queued = all.filter { $0.state == .queued }.reduce(0) { $0 + $1.left }
        guard speed > 0, queued > 0 else { return last }
        // To the minute, or it would be another date every time someone looks.
        let end = now.timeIntervalSinceReferenceDate + (queued + moving.reduce(0) { $0 + $1.left }) / speed
        return Swift.max(last, Date(timeIntervalSinceReferenceDate: (end / 60).rounded() * 60))
    }

    var state: Arrival.State { filter { $0.state != .adding }.map(\.state).min { $0.rawValue < $1.rawValue } ?? (isEmpty ? .queued : .adding) }

    /// How it's going, all of them taken together.
    func text(now: Date = .now) -> String {
        if count == 1, let transfer = first?.transfer {
            return [transfer.stage.label, transfer.fraction.map(DownloadWords.percent), transfer.rate, transfer.remaining].compactMap { $0 }.joined(separator: " · ")
        }
        let percent = share.flatMap { $0 >= 0.01 ? DownloadWords.percent($0) : nil }
        switch state {
        case .adding: return DownloadWords.adding
        case .queued: return percent.map { "\($0), queued" } ?? "Queued"
        case .paused: return percent.map { "Paused at \($0)" } ?? "Paused"
        case .stalled: return percent.map { "\($0), stalled" } ?? "Stalled"
        case .moving:
            return [percent ?? "0%", until(now: now).map { Format.left($0.timeIntervalSince(now)) }].compactMap { $0 }.joined(separator: ", ")
        }
    }
}

/// Everything that was asked for of one title, or that comes in for it.
struct Wish: Identifiable, Equatable {
    let title: TitleID
    var requests: [SeerrRequest] = []
    var arrivals: [Arrival] = []
    var id: TitleID { title }

    /// Of several requests the one that needs someone to do something comes first.
    var standing: Standing { requests.map(\.standing).max { $0.rank < $1.rank } ?? .requested }
    var seasons: [Int] { Array(Set(requests.flatMap(\.seasonNumbers) + arrivals.flatMap { $0.episodes.map(\.season) })).sorted() }

    /// Someone can ask for the seasons of a show one after the other, and that's still one show.
    /// - Parameter arrivals: also what comes in without anyone having asked for it here.
    static func all(_ requests: [SeerrRequest], _ arrivals: [TitleID: [Arrival]]) -> [Wish] {
        var all: [Wish] = []
        for request in requests {
            guard let title = request.titleID else { continue }
            if let place = all.firstIndex(where: { $0.title == title }) { all[place].requests.append(request) } else { all.append(Wish(title: title, requests: [request], arrivals: arrivals[title] ?? [])) }
        }
        let others = arrivals.filter { title, _ in !all.contains { $0.title == title } }.sorted { $0.key.path < $1.key.path }
        return all + others.map { Wish(title: $0.key, arrivals: $0.value) }
    }

    /// Two titles at TMDB can be the same one in the library.
    static func once(_ items: [Item]) -> [Item] { var seen = Set<String>(); return items.filter { seen.insert($0.id).inserted } }
    static func titles(_ all: [SeerrRequest]) -> [TitleID] { var seen = Set<TitleID>(); return all.compactMap(\.titleID).filter { seen.insert($0).inserted } }

    /// The requests that someone still has to approve.
    var undecided: [SeerrRequest] { requests.filter { $0.standing == .waiting } }
    /// Whether that's only some of it, such as one season of a show that otherwise comes in already.
    var isPartlyDecided: Bool { !undecided.isEmpty && (undecided.count < requests.count || !arrivals.isEmpty) }
    /// The same without what still has to be approved.
    var decided: Wish { var wish = self; wish.requests.removeAll { $0.standing == .waiting }; return wish }

    /// The companion remembers recent imports even after the last transfer has finished.
    var recentlyImported: Bool { !arrivals.isEmpty && arrivals.allSatisfy { $0.transfer?.stage == .ready } }

    /// What comes in, with what moves at the top.
    static func coming(_ all: [Wish]) -> [Wish] {
        all.enumerated().filter { !$0.element.arrivals.isEmpty && !$0.element.recentlyImported }
            .sorted { ($0.element.arrivals.state.rawValue, $0.offset) < ($1.element.arrivals.state.rawValue, $1.offset) }.map(\.element)
    }

    /// What nothing comes in for yet: first what someone has to do something about, and last what isn't out.
    static func waiting(_ all: [Wish], release: (TitleID) -> Date?, now: Date = .now) -> [Wish] {
        func rank(_ wish: Wish) -> (Int, Date) {
            switch wish.standing {
            case .waiting: (0, .distantPast)
            case .failed: (1, .distantPast)
            default: release(wish.title).map { $0 > now ? (3, $0) : (2, .distantPast) } ?? (2, .distantPast)
            }
        }
        let waiting = all.compactMap { wish -> Wish? in
            if wish.arrivals.isEmpty { return wish }
            guard wish.recentlyImported else { return nil }
            // An imported episode doesn't settle other requests for this show. Only the
            // outstanding requests should supply the season labels and actions here.
            let outstanding = wish.requests.filter { request in
                request.status == 1 || request.status == 4 || (wish.title.isShow && request.status == 2)
            }
            return outstanding.isEmpty ? nil : Wish(title: wish.title, requests: outstanding)
        }
        return waiting.enumerated().map { (wish: $0.element, rank: rank($0.element), place: $0.offset) }.sorted { ($0.rank.0, $0.rank.1, $0.place) < ($1.rank.0, $1.rank.1, $1.place) }.map(\.wish)
    }

    /// Why nothing comes in for it yet.
    func reason(release: Date?, now: Date = .now) -> String {
        switch standing {
        case .waiting, .failed: standing.text(now: now)
        default: if let release, release > now { "Out \(Standing.day(release, now: now))" } else { "No download found yet" }
        }
    }
}

/// What comes to this device of one film, show or album.
struct Load: Identifiable, Equatable {
    var entries: [Downloads.Entry]
    var id: String { entries[0].id }

    /// In the order they were added. What someone wouldn't tell apart is one.
    static func all(_ entries: [Downloads.Entry]) -> [Load] {
        var all: [(key: String, load: Load)] = []
        for entry in entries where !entry.isComplete {
            let item = entry.item, key = (item.type == "Episode" ? item.seriesId : item.type == "Audio" ? item.albumId : nil) ?? entry.id
            if let place = all.firstIndex(where: { $0.key == key }) { all[place].load.entries.append(entry) } else { all.append((key, Load(entries: [entry]))) }
        }
        return all.map(\.load)
    }

    /// What was given up on, unless it goes on by itself.
    var failed: [Downloads.Entry] { entries.filter { $0.failed != nil && $0.isInterrupted != true } }
    var hasFailed: Bool { failed.count == entries.count }
}

@MainActor
extension Downloads {
    func share(of load: Load) -> Double? {
        let going = load.entries.filter { $0.failed == nil }, usual = going.map(\.bytes).max().map { max(1, $0) } ?? 1
        let total = going.reduce(0.0) { $0 + Double($1.bytes > 0 ? $1.bytes : usual) }
        guard total > 0 else { return nil }
        return going.reduce(0.0) { $0 + Double($1.bytes > 0 ? $1.bytes : usual) * (progress(for: $1.item.id) ?? 0) } / total
    }

    /// Whether any of it is coming in right now.
    func isMoving(_ load: Load) -> Bool { load.entries.contains { $0.failed == nil && (progress(for: $0.item.id) ?? 0) > 0 } }

    /// How far it is, how fast it's going and how long that takes. It changes all the time, so whoever shows it asks again.
    func words(for load: Load, at now: Date = .now, brief: Bool = false) -> [String] {
        if load.hasFailed { return [load.entries[0].failed ?? ""] }
        let going = load.entries.filter { $0.failed == nil }
        guard let share = self.share(of: load), isMoving(load) else {
            if going.isEmpty { return [DownloadWords.forServer] }
            return [pauses.contains(.playing) && going.allSatisfy { $0.size != nil } ? DownloadWords.afterVideo : "Queued"]
        }
        if pauses.contains(.playing), going.allSatisfy({ $0.size != nil }) { return [DownloadWords.afterVideo] }
        let speeds = going.compactMap { self.speed(of: $0, at: now)?.bytes }, speed = speeds.isEmpty ? nil : speeds.reduce(0, +)
        let total = going.contains { $0.bytes == 0 } ? 0 : going.reduce(0) { $0 + $1.bytes }
        let amount = brief || total == 0 || going.contains { $0.size != nil } ? DownloadWords.percent(share) : DownloadWords.part(share, of: total)
        return [amount, brief ? nil : speed.map(Format.speed), total > 0 ? speed.map { Format.left(Double(total) * (1 - share) / $0) } : nil].compactMap { $0 }
    }
}

extension Wish {
    var isQueued: Bool {
        let pending = arrivals.filter { $0.transfer?.stage != .ready }
        return !pending.isEmpty && pending.allSatisfy { $0.state == .queued }
    }

    /// Show a transfer with live measurements before any queued or completed episodes.
    var displayParts: [Arrival] {
        let rows = isQueued ? arrivals.filter { $0.transfer?.stage != .ready } : arrivals
        func rank(_ row: Arrival) -> Int {
            if row.transfer?.stage == .ready { return 4 }
            if row.transfer?.priority == true { return 0 }
            if row.state == .moving || row.transfer?.stage == .importing { return 1 }
            return row.state == .queued ? 3 : 2
        }
        return rows.sorted { rank($0) < rank($1) }
    }

    static func upNext(_ coming: [Wish]) -> [Wish] {
        coming.filter(\.isQueued).sorted { a, b in
            a.arrivals.contains { $0.transfer?.priority == true } && !b.arrivals.contains { $0.transfer?.priority == true }
        }
    }
}
