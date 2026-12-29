import SwiftUI

struct DetailData: Codable, Equatable, Sendable {
    var item: Item
    /// For a show, the episode that Play would start.
    var upNext: Item?
    /// Whether that's only the best there was, because the server couldn't be asked which one it is. Copies from before this was kept don't have it.
    var isGuess: Bool?
    var seasons: [Item] = []
    var similar: [Item] = []
    var extras: [Item] = []
    var collections: [Item] = []
    var trailer: Item?
    /// The episodes of the season it opens with.
    var episodes: [String: [Item]]?
    /// The films it's one of, for one that isn't in the library.
    var set: TitleRow?
    /// When it can first be had at home.
    var release: Date?

    /// The season to carry on with.
    var openingSeason: Item? {
        let wanted = item.type == "Episode" ? item.seasonId : upNext?.seasonId
        return seasons.first { $0.id == wanted } ?? seasons.first { $0.indexNumber != 0 } ?? seasons.first
    }
    /// Whether it's a show and nobody knows which episode comes next.
    var lacksNext: Bool { item.type == "Series" && (upNext == nil || isGuess == true) }
}

/// How far a title's page has scrolled into the details, from 0 to 1. It's an object so that only what follows it is drawn again as it moves.
@MainActor @Observable
final class Frost {
    var amount = 0.0 {
        didSet {
            #if os(iOS)
            followers.removeAll { !$0(amount) }
            #endif
            if isClear != (amount < 0.5) { isClear = amount < 0.5 }
        }
    }
    /// Whether the art is still clear enough at the top to decide the colour of what lies on it.
    private(set) var isClear = true

    #if os(iOS)
    /// Views that keep up by themselves, for as long as they say they're there.
    @ObservationIgnored private var followers: [(Double) -> Bool] = []
    func follow(_ change: @escaping (Double) -> Bool) { followers.append(change) }
    #endif

    /// Everything is frosted once the page has moved by a bit more than half its height. It starts and ends gently.
    static func amount(scrolled: CGFloat, height: CGFloat) -> Double {
        let way = min(1, max(0, Double(scrolled / max(1, height * 0.6))))
        return (way * way * (3 - 2 * way) * 100).rounded() / 100
    }
}

/// Full-window art that stays still while the page scrolls over it. Swiftfin's Apple TV app treats its backdrops the same way:
/// one sheet of system glass, fading in from a third of the way down. Here it closes over the rest as the details come up.
struct Backdrop: View {
    @Environment(AppModel.self) private var model
    @Environment(\.metrics) private var metrics
    @Environment(\.isActivePage) private var isActive
    let item: Item
    let frost: Frost
    /// Covers all of the art from the start.
    var isCovered = false
    private var isClear: Bool { !isCovered && frost.isClear }
    #if os(iOS)
    @Environment(\.isSettledPage) private var isSettled
    let art: ArtModel
    /// The whole picture waits for this. It would slow down the page while it moves in, and take from a film or another title that's over it.
    private var isAtRest: Bool { isSettled && isActive }
    #else
    private var amount: Double { isCovered ? 1 : frost.amount }
    private var isAtRest: Bool { isActive }
    #endif
    @State private var isBright = false
    /// Art the server named but couldn't give, so the page is as dark as one that has none.
    @State private var missing: URL?
    /// The same until the connection is back, when neither the small one nor the whole one is there.
    @State private var unreached: URL?

    /// What sits on top of the art, in points: the back arrow and, on iOS, the clock and the battery.
    private var spots: [CGRect] {
        if Platform.isMac { return [CGRect(x: model.isFullScreen ? metrics.margin - 12 : 84, y: 6, width: 40, height: 40)] }
        let width = metrics.width, top = max(20, metrics.safe.top)
        let arrow = CGRect(x: 0, y: top, width: 64, height: 52)
        let clock = metrics.isCompact ? CGRect(x: width * 0.1, y: 12, width: width * 0.16, height: top - 12) : CGRect(x: 0, y: 0, width: width * 0.16, height: top)
        let battery = CGRect(x: width * (metrics.isCompact ? 0.74 : 0.86), y: clock.minY, width: width * (metrics.isCompact ? 0.2 : 0.14), height: clock.height)
        return [arrow, clock, battery]
    }

    /// The size the art fills. On an upright screen it keeps to the top.
    private var frame: CGSize { CGSize(width: metrics.width, height: metrics.isTall ? metrics.height * 0.7 : metrics.height) }

    /// Which part of a picture is seen at a spot, as fractions of the picture, when the picture fills a frame and is cut off evenly at its sides.
    static func part(at spot: CGRect, filling frame: CGSize, with picture: CGSize) -> CGRect {
        guard picture.width > 0, picture.height > 0, frame.width > 0, frame.height > 0 else { return .zero }
        let scale = max(frame.width / picture.width, frame.height / picture.height)
        let width = picture.width * scale, height = picture.height * scale
        return CGRect(x: (spot.minX + (width - frame.width) / 2) / width, y: (spot.minY + (height - frame.height) / 2) / height, width: spot.width / width, height: spot.height / height)
    }

    /// The art and how much of it shows. A new size puts other parts of it behind the arrow.
    private struct Seen: Equatable { let url: URL; let frame: CGSize; let isFullScreen, isAtRest: Bool }

