import Foundation

/// The subset of Jellyfin's item model that the app reads. Every field is optional because servers from
/// 10.8 to 12.x return different sets.
struct Item: Codable, Identifiable, Hashable, Sendable {
    var id: String
    var name: String?
    var originalTitle: String?
    var originalLanguage: String?
    var type: String?
    var collectionType: String?
    var mediaType: String?
    var isFolder: Bool?
    var overview: String?
    var taglines: [String]?
    var genres: [String]?
    var genreItems: [NamedID]?
    var studios: [NamedID]?
    var tags: [String]?
    var productionYear: Int?
    var premiereDate: String?
    var endDate: String?
    var status: String?
    var officialRating: String?
    var communityRating: Double?
    var criticRating: Double?
    var runTimeTicks: Int64?
    var cumulativeRunTimeTicks: Int64?
    var indexNumber: Int?
    var indexNumberEnd: Int?
    var parentIndexNumber: Int?
    var parentId: String?
    var sortName: String?
    var container: String?
    var path: String?
    var dateCreated: String?
    var dateLastMediaAdded: String?
    var locationType: String?
    /// Its numbers elsewhere, such as at TMDB.
    var providerIds: [String: String]?
    /// Only for what isn't on the server and came from Seerr.
    var listing: Listing?

    var seriesName: String?
    var seriesId: String?
    var seasonId: String?
    var seasonName: String?
    var album: String?
    var albumId: String?
    var albumArtist: String?
    var artists: [String]?
    var artistItems: [NamedID]?
    var albumArtists: [NamedID]?

    var userData: UserData?
    var childCount: Int?
    var recursiveItemCount: Int?
    var songCount: Int?
    var localTrailerCount: Int?
    var specialFeatureCount: Int?
    var remoteTrailers: [MediaURL]?
    var externalUrls: [MediaURL]?
    var people: [Person]?
    var chapters: [Chapter]?
    var trickplay: [String: [String: Trickplay]]?
    var mediaSources: [MediaSource]?
    var mediaStreams: [MediaStream]?
    var mediaSourceCount: Int?
    var partCount: Int?
    var hasLyrics: Bool?
    var hasSubtitles: Bool?
    var canDelete: Bool?
    var canDownload: Bool?
    var normalizationGain: Double?
    var albumNormalizationGain: Double?
    var playlistItemId: String?
    var extraType: String?

    var imageTags: [String: String]?
    var backdropImageTags: [String]?
    var primaryImageAspectRatio: Double?
    var imageBlurHashes: [String: [String: String]]?
    var parentLogoItemId: String?
    var parentLogoImageTag: String?
    var parentBackdropItemId: String?
    var parentBackdropImageTags: [String]?
    var parentThumbItemId: String?
    var parentThumbImageTag: String?
    var parentPrimaryImageItemId: String?
    var parentPrimaryImageTag: String?
    var seriesPrimaryImageTag: String?
    var seriesThumbImageTag: String?
    var albumPrimaryImageTag: String?
    var channelPrimaryImageTag: String?
    var width: Int?
    var height: Int?
    var cameraMake: String?
    var cameraModel: String?
    var aperture: Double?
    var exposureTime: Double?
    var isoSpeedRating: Int?
    var focalLength: Double?

    // Live TV
    var channelId: String?
    var channelName: String?
    var channelNumber: String?
    var number: String?
    var startDate: String?
    var currentProgram: Box<Item>?
    var episodeTitle: String?
    var isLive: Bool?
    var isMovie: Bool?
    var isSeries: Bool?
    var isNews: Bool?
    var isKids: Bool?
    var isSports: Bool?
    var isPremiere: Bool?
    var isRepeat: Bool?
    var timerId: String?
    var seriesTimerId: String?
    var programId: String?

    init(id: String, name: String? = nil, type: String? = nil) {
        self.id = id
        self.name = name
        self.type = type
    }

    /// People can list the same person twice, so playlists and queues need their own identity.
    var rowID: String { playlistItemId ?? id }
}

