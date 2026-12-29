import AVFoundation
import SwiftUI

/// Films and shows that belong together, or the work of one person or genre.
struct CollectionPage: View {
    @Environment(AppModel.self) private var model
    @Environment(\.metrics) private var metrics
    let initial: Item
    @State private var data: Loaded<Contents>

    init(initial: Item) {
        self.initial = initial
        _data = State(initialValue: Loaded(PageRequest.collection(initial.id, user: PageStore.shared.user).key))
    }

    struct Contents: Codable, Equatable, Sendable { var item: Item; var items: [Item] }

    var body: some View {
        let items = data.value?.items ?? []
        GridPage(width: metrics.poster, shape: .poster, count: items.count, ids: items.map(\.id)) {
            VStack(alignment: .leading, spacing: 22) {
                AdaptiveStack(alignment: .firstTextBaseline, spacing: metrics.isCompact ? 4 : 18) {
                    PageTitle(data.value?.item.title ?? initial.title).textSelection(.enabled)
                    if !metrics.isCompact { Spacer() }
                    if let items = data.value?.items, !items.isEmpty {
                        let playable = items.allSatisfy { $0.isFolder != true && !$0.isPlayableFolder }
                        HStack(spacing: 0) {
                            TextOption(title: "Play all", size: metrics.nav,
                                       hovered: { if let first = items.first { model.prefetcher.hoverPlay(first, $0) } },
                                       pressed: { if let first = items.first { model.prefetcher.press(first) } }) {
                                if playable { model.play(items) } else { model.play(initial) }
                            }
                            TextOption(title: "Shuffle", size: metrics.nav) {
                                if playable { model.play(items, shuffled: true) } else { model.play(initial, shuffled: true) }
                            }
                            ActionMenu(item: data.value?.item ?? initial, skips: ["Play", "Resume", "Shuffle"], opensLeft: !metrics.isCompact, textSize: metrics.nav).frame(height: 38)
                        }
                        .padding(metrics.isCompact ? .leading : .trailing, metrics.isCompact ? -11 : -14)
                    }
                }
                if let overview = data.value?.item.overview, !overview.isEmpty {
                    Text(overview).font(.ui(metrics.reading * 0.85, 480)).lineSpacing(5).foregroundStyle(Theme.ink).textSelection(.enabled).frame(maxWidth: 900, alignment: .leading).padding(.bottom, 12)
                }
                if data.value?.items.isEmpty == true { EmptyMessage(text: "There's nothing in this collection yet.") }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } cell: { index in
            let item = items[index]
            return Card(item: item, shape: .poster, extra: model.canEditCollections ? [ItemAction(title: "Remove from this collection") { remove(item) }] : [])
        }
        .loads(id: model.revision) {
            guard let client = model.client else { return }
            await data.load(.collection(initial.id, user: client.userID), from: client)
        }
    }

    private func remove(_ item: Item) {
        data.edit { $0.items.removeAll { $0.id == item.id } }
        Task { do { try await model.client?.removeFromCollection(initial.id, ids: [item.id]) } catch { model.show("The server didn't remove that."); model.libraryChanged() } }
    }
}

/// Everything else that can be done to an item. The options run on along the line the button is in.
struct ActionMenu: View {
    @Environment(AppModel.self) private var model
    @Environment(\.metrics) private var metrics
    let item: Item
    var skips: Set<String> = []
    var onPage = false
    /// For a button at the right edge, where there's only room before it.
    var opensLeft = false
    var size: CGFloat = 20
    var textSize: CGFloat?
    /// For a row that makes room while this is open.
    var opened: Binding<Bool>?
    @State private var isOpen = false
    @State private var submenu: ItemAction?

    var body: some View {
        HStack(spacing: opensLeft ? 0 : 6) {
            if isOpen, opensLeft { line.transition(.opacity.combined(with: .offset(x: 14))) }
            IconButton("ellipsis", "More", size: size, box: 48, isOn: isOpen) { withAnimation(.easeOut(duration: 0.22)) { isOpen.toggle(); opened?.wrappedValue = isOpen; submenu = nil } }
            if isOpen, !opensLeft { line.transition(.opacity.combined(with: .offset(x: -14))) }
        }
        .unfolds(isOpen) { close() }
    }

    private var line: some View {
        FadingLine {
            HStack(spacing: 0) {
                if let submenu {
                    BackOption(title: submenu.title, size: textSize ?? metrics.menu) { withAnimation(.easeOut(duration: 0.18)) { self.submenu = nil } }
                    ForEach(submenu.children ?? []) { child in TextOption(title: child.title, size: textSize, dim: opensLeft ? 0.68 : 0.88) { child.run(); close() } }
                } else {
                    ForEach(model.actions(for: item, onPage: onPage).filter { !skips.contains($0.title) }) { action in
                        TextOption(title: action.title, size: textSize, dim: opensLeft ? 0.68 : 0.88) {
                            if action.children != nil { withAnimation(.easeOut(duration: 0.18)) { submenu = action } } else { action.run(); close() }
                        }
                    }
                }
            }
            .artShadow()
        }
        .id(submenu?.id ?? "")
    }

