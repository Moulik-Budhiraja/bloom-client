import Foundation

enum SortKey: String, CaseIterable, Codable, Sendable {
    case name = "SortName"
    case added = "DateCreated,SortName"
    case released = "PremiereDate,ProductionYear,SortName"
    case rating = "CommunityRating,SortName"
    case critics = "CriticRating,SortName"
    case runtime = "Runtime,SortName"
    case played = "DatePlayed,SortName"
    case playCount = "PlayCount,SortName"
    case parental = "OfficialRating,SortName"
    case random = "Random"
    case artist = "AlbumArtist,SortName"

    var title: String {
        switch self {
        case .name: "Name"
        case .added: "Date added"
        case .released: "Release date"
        case .rating: "Rating"
        case .critics: "Critics"
        case .runtime: "Length"
        case .played: "Last played"
        case .playCount: "Times played"
        case .parental: "Age rating"
        case .random: "Random"
        case .artist: "Artist"
        }
    }
    var defaultsToDescending: Bool { [.added, .released, .rating, .critics, .played, .playCount].contains(self) }
}

extension JellyfinClient {
    static let rowFields = "PrimaryImageAspectRatio,Overview,ChildCount"
    static let gridFields = "PrimaryImageAspectRatio,SortName,ChildCount"
    static let detailFields = "Overview,People,Genres,Studios,Chapters,MediaSources,MediaStreams,ProviderIds,Taglines,Tags,RemoteTrailers,ExternalUrls,Trickplay,CanDelete,CanDownload,PrimaryImageAspectRatio,ChildCount,Path"
    static let imageTypes = "Primary,Backdrop,Thumb,Logo"

    // MARK: Signing in

    static func publicInfo(at url: URL) async throws -> PublicInfo { try await JellyfinClient(base: url).publicInfo() }

    func publicInfo() async throws -> PublicInfo {
        let info: PublicInfo = try await get("/System/Info/Public")
        guard info.id != nil, info.version != nil else { throw JellyfinError.notJellyfin }
        return info
    }

    func signIn(name: String, password: String) async throws -> AuthResult {
        try await post("/Users/AuthenticateByName", body: ["username": name, "pw": password], as: AuthResult.self)
    }

    func publicUsers() async throws -> [User] { try await get("/Users/Public") }
    func branding() async throws -> BrandingInfo { try await get("/Branding/Configuration") }

    func quickConnectEnabled() async -> Bool {
        guard let data = try? await data("GET", "/QuickConnect/Enabled") else { return false }
        return String(decoding: data, as: UTF8.self).lowercased().contains("true")
    }

    func startQuickConnect() async throws -> QuickConnectResult {
        // The method changed from GET to POST in 10.9.
        let data = try await data(isModern ? "POST" : "GET", "/QuickConnect/Initiate")
        return try decodeJSON(QuickConnectResult.self, from: data)
    }

    func quickConnectState(secret: String) async throws -> QuickConnectResult {
        try await get("/QuickConnect/Connect", ["secret": secret])
    }

    func signIn(quickConnectSecret secret: String) async throws -> AuthResult {
        try await post("/Users/AuthenticateWithQuickConnect", body: ["secret": secret], as: AuthResult.self)
    }

    /// Approves another device's Quick Connect code.
    func approveQuickConnect(code: String) async throws { try await post("/QuickConnect/Authorize", ["code": code]) }

    func me() async throws -> User { try await get("/Users/Me") }

    /// Whether the server takes this sign-in. Nothing when it can't say now.
    func isSignedIn() async -> Bool? {
        do { try await data("GET", "/Users/Me"); return true } catch { return (error as? JellyfinError) == .unauthorized ? false : nil }
    }
    func signOut() async throws { try await post("/Sessions/Logout") }

    func save(_ configuration: UserConfiguration) async throws {
        if isModern {
            try await post("/Users/Configuration", ["userId": userID], body: configuration)
        } else {
            try await post("/Users/\(userID)/Configuration", body: configuration)
        }
    }

    // MARK: Browsing