/// What Seerr knows of a title or person that Jellyfin's own fields have no place for.
struct Listing: Codable, Hashable, Sendable {
    /// Its number at TMDB.
    var id: Int
    var poster: String?
    var backdrop: String?
    var votes: Int?
    var popularity: Double?
    var genres: [Int]?
    var language: String?
}

/// Lets `Item` contain another `Item`.
final class Box<T: Codable & Hashable & Sendable>: Codable, Hashable, Sendable {
    let value: T
    init(_ value: T) { self.value = value }
    init(from decoder: Decoder) throws { value = try T(from: decoder) }
    func encode(to encoder: Encoder) throws { try value.encode(to: encoder) }
    static func == (a: Box<T>, b: Box<T>) -> Bool { a.value == b.value }
    func hash(into hasher: inout Hasher) { hasher.combine(value) }
}

struct NamedID: Codable, Hashable, Sendable { var name: String?; var id: String? }
struct MediaURL: Codable, Hashable, Sendable { var name: String?; var url: String? }

struct UserData: Codable, Hashable, Sendable {
    var playbackPositionTicks: Int64?
    var playedPercentage: Double?
    var unplayedItemCount: Int?
    var playCount: Int?
    var isFavorite: Bool?
    var played: Bool?
    var lastPlayedDate: String?
    var itemId: String?
}

struct Person: Codable, Hashable, Sendable {
    var id: String?
    var name: String?
    var role: String?
    var type: String?
    var primaryImageTag: String?
}

struct Chapter: Codable, Hashable, Sendable {
    var startPositionTicks: Int64?
    var name: String?
    var imageTag: String?
    var start: Double { Double(startPositionTicks ?? 0) / ticksPerSecond }
}

struct Trickplay: Codable, Hashable, Sendable {
    var width: Int
    var height: Int
    var tileWidth: Int
    var tileHeight: Int
    var thumbnailCount: Int
    var interval: Int
}

struct MediaSource: Codable, Hashable, Sendable, Identifiable {
    var id: String?
    var name: String?
    var path: String?
    var container: String?
    var size: Int64?
    var bitrate: Int?
    var runTimeTicks: Int64?
    var `protocol`: String?
    var isRemote: Bool?
    var isInfiniteStream: Bool?
    var supportsDirectPlay: Bool?
    var supportsDirectStream: Bool?
    var supportsTranscoding: Bool?
    var requiresOpening: Bool?
    var requiresClosing: Bool?
    var openToken: String?
    var liveStreamId: String?
    var transcodingUrl: String?
    var transcodingContainer: String?
    var transcodingSubProtocol: String?
    var defaultAudioStreamIndex: Int?
    var defaultSubtitleStreamIndex: Int?
    var mediaStreams: [MediaStream]?
    var eTag: String?

    /// For the end of a stream's address, which tells the player what's in it.
    var fileExtension: String { container?.split(separator: ",").first.map { "." + $0 } ?? "" }
    var video: MediaStream? { mediaStreams?.first { $0.type == "Video" && $0.codec != "mjpeg" && $0.codec != "png" } }
    var audio: [MediaStream] { (mediaStreams ?? []).filter { $0.type == "Audio" } }
    var subtitles: [MediaStream] { (mediaStreams ?? []).filter { $0.type == "Subtitle" } }
}

struct MediaStream: Codable, Hashable, Sendable {
    /// What to ask the server for when loading these subtitles on their own.
    var fileFormat: String {
        switch codec?.lowercased() {
        case "ass", "ssa": "ass"
        case "pgssub": "sup"
        case "webvtt", "vtt": "vtt"
        default: "srt"
        }
    }

    var index: Int?
    var type: String?
    var codec: String?
    var dvProfile: Int?
    var profile: String?
    var language: String?
    var title: String?
    var displayTitle: String?
    var isDefault: Bool?
    var isForced: Bool?
    var isHearingImpaired: Bool?
    var isExternal: Bool?
    var isTextSubtitleStream: Bool?
    var supportsExternalStream: Bool?
    var deliveryMethod: String?
    var deliveryUrl: String?
    var path: String?
    var width: Int?
    var height: Int?
    var bitRate: Int?
    var bitDepth: Int?
    var channels: Int?
    var channelLayout: String?
    var sampleRate: Int?
    var averageFrameRate: Double?
    var realFrameRate: Double?
    var videoRange: String?
    var videoRangeType: String?
    var videoDoViTitle: String?
    var colorTransfer: String?
    var colorPrimaries: String?
    var pixelFormat: String?
    var audioSpatialFormat: String?
    var isInterlaced: Bool?
}