    var body: some View {
        if let client = model.client, let url = Artwork.behind(item, client: client), url != missing, url != unreached {
            picture(url, client)
            .clipped()
            .task(id: Seen(url: url, frame: frame, isFullScreen: model.isFullScreen, isAtRest: isAtRest)) {
                // Without either of them the page is dark. On iOS `art` says so.
                guard let image = await seen(url, client) else { if Platform.isMac, isActive, !Task.isCancelled { missing = url }; return }
                Stopwatch.note("backdrop")
                let parts = spots.map { Self.part(at: $0, filling: frame, with: CGSize(width: image.width, height: image.height)) }
                // On the Mac the arrow turns black. On iOS a soft shade goes under everything, which can come sooner.
                let limit = Platform.isMac ? 0.5 : 0.4
                isBright = await Task.detached { parts.contains { image.brightness(in: $0) > limit } }.value
            }
            // By the time that's known another page may be open, and only here does it show.
            .onChange(of: isBright) { _, bright in if isActive { model.hasBrightArt = bright && isClear } }
            .onChange(of: isClear) { _, clear in if isActive { model.hasBrightArt = isBright && clear } }
            .onChange(of: isActive) { _, active in if active { model.hasBrightArt = isBright && isClear } }
        } else {
            Theme.background.task(id: isAtRest) {
                #if os(iOS)
                art.settle(isAtRest)
                #endif
                guard let unreached, let client = model.client else { return }
                // A small preview can return under another page. Only the front page waits for the whole picture.
                let urls = [Artwork.behindAtFirst(item, client: client), isAtRest ? unreached : nil].compactMap { $0 }
                // Whichever of them comes first.
                let isBack = await withTaskGroup(of: Bool.self) { group in
                    for url in urls { group.addTask { await ImageLoader.shared.image(url, unreached: {}) != nil } }
                    let isBack = await group.contains(true)
                    group.cancelAll()
                    return isBack
                }
                if isBack, !Task.isCancelled { withAnimation(Motion.arrive) { self.unreached = nil } }
            }
        }
    }

    /// A small one says just as well how bright it is, and is here sooner. The whole one says it when that can't be had, once the page is in front.
    private func seen(_ url: URL, _ client: JellyfinClient) async -> CGImage? {
        let small = Artwork.behindAtFirst(item, client: client)
        if let small, let image = await ImageLoader.shared.image(small) { return image }
        guard isAtRest, !Task.isCancelled else { return nil }
        // Only now is there nothing to look at, unless the small one came after all.
        return await ImageLoader.shared.image(url) { if ImageLoader.cached(url) == nil, small.flatMap(ImageLoader.cached) == nil { unreached = url } }
    }

    #if os(macOS)
    private func picture(_ url: URL, _ client: JellyfinClient) -> some View {
        Blurring(amount: amount) { Picture(url: url, first: Artwork.behindAtFirst(item, client: client), hash: Artwork.hash(item, .wide)) }
            .overlay {
                Rectangle().fill(Material.regular).materialActiveAppearance(.active)
                    .mask {
                        LinearGradient(stops: [.init(color: .black.opacity(amount), location: 0.3 * (1 - amount)), .init(color: .black, location: 1)], startPoint: .top, endPoint: .bottom)
                    }
            }
    }
    #else
    /// On an upright screen the art keeps to the top, where more of it fits, and carries on below as frost.
    private func picture(_ url: URL, _ client: JellyfinClient) -> some View {
        let _ = art.show(url, first: Artwork.behindAtFirst(item, client: client), hash: Artwork.hash(item, .wide),
                         drawing: ArtDrawing(screen: CGSize(width: metrics.width, height: metrics.height), art: frame, isTall: metrics.isTall), isCovered: isCovered, isSettled: isAtRest) { [missing = $missing] in missing.wrappedValue = $0 }
        return ArtView(model: art, frost: frost, isCovered: isCovered)
    }
    #endif
}

#if os(macOS)

/// A picture that loses its focus little by little. Only fading glass in over it would show the sharp picture through the glass.
private struct Blurring<Content: View>: View {
    let amount: Double
    @ViewBuilder let content: Content
    var body: some View { content.blur(radius: 26 * amount, opaque: true) }
}

/// Fades out what scrolls up before it reaches the back arrow. At the top of the page there's nothing to fade.
private struct ArrowRoom: View {
    @Environment(\.metrics) private var metrics
    let frost: Frost
    var body: some View {
        let shows = 1 - min(1, frost.amount * 8)
        VStack(spacing: 0) {
            Color.black.opacity(shows).frame(height: metrics.safe.top + 40)
            LinearGradient(colors: [.black.opacity(shows), .black], startPoint: .top, endPoint: .bottom).frame(height: 56)
            Color.black
        }
    }
}
#endif

private extension View {
    @ViewBuilder func fadesUnderArrow(_ frost: Frost) -> some View {
        #if os(macOS)
        mask { ArrowRoom(frost: frost) }
        #else
        self
        #endif
    }
}

extension CGImage {
    /// The average brightness of part of the picture, from 0 to 1.
    func brightness(in area: CGRect) -> Double {
        let rect = CGRect(x: area.minX * CGFloat(width), y: area.minY * CGFloat(height), width: max(1, area.width * CGFloat(width)), height: max(1, area.height * CGFloat(height)))
        guard let part = cropping(to: rect) else { return 0 }
        var pixel = [UInt8](repeating: 0, count: 4)
        guard let context = CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return 0 }
        context.interpolationQuality = .medium
        context.draw(part, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return (0.2126 * Double(pixel[0]) + 0.7152 * Double(pixel[1]) + 0.0722 * Double(pixel[2])) / 255
    }
}

