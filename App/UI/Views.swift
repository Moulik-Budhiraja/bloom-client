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
    #endif

    var body: some View {
        ScrollView(.vertical) { content.padding(.top, metrics.bar + (metrics.isCompact ? 14 : 34)).padding(.bottom, model.footerHeight + (metrics.isCompact ? 34 : 70)) }
            .scrollIndicators(.automatic)
            #if os(iOS)
            .scrollPosition($position)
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
}

extension EnvironmentValues {
    @Entry var isActivePage = true
}

extension AppModel {
    /// Room for the music bar or the remote control at the foot of the window.
    var footerHeight: CGFloat { playingBarHeight + tabBarHeight + bottomInset }
    /// The same for pages of their own, which have no bar of places under them.
    var pageFooterHeight: CGFloat { playingBarHeight + bottomInset }
    var playingBarHeight: CGFloat { !showsFooter ? 0 : usesTabs ? (devices.target == nil ? 68 : 116) : 84 }
    var tabBarHeight: CGFloat { usesTabs ? 52 : 0 }
    var showsFooter: Bool { (playback.isActive && playback.isAudio && page.route != .nowPlaying) || devices.target != nil }
}

// MARK: - Cards

/// A picture with its name under it. Clicking the picture does the main thing; the name always opens the item.
struct Card: View {
    @Environment(AppModel.self) private var model
    @Environment(\.metrics) private var metrics
    @Environment(\.softInk) private var soft
    let item: Item
    var shape: Artwork.Shape?
    var width: CGFloat?
    var title: String?
    var subtitle: String?
    var overview: String?
    var plays = false
    var context: [Item] = []
    var action: (() -> Void)?
    var extra: [ItemAction] = []
    @State private var hovering = false