struct ItemsResult: Codable, Sendable {
    var items: [Item]
    var totalRecordCount: Int?
    var startIndex: Int?
}

struct PlaybackInfo: Codable, Sendable {
    var mediaSources: [MediaSource]?
    var playSessionId: String?
    var errorCode: String?
}

struct User: Codable, Hashable, Identifiable, Sendable {
    var id: String
    var name: String?
    var primaryImageTag: String?
    var hasPassword: Bool?
    var configuration: UserConfiguration?
    var policy: UserPolicy?
}

struct UserPolicy: Codable, Hashable, Sendable {
    var isAdministrator: Bool?
    var enableContentDownloading: Bool?
    var enableLiveTvAccess: Bool?
    var enableLiveTvManagement: Bool?
    var enableCollectionManagement: Bool?
    var enableSubtitleManagement: Bool?
    var enableRemoteControlOfOtherUsers: Bool?
    var enableSharedDeviceControl: Bool?
    var syncPlayAccess: String?
    var enableAllFolders: Bool?
    var blockedMediaFolders: [String]?
    var maxParentalRating: Int?
    var blockedTags: [String]?
    var allowedTags: [String]?
    var blockUnratedItems: [String]?

    /// Whether nothing on the server is kept from them.
    var seesAll: Bool { enableAllFolders == true && maxParentalRating == nil && [blockedMediaFolders, blockedTags, allowedTags, blockUnratedItems].allSatisfy { ($0 ?? []).isEmpty } }
}

struct UserConfiguration: Codable, Hashable, Sendable {
    var audioLanguagePreference: String?
    var playDefaultAudioTrack: Bool?
    var subtitleLanguagePreference: String?
    var displayMissingEpisodes: Bool?
    var groupedFolders: [String]?
    var subtitleMode: String?
    var displayCollectionsView: Bool?
    var enableLocalPassword: Bool?
    var orderedViews: [String]?
    var latestItemsExcludes: [String]?
    var myMediaExcludes: [String]?
    var hidePlayedInLatest: Bool?
    var rememberAudioSelections: Bool?
    var rememberSubtitleSelections: Bool?
    var enableNextEpisodeAutoPlay: Bool?
    var castReceiverId: String?
}

struct AuthResult: Codable, Sendable {
    var user: User
    var accessToken: String
    var serverId: String?
}

struct PublicInfo: Codable, Hashable, Sendable {
    var id: String?
    var serverName: String?
    var version: String?
    var localAddress: String?
    var productName: String?
}

struct BrandingInfo: Codable, Sendable {
    var loginDisclaimer: String?
    var splashscreenEnabled: Bool?
}

struct QuickConnectResult: Codable, Sendable {
    var authenticated: Bool?
    var secret: String?
    var code: String?
}

struct SegmentsResult: Codable, Sendable { var items: [Segment] }
struct Segment: Codable, Hashable, Sendable, Identifiable {
    var id: String?
    var type: String?
    var startTicks: Int64?
    var endTicks: Int64?
    var start: Double { Double(startTicks ?? 0) / ticksPerSecond }
    var end: Double { Double(endTicks ?? 0) / ticksPerSecond }
}

/// The Intro Skipper plugin, which older servers use in place of media segments.
struct IntroTimestamps: Codable, Sendable {
    var valid: Bool?
    var introStart: Double?
    var introEnd: Double?
}

struct SkipperSegments: Codable, Sendable {
    var introduction: IntroTimestamps?
    var credits: IntroTimestamps?
}

struct Lyrics: Codable, Hashable, Sendable {
    struct Line: Codable, Hashable, Sendable {
        var text: String?
        var start: Int64?
    }
    var lyrics: [Line]?
}