    func views() async throws -> [Item] {
        let result: ItemsResult = isModern
            ? try await get("/UserViews", ["userId": userID])
            : try await get("/Users/\(userID)/Views")
        return result.items
    }

    func resume(mediaType: String = "Video", limit: Int = 20) async throws -> [Item] {
        var query: Query = [
            "limit": "\(limit)", "mediaTypes": mediaType, "fields": Self.rowFields,
            "enableImageTypes": Self.imageTypes, "recursive": "true",
        ]
        if isModern { query["userId"] = userID }
        let result: ItemsResult = try await get(isModern ? "/UserItems/Resume" : "/Users/\(userID)/Items/Resume", query)
        return result.items
    }

    func nextUp(series: String? = nil, limit: Int = 20, cutoffDays: Int? = nil, rewatching: Bool = false) async throws -> [Item] {
        let cutoff = cutoffDays.map { isoString(Date().addingTimeInterval(-Double($0) * 86400)) }
        let result: ItemsResult = try await get("/Shows/NextUp", [
            "userId": userID, "seriesId": series, "limit": "\(limit)", "fields": series == nil ? Self.rowFields : Self.rowFields + ",MediaSources",
            "enableImageTypes": Self.imageTypes, "nextUpDateCutoff": cutoff,
            "enableRewatching": rewatching ? "true" : nil,
            "enableResumable": isModern ? "false" : nil, "disableFirstEpisode": "true",
        ])
        return result.items
    }

    /// The newest things in a library, watched or not. The server's own list leaves out what's been watched unless someone finds the setting for it.
    func latest(in library: Item, limit: Int = 30) async throws -> [Item] {
        if let (type, sort) = ["movies": ("Movie", "DateCreated,SortName"), "tvshows": ("Series", "DateLastContentAdded,SortName")][library.collectionType ?? ""] {
            return try await items([
                "parentId": library.id, "includeItemTypes": type, "recursive": "true", "sortBy": sort, "sortOrder": "Descending",
                "limit": "\(limit)", "fields": Self.rowFields, "collapseBoxSetItems": "false", "enableTotalRecordCount": "false",
            ]).items
        }
        @Sendable func list(played: Bool) async throws -> [Item] {
            var query: Query = [
                "parentId": library.id, "limit": "\(limit)", "fields": Self.rowFields + ",DateCreated,DateLastMediaAdded", "enableImageTypes": Self.imageTypes, "isPlayed": "\(played)",
            ]
            if isModern { query["userId"] = userID }
            return try await get(isModern ? "/Items/Latest" : "/Users/\(userID)/Items/Latest", query)
        }
        async let fresh = list(played: false)
        async let played = list(played: true)
        return try await Self.newest(fresh + played, limit: limit)
    }

    /// One list out of several, with the newest first. An album or a folder is as new as the last thing in it.
    static func newest(_ items: [Item], limit: Int) -> [Item] {
        func date(_ item: Item) -> String { max(item.dateCreated ?? "", item.dateLastMediaAdded ?? "") }
        var seen = Set<String>()
        return Array(items.filter { seen.insert($0.id).inserted }.enumerated()
            .sorted { (date($1.element), $0.offset) < (date($0.element), $1.offset) }.prefix(limit).map(\.element))
    }

    func items(_ query: Query) async throws -> ItemsResult {
        var full: Query = ["userId": userID, "enableImageTypes": Self.imageTypes, "fields": Self.gridFields]
        full.merge(query) { $1 }
        return try await get("/Items", full)
    }

    func item(_ id: String) async throws -> Item {
        isModern
            ? try await get("/Items/\(id)", ["userId": userID])
            : try await get("/Users/\(userID)/Items/\(id)")
    }

    func similar(to item: Item, limit: Int = 16) async throws -> [Item] {
        let result: ItemsResult = try await get("/Items/\(item.id)/Similar", [
            "userId": userID, "limit": "\(limit)", "fields": Self.gridFields,
        ])
        return result.items
    }

