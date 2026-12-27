import Foundation
import Observation
import SwiftUI

enum SegmentAction: String, Codable, CaseIterable { case ask, skip, ignore
    var title: String { switch self { case .ask: "Show button"; case .skip: "Skip"; case .ignore: "Play" } }
}

enum HomeSection: String, Codable, CaseIterable, Identifiable {
    case continueWatching, recordings, latest, resumeAudio, liveTV
    var id: String { rawValue }
    var title: String {
        switch self {
        case .continueWatching: "Continue watching and next up"
        case .latest: "Recently added"
        case .recordings: "Recording now"
        case .liveTV: "On now"
        case .resumeAudio: "Continue listening"
        }
    }
}

struct Settings: Codable, Equatable {
    enum HDR: String, Codable, CaseIterable { case automatic, off
        var title: String { self == .automatic ? "Automatic" : "Off" }
    }
    enum Renderer: String, Codable, CaseIterable { case automatic, native, metal
        var title: String { switch self { case .automatic: "Automatic"; case .native: "System"; case .metal: "mpv" } }
    }
    enum Normalization: String, Codable, CaseIterable { case off, track, album
        var title: String { switch self { case .off: "Off"; case .track: "By track"; case .album: "By album" } }
    }

    // General
    var showBackdropMusic = false
    var backdropMusicVolume = 40.0

    // Look
    /// Percentages of the usual size.
    var cardSize = 100.0
    var textSize = 100.0
    var showsNames = true
    var showsWatchedMarks = true
    var showsLogos = true

    // Home
    var homeSections: [HomeSection] = [.continueWatching, .recordings, .latest, .resumeAudio, .liveTV]
    var nextUpDays = 365
    var nextUpRewatching = false
    var hiddenLibraries: [String] = []
    /// The library each account looked at last.
    var lastLibrary: [String: String] = [:]
    /// The part of the music library and of live TV that was open last, such as the artists or the guide.
    var lastTab: [String: String] = [:]

    // Playback
    var homeBitrate = 0
    var awayBitrate = 0
    var musicBitrate = 0
    var maxHeight = 0
    var hdr = HDR.automatic
    var renderer = Renderer.automatic
    var hardwareDecoding = true
    var playNext = true
    var stillWatchingAfter = 3
    var cinemaMode = false
    var openFullScreen = false
    var skipBack = 10
    var skipForward = 30
    var resumeRewind = 0
    var speed = 1.0
    /// How long the player's controls stay after the last touch or movement.
    var controlsSeconds = Platform.isMac ? 3.0 : 4.0
    /// Sliding up and down on the picture for brightness and volume.
    var slidesLevels = true
    /// How fast the video plays while a finger is held on it. 0 for not at all.
    var holdSpeed = 2.0
    var rememberSpeed = false
    var showsRemainingTime = false
    var segmentActions: [String: SegmentAction] = [
        "Intro": .ask, "Outro": .ask, "Recap": .ask, "Preview": .ask, "Commercial": .ask,
    ]

    // Audio
    var audioChannels = 0
    var passthrough = false
    var normalization = Normalization.off
    var volume = 100.0
    var muted = false

    // Subtitles
    var subtitleFont = ""
    var subtitleSize = 100.0
    var subtitleBold = false
    var subtitleColor = "#FFFFFF"
    var subtitleOpacity = 100.0
    var subtitleOutline = true
    var subtitleBackground = 0.0
    var subtitlePosition = 0.0
    var subtitleOverrideStyled = false
    var burnInSubtitles = false

    // Shortcuts to other apps
    var externalPlayer = ""

    init() {}