struct RemoteSubtitle: Codable, Hashable, Identifiable, Sendable {
    var id: String?
    var name: String?
    var providerName: String?
    var format: String?
    var downloadCount: Int?
    var communityRating: Double?
    var isHashMatch: Bool?
    var threeLetterISOLanguageName: String?
}

struct Filters: Codable, Sendable {
    var genres: [String]?
    var tags: [String]?
    var officialRatings: [String]?
    var years: [Int]?
}

struct RecordingTimer: Codable, Hashable, Identifiable, Sendable {
    var id: String?
    var name: String?
    var channelId: String?
    var channelName: String?
    var programId: String?
    var overview: String?
    var startDate: String?
    var endDate: String?
    var status: String?
    var seriesTimerId: String?
    var prePaddingSeconds: Int?
    var postPaddingSeconds: Int?
    var recordNewOnly: Bool?
    var recordAnyTime: Bool?
    var recordAnyChannel: Bool?
    var dayPattern: String?
    var programInfo: Item?
}
struct TimersResult: Codable, Sendable { var items: [RecordingTimer] }

struct RemoteSession: Codable, Hashable, Identifiable, Sendable {
    var id: String?
    var userId: String?
    var userName: String?
    var client: String?
    var deviceName: String?
    var deviceId: String?
    var supportsRemoteControl: Bool?
    var supportsMediaControl: Bool?
    var playableMediaTypes: [String]?
    var supportedCommands: [String]?
    var nowPlayingItem: Item?
    var nowPlayingQueue: [Queued]?
    var playState: PlayState?

    struct Queued: Codable, Hashable, Sendable { var id: String? }

    struct PlayState: Codable, Hashable, Sendable {
        var positionTicks: Int64?
        var canSeek: Bool?
        var isPaused: Bool?
        var isMuted: Bool?
        var volumeLevel: Int?
        var audioStreamIndex: Int?
        var subtitleStreamIndex: Int?
    }
}

struct SyncGroup: Codable, Hashable, Identifiable, Sendable {
    var groupId: String?
    var groupName: String?
    var state: String?
    var participants: [String]?
    var id: String { groupId ?? "" }
}

struct ThemeMedia: Codable, Sendable {
    var themeSongsResult: ItemsResult?
    var themeVideosResult: ItemsResult?
}

struct CreatedItem: Codable, Sendable { var id: String }

let ticksPerSecond = 10_000_000.0

// MARK: - Derived values

extension Item {
    var title: String {
        guard let name else { return "Untitled" }
        // Music files often have their genres in lower case.
        return type == "MusicGenre" ? name.prefix(1).uppercased() + name.dropFirst() : name
    }
    var runtime: Double { Double(runTimeTicks ?? 0) / ticksPerSecond }
    var resumePosition: Double { Double(userData?.playbackPositionTicks ?? 0) / ticksPerSecond }
    var isPlayed: Bool { userData?.played ?? false }
    var isFavorite: Bool { userData?.isFavorite ?? false }

    /// 0 to 1, or nil when there is nothing to resume.
    var progress: Double? {
        if resumePosition > 0, runtime > 0 { return min(1, resumePosition / runtime) }
        if let percent = userData?.playedPercentage, percent > 0, percent < 100, isVideo { return percent / 100 }
        return nil
    }

    var isAudio: Bool { type == "Audio" || type == "AudioBook" || mediaType == "Audio" }
    var isBook: Bool { type == "Book" || mediaType == "Book" }
    var isPhoto: Bool { type == "Photo" || mediaType == "Photo" }
    var isChannel: Bool { type == "TvChannel" || type == "LiveTvChannel" }
    var isProgram: Bool { type == "Program" || type == "LiveTvProgram" }
    var isVideo: Bool {
        ["Movie", "Episode", "Video", "MusicVideo", "Trailer", "Recording"].contains(type ?? "")
            || (mediaType == "Video" && isFolder != true)
    }
    /// Containers that play their children.
    var isPlayableFolder: Bool {
        ["Series", "Season", "BoxSet", "Playlist", "MusicAlbum", "MusicArtist", "MusicGenre", "Genre", "PhotoAlbum"].contains(type ?? "")
    }
    var isMissing: Bool { locationType == "Virtual" }