struct DetailPage: View {
    @Environment(AppModel.self) private var model
    @Environment(\.metrics) private var metrics
    @Environment(\.isActivePage) private var isActive
    let initial: Item
    @State private var data: Loaded<DetailData>
    @State private var frost = Frost()
    #if os(iOS)
    @State private var art = ArtModel()
    @Environment(\.isSettledPage) private var isSettled
    /// How much of what's under the first screen is there. It's made once the page has arrived, one part after the other.
    @State private var parts = 0
    #else
    private let parts = 9
    #endif
    @State private var season: Item?
    /// Whether that season is only open because the episode to carry on with didn't come. Someone who opens one themselves stays there.
    @State private var isGuessed: Bool
    @State private var episodes: [String: [Item]] = [:]
    @State private var showsDetails = false
    @State private var cover: (url: URL, image: CGImage)?
    @State private var showsMore = false
    @State private var related: [Item] = []
    @State private var needsNumber = false
    /// Waits for the server's own trailer after a press.
    @State private var trailerTask: Task<Void, Never>?

    init(initial: Item) {
        self.initial = initial
        let data = Loaded<DetailData>(PageRequest.detail(initial.id, user: PageStore.shared.user).key)
        _data = State(initialValue: data)
        _season = State(initialValue: data.value?.openingSeason)
        _isGuessed = State(initialValue: data.value?.lacksNext ?? false)
        _episodes = State(initialValue: data.value?.episodes ?? [:])
    }

    private var item: Item { data.value?.item ?? initial }
    private var hasOnlyCover: Bool { model.client.map { Artwork.hasOnlyCover(item, client: $0) } ?? false }
    private var coverURL: URL? { hasOnlyCover ? model.client.flatMap { Artwork.poster(item, client: $0, width: 900) } : nil }
    /// With no picture to look at, the title starts at the top.
    private var hasNothing: Bool { model.client.map { Artwork.hasNothing(item, client: $0) } ?? false }
    private var isShow: Bool { item.type == "Series" }
    private var standing: Standing? { model.requests.standing(item) }
    /// Give the library time to supply the number before asking again with the one on the page.
    private struct Alike: Hashable { let id: String; let type: String?; let number: TitleID?; let isOn, isReached, isReady: Bool }

