import SwiftUI

/// Tells apart a wheel that scrolls this list from everything else, and keeps pages in step with the bar.
struct PageScroll<Content: View>: View {
    @Environment(AppModel.self) private var model
    @Environment(\.isActivePage) private var isActive
    @Environment(\.metrics) private var metrics
    @ViewBuilder var content: Content
    @State private var glass = 0.0
    #if os(iOS)
    @Environment(\.pageGlass) private var pageGlass
    @State private var position = ScrollPosition(edge: .top)
    @State private var held = Held()
    #endif

    var body: some View {
        ScrollView(.vertical) { content.padding(.top, metrics.top).padding(.bottom, model.footerHeight + (metrics.isCompact ? 34 : 70)).scrollsWithKeys().coordinateSpace(.named("page")) }
            .scrollIndicators(.automatic)
            #if os(iOS)
            .scrollPosition($position)
            .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.y + $0.contentInsets.top } action: { held.y = $1 }
            .onPreferenceChange(RowPlaces.self) { hold($0) }
            .onChange(of: model.topRequests) { if isActive { withAnimation(.easeOut(duration: 0.35)) { position.scrollTo(edge: .top) } } }
            .scrollDismissesKeyboard(.immediately)
            #endif
            .onScrollGeometryChange(for: Double.self) { geometry in
                let scrolled = Double(geometry.contentOffset.y + geometry.contentInsets.top)
                let amount: Double = min(1, max(0, scrolled / 60))
                return (amount * 20).rounded() / 20
            } action: { _, new in
                glass = new
                #if os(iOS)
                pageGlass?.amount = new
                #endif
                if isActive { model.barGlass = new }
            }
            .onChange(of: isActive) { _, active in if active { model.barGlass = glass } }
    }

    #if os(iOS)
    /// How far the page is scrolled, and where its rows were.
    private final class Held { var y: CGFloat = 0; var rows = RowPlaces.defaultValue }

    /// What's in view stays where it is when rows come or go above it. The Mac's rows see to it by themselves.
    private func hold(_ rows: [AnyHashable: CGRect]) {
        let before = held.rows, edge = held.y + metrics.bar
        held.rows = rows
        guard model.glides == 0, before.keys != rows.keys, before.values.contains(where: { $0.minY < edge }),
              let top = before.filter({ $0.value.maxY > edge && rows[$0.key] != nil }).min(by: { $0.value.minY < $1.value.minY }), let now = rows[top.key], now.minY != top.value.minY else { return }
        position.scrollTo(y: held.y + now.minY - top.value.minY)
    }
    #endif
}

extension EnvironmentValues {
    @Entry var isActivePage = true
    /// Whether the page has stopped moving into place.
    @Entry var isSettledPage = true
}

extension AppModel {
    /// Room for the music bar or the remote control at the foot of the window.
    var footerHeight: CGFloat { playingBarHeight + tabBarHeight + bottomInset }
    /// The same for pages of their own, which have no bar of places under them.
    var pageFooterHeight: CGFloat { playingBarHeight + bottomInset }
    var playingBarHeight: CGFloat { showsFooter ? 84 : 0 }
    var tabBarHeight: CGFloat { usesTabs ? 52 : 0 }
    var showsFooter: Bool { page.route != .elsewhere && (showsMusic || showsElsewhere) }
    var showsMusic: Bool { playback.isActive && playback.isAudio && page.route != .nowPlaying && devices.target == nil }
    /// Music that plays here comes first, unless another device was chosen.
    var showsElsewhere: Bool { devices.target != nil || devices.bar != nil && !(playback.isActive && playback.isAudio) }
}

// MARK: - Cards