    /// Falls back to the default for anything a saved copy doesn't have, so new settings don't reset old ones.
    init(from decoder: Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func read<T: Decodable>(_ key: CodingKeys, _ value: inout T) { if let v = try? c.decode(T.self, forKey: key) { value = v } }
        read(.showBackdropMusic, &showBackdropMusic); read(.backdropMusicVolume, &backdropMusicVolume)
        read(.cardSize, &cardSize); read(.textSize, &textSize); read(.showsNames, &showsNames); read(.showsWatchedMarks, &showsWatchedMarks); read(.showsLogos, &showsLogos)
        read(.controlsSeconds, &controlsSeconds); read(.slidesLevels, &slidesLevels); read(.holdSpeed, &holdSpeed); read(.subtitleOpacity, &subtitleOpacity)
        read(.homeSections, &homeSections); read(.nextUpDays, &nextUpDays); read(.nextUpRewatching, &nextUpRewatching); read(.hiddenLibraries, &hiddenLibraries); read(.lastLibrary, &lastLibrary); read(.lastTab, &lastTab)
        read(.homeBitrate, &homeBitrate); read(.awayBitrate, &awayBitrate); read(.musicBitrate, &musicBitrate); read(.maxHeight, &maxHeight)
        read(.hdr, &hdr); read(.renderer, &renderer); read(.hardwareDecoding, &hardwareDecoding)
        read(.playNext, &playNext); read(.stillWatchingAfter, &stillWatchingAfter); read(.cinemaMode, &cinemaMode); read(.openFullScreen, &openFullScreen)
        read(.skipBack, &skipBack); read(.skipForward, &skipForward); read(.resumeRewind, &resumeRewind)
        read(.speed, &speed); read(.rememberSpeed, &rememberSpeed); read(.showsRemainingTime, &showsRemainingTime)
        var actions: [String: SegmentAction] = [:]
        read(.segmentActions, &actions)
        segmentActions.merge(actions) { $1 }
        read(.audioChannels, &audioChannels); read(.passthrough, &passthrough); read(.normalization, &normalization); read(.volume, &volume); read(.muted, &muted)
        read(.subtitleFont, &subtitleFont); read(.subtitleSize, &subtitleSize); read(.subtitleBold, &subtitleBold); read(.subtitleColor, &subtitleColor)
        read(.subtitleOutline, &subtitleOutline); read(.subtitleBackground, &subtitleBackground); read(.subtitlePosition, &subtitlePosition)
        read(.subtitleOverrideStyled, &subtitleOverrideStyled); read(.burnInSubtitles, &burnInSubtitles); read(.externalPlayer, &externalPlayer)
    }

    /// The sizes that can be stepped through, in the settings and in the player.
    static let subtitleSizes = 30.0 ... 300.0, subtitleHeights = 0.0 ... 60.0

    mutating func resizeSubtitles(by change: Double) { subtitleSize = min(Self.subtitleSizes.upperBound, max(Self.subtitleSizes.lowerBound, subtitleSize + change)) }

    /// Moves a row of the home page past the next one that's shown.
    mutating func move(_ section: HomeSection, by step: Int) {
        guard let from = homeSections.firstIndex(of: section), homeSections.indices.contains(from + step) else { return }
        homeSections.swapAt(from, from + step)
    }
}