    private func itemExtras(_ id: String, _ kind: String) async throws -> [Item] {
        let data = isModern
            ? try await data("GET", "/Items/\(id)/\(kind)", ["userId": userID])
            : try await data("GET", "/Users/\(userID)/Items/\(id)/\(kind)")
        // Trailers and extras come as a bare list, intros as a result object.
        if let list = try? JSONDecoder.jellyfin.decode([Item].self, from: data) { return list }
        return try decodeJSON(ItemsResult.self, from: data).items
    }

    func extras(_ id: String) async throws -> [Item] { try await itemExtras(id, "SpecialFeatures") }
    func trailers(_ id: String) async throws -> [Item] { try await itemExtras(id, "LocalTrailers") }
    func intros(_ id: String) async throws -> [Item] { try await itemExtras(id, "Intros") }

    func additionalParts(_ id: String) async throws -> [Item] {
        let result: ItemsResult = try await get("/Videos/\(id)/AdditionalParts", ["userId": userID])
        return result.items
    }

    func collections(containing id: String) async throws -> [Item] {
        guard isModern else { return [] }
        let result: ItemsResult = try await get("/Items/\(id)/Collections", ["userId": userID])
        return result.items
    }

    func themeMedia(_ id: String) async throws -> ThemeMedia {
        try await get("/Items/\(id)/ThemeMedia", ["userId": userID, "inheritFromParent": "true"])
    }

    func seasons(of series: String, missing: Bool = false) async throws -> [Item] {
        let result: ItemsResult = try await get("/Shows/\(series)/Seasons", [
            "userId": userID, "fields": Self.gridFields, "isMissing": missing ? nil : "false",
        ])
        return result.items
    }

    func episodes(of series: String, season: String? = nil, missing: Bool = false) async throws -> [Item] {
        let result: ItemsResult = try await get("/Shows/\(series)/Episodes", [
            "userId": userID, "seasonId": season, "fields": "Overview,PrimaryImageAspectRatio,Chapters",
            "isMissing": missing ? nil : "false",
        ])
        return result.items
    }

    func filters(parent: String?, types: String?) async throws -> Filters {
        try await get("/Items/Filters", ["userId": userID, "parentId": parent, "includeItemTypes": types])
    }

    func genres(parent: String?, types: String?) async throws -> [Item] {
        let music = types?.contains("Music") == true || types == "Audio"
        let result: ItemsResult = try await get(music && !isModern ? "/MusicGenres" : "/Genres", [
            "userId": userID, "parentId": parent, "includeItemTypes": types, "sortBy": "SortName", "enableTotalRecordCount": "false",
        ])
        return result.items
    }

    /// Genres with the cover of an album from each, because most have no picture of their own.
    func musicGenres(parent: String?) async throws -> [Item] {
        async let genres = genres(parent: parent, types: "MusicAlbum")
        let albums = try? await items(["parentId": parent, "recursive": "true", "includeItemTypes": "MusicAlbum", "imageTypes": "Primary", "fields": "Genres", "limit": "2000", "enableTotalRecordCount": "false"]).items
        var covers: [String: [Item]] = [:], used: Set<String> = []
        for album in albums ?? [] { for genre in album.genres ?? [] { covers[genre.lowercased(), default: []].append(album) } }
        return try await genres.map { genre in
            var genre = genre
            let choices = covers[genre.title.lowercased()] ?? []
            if let album = choices.first(where: { !used.contains($0.id) }) ?? choices.first, let tag = album.imageTags?["Primary"] {
                used.insert(album.id)
                genre.imageTags = nil
                genre.parentPrimaryImageItemId = album.id
                genre.parentPrimaryImageTag = tag
            }
            return genre
        }
    }

    func artists(parent: String?, albumArtistsOnly: Bool, query: Query = [:]) async throws -> ItemsResult {
        var full: Query = ["userId": userID, "parentId": parent, "sortBy": "SortName", "fields": Self.gridFields]
        full.merge(query) { $1 }
        return try await get(albumArtistsOnly ? "/Artists/AlbumArtists" : "/Artists", full)
    }

    func people(search: String, limit: Int = 12) async throws -> [Item] {
        let result: ItemsResult = try await get("/Persons", ["userId": userID, "searchTerm": search, "limit": "\(limit)"])
        return result.items
    }