/// A picture with its name under it. Clicking the picture does the main thing; the name always opens the item.
/// This says what's on one. The Mac draws it with SwiftUI, and iOS with cells that take a phone much less work.
struct Card {
    let item: Item
    var shape: Artwork.Shape?
    var width: CGFloat?
    var title: String?
    var subtitle: String?
    var overview: String?
    var plays = false
    /// What it's among, for photos and songs that lead on to the next one.
    var context: () -> [Item] = { [] }
    var action: (() -> Void)?
    /// Told when it's opened or played, before that happens.
    var opened: (() -> Void)?
    var extra: [ItemAction] = []
    var isFromTop = false
    /// Shows its name even where posters go without.
    var isNamed = false
    var hasMenu = true
    /// The one that the page is about.
    var isCurrent = false
    var isRecording = false
    var isDim = false
    /// The one at the end of a row, which leads to the rest instead of to a title.
    var isMore = false

    static func more(shape: Artwork.Shape, width: CGFloat, action: @escaping () -> Void) -> Card {
        Card(item: Item(id: "more", name: "See more"), shape: shape, width: width, title: "", subtitle: "", action: action, hasMenu: false, isMore: true)
    }

    /// "Season 1" says little by itself, so a season goes by the name of its show.
    var name: String { title ?? (item.type == "Season" ? item.seriesName : nil) ?? item.title }
    var second: String { subtitle ?? (item.type == "Season" && item.seriesName != nil ? item.title : item.subtitle) }

    /// A poster says what it is by itself, and a missing one has the name in its place. Everything else needs its name.
    @MainActor func showsName(_ model: AppModel) -> Bool { isNamed || model.preferences.showsNames || (shape ?? Artwork.shape(item)) != .poster || overview != nil }
    @MainActor func isSelected(_ model: AppModel) -> Bool { model.selection.contains { $0.id == item.id } }
    /// Nothing can be done to several titles at once when they aren't there.
    var canSelect: Bool { hasMenu && !item.isListed }
    @MainActor func mark(_ model: AppModel) -> CardMark? { item.isListed ? CardMark(model.requests.standing(item)) : nil }
    /// What the mark and the line on its picture say.
    @MainActor func state(_ model: AppModel) -> String {
        if let mark = mark(model) { return mark.label }
        if isMarkedWatched(model) { return "Watched" }
        return item.isAudio ? "" : model.progress(item).map { "\(Int($0 * 100)) percent watched" } ?? ""
    }
    @MainActor func isMarkedWatched(_ model: AppModel) -> Bool { model.preferences.showsWatchedMarks && model.isPlayed(item) && !item.isAudio && item.type != "MusicAlbum" && item.type != "MusicArtist" }
    @MainActor func url(_ model: AppModel, _ metrics: Metrics) -> URL? { model.client.flatMap { Artwork.url(item, shape ?? Artwork.shape(item), client: $0, width: Artwork.pixels(width ?? metrics.poster)) } }
    @MainActor func menuItems(_ model: AppModel) -> [Item] { isSelected(model) && model.selection.count > 1 ? model.selection : [item] }

    @MainActor func tap(picture: Bool, _ model: AppModel) {
        if hasMenu, Platform.isSelecting || !model.selection.isEmpty { return canSelect ? model.toggleSelection(item) : () }
        opened?()
        // What isn't an item has no page of its own to open.
        if picture || item.type == nil, let action { return action() }
        if picture, plays { return model.play(item) }
        if item.isPhoto { return model.photo = PhotoShow(items: context().filter { $0.isPhoto }, item: item) }
        if item.isAudio, case let context = context(), !context.isEmpty { return model.play(context, at: context.firstIndex { $0.id == item.id } ?? 0) }
        if item.type == "Video", item.extraType != nil { return model.play(item) }
        model.open(item)
    }
}

