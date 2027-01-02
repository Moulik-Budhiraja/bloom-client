import Foundation

/// Bytes refer to the current step. A completed download says nothing about how much has been copied.
struct Transfer: Decodable, Hashable, Identifiable, Sendable {
    enum Stage: String, Decodable, Sendable {
        case queued, downloading, paused, stalled, checking, downloaded, importing, blocked, scanning, ready
        var label: String {
            switch self {
            case .queued: "Queued"
            case .downloading: "Downloading"
            case .paused: "Paused"
            case .stalled: "Stalled"
            case .checking: "Checking files"
            case .downloaded: "Waiting to import"
            case .importing: "Importing"
            case .blocked: "Needs attention"
            case .scanning: "Scanning library"
            case .ready: "In your library"
            }
        }
    }
    let mediaType: String
    let tmdbId: Int
    let id: String
    let stage: Stage
    let size, left: Double
    var speed, eta: Double?
    var quality: String?
    var episodes: [SeerrDownload.Episode]?
    var priority: Bool?

    var title: TitleID { TitleID(isShow: mediaType == "tv", id: tmdbId) }
    var fraction: Double? {
        guard size > 0, size < Double(Int64.max), left >= 0, left <= size else { return nil }
        switch stage {
        case .downloading, .importing, .paused, .stalled: return 1 - left / size
        case .queued, .blocked: return left > 0 && left < size ? 1 - left / size : nil
        default: return nil
        }
    }

    var amount: String? { fraction.map { DownloadWords.part($0, of: Int64(size)) } }
    var rate: String? {
        guard let speed, speed >= 0, speed < 1e15, stage == .downloading || stage == .importing else { return nil }
        return speed == 0 ? "0 KB/s" : Format.speed(speed)
    }
    var remaining: String? {
        guard let eta, eta > 0, eta < 8640000, speed != 0, stage == .downloading || stage == .importing else { return nil }
        return Format.left(eta)
    }

    var arrival: Arrival {
        let state: Arrival.State = switch stage {
        case .queued: .queued
        case .paused: .paused
        case .stalled, .blocked: .stalled
        case .downloading: .moving
        default: .adding
        }
        let parts: [Arrival.Episode] = (episodes ?? []).compactMap {
            guard let season = $0.seasonNumber, let number = $0.episodeNumber else { return nil }
            return .init(season: season, number: number)
        }
        return Arrival(id: id, episodes: parts, size: fraction == nil ? 0 : size, left: fraction == nil ? 0 : left, state: state, transfer: self)
    }

    static func group(_ rows: [Transfer]) -> [TitleID: [Transfer]] {
        var seen = Set<String>()
        let valid = rows.filter { ["tv", "movie"].contains($0.mediaType) && $0.tmdbId > 0 && seen.insert($0.id).inserted }
        return Dictionary(grouping: valid, by: \.title).mapValues { rows in
            func order(_ row: Transfer) -> (Int, Arrival.Episode, String) {
                let priority = row.stage == .ready ? 2 : row.stage == .queued ? 1 : 0
                return (priority, row.arrival.episodes.min() ?? .init(season: 0, number: 0), row.id)
            }
            return rows.sorted { order($0) < order($1) }
        }
    }
}

extension Arrival {
    /// Other servers provide Seerr's transfer totals, but no copy counters.
    func progress(for title: TitleID, now: Date) -> Transfer {
        if let transfer { return transfer }
        let stage: Transfer.Stage = switch state {
        case .adding: .importing
        case .moving: .downloading
        case .queued: .queued
        case .stalled: .stalled
        case .paused: .paused
        }
        return Transfer(mediaType: title.kind, tmdbId: title.id, id: id, stage: stage, size: state == .adding ? 0 : size, left: left, eta: until?.timeIntervalSince(now))
    }
}

extension Transfer {
    /// Only use a moving indicator when a step is active and its total is unknown.
    var trackShare: Double? {
        switch stage {
        case .checking, .scanning: nil
        case .importing, .downloading: fraction
        case .ready: 1
        default: fraction ?? 0
        }
    }

    var measurements: [String] {
        if let fraction, let amount { return [DownloadWords.percent(fraction), amount] }
        if stage == .queued, size > 0, size < Double(Int64.max) { return [Format.bytes(Int64(size))] }
        return []
    }

    var queueDetail: String { measurements.isEmpty ? "Queued" : measurements.joined(separator: " · ") }

    var canPrioritize: Bool {
        priority != nil && [.queued, .stalled, .downloading].contains(stage) &&
            id.utf8.count == 32 && id.allSatisfy { $0.isASCII && $0.isHexDigit && !$0.isUppercase }
    }
}