    func playlistItems(_ id: String) async throws -> [Item] {
        let result: ItemsResult = try await get("/Playlists/\(id)/Items", ["userId": userID, "fields": "PrimaryImageAspectRatio"])
        return result.items
    }

    func instantMix(from item: Item, limit: Int = 200) async throws -> [Item] {
        let result: ItemsResult = try await get("/Items/\(item.id)/InstantMix", [
            "userId": userID, "limit": "\(limit)", "fields": "PrimaryImageAspectRatio",
        ])
        return result.items
    }

    // MARK: Changing items

    func setPlayed(_ played: Bool, _ id: String) async throws {
        let path = isModern ? "/UserPlayedItems/\(id)" : "/Users/\(userID)/PlayedItems/\(id)"
        try await data(played ? "POST" : "DELETE", path, isModern ? ["userId": userID] : [:])
    }

    func setFavorite(_ favorite: Bool, _ id: String) async throws {
        let path = isModern ? "/UserFavoriteItems/\(id)" : "/Users/\(userID)/FavoriteItems/\(id)"
        try await data(favorite ? "POST" : "DELETE", path, isModern ? ["userId": userID] : [:])
    }

    /// Where to carry on from. Setting it to the start takes the item out of what's being watched and changes nothing else.
    func setPosition(_ ticks: Int64, _ id: String) async throws {
        if isModern {
            struct Body: Encodable { let playbackPositionTicks: Int64 }
            try await post("/UserItems/\(id)/UserData", ["userId": userID], body: Body(playbackPositionTicks: ticks))
        } else {
            try await data("DELETE", "/Users/\(userID)/PlayingItems/\(id)", ["positionTicks": "\(ticks)"])
        }
    }

    func delete(_ id: String) async throws { try await data("DELETE", "/Items/\(id)") }

    func createPlaylist(name: String, ids: [String], mediaType: String?) async throws -> String {
        struct Body: Encodable { let name: String; let ids: [String]; let userId: String; let mediaType: String? }
        return try await post("/Playlists", body: Body(name: name, ids: ids, userId: userID, mediaType: mediaType), as: CreatedItem.self).id
    }

    func addToPlaylist(_ playlist: String, ids: [String]) async throws {
        try await post("/Playlists/\(playlist)/Items", ["ids": ids.joined(separator: ","), "userId": userID])
    }

    func removeFromPlaylist(_ playlist: String, entries: [String]) async throws {
        try await data("DELETE", "/Playlists/\(playlist)/Items", ["entryIds": entries.joined(separator: ",")])
    }

    func movePlaylistItem(_ playlist: String, entry: String, to index: Int) async throws {
        try await post("/Playlists/\(playlist)/Items/\(entry)/Move/\(index)")
    }

    func createCollection(name: String, ids: [String]) async throws -> String {
        try await post("/Collections", ["name": name, "ids": ids.joined(separator: ",")], as: CreatedItem.self).id
    }

    func addToCollection(_ collection: String, ids: [String]) async throws {
        try await post("/Collections/\(collection)/Items", ["ids": ids.joined(separator: ",")])
    }

    func removeFromCollection(_ collection: String, ids: [String]) async throws {
        try await data("DELETE", "/Collections/\(collection)/Items", ["ids": ids.joined(separator: ",")])
    }

    // MARK: Playback data

    func segments(_ id: String) async throws -> [Segment] {
        if version >= ServerVersion("10.10") {
            let result: SegmentsResult = try await get("/MediaSegments/\(id)")
            return result.items
        }
        /// Nothing when the server doesn't know what that is, because it doesn't have the plugin.
        func ask<Answer: Decodable>(_ path: String) async throws -> Answer? {
            do { return try await get(path, as: Answer.self) } catch JellyfinError.server(404, _) { return nil }
        }
        func segment(_ found: IntroTimestamps?, _ type: String) -> Segment? {
            guard let found, found.valid == true, let start = found.introStart, let end = found.introEnd, end > start else { return nil }
            return Segment(id: type, type: type, startTicks: Int64(start * ticksPerSecond), endTicks: Int64(end * ticksPerSecond))
        }
        if let both: SkipperSegments = try await ask("/Episode/\(id)/IntroSkipperSegments") {
            return [segment(both.introduction, "Intro"), segment(both.credits, "Outro")].compactMap { $0 }
        }
        // The plugin's first versions only knew intros.
        return [segment(try await ask("/Episode/\(id)/IntroTimestamps/v1"), "Intro")].compactMap { $0 }
    }