    var body: some View {
        ZStack {
            #if os(iOS)
            Backdrop(item: item, frost: frost, isCovered: hasOnlyCover, art: art)
            #else
            Backdrop(item: item, frost: frost, isCovered: hasOnlyCover)
            #endif
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 0) {
                    front.padding(.top, hasNothing ? metrics.bar + 40 : 0).frame(height: hasNothing ? nil : metrics.height)
                    if parts > 0 { rest.padding(.bottom, 60 + model.pageFooterHeight) }
                }
                .frame(maxWidth: .infinity, alignment: .leading).scrollsWithKeys()
            }
            .onScrollGeometryChange(for: Double.self) { Frost.amount(scrolled: $0.contentOffset.y + $0.contentInsets.top, height: metrics.height) } action: { _, new in frost.amount = new }
            .fadesUnderArrow(frost)
            #if os(iOS)
            // The same art again, over what scrolls up behind the back arrow.
            if !hasNothing { ArtView(model: art, frost: frost, isCovered: hasOnlyCover, strip: metrics.safe.top + 96).frame(height: metrics.safe.top + 96).frame(maxHeight: .infinity, alignment: .top).allowsHitTesting(false) }
            #endif
        }
        .environment(\.softInk, Theme.softOnArt)
        #if os(iOS)
        .task(id: isSettled) {
            while isSettled, parts < 4 {
                try? await Task.sleep(for: .milliseconds(30))
                if Task.isCancelled { return }
                parts += 1
            }
        }
        #endif
        .onAppear { Stopwatch.note("page there, \(data.value == nil ? "empty" : "filled")") }
        .loads(id: model.revision) { await load(); Stopwatch.note("page up to date") }
        .loads(id: season?.id) { await loadEpisodes() }
        .task(id: item.id) { await playTheme() }
        // What Seerr couldn't be asked for is asked for again. Until it's there, what the library has on its own comes out the same each time.
        .loads(id: Alike(id: item.id, type: item.type, number: needsNumber ? item.titleID : nil, isOn: model.requests.isOn, isReached: model.requests.isReached, isReady: parts > 2)) {
            guard parts > 2, ["Movie", "Series"].contains(item.type ?? "") else { return }
            if related.isEmpty { related = model.requests.knownRelated(to: item) }
            let title = item
            let new = await model.requests.related(to: title) { some in if related.isEmpty { withAnimation(Motion.arrive) { related = some } } }
            guard !Task.isCancelled else { return }
            if title.titleID == nil, model.requests.copies[title.id]?.titleID == nil { needsNumber = true }
            if new != related { withAnimation(Motion.arrive) { related = new } }
        }
        // A request is only followed while someone looks at it.
        .task(id: isActive && standing?.isOnItsWay == true) { if isActive, standing?.isOnItsWay == true { await model.requests.follow() } }
        .task(id: isActive ? coverURL : nil) {
            guard isActive, let coverURL, cover?.url != coverURL,
                  let image = await ImageLoader.shared.image(coverURL, unreached: {}), !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.25)) { cover = (coverURL, image) }
        }
        .onDisappear { model.themes.stop(); model.prefetcher.close(playTarget); trailerTask?.cancel() }
        // Whoever has gone on to something else doesn't want the trailer over it.
        .onChange(of: isActive) { _, active in if !active { trailerTask?.cancel() } }
        .task(id: Playable(id: playTarget.id, isActive: isActive && (!isShow || data.value?.upNext != nil))) {
            guard !item.isListed else { return }
            let ready = isActive && (!isShow || data.value?.upNext != nil)
            if ready { model.prefetcher.open(playTarget) } else { model.prefetcher.close(playTarget) }
        }
    }

    // MARK: The first screen

    private var front: some View {
        VStack(alignment: .leading, spacing: 0) {
            Spacer(minLength: 0)
            if let url = coverURL, let image = cover?.url == url ? cover?.image : ImageLoader.cached(url) {
                Image(decorative: image, scale: 1).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 8)).enlarges(item.title, url, radius: 8)
                    .frame(maxWidth: metrics.width * (metrics.isTall ? 0.6 : 0.4), maxHeight: metrics.height * 0.42, alignment: .leading).padding(.bottom, 34).transition(.opacity)
            }
            title
            HStack(spacing: metrics.isCompact ? 14 : 18) { ForEach(facts, id: \.self) { Text($0).lineLimit(1) } }
                .font(.ui(min(22, max(17, metrics.width * 0.0125)), 550)).foregroundStyle(Theme.ink).artShadow()
                .padding(.top, metrics.isCompact ? 14 : 22).padding(.bottom, metrics.isCompact ? 16 : 20)
            if metrics.isCompact { compactActions } else { actions }
        }
        .padding(.horizontal, metrics.margin)
        .padding(.bottom, min(56, max(metrics.isCompact ? 12 : 30, metrics.height * (metrics.isCompact ? 0.015 : 0.042))) + model.pageFooterHeight)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// An episode has the name of its show over its own, which leads there.
    @ViewBuilder private var title: some View {
        if item.type == "Episode", let series = item.seriesId { TitleArt(item: item) { model.open(id: series, name: item.seriesName, type: "Series") } } else { TitleArt(item: item) }
    }

    private var facts: [String] {
        var list: [String] = []
        if item.type == "Episode" {
            if let code = item.episodeCode { list.append(code) }
            if let date = item.premiereDate.flatMap(parseDate) { list.append(date.formatted(.dateTime.day().month(.wide).year())) }
        } else if let year = item.yearLine { list.append(year) }
        if isShow, let count = item.isListed ? item.childCount : data.value?.seasons.count, count > 1 { list.append("\(count) seasons") }
        if !isShow, !item.isBook, item.runtime > 0 { list.append(Format.runtime(item.runtime)) }
        if let rating = item.officialRating, !rating.isEmpty { list.append(rating) }
        // Whether it's any good matters most for something that isn't there yet.
        if item.isListed, let score = item.communityRating, score > 0 { list.append(score.formatted(.number.precision(.fractionLength(1)))) }
        return list
    }

    private struct Playable: Equatable { let id: String; let isActive: Bool }
    private var playTarget: Item { isShow ? data.value?.upNext ?? item : item }

    private var playTitle: String {
        if item.isBook { return model.book == nil && AppModel.savedPlace(item) > 0 ? "Continue reading" : "Read" }
        let target = playTarget
        let ticks = model.data(target)?.playbackPositionTicks ?? 0
        if isShow {
            guard let code = target.episodeCode else { return "Play" }
            return ticks > 0 ? "Resume \(code)" : "Play \(code)"
        }
        return ticks > 0 && target.runtime > 0 ? "Resume, \(Format.left(target.runtime - Double(ticks) / ticksPerSecond))" : "Play"
    }

    /// Nobody can have it before this.
    private var release: Date? { data.value?.release ?? item.premiereDate.flatMap(parseDate) }
    private static let requestActions: Set<String> = ["Request", "Request…"]

    @ViewBuilder private var actions: some View {
        if item.isListed {
            HStack(spacing: 6) {
                RequestButton(item: item, release: release).padding(.trailing, 10)
                trailerButton
                ActionMenu(item: item, skips: Self.requestActions, onPage: true, size: 21)
            }
            .frame(height: 66)
        } else { ownActions }
    }

    private var ownActions: some View {
        HStack(spacing: 6) {
            if !item.isMissing {
                SolidButton(title: playTitle, symbol: item.isBook ? "book.fill" : "play.fill",
                            hovered: { if !item.isBook { model.prefetcher.hoverPlay(playTarget, $0) } },
                            pressed: { if !item.isBook { model.prefetcher.press(playTarget) } }) { model.play(playTarget) }.padding(.trailing, 10)
            }
            trailerButton
            marks
            if !Platform.isMac { downloadButton }
            ActionMenu(item: item, skips: Platform.isMac ? [] : ["Download", "Remove download"], onPage: true, size: 21)
        }
        .frame(height: 66)
    }

    /// The main thing across the whole width, and everything else spread out under it.
    private var compactActions: some View {
        VStack(spacing: 6) {
            if item.isListed { RequestButton(item: item, release: release, isWide: true) }
            else if !item.isMissing {
                SolidButton(title: playTitle, symbol: item.isBook ? "book.fill" : "play.fill", isWide: true,
                            pressed: { if !item.isBook { model.prefetcher.press(playTarget) } }) { model.play(playTarget) }
            }
            HStack(spacing: 0) {
                if !showsMore {
                    Group {
                        trailerButton
                        if !item.isListed {
                            marks
                            downloadButton
                        }
                    }
                    .frame(maxWidth: .infinity)
                }
                ActionMenu(item: item, skips: Self.requestActions.union(["Download", "Remove download"]), onPage: true, size: 21, opened: $showsMore).frame(maxWidth: .infinity, alignment: showsMore ? .leading : .center)
            }
            .frame(height: 52)
        }
    }

    @ViewBuilder private var trailerButton: some View {
        if data.value?.trailer != nil || item.remoteTrailers?.isEmpty == false {
            IconButton("movieclapper", "Trailer", size: 20, box: 48,
                       hovered: { if let local = data.value?.trailer { model.prefetcher.hoverPlay(local, $0) } },
                       pressed: { if let local = data.value?.trailer { model.prefetcher.press(local) } }) { playTrailer() }
        }
    }

    @ViewBuilder private var marks: some View {
        IconButton("checkmark", model.isPlayed(item) ? item.isBook ? "Read" : "Watched" : item.isBook ? "Mark as read" : "Mark as watched", size: 21, box: 48, isOn: model.isPlayed(item), weight: model.isPlayed(item) ? .bold : .regular) { model.setPlayed(!model.isPlayed(item), item) }
            .opacity(model.isPlayed(item) ? 1 : 0.62)
        IconButton(model.isFavorite(item) ? "heart.fill" : "heart", "Favorite", size: 21, box: 48, isOn: model.isFavorite(item)) { model.setFavorite(!model.isFavorite(item), item) }
    }

    @ViewBuilder private var downloadButton: some View {
        if model.user?.policy?.enableContentDownloading != false, !item.isMissing {
            let isHere = Downloads.shared.entry(for: item.id)?.isComplete == true
            if Downloads.shared.progress(for: item.id) != nil { Spinner(size: 22).frame(width: 48, height: 48) } else {
                IconButton(isHere ? "arrow.down.circle.fill" : "arrow.down.circle", isHere ? "Remove download" : "Download", size: 21, box: 48, isOn: isHere) {
                    if isHere { Downloads.shared.remove(item: item.id) } else { model.download([item]) }
                }
            }
        }
    }

    private func playTrailer() {
        trailerTask?.cancel()
        if let local = data.value?.trailer { return model.playback.play([local]) }
        trailerTask = Task {
            // The server's own may still be on its way.
            var local: Item?
            if (item.localTrailerCount ?? 0) > 0, let client = model.client { local = await PlaybackManager.value(of: Task { try? await client.trailers(item.id).first }, within: 2) }
            // The wait doesn't end by itself when this is cancelled.
            guard !Task.isCancelled else { return }
            if let local { return model.playback.play([local]) }
            if let link = item.remoteTrailers?.last?.url, let url = URL(string: link) { model.trailer = url }
        }
    }

    // MARK: Further down

    @ViewBuilder private var rest: some View {
        let sections = min(76, max(40, metrics.width * 0.04))
        VStack(alignment: .leading, spacing: sections) {
            VStack(alignment: .leading, spacing: 14) {
                if let tagline = item.taglines?.first, !tagline.isEmpty { Text(tagline).font(.ui(metrics.reading, 640)).foregroundStyle(Theme.ink).textSelection(.enabled) }
                if let overview = item.overview, !overview.isEmpty {
                    Text(overview).font(.ui(metrics.reading, 480)).lineSpacing(metrics.reading * 0.24).foregroundStyle(Theme.ink).textSelection(.enabled)
                }
            }
            .frame(maxWidth: metrics.reading * 43, alignment: .leading)
            .padding(.horizontal, metrics.margin).padding(.top, metrics.height * 0.03)

            if parts > 1, !(data.value?.seasons.isEmpty ?? true) || item.type == "Episode" { episodesSection }

            let people = Self.oneTileEach(item.people ?? [])
            if parts > 2, !people.isEmpty {
                Row(data: people, cellWidth: metrics.person, label: { RowTitle("Cast and crew") }) { .person($0, width: metrics.person) }
            }
            if parts > 2, let extras = data.value?.extras, !extras.isEmpty {
                Row(data: extras, cellWidth: metrics.still, label: { RowTitle("Extras") }) { extra in
                    Card(item: extra, shape: .wide, width: metrics.still, subtitle: extra.runtime > 0 ? Format.runtime(extra.runtime) : "", plays: true)
                }
            }
            if parts > 3, let sets = data.value?.collections, !sets.isEmpty {
                Row(data: sets, cellWidth: metrics.poster, label: { RowTitle("Collections") }) { Card(item: $0, shape: .poster, width: metrics.poster) }
            }
            if parts > 3, let set = data.value?.set {
                Row(data: set.items.map(model.requests.resolve), cellWidth: metrics.poster, label: { RowTitle(set.title) }) { part in
                    Card(item: part, shape: .poster, width: metrics.poster, action: part.titleID == item.titleID ? {} : nil, isCurrent: part.titleID == item.titleID)
                }
            }
            // The rest of its series has a row of its own when that's there.
            let own = Set((data.value?.set?.items ?? []).compactMap(\.titleID)), alike = model.requests.current(related).filter { item in item.titleID.map { !own.contains($0) } ?? true }
            if parts > 3, !alike.isEmpty {
                Row(data: alike, cellWidth: metrics.poster, label: { RowTitle("More like this") }) { Card(item: $0, shape: .poster, width: metrics.poster) }
            } else if parts > 3, let similar = data.value?.similar, !similar.isEmpty {
                let shape = Artwork.shape(similar[0])
                Row(data: similar, cellWidth: metrics.card(shape), label: { RowTitle("More like this") }) { Card(item: $0, shape: shape, width: metrics.card(shape)) }
            }
            details
        }
    }

    /// Lists each person once, with everything they did. Directors come last, after the cast and the rest of the crew.
    static func oneTileEach(_ people: [Person]) -> [Credit] {
        var order: [String] = [], credits: [String: Credit] = [:]
        for person in people.filter({ $0.type != "Director" }) + people.filter({ $0.type == "Director" }) {
            guard let name = person.name else { continue }
            let key = person.id ?? name
            let role = person.role.flatMap { $0.isEmpty ? nil : $0 } ?? (person.type == "Actor" ? "" : person.type == "GuestStar" ? "Guest" : person.type ?? "")
            if var known = credits[key] {
                if !role.isEmpty, !known.roles.contains(role) { known.roles.append(role) }
                credits[key] = known
            } else {
                credits[key] = Credit(person: person, roles: role.isEmpty ? [] : [role])
                order.append(key)
            }
        }
        return order.compactMap { credits[$0] }
    }

    struct Credit: Identifiable { let person: Person; var roles: [String]; var id: String { person.id ?? person.name ?? "" } }

    @ViewBuilder private var episodesSection: some View {
        let seasons = data.value?.seasons ?? []
        let list = season.flatMap { episodes[$0.id] } ?? []
        Row(data: list, cellWidth: metrics.still, start: list.first { $0.id == (isShow ? data.value?.upNext?.id : item.id) }?.id, label: {
            FadingLine {
                HStack(spacing: 0) {
                    ForEach(seasons) { entry in
                        TextOption(title: entry.title, isOn: season?.id == entry.id, size: metrics.heading, dim: 0.5) { withAnimation(Motion.arrive) { season = entry; isGuessed = false } }
                    }
                }
            }
            .padding(.leading, -11)
        }) { .episode($0, width: metrics.still, isCurrent: $0.id == item.id) }
        .frame(minHeight: metrics.still * 9 / 16 + 150, alignment: .top)
        .id(season?.id)
        .transition(.opacity)
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 18) {
            Button { withAnimation(.easeOut(duration: 0.22)) { showsDetails.toggle() } } label: {
                HStack(spacing: 9) {
                    RowTitle("Details")
                    Image(systemName: "chevron.right").font(.system(size: 15, weight: .bold)).foregroundStyle(Theme.softOnArt).rotationEffect(.degrees(showsDetails ? 90 : 0))
                }
            }
            .buttonStyle(PlainPress(scale: 1))
            if showsDetails { MediaDetails(item: item) }
        }
        .padding(.horizontal, metrics.margin)
    }

    // MARK: Loading

    private func load() async {
        guard let client = model.client else { return }
        if initial.isListed {
            guard let title = initial.titleID else { return }
            // It may have arrived since, and then this is the library's own.
            async let library: Void = model.requests.loadLibrary()
            await data.load(.listed(title, model.requests, user: client.userID), from: client)
            return await library
        }
        let request = PageRequest.detail(initial.id, user: client.userID, missing: model.user?.configuration?.displayMissingEpisodes == true, known: initial, shown: data.value) { data.fill($0); chooseSeason() }
        await data.recall(request.key)
        chooseSeason()
        await data.load(request, from: client)
        guard !Task.isCancelled else { return }
        chooseSeason()
        if season != nil, season?.id != data.value?.openingSeason?.id { await loadEpisodes(again: true) }
    }

    /// Opens the season to carry on with, along with the episodes that came with the page.
    private func chooseSeason() {
        guard let value = data.value else { return }
        withAnimation(Motion.arrive) {
            for (id, list) in value.episodes ?? [:] where episodes[id] != list { episodes[id] = list }
            if season == nil || !value.seasons.contains(where: { $0.id == season?.id }) || isGuessed && !value.lacksNext { (season, isGuessed) = (value.openingSeason, value.lacksNext) }
        }
    }

    /// The episode to carry on with: one that's half watched, then the next one, then the first.
    /// - Parameter before: the page as it was the last time. Its episode is better than the next best while the server is away.
    static func upNext(_ client: JellyfinClient, series: String, before: DetailData?) async -> (episode: Item?, isGuess: Bool) {
        let base: Query = ["parentId": series, "recursive": "true", "includeItemTypes": "Episode", "limit": "1", "fields": "Overview", "isMissing": "false"]
        async let next = client.nextUp(series: series, limit: 1).first
        let last: (episode: Item?, isGuess: Bool)? = before?.upNext == nil ? nil : (before?.upNext, before?.isGuess == true)
        var isGuess = false, failed = false
        do {
            if let half = try await client.items(base.merging(["filters": "IsResumable", "sortBy": "DatePlayed", "sortOrder": "Descending"]) { $1 }).items.first { return (half, false) }
        } catch {
            failed = true
            if Reach.isPassing(error) { if let last { return last }; isGuess = true }
        }
        do {
            if let next = try await next { return (next, isGuess) }
        } catch {
            failed = true
            if Reach.isPassing(error) { if let last { return last }; isGuess = true }
        }
        let regular = try? await client.items(base.merging(["sortBy": "ParentIndexNumber,IndexNumber", "limit": "40"]) { $1 }).items
        if let first = regular?.first(where: { $0.parentIndexNumber != 0 }) ?? regular?.first { return (first, isGuess) }
        if failed || regular == nil, let last { return last }
        return (nil, false)
    }

    private func loadEpisodes(again: Bool = false) async {
        guard let client = model.client, let season, let series = isShow ? item.id : item.seriesId, again || episodes[season.id] == nil else { return }
        let missing = model.user?.configuration?.displayMissingEpisodes == true
        if let list = try? await client.episodes(of: series, season: season.id, missing: missing), episodes[season.id] != list { withAnimation(Motion.arrive) { episodes[season.id] = list } }
    }

    private func playTheme() async {
        guard !item.isListed, model.preferences.showBackdropMusic, let client = model.client, !model.playback.isActive else { return }
        guard let song = try? await client.themeMedia(item.id).themeSongsResult?.items.first, !Task.isCancelled else { return }
        model.themes.play(client.streamURL(song), volume: model.preferences.backdropMusicVolume / 100)
    }
}

