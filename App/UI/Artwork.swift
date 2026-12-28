import SwiftUI

/// Finds the right picture for an item. Episodes, seasons and songs often borrow their parent's.
enum Artwork {
    enum Shape { case poster, square, wide
        var ratio: CGFloat { switch self { case .poster: 2 / 3; case .square: 1; case .wide: 16 / 9 } }
    }

    static func shape(_ item: Item) -> Shape {
        switch item.type {
        case "MusicAlbum", "MusicArtist", "Audio", "AudioBook", "Playlist", "MusicGenre", "TvChannel", "LiveTvChannel", "PhotoAlbum": .square
        case "Video", "MusicVideo", "Photo", "Episode", "Trailer", "Program", "LiveTvProgram", "Recording", "CollectionFolder", "UserView", "Folder": .wide
        default: .poster
        }
    }

    // MARK: Titles that aren't on the server

    /// TMDB has every picture in a few sizes, and these are the ones that are close to what's asked for.
    private static func listed(_ path: String?, _ size: String) -> URL? { path.flatMap { $0.isEmpty ? nil : URL(string: "https://image.tmdb.org/t/p/\(size)\($0)") } }

    private static func listedCover(_ listing: Listing, _ width: Int) -> URL? {
        listed(listing.poster, width <= 200 ? "w185" : width <= 400 ? "w342" : width <= 600 ? "w500" : "w780")
    }

    private static func listedBackdrop(_ listing: Listing, _ width: Int) -> URL? {
        // The original can be ten megabytes, which only a big window makes anything of.
        listed(listing.backdrop, width <= 780 ? "w780" : width <= 1280 ? "w1280" : Platform.isMac && width > 1920 ? "original" : "w1920_and_h1080_bestv2")
    }

    // MARK: Titles that are

    private static func primary(_ item: Item, _ client: JellyfinClient, _ width: Int) -> URL? {
        if let tag = item.imageTags?["Primary"] { return client.imageURL(item.id, .primary, tag: tag, width: width, fill: false) }
        if let id = item.parentPrimaryImageItemId, let tag = item.parentPrimaryImageTag { return client.imageURL(id, .primary, tag: tag, width: width, fill: false) }
        return nil
    }

    static func poster(_ item: Item, client: JellyfinClient, width: Int) -> URL? {
        if let listing = item.listing { return listedCover(listing, width) }
        if item.type == "Episode", let series = item.seriesId, let tag = item.seriesPrimaryImageTag {
            return client.imageURL(series, .primary, tag: tag, width: width, fill: false)
        }
        if item.isAudio, let album = item.albumId, let tag = item.albumPrimaryImageTag {
            return client.imageURL(album, .primary, tag: tag, width: width, fill: false)
        }
        if let url = primary(item, client, width) { return url }
        if let series = item.seriesId, let tag = item.seriesPrimaryImageTag { return client.imageURL(series, .primary, tag: tag, width: width, fill: false) }
        if let channel = item.channelId, let tag = item.channelPrimaryImageTag { return client.imageURL(channel, .primary, tag: tag, width: width, fill: false) }
        guard hasNoPicture(item) else { return nil }
        let own = item.type == "Episode" ? nil : item.id
        return client.missingImageURL([own, item.seriesId].compactMap { $0 }.map { ($0, .primary) } + (item.type == "Episode" ? [(item.id, .primary)] : []), width: width)
    }

    /// Whether the server has nothing at all for a title that could be looked up. One that only lacks some kinds of picture is left as it is.
    private static func hasNoPicture(_ item: Item) -> Bool {
        !item.isListed && ["Movie", "Series", "Season", "Episode", "BoxSet"].contains(item.type ?? "") && item.extraType == nil && (item.imageTags ?? [:]).isEmpty && (item.backdropImageTags ?? []).isEmpty
            && item.seriesPrimaryImageTag == nil && item.parentPrimaryImageTag == nil && (item.parentBackdropImageTags ?? []).isEmpty && item.parentThumbImageTag == nil
    }