    func lyrics(_ id: String) async throws -> Lyrics {
        try await get("/Audio/\(id)/Lyrics")
    }

    func searchSubtitles(_ id: String, language: String) async throws -> [RemoteSubtitle] {
        try await get("/Items/\(id)/RemoteSearch/Subtitles/\(language)")
    }

    func downloadSubtitle(_ subtitle: String, for id: String) async throws {
        let escaped = subtitle.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? subtitle
        // Provider IDs contain slashes and spaces, so the path can't be built by URLComponents.
        guard let url = resolve("/Items/\(id)/RemoteSearch/Subtitles/\(escaped)") else { throw JellyfinError.badResponse }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue(authorization, forHTTPHeaderField: "Authorization")
        let (_, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200 ..< 300).contains(status) else { throw JellyfinError.server(status, "") }
    }

    // MARK: Live TV

    func channels(favorites: Bool = false) async throws -> [Item] {
        let result: ItemsResult = try await get("/LiveTv/Channels", [
            "userId": userID, "addCurrentProgram": "true", "enableFavoriteSorting": "true",
            "isFavorite": favorites ? "true" : nil, "fields": "PrimaryImageAspectRatio,ChannelInfo", "enableUserData": "true",
        ])
        return result.items
    }

    func programs(channels: [String], from start: Date, to end: Date) async throws -> [Item] {
        struct Body: Encodable {
            let channelIds: [String]; let userId: String; let minEndDate: String; let maxStartDate: String
            let sortBy = ["StartDate"]; let enableTotalRecordCount = false; let enableImages = true; let imageTypeLimit = 1
        }
        let body = Body(channelIds: channels, userId: userID, minEndDate: isoString(start), maxStartDate: isoString(end))
        return try await post("/LiveTv/Programs", body: body, as: ItemsResult.self).items
    }

    func programs(_ query: Query) async throws -> [Item] {
        var full: Query = ["userId": userID, "limit": "24", "enableTotalRecordCount": "false", "fields": "ChannelInfo,Overview,PrimaryImageAspectRatio"]
        full.merge(query) { $1 }
        let result: ItemsResult = try await get("/LiveTv/Programs", full)
        return result.items
    }

    func recordings(inProgress: Bool? = nil) async throws -> [Item] {
        let result: ItemsResult = try await get("/LiveTv/Recordings", [
            "userId": userID, "isInProgress": inProgress.map { "\($0)" }, "fields": "PrimaryImageAspectRatio,Overview,CanDelete,DateCreated",
        ])
        return result.items
    }

    func timers() async throws -> [RecordingTimer] { try await get("/LiveTv/Timers", as: TimersResult.self).items }
    func seriesTimers() async throws -> [RecordingTimer] { try await get("/LiveTv/SeriesTimers", as: TimersResult.self).items }

    /// Records one program, or every episode when `series` is true.
    func record(program: String, series: Bool) async throws {
        let defaults = try await data("GET", "/LiveTv/Timers/Defaults", ["programId": program])
        try await data("POST", series ? "/LiveTv/SeriesTimers" : "/LiveTv/Timers", body: defaults)
    }

    func cancelTimer(_ id: String) async throws { try await data("DELETE", "/LiveTv/Timers/\(id)") }
    func cancelSeriesTimer(_ id: String) async throws { try await data("DELETE", "/LiveTv/SeriesTimers/\(id)") }

    // MARK: Other devices