#if os(macOS)
struct CardView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.metrics) private var metrics
    @Environment(\.softInk) private var soft
    let card: Card
    let titles: SeenTitles
    /// This card, whichever title it shows. In a library the cards are known by their place, so a title can move from one to another.
    @State private var place = UUID()
    @State private var hovering = false

    init(_ card: Card, in titles: SeenTitles) { self.card = card; self.titles = titles }

    var body: some View {
        let item = card.item, shape = card.shape ?? Artwork.shape(item), radius = Theme.radius
        VStack(alignment: .leading, spacing: 0) {
            Button { card.tap(picture: true, model) } label: {
                ZStack {
                    Cover(item: item, url: card.url(model, metrics), hash: Artwork.hash(item, shape), contentMode: item.isChannel ? .fit : .fill, alignment: card.isFromTop ? .top : .center, inset: item.isChannel ? 18 : 0)
                    if card.plays { playMark }
                }
                .aspectRatio(shape.ratio, contentMode: .fit)
                .overlay(alignment: .bottomLeading) { if let progress = model.progress(item), !item.isAudio { ProgressLine(value: progress).padding(12) } }
                .overlay(alignment: .topTrailing) { badge }
                .overlay(alignment: .topLeading) {
                    if !model.selection.isEmpty, card.canSelect {
                        Image(systemName: isSelected ? "checkmark.circle.fill" : "circle").font(.system(size: 25, weight: .medium))
                            .symbolRenderingMode(.palette).foregroundStyle(isSelected ? Theme.darkInk : Color.white, Theme.ink)
                            .background(Circle().fill(Color.black.opacity(isSelected ? 0 : 0.35))).shadow(color: .black.opacity(0.5), radius: 4)
                            .padding(10).transition(.opacity)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: item.type == "MusicArtist" ? card.width ?? metrics.poster : radius, style: .continuous))
                .overlay {
                    if isSelected { RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(Theme.ink, lineWidth: 3) }
                    else if card.isCurrent { RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(Theme.ink.opacity(0.85), lineWidth: 2) }
                }
                .scaleEffect(hovering ? 1.036 : 1)
                .animation(.spring(response: 0.36, dampingFraction: 0.82), value: hovering)
            }
            .buttonStyle(PlainPress(scale: 0.985) { if card.plays || item.isAudio || (item.type == "Video" && item.extraType != nil) { model.prefetcher.press(item, whilePlaying: item.isAudio) } })
            .accessibilityLabel(card.name)
            .accessibilityValue(card.state(model))
            .accessibilityHint(card.plays ? "Plays" : "Opens")

            if card.showsName(model) { Button { card.tap(picture: false, model) } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(card.name).font(.ui(metrics.body, 600)).foregroundStyle(Theme.ink).lineLimit(1)
                    let second = card.second
                    if card.overview == nil { Text(second.isEmpty ? " " : second).font(.ui(metrics.body, 500)).foregroundStyle(soft).lineLimit(1) }
                    if let overview = card.overview {
                        Text(overview).font(.ui(metrics.body, 500)).foregroundStyle(soft).lineSpacing(2).lineLimit(2, reservesSpace: true).multilineTextAlignment(.leading).padding(.top, 4)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 12)
            }
            .buttonStyle(PlainPress(scale: 1))
            .accessibilityHidden(true) }
        }
        .frame(width: card.width)
        .opacity(card.isDim ? 0.5 : 1)
        .onHover { hovering = $0; model.prefetcher.point(at: item, $0, plays: card.plays || item.isAudio || (item.type == "Video" && item.extraType != nil)) }
        .onAppear { titles.set(item, at: place) }
        .onDisappear { titles.set(nil, at: place) }
        .onChange(of: item.id) { titles.set(item, at: place) }
        .contextMenu { if card.hasMenu { ItemMenu(items: card.menuItems(model), canSelect: card.canSelect, plays: card.plays && !card.isCurrent, extra: card.extra) } }
        .draggable(item.title)
    }

    private var isSelected: Bool { card.isSelected(model) }

    private var playMark: some View {
        Image(systemName: "play.fill").font(.system(size: 23, weight: .medium)).foregroundStyle(.white)
            .frame(width: 58, height: 58)
            .background(Color.black.opacity(0.5), in: Circle())
            .scaleEffect(hovering ? 1 : 0.9).opacity(hovering ? 1 : 0)
            .animation(.easeOut(duration: 0.2), value: hovering)
    }

    @ViewBuilder private var badge: some View {
        if let mark = card.mark(model) {
            MarkBadge(mark: mark).padding(9)
        } else if card.isRecording {
            Circle().fill(Theme.recording).frame(width: 12, height: 12).padding(12).accessibilityLabel("Set to record")
        } else if card.isMarkedWatched(model) {
            Image(systemName: "checkmark").font(.system(size: 12, weight: .bold)).foregroundStyle(Theme.darkInk)
                .frame(width: 24, height: 24).background(Theme.ink, in: Circle()).padding(9)
                .accessibilityLabel("Watched")
        } else if Downloads.shared.isComing(card.item.id) {
            Spinner(size: 20).padding(10)
        }
    }
}
#endif