    /// A 16:9 picture: the episode's still, or a film's backdrop.
    static func wide(_ item: Item, client: JellyfinClient, width: Int) -> URL? {
        if let listing = item.listing { return listedBackdrop(listing, width) ?? listedCover(listing, width) }
        let own = ["Episode", "Video", "MusicVideo", "Photo", "Recording", "Trailer", "Program", "LiveTvProgram", "CollectionFolder", "UserView", "Folder", "PhotoAlbum"].contains(item.type ?? "") || item.extraType != nil
        if own, let url = primary(item, client, width) { return url }
        return backdrop(item, client: client, width: width)
            ?? item.imageTags?["Thumb"].map { client.imageURL(item.id, .thumb, tag: $0, width: width, fill: false) }
            ?? item.parentThumbItemId.flatMap { id in item.parentThumbImageTag.map { client.imageURL(id, .thumb, tag: $0, width: width, fill: false) } }
            ?? primary(item, client, width)
            ?? missingBackdrop(item, client, width, own: own)
    }

    private static func missingBackdrop(_ item: Item, _ client: JellyfinClient, _ width: Int, own: Bool) -> URL? {
        guard hasNoPicture(item) else { return nil }
        return client.missingImageURL((own ? [(item.id, .primary)] : []) + [(item.seriesId ?? item.id, .backdrop)] + (item.type == "Season" || item.type == "BoxSet" ? [(item.id, .primary)] : []), width: width)
    }

    static func backdrop(_ item: Item, client: JellyfinClient, width: Int) -> URL? {
        if let listing = item.listing { return listedBackdrop(listing, width) }
        if let tag = item.backdropImageTags?.first { return client.imageURL(item.id, .backdrop, tag: tag, width: width, index: 0, fill: false) }
        if let id = item.parentBackdropItemId, let tag = item.parentBackdropImageTags?.first {
            return client.imageURL(id, .backdrop, tag: tag, width: width, index: 0, fill: false)
        }
        return missingBackdrop(item, client, width, own: item.type == "Episode")
    }

    /// Whether an upright cover is all there is, which would be blown up past recognition behind a whole window.
    static func hasOnlyCover(_ item: Item, client: JellyfinClient) -> Bool {
        if let listing = item.listing { return listing.backdrop == nil && listing.poster != nil }
        return shape(item) == .poster && item.imageTags?["Primary"] != nil && item.imageTags?["Thumb"] == nil && item.parentThumbImageTag == nil && backdrop(item, client: client, width: 400) == nil
    }

    /// Whether there's nothing at all to show behind a title.
    static func hasNothing(_ item: Item, client: JellyfinClient) -> Bool {
        backdrop(item, client: client, width: 400) == nil && wide(item, client: client, width: 400) == nil && poster(item, client: client, width: 400) == nil
    }

    static func logo(_ item: Item, client: JellyfinClient, width: Int = 1200) -> URL? {
        if let tag = item.imageTags?["Logo"] { return client.imageURL(item.id, .logo, tag: tag, width: width, fill: false) }
        if let id = item.parentLogoItemId, let tag = item.parentLogoImageTag { return client.imageURL(id, .logo, tag: tag, width: width, fill: false) }
        return hasNoPicture(item) ? client.missingImageURL([(item.seriesId ?? item.id, .logo)], width: width) : nil
    }

    static func url(_ item: Item, _ shape: Shape, client: JellyfinClient, width: Int) -> URL? {
        shape == .wide ? wide(item, client: client, width: width) : poster(item, client: client, width: width)
    }

    /// The pictures on a title's own page. What lies behind it comes in a small version, which is here in no time.
    static func page(_ item: Item, client: JellyfinClient, showsLogo: Bool) -> [URL] {
        [behindAtFirst(item, client: client), showsLogo ? logo(item, client: client) : nil, hasOnlyCover(item, client: client) ? poster(item, client: client, width: 900) : nil].compactMap { $0 }
    }

    /// What lies behind a title's page.
    static func behind(_ item: Item, client: JellyfinClient) -> URL? { backdrop(item, client: client, width: 3840) ?? wide(item, client: client, width: 1920) }