    var episodeCode: String? {
        guard type == "Episode", let number = indexNumber else { return nil }
        let end = indexNumberEnd.map { $0 > number ? "–\($0)" : "" } ?? ""
        guard let season = parentIndexNumber else { return "E\(number)\(end)" }
        return season == 0 ? "Special \(number)\(end)" : "S\(season) E\(number)\(end)"
    }

    var artistLine: String {
        if let artists, !artists.isEmpty { return artists.joined(separator: ", ") }
        return albumArtist ?? ""
    }

    /// The artists in that line with the IDs of their pages, as long as they make up the same line.
    var linkedArtists: [NamedID] {
        for list in [artistItems, albumArtists] {
            if let list, !list.isEmpty, list.compactMap(\.name).joined(separator: ", ") == artistLine { return list }
        }
        // Names that are written differently: the whole line leads to the first of them.
        guard !artistLine.isEmpty, var first = artistItems?.first ?? albumArtists?.first else { return [] }
        first.name = artistLine
        return [first]
    }

    var yearLine: String? {
        guard let start = productionYear else { return nil }
        guard type == "Series" else { return String(start) }
        if status == "Continuing" { return "\(start) – Present" }
        if let end = endDate?.prefix(4), let endYear = Int(end), endYear != start { return "\(start) – \(endYear)" }
        return String(start)
    }

    /// A short second line for posters and rows.
    var subtitle: String {
        switch type {
        case "Episode": return [seriesName, episodeCode].compactMap { $0 }.joined(separator: " · ")
        case "Season": return seriesName ?? ""
        case "MusicAlbum": return albumArtist ?? yearLine ?? ""
        case "Audio": return artistLine
        case "MusicVideo": return artistLine.isEmpty ? (yearLine ?? "") : artistLine
        case "BoxSet", "Playlist", "PhotoAlbum", "Folder", "CollectionFolder":
            guard let count = childCount, count > 0 else { return "" }
            return count == 1 ? "1 item" : "\(count) items"
        case "Program", "LiveTvProgram": return channelName ?? ""
        // Their "year" is when they were born.
        case "MusicArtist", "Person": return ""
        default: return yearLine ?? ""
        }
    }

    /// Whether it's only known from Seerr, and there's nothing on the server to play.
    var isListed: Bool { listing != nil }

    /// What Seerr calls it. Only films and shows have one.
    var titleID: TitleID? {
        guard type == "Movie" || type == "Series", let number = listing?.id ?? providerIds?["Tmdb"].flatMap(Int.init) else { return nil }
        return TitleID(isShow: type == "Series", id: number)
    }

    var programStart: Date? { startDate.flatMap(parseDate) }
    var programEnd: Date? { endDate.flatMap(parseDate) }
    var added: Date? { dateCreated.flatMap(parseDate) }
    var videoStream: MediaStream? { mediaSources?.first?.video ?? mediaStreams?.first { $0.type == "Video" } }
}

extension MediaStream {
    /// Some films were made ordinary again and still say that they have Dolby Vision, which is only meant for the picture they had before.
    var isFormerlyDolby: Bool { dvProfile != nil && dvProfile != 5 && colorTransfer == "bt709" && videoRangeType != "DOVIWithSDR" }

    var isHDR: Bool { !isFormerlyDolby && (videoRange == "HDR" || ["smpte2084", "arib-std-b67"].contains(colorTransfer ?? "")) }

    /// "4K", "1080p" and so on, from the frame's width as well as height so that wide films aren't mislabelled.
    var resolution: String? {
        guard let width, let height else { return nil }
        if width >= 7000 || height >= 4000 { return "8K" }
        if width >= 3200 || height >= 2000 { return "4K" }
        if width >= 2400 || height >= 1400 { return "1440p" }
        if width >= 1800 || height >= 1000 { return "1080p" }
        if width >= 1200 || height >= 700 { return "720p" }
        return "\(height)p"
    }