/// The title as its logo when the server has one, and as large type when it doesn't.
struct TitleArt: View {
    @Environment(AppModel.self) private var model
    @Environment(\.metrics) private var metrics
    @Environment(\.isActivePage) private var isActive
    let item: Item
    /// Opens the show whose name is over the episode's.
    var openShow: (() -> Void)?
    @State private var logo: (url: URL, image: CGImage)?
    @State private var failed: URL?

    var body: some View {
        let url = model.preferences.showsLogos ? model.client.flatMap { Artwork.logo(item, client: $0) } : nil
        let image = url.flatMap { logo?.url == $0 ? logo?.image : ImageLoader.cached($0) }
        let showsName = image == nil && failed == url
        VStack(alignment: .leading, spacing: 14) {
            if let image {
                leadsToShow { Image(decorative: image, scale: 1).resizable().interpolation(.high).aspectRatio(contentMode: .fit) }
                    .accessibilityLabel(item.seriesName ?? item.title)
                    .frame(maxWidth: min(metrics.width * (metrics.isCompact ? 0.72 : 0.4), 760), maxHeight: min(metrics.height * (metrics.isTall ? 0.16 : 0.27), 300), alignment: .bottomLeading)
                    .shadow(color: .black.opacity(0.45), radius: 11, y: 2)
                    .transition(.opacity)
            } else if url == nil || showsName {
                if let series = item.seriesName, item.type == "Episode" { leadsToShow { Text(series).font(.ui(metrics.heading, 620)).foregroundStyle(Theme.ink).artShadow() } }
            }
            if item.type == "Episode" || url == nil || showsName { name }
        }
        .task(id: isActive ? url : nil) {
            guard isActive, let url, logo?.url != url else { return }
            // Without a connection the title is there as text until the logo comes.
            let image = await ImageLoader.shared.image(url) { if logo?.url != url { withAnimation(Motion.arrive) { failed = url } } }
            guard !Task.isCancelled else { return }
            if image != nil { Stopwatch.note("logo") }
            withAnimation(Motion.arrive) { logo = image.map { (url, $0) }; failed = image == nil ? url : nil }
        }
    }