    var body: some View {
        let shape = shape ?? Artwork.shape(item), radius = Theme.radius
        let picture = width ?? metrics.poster
        VStack(alignment: .leading, spacing: 0) {
            Button { tap(picture: true) } label: {
                ZStack {
                    let url = model.client.flatMap { Artwork.url(item, shape, client: $0, width: Artwork.pixels(picture)) }
                    Cover(item: item, url: url, hash: Artwork.hash(item, shape), contentMode: item.isChannel ? .fit : .fill, inset: item.isChannel ? 18 : 0)
                    #if os(macOS)
                    if plays { playMark }
                    #else
                    if plays { LinearGradient(gradient: .eased(.black, from: 0, to: 0.5), startPoint: UnitPoint(x: 0.5, y: 0.6), endPoint: .bottom) }
                    #endif
                }
                .aspectRatio(shape.ratio, contentMode: .fit)
                .overlay(alignment: .bottomLeading) {
                    HStack(spacing: 9) {
                        // There's no pointer to show it under, so a card that plays says so all the time.
                        if !Platform.isMac, plays { Image(systemName: "play.fill").font(.system(size: 14)).foregroundStyle(.white).shadow(color: .black.opacity(0.5), radius: 4) }
                        if let progress = model.progress(item), !item.isAudio { ProgressLine(value: progress) }
                    }
                    .padding(12)
                }
                .overlay(alignment: .topTrailing) { badge }
                .overlay(alignment: .topLeading) {
                    if !model.selection.isEmpty {
                        Image(systemName: isSelected ? "checkmark.circle.fill" : "circle").font(.system(size: 25, weight: .medium))
                            .symbolRenderingMode(.palette).foregroundStyle(isSelected ? Theme.darkInk : Color.white, Theme.ink)
                            .background(Circle().fill(Color.black.opacity(isSelected ? 0 : 0.35))).shadow(color: .black.opacity(0.5), radius: 4)
                            .padding(10).transition(.opacity)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: item.type == "MusicArtist" ? picture : radius, style: .continuous))
                .overlay { if isSelected { RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(Theme.ink, lineWidth: 3) } }
                .scaleEffect(hovering ? 1.036 : 1)
                .animation(.spring(response: 0.36, dampingFraction: 0.82), value: hovering)
            }
            .buttonStyle(PlainPress(scale: 0.985) { if plays { model.prefetcher.press(item) } })
            .accessibilityLabel(title ?? item.title)
            .accessibilityHint(plays ? "Plays" : "Opens")

            if showsName { Button { tap(picture: false) } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title ?? item.title).font(.ui(metrics.body, 600)).foregroundStyle(Theme.ink).lineLimit(1)
                    let second = subtitle ?? item.subtitle
                    if overview == nil { Text(second.isEmpty ? " " : second).font(.ui(metrics.body, 500)).foregroundStyle(soft).lineLimit(1) }
                    if let overview {
                        Text(overview).font(.ui(metrics.body, 500)).foregroundStyle(soft).lineSpacing(2).lineLimit(2, reservesSpace: true).multilineTextAlignment(.leading).padding(.top, 4)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 12)
            }
            .buttonStyle(PlainPress(scale: 1))
            .accessibilityHidden(true) }
        }
        .frame(width: width)
        .onHover { hovering = $0; model.prefetcher.point(at: item, $0) }
        .onAppear { model.prefetcher.shown(item) }
        .onDisappear { model.prefetcher.hidden(item) }
        .contextMenu { ItemMenu(items: menuItems, canSelect: true, extra: extra) }
        #if os(macOS)
        .draggable(item.title)
        #endif
    }

    /// A poster says what it is by itself, and a missing one has the name in its place. Everything else needs its name.
    private var showsName: Bool { model.preferences.showsNames || (shape ?? Artwork.shape(item)) != .poster || overview != nil }
    private var isSelected: Bool { model.selection.contains { $0.id == item.id } }
    private var menuItems: [Item] { isSelected && model.selection.count > 1 ? model.selection : [item] }

    private func tap(picture: Bool) {
        if Platform.isSelecting || !model.selection.isEmpty { return model.toggleSelection(item) }
        if picture, let action { return action() }
        if picture, plays { return model.play(item) }
        if item.isPhoto { return model.photo = PhotoShow(items: context.filter { $0.isPhoto }, item: item) }
        if item.isAudio, !context.isEmpty { return model.play(context, at: context.firstIndex { $0.id == item.id } ?? 0) }
        if item.type == "Video", item.extraType != nil { return model.play(item) }
        model.open(item)
    }

    private var playMark: some View {
        Image(systemName: "play.fill").font(.system(size: 23, weight: .medium)).foregroundStyle(.white)
            .frame(width: 58, height: 58)
            .background(Color.black.opacity(0.5), in: Circle())
            .scaleEffect(hovering ? 1 : 0.9).opacity(hovering ? 1 : 0)
            .animation(.easeOut(duration: 0.2), value: hovering)
    }

    @ViewBuilder private var badge: some View {
        if model.preferences.showsWatchedMarks, model.isPlayed(item), !item.isAudio, item.type != "MusicAlbum", item.type != "MusicArtist" {
            Image(systemName: "checkmark").font(.system(size: 12, weight: .bold)).foregroundStyle(Theme.darkInk)
                .frame(width: 24, height: 24).background(Theme.ink, in: Circle()).padding(9)
                .accessibilityLabel("Watched")
        } else if Downloads.shared.progress(for: item.id) != nil {
            Spinner(size: 20).padding(10)
        }
    }
}