struct ProgressLine: View {
    let value: Double
    var height: CGFloat = 4
    /// What VoiceOver says has been done with that much of it.
    var done = "watched"
    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.black.opacity(0.4)).overlay { Capsule().fill(Color.white.opacity(0.26)) }
                Capsule().fill(Theme.ink).frame(width: max(height, geometry.size.width * min(1, max(0, value))))
            }
        }
        .frame(height: height)
        .shadow(color: .black.opacity(0.5), radius: 5)
        .accessibilityLabel("\(Int(value * 100)) percent \(done)")
    }
}

extension AppModel {
    func toggleSelection(_ item: Item) {
        if let index = selection.firstIndex(where: { $0.id == item.id }) { selection.remove(at: index) } else { selection.append(item) }
    }
}

/// The right-click menu.
struct ItemMenu: View {
    @Environment(AppModel.self) private var model
    let items: [Item]
    var canSelect = false
    var plays = false
    /// What only makes sense where the item is shown, such as taking it out of a playlist.
    var extra: [ItemAction] = []

    var body: some View {
        if items.count == 1 {
            ForEach(model.actions(for: items[0], plays: plays, extra: extra)) { entry($0) }
            if canSelect, model.selection.isEmpty { Divider(); Button("Select") { model.toggleSelection(items[0]) } }
        } else {
            ForEach(model.selectionActions) { entry($0) }
        }
    }

    @ViewBuilder private func entry(_ action: ItemAction) -> some View {
        if let children = action.children {
            Menu(action.title) { ForEach(children) { child in Button(child.title) { child.run() } } }
        } else {
            Button(action.title, role: action.title == "Delete" ? .destructive : nil) { action.run() }
        }
    }
}

extension AppModel {
    var selectionActions: [ItemAction] {
        let items = selection
        var list = [
            ItemAction(title: "Play") { self.selection = []; self.play(items) },
            ItemAction(title: "Mark as watched") { items.forEach { self.setPlayed(true, $0) }; self.selection = [] },
            ItemAction(title: "Mark as unwatched") { items.forEach { self.setPlayed(false, $0) }; self.selection = [] },
            ItemAction(title: "Add to favorites") { items.forEach { self.setFavorite(true, $0) }; self.selection = [] },
            ItemAction(title: "Add to playlist", children: playlists.map { list in ItemAction(title: list.title) { self.add(items, to: list); self.selection = [] } }
                + [ItemAction(title: "New playlist…") { self.newPlaylist(items); self.selection = [] }]),
        ]
        if canEditCollections {
            list.append(ItemAction(title: "Add to collection", children: collections.map { set in ItemAction(title: set.title) { self.add(items, to: set); self.selection = [] } }
                    + [ItemAction(title: "New collection…") { self.newCollection(items); self.selection = [] }]))
        }
        if user?.policy?.enableContentDownloading != false { list.append(ItemAction(title: "Download") { self.download(items); self.selection = [] }) }
        if user?.policy?.isAdministrator == true { list.append(ItemAction(title: "Delete") { self.confirmDelete(items) }) }
        return list
    }
}

// MARK: - Rows

extension View {
    /// Has the pages of the titles in a row or grid fetched ahead of time, while they're on the screen.
    func fetchesPages(of titles: SeenTitles, isRow: Bool = false) -> some View { modifier(PageFetching(titles: titles, isRow: isRow)) }
}

private struct PageFetching: ViewModifier {
    @Environment(AppModel.self) private var model
    @Environment(\.isActivePage) private var isActive
    let titles: SeenTitles
    let isRow: Bool
    @State private var isInView = false