    @ViewBuilder private func leadsToShow(@ViewBuilder _ name: () -> some View) -> some View {
        if let openShow { Button(action: openShow, label: name).buttonStyle(PlainPress()).help("Go to show") } else { name() }
    }

    private var name: some View {
        let isEpisode = item.type == "Episode"
        let size = isEpisode ? min(56, max(metrics.isCompact ? 30 : 34, metrics.width * 0.032)) : min(132, max(metrics.isCompact ? 46 : 54, metrics.width * 0.07)) * (item.title.count > 26 ? 0.68 : 1)
        return Text(item.title).font(.ui(size, 660)).tracking(size * -0.032).lineSpacing(-size * 0.12).foregroundStyle(Theme.ink)
            .lineLimit(3).minimumScaleFactor(0.6)
            .frame(maxWidth: metrics.isCompact ? .infinity : metrics.width * 0.72, alignment: .leading)
            .artShadow()
            .accessibilityAddTraits(.isHeader)
    }
}

extension Card {
    @MainActor static func person(_ credit: DetailPage.Credit, width: CGFloat) -> Card {
        var item = Item(id: credit.person.id ?? credit.id, name: credit.person.name, type: "Person")
        if item.id.hasPrefix("tmdb/") { item.listing = Listing(id: Int(item.id.split(separator: "/").last ?? "") ?? 0, poster: credit.person.primaryImageTag) }
        else if credit.person.id != nil, let tag = credit.person.primaryImageTag { item.imageTags = ["Primary": tag] }
        return Card(item: item, shape: .poster, width: width, subtitle: credit.roles.joined(separator: ", "), action: credit.person.id == nil ? {} : nil, isFromTop: true, isNamed: true, hasMenu: false)
    }