@MainActor @Observable @dynamicMemberLookup
final class Preferences {
    var settings: Settings { didSet { if !applying, settings != oldValue { save(from: oldValue) } } }
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let key = defaults.data(forKey: "deviceSettings") == nil ? "settings" : "deviceSettings"
        settings = defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(Settings.self, from: $0) } ?? Settings()
    }

    subscript<T>(dynamicMember path: WritableKeyPath<Settings, T>) -> T {
        get { settings[keyPath: path] }
        set { settings[keyPath: path] = newValue }
    }

    @ObservationIgnored private var applying = false
    @ObservationIgnored private var client: JellyfinClient?
    @ObservationIgnored private var account: String?
    @ObservationIgnored private var sending: Task<Void, Never>?
    @ObservationIgnored private var again = false
    private var cache = AccountSettingsCache()
    var isRefreshing: Bool { sending != nil }

    func use(_ client: JellyfinClient?, account: String?) {
        if self.account != account || self.client !== client {
            sending?.cancel()
            sending = nil
            self.client = client
        }
        if self.account != account {
            self.account = account
            cache = account.flatMap { defaults.data(forKey: "settings/" + $0) }
                .flatMap { try? JSONDecoder().decode(AccountSettingsCache.self, from: $0) } ?? AccountSettingsCache()
            if let account {
                // An existing account choice always wins over a value from before sync.
                let first = defaults.string(forKey: "settingsOwner") ?? account
                if defaults.data(forKey: "settings/" + account) == nil,
                   let data = defaults.data(forKey: "settings"), let old = try? JSONDecoder().decode(Settings.self, from: data) {
                    for field in Setting.changes(from: Settings(), to: old, account: account)
                        where first == account || field.name.hasPrefix("hiddenLibraries.") {
                        if let value = field.read(old) { cache.shared[field.name] = .init(value: value, updated: 0) }
                    }
                }
                defaults.set(first, forKey: "settingsOwner")
                persist()
            }
            apply()
        }
        refresh()
    }

    func isLocal(_ field: Setting) -> Bool { cache.local[field.name] != nil }

    enum Scope { case local, shared, publish }

    func setScope(_ scope: Scope, for field: Setting) {
        guard account != nil, let value = field.read(settings) else { return }
        switch scope {
        case .local:
            cache.local[field.name] = value
        case .shared, .publish:
            if scope == .publish { cache.publish(value, for: field.name) }
            cache.local[field.name] = nil
        }
        persist()
        apply()
        if scope != .local { refresh() }
    }

    private func save(from old: Settings) {
        if account == nil && defaults.string(forKey: "settingsOwner") == nil {
            if let data = try? JSONEncoder().encode(settings) { defaults.set(data, forKey: "settings") }
            return
        }
        if settings.deviceSettings != old.deviceSettings, let data = try? JSONEncoder().encode(settings.deviceSettings) {
            defaults.set(data, forKey: "deviceSettings")
        }
        guard let account else { return }
        let changed = Setting.changes(from: old, to: settings, account: account)
        guard !changed.isEmpty else { return }
        var send = false
        for field in changed {
            guard let value = field.read(settings) else { continue }
            if isLocal(field) { cache.local[field.name] = value }
            else { cache.publish(value, for: field.name); send = true }
        }
        persist()
        if send { refresh() }
    }

    private func persist() {
        if let account, let data = try? JSONEncoder().encode(cache) { defaults.set(data, forKey: "settings/" + account) }
    }

    private func apply() {
        let next = cache.resolved(over: settings, account: account ?? "")
        guard next != settings else { return }
        applying = true
        settings = next
        applying = false
    }

    /// Merge after the read so an edit made while waiting for Jellyfin is never rolled back.
    func refresh() {
        guard let client, let account else { return }
        guard sending == nil else { again = true; return }
        sending = Task {
            defer { if !Task.isCancelled { sending = nil } }
            do {
                repeat {
                    again = false
                    var remote = try await client.kept(on: "bloomsettings", or: [String: AccountSettingsCache.Entry](), strict: true)
                    try Task.checkCancellation()
                    let before = cache.shared
                    let send = cache.merge(&remote, account: account)
                    if before != cache.shared { persist(); apply() }
                    if send { try await client.keep(remote, on: "bloomsettings") }
                    try Task.checkCancellation()
                } while again
            } catch {
                // The next connection, foreground or edit retries from the copy on disk.
            }
        }
    }

    // Sort and filter choices for each library. Two servers can give a library the same ID, so each account keeps its own.
    func libraryOptions(_ id: String, account: String) -> LibraryOptions? {
        defaults.data(forKey: "library/\(account)/\(id)").flatMap { try? JSONDecoder().decode(LibraryOptions.self, from: $0) }
    }
    func setLibraryOptions(_ options: LibraryOptions, _ id: String, account: String) {
        defaults.set(try? JSONEncoder().encode(options), forKey: "library/\(account)/\(id)")
    }
}

struct LibraryOptions: Codable, Equatable, Sendable {
    var sort = SortKey.name
    var descending = false
    var unplayed = false
    var played = false
    var favorite = false
    var resumable = false
    var genres: Set<String> = []
    var tags: Set<String> = []
    var ratings: Set<String> = []
    var years: Set<Int> = []
    var hasSubtitles = false
    var only4K = false

    var filterCount: Int {
        [unplayed, played, favorite, resumable, hasSubtitles, only4K].filter { $0 }.count + genres.count + tags.count + ratings.count + years.count
    }
    mutating func clearFilters() { self = LibraryOptions(sort: sort, descending: descending) }

    var query: Query {
        var filters: [String] = []
        if unplayed { filters.append("IsUnplayed") }
        if played { filters.append("IsPlayed") }
        if favorite { filters.append("IsFavorite") }
        if resumable { filters.append("IsResumable") }
        let order = descending ? "Descending" : "Ascending"
        return [
            "sortBy": sort.rawValue,
            "sortOrder": sort.rawValue.split(separator: ",").enumerated().map { $0.offset == 0 ? order : "Ascending" }.joined(separator: ","),
            "filters": filters.isEmpty ? nil : filters.joined(separator: ","),
            "genres": genres.isEmpty ? nil : genres.sorted().joined(separator: "|"),
            "tags": tags.isEmpty ? nil : tags.sorted().joined(separator: "|"),
            "officialRatings": ratings.isEmpty ? nil : ratings.sorted().joined(separator: "|"),
            "years": years.isEmpty ? nil : years.sorted().map(String.init).joined(separator: ","),
            "hasSubtitles": hasSubtitles ? "true" : nil,
            "is4K": only4K ? "true" : nil,
        ]
    }
}