    /// This account's other devices. An administrator is told about everybody's, and nobody else's are any of ours.
    func sessions() async throws -> [RemoteSession] {
        let sessions: [RemoteSession] = try await get("/Sessions")
        return sessions.filter { $0.deviceId != deviceID && $0.belongs(to: userID) }
    }

    func play(on session: String, ids: [String], command: String = "PlayNow", startTicks: Int64 = 0, startIndex: Int = 0) async throws {
        try await post("/Sessions/\(session)/Playing", [
            "playCommand": command, "itemIds": ids.joined(separator: ","),
            "startPositionTicks": "\(startTicks)", "startIndex": startIndex > 0 ? "\(startIndex)" : nil,
        ])
    }

    func sendPlaystate(_ command: String, to session: String, seekTicks: Int64? = nil) async throws {
        try await post("/Sessions/\(session)/Playing/\(command)", ["seekPositionTicks": seekTicks.map(String.init)])
    }

    func sendCommand(_ name: String, to session: String, arguments: [String: String] = [:]) async throws {
        struct Body: Encodable { let name: String; let arguments: [String: String] }
        try await post("/Sessions/\(session)/Command", body: Body(name: name, arguments: arguments))
    }

    // MARK: Watching together

    func syncGroups() async throws -> [SyncGroup] { try await get("/SyncPlay/List") }

    func syncPlay(_ action: String, _ body: (any Encodable & Sendable)? = nil) async throws {
        try await post("/SyncPlay/\(action)", body: body)
    }

    // MARK: Images and files

    enum ImageKind: String { case primary = "Primary", backdrop = "Backdrop", thumb = "Thumb", logo = "Logo" }

    func imageURL(_ id: String, _ kind: ImageKind, tag: String?, width: Int? = nil, height: Int? = nil, index: Int? = nil, fill: Bool = true) -> URL {
        var query: Query = ["tag": tag, "quality": kind == .logo ? "100" : "90"]
        query[fill ? "fillWidth" : "maxWidth"] = width.map(String.init)
        query[fill ? "fillHeight" : "maxHeight"] = height.map(String.init)
        return url("/Items/\(id)/Images/\(kind.rawValue)" + (index.map { "/\($0)" } ?? ""), query)
    }

    /// Stands for pictures the server has none of, best first. See `MissingArtwork`.
    func missingImageURL(_ wanted: [(id: String, kind: ImageKind)], width: Int) -> URL {
        url("/Items/\(wanted[0].id)/Images/\(wanted[0].kind.rawValue)",
            ["missing": wanted.map { "\($0.id)/\($0.kind.rawValue)" }.joined(separator: ","), "maxWidth": String(width)])
    }

    /// What the server's image sources have for an item.
    func remoteImages(_ id: String) async throws -> [RemoteImage] {
        struct Result: Decodable { let images: [RemoteImage]? }
        return try await get("/Items/\(id)/RemoteImages", as: Result.self).images ?? []
    }

    func userImageURL(_ user: User) -> URL? {
        guard let tag = user.primaryImageTag else { return nil }
        return isModern
            ? url("/UserImage", ["userId": user.id, "tag": tag])
            : url("/Users/\(user.id)/Images/Primary", ["tag": tag, "width": "128", "quality": "90"])
    }

    func downloadURL(_ id: String) -> URL { url("/Items/\(id)/Download") }

    /// A link that works without a header, for "Copy Stream URL" and external players.
    func streamURL(_ item: Item, source: String? = nil) -> URL {
        url("/\(item.isAudio ? "Audio" : "Videos")/\(item.id)/stream", ["static": "true", "mediaSourceId": source, "ApiKey": token])
    }

    /// Megabits per second, measured with one download from the server.
    func measureBitrate(bytes: Int = 4_000_000) async throws -> Double {
        let start = ContinuousClock.now
        let data = try await data("GET", "/Playback/BitrateTest", ["size": "\(bytes)"])
        let elapsed = (ContinuousClock.now - start).seconds
        return Double(data.count) * 8 / max(elapsed, 0.001) / 1_000_000
    }
}

extension Duration {
    var seconds: Double { Double(components.seconds) + Double(components.attoseconds) / 1e18 }
}