    func body(content: Content) -> some View {
        Group {
            // The rows of a page are all made at once, and most are further down. A grid only makes what can be seen.
            if isRow {
                content
                    #if os(iOS)
                    // A strip still displays its cells when the outer page scrolls it away.
                    .environment(\.isActivePage, isActive && isInView)
                    #endif
                    .onScrollVisibilityChange(threshold: 0.05) { isInView = $0 }
            } else { content.onAppear { isInView = true } }
        }
        .onChange(of: isActive && isInView) { _, isSeen in titles.seen(by: isSeen ? model.prefetcher : nil) }
        .onDisappear { isInView = false; titles.seen(by: nil) }
    }
}

#if os(macOS)
/// The last one in a row, for whoever wants more of the same.
private struct MoreTile: View {
    @Environment(\.metrics) private var metrics
    let card: Card
    @State private var hovering = false
    var body: some View {
        Button { card.action?() } label: {
            VStack(spacing: 12) {
                Image(systemName: "arrow.right").font(.system(size: 24, weight: .semibold))
                Text(card.item.title).font(.ui(metrics.body * 1.05, 600))
            }
            .foregroundStyle(Theme.ink)
            .frame(width: card.width, height: (card.width ?? 0) / (card.shape ?? .poster).ratio)
            .background(Color.white.opacity(hovering ? 0.1 : 0.06), in: RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
            .contentShape(Rectangle())
            .animation(.easeOut(duration: 0.18), value: hovering)
        }
        .buttonStyle(PlainPress(scale: 0.985))
        .onHover { hovering = $0 }
    }
}
#endif

/// A titled line of cards that scrolls sideways.
struct Row<Data: RandomAccessCollection, Label: View>: View where Data.Element: Identifiable, Data.Index == Int {
    @Environment(\.metrics) private var metrics
    let data: Data
    let cellWidth: CGFloat
    /// The item to start at, such as the next episode of a season.
    var start: Data.Element.ID?
    /// Opens the rest of what the row begins with. It ends with a card for that.
    var more: (() -> Void)?
    @ViewBuilder var label: Label
    var cell: (Data.Element) -> Card
    #if os(macOS)
    @State private var position = ScrollPosition(edge: .leading)
    @State private var reach = RowReach()
    /// Goes up in every frame while an arrow's glide runs, which makes the row again. Without that, SwiftUI jumps there on every other click and stops one margin too far.
    @State private var frame = 0
    @State private var titles = SeenTitles()

    /// Worked out here, because a lazy row only guesses its length until every card has been on screen.
    private var length: CGFloat { CGFloat(data.count + (more == nil ? 0 : 1)) * (cellWidth + metrics.gap) - metrics.gap + 2 * metrics.margin }