struct ProgressLine: View {
    let value: Double
    var height: CGFloat = 4
    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.black.opacity(0.4)).overlay { Capsule().fill(Color.white.opacity(0.26)) }
                Capsule().fill(Theme.ink).frame(width: max(height, geometry.size.width * min(1, max(0, value))))
            }
        }
        .frame(height: height)
        .shadow(color: .black.opacity(0.5), radius: 5)
        .accessibilityLabel("\(Int(value * 100)) percent watched")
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
    /// What only makes sense where the item is shown, such as taking it out of a playlist.
    var extra: [ItemAction] = []

    var body: some View {
        if items.count == 1 {
            ForEach(model.actions(for: items[0])) { entry($0) }
            if !extra.isEmpty { Divider(); ForEach(extra) { entry($0) } }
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

/// A titled line of cards that scrolls sideways.
struct Row<Data: RandomAccessCollection, Label: View, Cell: View>: View where Data.Element: Identifiable {
    @Environment(\.metrics) private var metrics
    let data: Data
    let cellWidth: CGFloat
    /// The item to start at, such as the next episode of a season.
    var start: Data.Element.ID?
    @ViewBuilder var label: Label
    @ViewBuilder var cell: (Data.Element) -> Cell
    @State private var position = ScrollPosition(edge: .leading)
    @State private var reach = Reach()

    private struct Reach { var offset: CGFloat = 0, view: CGFloat = 0 }
    /// Worked out here, because a lazy row only guesses its length until every card has been on screen.
    private var length: CGFloat { CGFloat(data.count) * (cellWidth + metrics.gap) - metrics.gap + 2 * metrics.margin }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 2) {
                label
                Spacer(minLength: 20)
                if Platform.isMac, reach.view > 0, length > reach.view + 4 {
                    IconButton("chevron.left", "Back", size: 16, box: 34) { page(-1) }.opacity(reach.offset > 4 ? 1 : 0.3).disabled(reach.offset <= 4)
                    IconButton("chevron.right", "Forward", size: 16, box: 34) { page(1) }
                        .opacity(reach.offset + reach.view < length - 4 ? 1 : 0.3).disabled(reach.offset + reach.view >= length - 4)
                }
            }
            .buttonStyle(.plain)
            .padding(.horizontal, metrics.margin)
            .frame(height: 34)

            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: metrics.gap) { ForEach(data) { element in cell(element).id(element.id) } }
                    .scrollTargetLayout()
                    .padding(.vertical, 8)
            }
            .contentMargins(.horizontal, metrics.margin, for: .scrollContent)
            .padding(.vertical, -8)
            .scrollIndicators(.never)
            .scrollClipDisabled()
            .scrollPosition($position)
            .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.x + $0.contentInsets.leading } action: { _, new in reach.offset = new }
            // The scroll view's own idea of its width leaves the margins out.
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { reach.view = $0 }
            .onAppear { if let start, start != data.first?.id { position.scrollTo(id: start, anchor: .leading) } }
            .onChange(of: start) { _, new in if let new { position.scrollTo(id: new, anchor: .leading) } }
        }
    }

    private func page(_ direction: CGFloat) {
        let step = cellWidth + metrics.gap, count = max(1, floor((reach.view - 2 * metrics.margin + metrics.gap) / step))
        let card = (reach.offset / step).rounded() + direction * count
        let target = min(max(0, card * step), length - reach.view)
        withAnimation(.spring(response: 0.5, dampingFraction: 0.95)) { position.scrollTo(x: target) }
    }
}

struct RowTitle: View {
    @Environment(\.metrics) private var metrics
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View { Text(text).font(.ui(metrics.heading, 620)).foregroundStyle(Theme.ink).lineLimit(1).accessibilityAddTraits(.isHeader) }
}

struct PageTitle: View {
    @Environment(\.metrics) private var metrics
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View { Text(text).font(.ui(metrics.title, 640)).tracking(-0.6).foregroundStyle(Theme.ink).lineLimit(1).accessibilityAddTraits(.isHeader) }
}

/// The title of one of the app's places, unless the bar already has it.
struct PlaceTitle: View {
    @Environment(\.barHasTitle) private var barHasTitle
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View { if !barHasTitle { PageTitle(text) } }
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

/// A grid of cards that fills the page.
struct CardGrid<Content: View>: View {
    @Environment(\.metrics) private var metrics
    var width: CGFloat
    @ViewBuilder var content: Content
    private var gap: CGFloat { metrics.isCompact ? 12 : metrics.gap }
    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: metrics.isCompact ? width * 0.8 : width), spacing: gap, alignment: .top)], alignment: .leading, spacing: min(44, max(metrics.isCompact ? 20 : 26, metrics.width * 0.023))) { content }
    }
}

extension Metrics {
    func card(_ shape: Artwork.Shape) -> CGFloat { switch shape { case .poster: poster; case .square: square; case .wide: still } }
}