    static func behindAtFirst(_ item: Item, client: JellyfinClient) -> URL? { backdrop(item, client: client, width: 960) ?? wide(item, client: client, width: 960) }

    static func person(_ person: Person, client: JellyfinClient, width: Int) -> URL? {
        guard let id = person.id, let tag = person.primaryImageTag else { return nil }
        return client.imageURL(id, .primary, tag: tag, width: width, fill: false)
    }

    /// The same picture in the best size the server has.
    static func best(_ url: URL) -> URL {
        if url.host() == "image.tmdb.org" { return url.deletingLastPathComponent().deletingLastPathComponent().appending(path: "original/" + url.lastPathComponent) }
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false), let query = parts.percentEncodedQueryItems else { return url }
        parts.percentEncodedQueryItems = query.filter { !["maxWidth", "maxHeight", "fillWidth", "fillHeight"].contains($0.name) }
        return parts.url ?? url
    }

    /// Rounds up to a few sizes, so the same picture isn't fetched again for every window width.
    static func pixels(_ points: CGFloat, scale: CGFloat = 2) -> Int {
        let wanted = Int(points * scale)
        return [240, 400, 600, 900, 1280, 1920, 2560, 3840].first { $0 >= wanted } ?? 3840
    }

    static func hash(_ item: Item, _ shape: Shape) -> String? {
        let kinds = shape == .wide ? ["Backdrop", "Primary", "Thumb"] : ["Primary"]
        for kind in kinds { if let hash = item.imageBlurHashes?[kind]?.first?.value { return hash } }
        return nil
    }
}

/// A picture that appears at once when it's in memory and fades in over its blurred preview when it isn't.
struct Picture: View {
    @Environment(\.isActivePage) private var isActive
    let url: URL?
    /// A smaller version to look at until the whole one is in.
    var first: URL?
    var hash: String?
    var contentMode = ContentMode.fill
    var alignment = Alignment.center
    /// Told when there's no picture to show, and when there is one after all because the connection came back.
    var onMissing: ((Bool) -> Void)?
    /// Anything slower than this is seen to be missing first, so it fades in.
    static let instant = Duration.milliseconds(25)
    @Environment(\.rowCovers) private var row
    @State private var loaded: (url: URL, image: CGImage)?
    @State private var early: (url: URL, image: CGImage)?

    var body: some View {
        let whole = url.flatMap { Self.held(loaded, $0) ?? ImageLoader.cached($0) }
        let image = whole ?? first.flatMap { Self.held(early, $0) ?? ImageLoader.cached($0) }
        Color.clear
            .overlay(alignment: alignment) {
                ZStack {
                    if image == nil, contentMode == .fill, let hash, let blur = BlurHash.image(hash) {
                        Image(decorative: blur, scale: 1).resizable().transition(.held(Motion.seconds))
                    }
                    if let image {
                        Image(decorative: image, scale: 1).resizable().interpolation(.high).aspectRatio(contentMode: contentMode)
                            // The whole picture fades in over the small one, which would jump to it otherwise.
                            .id(whole == nil).transition(contentMode == .fill ? .held(Motion.seconds) : .opacity).zIndex(whole == nil ? 1 : 2)
                    }
                }
            }
            .task(id: isActive ? url : nil) {
                guard isActive, let url, loaded?.url != url else { return }
                if let image = Self.held(loaded, url) ?? ImageLoader.cached(url) { loaded = (url, image); onMissing?(false); return }
                let asked = ContinuousClock.now, id = UUID()
                row?.waiting[id] = url
                defer { row?.waiting[id] = nil }
                // What a page opens with may ask in the same moment, and goes ahead.
                if row?.isSeen == false { await Task.yield() }
                let image = await ImageLoader.shared.image(url, first == nil ? row?.urgency ?? .now : .page) { onMissing?(true) }
                guard !Task.isCancelled else { return }
                guard let image else { onMissing?(true); return }
                // One that's here within a frame or two comes along with whatever it's on.
                if asked.duration(to: .now) < Self.instant { loaded = (url, image); onMissing?(false) } else { withAnimation(Motion.arrive) { loaded = (url, image); onMissing?(false) } }
            }
            .task(id: isActive && whole == nil ? first : nil) {
                guard isActive, whole == nil, let first, first != url, early?.url != first,
                      let image = await ImageLoader.shared.image(first, unreached: {}), !Task.isCancelled else { return }
                Stopwatch.note("small picture")
                if loaded?.url != url || url == nil { withAnimation(Motion.arrive) { early = (first, image) } }
            }
            // A long list keeps every card it ever showed, and shouldn't keep their pictures too.
            .onDisappear { loaded = nil; early = nil }
    }