    var body: some View {
        let _ = frame
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 2) {
                label
                Spacer(minLength: 20)
                RowArrows(reach: reach, page: page)
            }
            .buttonStyle(.plain)
            .padding(.horizontal, metrics.margin)
            .frame(height: 34)

            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: metrics.gap) {
                    ForEach(data) { element in CardView(cell(element), in: titles).id(element.id) }
                    if let more, let first = data.first.map(cell) { MoreTile(card: .more(shape: first.shape ?? Artwork.shape(first.item), width: cellWidth, action: more)) }
                }
                    .scrollTargetLayout()
                    .padding(.vertical, 8)
            }
            .contentMargins(.horizontal, metrics.margin, for: .scrollContent)
            .padding(.vertical, -8)
            .scrollIndicators(.never)
            .scrollClipDisabled()
            .modifier(CoversInView())
            .scrollPosition($position)
            .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.x + $0.contentInsets.leading } action: { _, new in
                reach.offset = new
                if reach.isGliding { frame += 1 }
            }
            .onScrollPhaseChange { _, new in reach.isGliding = new == .animating }
            // The scroll view's own idea of its width leaves the margins out.
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { reach.view = $0 }
            .onChange(of: length, initial: true) { reach.length = length }
            .onAppear { if let start, start != data.first?.id { position.scrollTo(id: start, anchor: .leading) } }
            .onChange(of: start) { _, new in if let new { position.scrollTo(id: new, anchor: .leading) } }
            .fetchesPages(of: titles, isRow: true)
        }
    }

    private func page(_ direction: CGFloat) {
        let step = cellWidth + metrics.gap, count = max(1, floor((reach.view - 2 * metrics.margin + metrics.gap) / step))
        let card = (reach.offset / step).rounded() + direction * count
        let target = min(max(0, card * step), length - reach.view)
        withAnimation(.spring(response: 0.5, dampingFraction: 0.95)) { position.scrollTo(x: target) }
    }
    #else
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 0) { label; Spacer(minLength: 20) }.buttonStyle(.plain).padding(.horizontal, metrics.margin).frame(height: 34)
            let first = data.startIndex
            let ids = data.map { AnyHashable($0.id) }, isLong = more != nil && !data.isEmpty
            CardStrip(ids: isLong ? ids + ["more"] : ids, start: start.flatMap { id in data.firstIndex { $0.id == id } }.map { $0 - first }, width: cellWidth) { place in
                guard place == data.count, let more else { return cell(data[first + place]) }
                let last = cell(data[first])
                return .more(shape: last.shape ?? Artwork.shape(last.item), width: cellWidth, action: more)
            }
            .padding(.bottom, 8)
        }
    }
    #endif
}

#if os(macOS)
/// How far a row is scrolled. It's an object that only tells its arrows, and only when one of them changes, because the row would make its cards again in every frame.
@MainActor @Observable
final class RowReach {
    @ObservationIgnored var offset: CGFloat = 0 { didSet { update() } }
    @ObservationIgnored var view: CGFloat = 0 { didSet { update() } }
    @ObservationIgnored var length: CGFloat = 0 { didSet { update() } }
    @ObservationIgnored var isGliding = false
    private(set) var isLong = false
    private(set) var canGoBack = false
    private(set) var canGoForward = false

    private func update() {
        let long = view > 0 && length > view + 4, back = offset > 4, forward = offset + view < length - 4
        if isLong != long { isLong = long }
        if canGoBack != back { canGoBack = back }
        if canGoForward != forward { canGoForward = forward }
    }
}

private struct RowArrows: View {
    let reach: RowReach
    let page: (CGFloat) -> Void
    var body: some View {
        if reach.isLong {
            IconButton("chevron.left", "Back", size: 16, box: 34) { page(-1) }.opacity(reach.canGoBack ? 1 : 0.3).disabled(!reach.canGoBack)
            IconButton("chevron.right", "Forward", size: 16, box: 34) { page(1) }.opacity(reach.canGoForward ? 1 : 0.3).disabled(!reach.canGoForward)
        }
    }
}
#endif

/// Rows one under the other. The Mac makes them as they come into view. A phone would stumble over that while it scrolls, so there
/// the ones below the first screen are made ahead, one at a time, as soon as the page is still.
struct RowStack<Line: Identifiable, Content: View>: View {
    @Environment(\.metrics) private var metrics
    let lines: [Line]
    /// Whether there can be hundreds of them.
    let isEndless: Bool
    @ViewBuilder var row: (Line) -> Content
    init(_ lines: [Line], isEndless: Bool = false, @ViewBuilder row: @escaping (Line) -> Content) { self.lines = lines; self.isEndless = isEndless; self.row = row }