    var rangeLabel: String? {
        if isFormerlyDolby { return nil }
        let kind = videoRangeType ?? ""
        if kind.hasPrefix("DOVI") || videoDoViTitle != nil { return "Dolby Vision" }
        if kind == "HDR10Plus" { return "HDR10+" }
        if kind == "HLG" || colorTransfer == "arib-std-b67" { return "HLG" }
        if kind == "HDR10" || colorTransfer == "smpte2084" { return "HDR10" }
        return videoRange == "HDR" ? "HDR" : nil
    }

    var languageName: String? {
        guard let language, !["und", "unk", "mis", "zxx", ""].contains(language.lowercased()) else { return nil }
        return Locale.current.localizedString(forLanguageCode: language)?.localizedCapitalized ?? language.uppercased()
    }

    var channelLabel: String? {
        switch channels {
        case nil, 0: return nil
        case 1: return "Mono"
        case 2: return "Stereo"
        case 6: return "5.1"
        case 7: return "6.1"
        case 8: return "7.1"
        case let count?: return "\(count) channels"
        }
    }

    var codecLabel: String? {
        guard let codec = codec?.lowercased() else { return nil }
        if let spatial = audioSpatialFormat, spatial != "None" { return spatial == "DolbyAtmos" ? "Atmos" : "DTS:X" }
        if let profile, profile.localizedCaseInsensitiveContains("atmos") { return "Atmos" }
        switch codec {
        case "eac3": return "Dolby Digital+"
        case "ac3": return "Dolby Digital"
        case "truehd": return "TrueHD"
        case "dts", "dca": return profile?.contains("HD") == true ? "DTS-HD" : "DTS"
        case "aac", "mp3", "flac", "alac", "h264", "hevc", "av1", "vp9", "ass", "ssa", "srt": return codec.uppercased()
        case "opus": return "Opus"
        case "vorbis": return "Vorbis"
        case "subrip": return "SRT"
        case "webvtt", "vtt": return "VTT"
        case "pgssub", "hdmv_pgs_subtitle": return "PGS"
        case "dvdsub", "dvd_subtitle": return "VobSub"
        case "dvbsub", "dvb_subtitle": return "DVB"
        case "mov_text": return "Text"
        default: return codec.hasPrefix("pcm") ? "PCM" : codec.uppercased()
        }
    }

    /// The name used in track menus.
    var menuTitle: String {
        var parts: [String] = []
        let language = languageName
        if let language { parts.append(language) }
        if let title, !title.isEmpty, title.lowercased() != language?.lowercased() { parts.append(title) }
        if parts.isEmpty { parts.append(displayTitle ?? "Track \((index ?? 0) + 1)") }
        if isForced == true, !parts.joined().localizedCaseInsensitiveContains("forced") { parts.append("Forced") }
        if isHearingImpaired == true, !parts.joined().contains("SDH") { parts.append("SDH") }
        return parts.joined(separator: ", ")
    }
}

extension MediaSource {
    /// "4K Dolby Vision", or the source's own name when versions can't be told apart by format.
    var formatLabel: String {
        [video?.resolution, video?.rangeLabel].compactMap { $0 }.joined(separator: " ")
    }
}

private let isoFormatter: ISO8601DateFormatter = {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime]
    return formatter
}()

/// Jellyfin writes up to seven fractional digits, which ISO8601DateFormatter rejects.
func parseDate(_ string: String) -> Date? {
    var text = string
    var fraction = 0.0
    if let dot = text.firstIndex(of: ".") {
        let end = text[dot...].dropFirst().firstIndex { !$0.isNumber } ?? text.endIndex
        fraction = Double("0" + text[dot..<end]) ?? 0
        text.removeSubrange(dot..<end)
    }
    if !text.hasSuffix("Z"), text.range(of: #"[+-]\d\d:\d\d$"#, options: .regularExpression) == nil { text += "Z" }
    return isoFormatter.date(from: text)?.addingTimeInterval(fraction)
}

func isoString(_ date: Date) -> String {
    date.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
}