    /// What's on the screen stays there when the server is reached at another address, even if it's no longer in memory otherwise.
    private static func held(_ picture: (url: URL, image: CGImage)?, _ url: URL) -> CGImage? { picture.flatMap { ImageLoader.isSame($0.url, url) ? $0.image : nil } }
}

/// The covers a row still waits for. While nobody can see the row they come after what's on the screen.
/// Nothing that's drawn depends on this, so a page isn't drawn again when its rows come and go.
@MainActor final class RowCovers {
    var waiting: [UUID: URL] = [:]
    var urgency: ImageLoader.Urgency { isSeen ? .now : .soon }
    var isSeen = false {
        didSet {
            guard isSeen != oldValue, !waiting.isEmpty else { return }
            let urls = Array(waiting.values), urgency = urgency
            // With the priority that they're asked for with, so that it can't overtake that.
            Task(priority: .userInitiated) { await ImageLoader.shared.move(urls, urgency) }
        }
    }
}

extension EnvironmentValues { @Entry var rowCovers: RowCovers? }

/// Lets the covers in a row know whether anybody can see it.
struct CoversInView: ViewModifier {
    @Environment(\.isActivePage) private var isActive
    @State private var covers = RowCovers()
    @State private var isInView = false
    func body(content: Content) -> some View {
        content.environment(\.rowCovers, covers)
            .onScrollVisibilityChange(threshold: 0.05) { isInView = $0 }
            .onChange(of: isActive && isInView) { _, isSeen in covers.isSeen = isSeen }
    }
}

/// Stands in for artwork the server doesn't have.
struct ArtworkFallback: View {
    let item: Item
    /// Whether a picture is on its way, which the symbol would show through as it fades in.
    var expectsPicture = false
    var body: some View {
        ZStack {
            Color(white: 0.13)
            if expectsPicture {}
            else if item.isChannel, let number = item.number ?? item.channelNumber { Text(number).font(.ui(34, 640)).foregroundStyle(Theme.ink.opacity(0.75)) }
            else { Image(systemName: Self.symbol(item)).font(.system(size: 30, weight: .regular)).foregroundStyle(Theme.ink.opacity(0.3)) }
        }
    }

    static func symbol(_ item: Item) -> String {
        switch item.type {
        case "Audio", "MusicAlbum", "MusicGenre": "music.note"
        case "MusicArtist", "Person": "person"
        case "Series", "Season", "Episode", "TvChannel", "LiveTvChannel", "Program": "tv"
        case "Book", "AudioBook": "book.closed"
        case "Photo", "PhotoAlbum": "photo"
        case "Playlist": "music.note.list"
        case "Folder", "CollectionFolder", "UserView": "folder"
        default: "film"
        }
    }
}

/// An item's picture over a plain tile, or a symbol when it has none.
struct Cover: View {
    let item: Item
    let url: URL?
    var hash: String?
    var contentMode = ContentMode.fill
    var alignment: Alignment = .center
    var inset: CGFloat = 0
    @State private var failed: URL?
    var body: some View {
        ArtworkFallback(item: item, expectsPicture: url != nil && failed != url)
        if let url { Picture(url: url, hash: hash, contentMode: contentMode, alignment: alignment) { if $0 != (failed == url) { failed = $0 ? url : nil } }.padding(inset) }
    }
}