    #if os(macOS)
    var body: some View { LazyVStack(alignment: .leading, spacing: metrics.rowSpacing) { ForEach(lines) { row($0) } } }
    #else
    @Environment(\.isSettledPage) private var isSettled
    /// Those that were on the page before stay when another comes in above them.
    @State private var made: Set<Line.ID> = []
    /// How high the rows are that can be left out.
    @State private var height: CGFloat = 0
    var body: some View {
        let first = Set(lines.prefix(isEndless ? 6 : .max).map(\.id))
        VStack(alignment: .leading, spacing: metrics.rowSpacing) {
            ForEach(lines.enumerated().filter { $0.offset < 3 || made.contains($0.element.id) }.map(\.element)) { line in
                Group { if first.contains(line.id) { row(line) } else { NearRow(height: $height) { row(line) } } }.background { GeometryReader { Color.clear.preference(key: RowPlaces.self, value: [line.id: $0.frame(in: .named("page"))]) } }
            }
        }
            .task(id: isSettled ? lines.map(\.id) : []) {
                guard isSettled else { return }
                var all = made.union(lines.prefix(3).map(\.id))
                for line in lines where !all.contains(line.id) {
                    try? await Task.sleep(for: .milliseconds(40))
                    if Task.isCancelled { return }
                    all.insert(line.id)
                    made = all
                }
                if made != all { made = all }
            }
    }
    #endif
}

#if os(iOS)
/// One of very many rows. Far from the screen there's only room for it, because a phone doesn't have the memory for all of them.
private struct NearRow<Content: View>: View {
    @Environment(\.metrics) private var metrics
    @Binding var height: CGFloat
    @ViewBuilder var content: Content
    @State private var isNear = true

    var body: some View {
        let reach = metrics.height * 2.5
        ZStack(alignment: .top) {
            if isNear { content.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { if $0 > 0, $0 != height { height = $0 } } }
            else { Color.clear.frame(height: height).accessibilityHidden(true) }
        }
        .onGeometryChange(for: Bool.self) { row in
            let place = row.frame(in: .scrollView(axis: .vertical))
            return place.maxY > -reach && place.minY < reach + reach / 2.5
        } action: { isNear = $0 }
    }
}

/// Where each row is in its page.
private struct RowPlaces: PreferenceKey {
    static let defaultValue: [AnyHashable: CGRect] = [:]
    static func reduce(value: inout [AnyHashable: CGRect], nextValue: () -> [AnyHashable: CGRect]) { value.merge(nextValue()) { $1 } }
}
#endif

struct RowTitle: View {
    @Environment(\.metrics) private var metrics
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View { Text(text).font(.ui(metrics.heading, 620)).foregroundStyle(Theme.ink).lineLimit(1).accessibilityAddTraits(.isHeader) }
}

/// The title of a row that goes on elsewhere.
struct RowLink: View {
    @Environment(\.metrics) private var metrics
    let text: String
    let action: () -> Void
    init(_ text: String, action: @escaping () -> Void) { self.text = text; self.action = action }
    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                RowTitle(text)
                Image(systemName: "chevron.right").font(.system(size: metrics.heading * 0.62, weight: .semibold)).foregroundStyle(Theme.soft)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(PlainPress(scale: 1))
    }
}

struct PageTitle: View {
    @Environment(\.metrics) private var metrics
    let text: String
    let lines: Int
    init(_ text: String, lines: Int = 3) { self.text = text; self.lines = lines }
    var body: some View { Text(text).font(.ui(metrics.title, 640)).tracking(-0.6).foregroundStyle(Theme.ink).lineLimit(lines).accessibilityAddTraits(.isHeader) }
}

/// The title of one of the app's places, unless the bar already has it.
struct PlaceTitle: View {
    @Environment(\.barHasTitle) private var barHasTitle
    @Environment(\.metrics) private var metrics
    let text: String
    init(_ text: String) { self.text = text }
    /// Beside its options there's only room for one line.
    var body: some View { if !barHasTitle { PageTitle(text, lines: metrics.isCompact ? 3 : 1) } }
}

/// Side by side, or one under the other where there's only a phone's width.
struct AdaptiveStack<Content: View>: View {
    @Environment(\.metrics) private var metrics
    var alignment = VerticalAlignment.center
    var leading = HorizontalAlignment.leading
    var spacing: CGFloat
    @ViewBuilder var content: Content
    var body: some View {
        if metrics.isCompact { VStack(alignment: leading, spacing: spacing) { content } } else { HStack(alignment: alignment, spacing: spacing) { content } }
    }
}