    private func close() { withAnimation(.easeOut(duration: 0.18)) { isOpen = false; opened?.wrappedValue = false; submenu = nil } }
}

struct PersonPage: View {
    @Environment(AppModel.self) private var model
    @Environment(\.metrics) private var metrics
    let initial: Item
    @State private var data: Loaded<Work>
    /// What the library doesn't have, by the best known first.
    @State private var others = Loaded<[Item]>()

    init(initial: Item) {
        self.initial = initial
        _data = State(initialValue: Loaded(PageRequest.person(initial.id, user: PageStore.shared.user).key))
    }

    private struct Known: Hashable { let number: Int?; let isOn: Bool }
    struct Work: Codable, Equatable, Sendable { var item: Item; var movies: [Item]; var shows: [Item]; var episodes: [Item] }

    var body: some View {
        let item = data.value?.item ?? initial
        PageScroll {
            VStack(alignment: .leading, spacing: metrics.rowSpacing) {
                AdaptiveStack(alignment: .top, spacing: metrics.gap * 1.6) {
                    if let client = model.client, item.imageTags?["Primary"] != nil || item.listing?.poster != nil {
                        let url = Artwork.poster(item, client: client, width: 900)
                        Picture(url: url, alignment: .top)
                            .frame(width: metrics.poster * 1.15, height: metrics.poster * 1.15 * 1.5).clipShape(RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
                            .enlarges(item.title, url, isFromTop: true)
                    }
                    VStack(alignment: .leading, spacing: 14) {
                        HStack(spacing: 8) {
                            PageTitle(item.title).textSelection(.enabled)
                            if !item.isListed { IconButton(model.isFavorite(item) ? "heart.fill" : "heart", "Favorite", size: 20, box: 48, isOn: model.isFavorite(item)) { model.setFavorite(!model.isFavorite(item), item) } }
                            if let taste = taste(item) { Thumbs(category: taste) }
                        }
                        .frame(minHeight: metrics.title * 1.25)
                        let life = Self.life(item)
                        if !life.isEmpty { Text(life).font(.ui(metrics.body * 1.1)).foregroundStyle(Theme.soft) }
                        if let overview = item.overview, !overview.isEmpty {
                            LongText(text: overview, lines: 7).frame(maxWidth: 860, alignment: .leading)
                        }
                    }
                    .padding(.top, 4)
                }
                .padding(.horizontal, metrics.margin)
                if let work = data.value {
                    let movies = work.movies.map(model.requests.resolve), shows = work.shows.map(model.requests.resolve)
                    if !movies.isEmpty { Row(data: movies, cellWidth: metrics.poster, label: { RowTitle("Movies") }) { Card(item: $0, shape: .poster, width: metrics.poster) } }
                    if !shows.isEmpty { Row(data: shows, cellWidth: metrics.poster, label: { RowTitle("Shows") }) { Card(item: $0, shape: .poster, width: metrics.poster) } }
                    if !work.episodes.isEmpty { Row(data: work.episodes, cellWidth: metrics.still, label: { RowTitle("Episodes") }) { .watch($0, width: metrics.still, model) } }
                    let missing = model.requests.current(others.value ?? []).filter(\.isListed)
                    if !missing.isEmpty { Row(data: missing, cellWidth: metrics.poster, label: { RowTitle("Not in your library") }) { Card(item: $0, shape: .poster, width: metrics.poster) } }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .loads(id: Known(number: data.value?.item.providerIds?["Tmdb"].flatMap(Int.init), isOn: model.requests.isOn)) {
            guard !initial.isListed, let number = data.value?.item.providerIds?["Tmdb"].flatMap(Int.init), let seerr = model.requests.client else { return }
            await model.requests.loadLibrary()
            await others.load("work/\(number)", unlessYoungerThan: 86400) {
                let work = try await seerr.work(of: number)
                model.requests.learn((work.cast ?? []) + (work.crew ?? []))
                return Array(Requests.known(for: work).filter { model.requests.resolve($0).isListed }.prefix(60))
            }
        }
        .loads(id: model.revision) {
            guard let client = model.client else { return }
            if let listing = initial.listing { return await data.load(.listedPerson(listing.id, model.requests, user: client.userID), from: client) }
            await data.load(.person(initial.id, user: client.userID), from: client)
        }
    }

    /// Whoever TMDB knows can be someone's taste.
    private func taste(_ item: Item) -> Category? {
        guard model.requests.isOn, let number = item.listing?.id ?? item.providerIds?["Tmdb"].flatMap(Int.init) else { return nil }
        return .person(number, item.title, item.listing?.poster)
    }

    private static func life(_ item: Item) -> String {
        let style = Date.FormatStyle.dateTime.day().month(.wide).year()
        guard let born = item.premiereDate.flatMap(parseDate) else { return "" }
        if let died = item.endDate.flatMap(parseDate) { return "\(born.formatted(style)) to \(died.formatted(style))" }
        return "Born \(born.formatted(style))"
    }
}

/// Text that folds after a few lines.
struct LongText: View {
    @Environment(\.metrics) private var metrics
    let text: String
    let lines: Int
    @State private var isOpen = false
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            // Folded, an empty line between paragraphs would only leave a hole at the end.
            Text(isOpen ? text : text.split(whereSeparator: \.isNewline).joined(separator: "\n")).font(.ui(metrics.body * 1.1, 480)).lineSpacing(5).foregroundStyle(Theme.ink).lineLimit(isOpen ? nil : lines).textSelection(.enabled)
            if text.count > lines * 95 { TextOption(title: isOpen ? "Less" : "More", size: metrics.body * 1.1) { withAnimation(.easeOut(duration: 0.2)) { isOpen.toggle() } }.padding(.leading, -11) }
        }
    }
}

/// Everything of one genre or from one studio.
struct GenrePage: View {
    let genre: Item
    var library: Item?
    var body: some View {
        LibraryPage(library: { var item = Item(id: genre.id, name: genre.title, type: genre.type); item.collectionType = "favorites"; return item }(), fixed: Self.query(genre, in: library), key: "genre")
    }

    static func query(_ genre: Item, in library: Item?) -> Query {
        [genre.type == "Studio" ? "studioIds" : "genreIds": genre.id, "parentId": library?.id, "recursive": "true", "includeItemTypes": genre.type == "MusicGenre" ? "MusicAlbum" : "Movie,Series"]
    }
}

struct FavoritesPage: View {
    @Environment(AppModel.self) private var model
    @Environment(\.metrics) private var metrics
    @State private var data = Loaded<[HomeData.Shelf]>("favorites/" + PageStore.shared.user)

    var body: some View {
        PageScroll {
            VStack(alignment: .leading, spacing: metrics.rowSpacing) {
                PlaceTitle("Favorites").padding(.horizontal, metrics.margin)
                if let shelves = data.value {
                    if shelves.isEmpty { EmptyMessage(text: "Anything you mark with a heart shows up here.").padding(.horizontal, metrics.margin) }
                    ForEach(shelves) { shelf in
                        let shape: Artwork.Shape = shelf.id == "Episode" || shelf.id == "Video,MusicVideo" ? .wide : Artwork.shape(shelf.items[0]), width = shelf.id == "People" ? metrics.person : metrics.card(shape)
                        Row(data: shelf.items, cellWidth: width, label: { RowTitle(shelf.library.title) }) { card($0, among: shelf.items, shape, width) }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .loads(id: model.revision) { await load() }
    }

    private func card(_ item: Item, among items: [Item], _ shape: Artwork.Shape, _ width: CGFloat) -> Card {
        if item.type == "Episode" { return .watch(item, width: width, model) }
        return Card(item: item, shape: shape, width: width, plays: item.type == "Video" || item.type == "MusicVideo", context: { items })
    }

    private func load() async {
        guard let client = model.client else { return }
        await data.load("favorites/" + client.userID) {
            let kinds = [("Movies", "Movie"), ("Shows", "Series"), ("Episodes", "Episode"), ("Collections", "BoxSet"), ("Videos", "Video,MusicVideo"), ("Albums", "MusicAlbum"), ("Artists", "Artists"),
                         ("Songs", "Audio"), ("Playlists", "Playlist"), ("Books", "Book,AudioBook"), ("Photos", "Photo"), ("Channels", "Channels"), ("People", "People")], old = data.value ?? []
            return try await withThrowingTaskGroup(of: (Int, HomeData.Shelf).self) { group in
                for (index, kind) in kinds.enumerated() {
                    group.addTask {
                        let items: [Item], before = old.first { $0.id == kind.1 }?.items ?? []
                        switch kind.1 {
                        case "Artists": items = (try? await client.artists(parent: nil, albumArtistsOnly: false, query: ["isFavorite": "true"]).items) ?? before
                        case "Channels": items = (try? await client.channels(favorites: true)) ?? before
                        case "People": items = (try? await client.get("/Persons", ["userId": client.userID, "isFavorite": "true"], as: ItemsResult.self).items) ?? before
                        default: items = try await client.items(["filters": "IsFavorite", "recursive": "true", "includeItemTypes": kind.1, "sortBy": "SortName", "limit": "200"]).items
                        }
                        return (index, HomeData.Shelf(library: Item(id: kind.1, name: kind.0), items: items))
                    }
                }
                var found: [(Int, HomeData.Shelf)] = []
                for try await entry in group where !entry.1.items.isEmpty { found.append(entry) }
                return found.sorted { $0.0 < $1.0 }.map(\.1)
            }
        }
    }
}

/// Plays a show's theme quietly while its page is open.
@MainActor
final class Themes {
    private var player: AVPlayer?
    func play(_ url: URL, volume: Double) {
        stop()
        let player = AVPlayer(url: url)
        player.volume = Float(volume)
        player.play()
        self.player = player
    }
    func stop() { player?.pause(); player = nil }
}