    @MainActor static func episode(_ episode: Item, width: CGFloat, isCurrent: Bool) -> Card {
        Card(item: episode, shape: .wide, width: width, title: (episode.indexNumber.map { "\($0). " } ?? "") + episode.title, overview: episode.isMissing ? "Not on the server" : episode.overview ?? "",
             plays: !episode.isMissing, isCurrent: isCurrent, isDim: episode.isMissing)
    }
}

/// Everything about the file and the title that most people never need.
struct MediaDetails: View {
    @Environment(AppModel.self) private var model
    @Environment(\.metrics) private var metrics
    let item: Item

    var body: some View {
        Grid(alignment: .topLeading, horizontalSpacing: metrics.isCompact ? 18 : 34, verticalSpacing: 12) {
            if let genres = item.genreItems, !genres.isEmpty {
                line("Genres") { WordList(words: genres.map { genre in (genre.name ?? "", { model.open(id: genre.id, name: genre.name, type: "Genre") }) }) }
            }
            else { text("Genres", item.genres?.joined(separator: ", ")) }
            if let studios = item.studios?.filter({ $0.name?.isEmpty == false }), !studios.isEmpty, !item.isListed {
                line("Studios") { WordList(words: studios.map { studio in (studio.name ?? "", { model.open(id: studio.id, name: studio.name, type: "Studio") }) }) }
            }
            else { text(item.type == "Series" ? "Networks" : "Studios", item.studios?.compactMap(\.name).joined(separator: ", ")) }
            if let original = item.originalTitle, original != item.name { text("Original title", original) }
            text("Rating", item.communityRating.map { $0.formatted(.number.precision(.fractionLength(1))) })
            text("Critics", item.criticRating.map { "\(Int($0))%" })
            if let date = item.premiereDate.flatMap(parseDate) { text(item.type == "Series" ? "First aired" : "Released", date.formatted(.dateTime.day().month(.wide).year())) }
            if let sources = item.mediaSources, !sources.isEmpty {
                ForEach(Array(sources.enumerated()), id: \.offset) { index, source in
                    if sources.count > 1 { GridRow { Text(AppModel.versionNames(sources)[index]).fontWeight(.semibold).gridCellColumns(2).padding(.top, 12) } }
                    text("Video", source.video.map(Self.describe))
                    text("Audio", source.audio.map(Self.describe).joined(separator: "\n"))
                    text("Subtitles", source.subtitles.map { [$0.menuTitle, $0.codecLabel].compactMap { $0 }.joined(separator: ", ") }.joined(separator: "\n"))
                    text("File", [source.container?.uppercased(), source.size.map(Format.bytes), source.bitrate.map(Format.bitrate)].compactMap { $0 }.joined(separator: ", "))
                    text("Location", source.path)
                }
            }
            text("Added", item.dateCreated.flatMap(parseDate)?.formatted(.dateTime.day().month(.wide).year()))
            text("Tags", item.tags?.joined(separator: ", "))
            if let links = item.externalUrls, !links.isEmpty {
                line("Links") { WordList(words: links.compactMap { link in link.url.flatMap(URL.init).map { url in (link.name ?? "", { Platform.open(url) }) } }) }
            } else if let title = item.titleID, item.isListed {
                let imdb = item.providerIds?["Imdb"].flatMap { URL(string: "https://www.imdb.com/title/\($0)") }
                line("Links") { WordList(words: [("IMDb", imdb), ("TMDB", URL(string: "https://www.themoviedb.org\(title.path)"))].compactMap { name, url in url.map { url in (name, { Platform.open(url) }) } }) }
            }
        }
        .font(.ui(min(21, max(16, metrics.width * 0.012))))
        .foregroundStyle(Theme.ink)
        .textSelection(.enabled)
        .frame(maxWidth: 1100, alignment: .leading)
    }