/// Says that there's nothing here, or that something went wrong and what to do.
struct EmptyMessage: View {
    @Environment(\.metrics) private var metrics
    let text: String
    var button: String?
    var action: (() -> Void)?
    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text(text).font(.ui(metrics.reading, 480)).foregroundStyle(Theme.soft).fixedSize(horizontal: false, vertical: true)
            if let button, let action { SolidButton(title: button, action: action) }
        }
        .frame(maxWidth: 620, alignment: .leading)
    }
}

/// A grid of cards that fills the page. It's for short lists on iOS, where a long one goes in a `GridPage`.
struct CardGrid: View {
    var width: CGFloat
    let ids: [AnyHashable]
    let cell: (Int) -> Card
    #if os(macOS)
    @Environment(\.metrics) private var metrics
    @State private var titles = SeenTitles()
    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: width), spacing: metrics.gap, alignment: .top)], alignment: .leading, spacing: metrics.gridSpacing) {
            ForEach(Array(ids.enumerated()), id: \.element) { index, _ in CardView(cell(index), in: titles) }
        }
        .fetchesPages(of: titles)
    }
    #else
    var body: some View { CardBlock(ids: ids, minimum: width, cell: cell) }
    #endif
}

/// A page with a long grid of cards under whatever comes first on it.
struct GridPage<Header: View>: View {
    @Environment(\.metrics) private var metrics
    var width: CGFloat
    let shape: Artwork.Shape
    let count: Int
    /// Which card is where. Without it, places stand for themselves.
    var ids: [String]?
    var goTo: GridPlace?
    /// Told which places are in view, for a list that's fetched as it's looked at.
    var looked: ((Range<Int>) -> Void)?
    @ViewBuilder var header: Header
    /// The card at a place, or nothing while it's on its way.
    let cell: (Int) -> Card?
    #if os(macOS)
    @State private var titles = SeenTitles()
    var body: some View {
        ScrollViewReader { reader in
            PageScroll {
                VStack(alignment: .leading, spacing: 22) {
                    header
                    if count > 0 {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: width), spacing: metrics.gap, alignment: .top)], alignment: .leading, spacing: metrics.gridSpacing) {
                            if let ids { ForEach(Array(ids.enumerated()), id: \.element) { index, _ in place(index) } }
                            else { ForEach(0 ..< count, id: \.self) { place($0) } }
                        }
                        .scrollTargetLayout(isEnabled: looked != nil)
                        .fetchesPages(of: titles)
                    }
                }
                .padding(.horizontal, metrics.margin)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            // The grid goes through all the places it ever made whenever a page comes in, so making one says nothing about whether it's in view.
            .onPlacesInView { looked?($0) }
            .onChange(of: goTo?.asked) { if let goTo { withAnimation(.easeOut(duration: 0.3)) { reader.scrollTo(goTo.index, anchor: .center) } } }
        }
    }

    @ViewBuilder private func place(_ index: Int) -> some View { if let card = cell(index) { CardView(card, in: titles) } else { Placeholder(shape: shape) } }
    #else
    var body: some View { CardPage(count: count, ids: ids, minimum: width, shape: shape, goTo: goTo, looked: looked, header: header, cell: cell) }
    #endif
}

extension View {
    /// Says which places can be seen of a lazy list that's the scroll view's target layout and goes by their numbers.
    func onPlacesInView(_ act: @escaping (Range<Int>) -> Void) -> some View {
        onScrollTargetVisibilityChange(idType: Int.self, threshold: 0.01) { places in
            if let first = places.min(), let last = places.max() { act(first ..< last + 1) }
        }
    }
}

/// A place in a grid that should come into view.
@MainActor @Observable
final class GridPlace {
    private(set) var asked = 0
    @ObservationIgnored private(set) var index = 0
    func go(to index: Int) { self.index = index; asked += 1 }
}

extension Metrics {
    var gridSpacing: CGFloat { min(44, max(isCompact ? 20 : 26, width * 0.023)) }
}

extension Metrics {
    func card(_ shape: Artwork.Shape) -> CGFloat { switch shape { case .poster: poster; case .square: square; case .wide: still } }
}