    @ViewBuilder private func text(_ title: String, _ value: String?) -> some View {
        if let value, !value.isEmpty { line(title) { Text(value).fixedSize(horizontal: false, vertical: true) } }
    }

    private func line(_ title: String, @ViewBuilder _ content: () -> some View) -> some View {
        GridRow {
            Text(title).foregroundStyle(Theme.softOnArt).fixedSize()
            content().frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    static func describe(_ stream: MediaStream) -> String {
        if stream.type == "Video" {
            let size = stream.width.flatMap { width in stream.height.map { "\(width) × \($0)" } }
            let rate = (stream.realFrameRate ?? stream.averageFrameRate).map { "\($0.formatted(.number.precision(.fractionLength(0 ... 2)))) fps" }
            return [size, stream.codecLabel, stream.rangeLabel ?? "SDR", rate, stream.bitRate.map(Format.bitrate)].compactMap { $0 }.joined(separator: ", ")
        }
        return [stream.menuTitle, stream.codecLabel, stream.channelLabel].compactMap { $0 }.joined(separator: ", ")
    }
}

/// Words in a sentence that can each be clicked.
struct WordList: View {
    let words: [(String, () -> Void)]
    var body: some View {
        Flow(spacing: 0) {
            ForEach(Array(words.enumerated()), id: \.offset) { index, word in WordLink(text: word.0 + (index < words.count - 1 ? ", " : ""), action: word.1) }
        }
    }
}

struct WordLink: View {
    let text: String
    let action: () -> Void
    @State private var hovering = false
    var body: some View {
        Button(action: action) { Text(text).underline(hovering).contentShape(Rectangle()) }.buttonStyle(.plain).onHover { hovering = $0 }
    }
}

/// Lays things out like words, wrapping at the end of a line.
struct Flow: Layout {
    var spacing: CGFloat = 8
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache _: inout ()) -> CGSize { place(subviews, proposal.width ?? .infinity).size }
    func placeSubviews(in bounds: CGRect, proposal _: ProposedViewSize, subviews: Subviews, cache _: inout ()) {
        for (view, point) in zip(subviews, place(subviews, bounds.width).points) { view.place(at: CGPoint(x: bounds.minX + point.x, y: bounds.minY + point.y), proposal: .unspecified) }
    }

    private func place(_ views: Subviews, _ width: CGFloat) -> (points: [CGPoint], size: CGSize) {
        var points: [CGPoint] = [], x: CGFloat = 0, y: CGFloat = 0, line: CGFloat = 0, widest: CGFloat = 0
        for view in views {
            let size = view.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width { x = 0; y += line + spacing; line = 0 }
            points.append(CGPoint(x: x, y: y))
            x += size.width + spacing
            line = max(line, size.height)
            widest = max(widest, x)
        }
        return (points, CGSize(width: min(width, widest), height: y + line))
    }
}
