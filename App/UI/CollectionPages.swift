import AVFoundation
import SwiftUI

/// Films and shows that belong together, or the work of one person or genre.
struct CollectionPage: View {
    @Environment(AppModel.self) private var model
    @Environment(\.metrics) private var metrics
    let initial: Item
    @State private var data = Loaded<Contents>()

    struct Contents: Codable, Equatable, Sendable { var item: Item; var items: [Item] }

    var body: some View {
        PageScroll {
            VStack(alignment: .leading, spacing: 22) {
                AdaptiveStack(alignment: .firstTextBaseline, spacing: metrics.isCompact ? 4 : 18) {
                    PageTitle(data.value?.item.title ?? initial.title)
                    if !metrics.isCompact { Spacer() }
                    if let items = data.value?.items, !items.isEmpty {
                        HStack(spacing: 0) {
                            TextOption(title: "Play all", size: metrics.nav) { model.play(initial) }
                            TextOption(title: "Shuffle", size: metrics.nav) { model.play(initial, shuffled: true) }
                            ActionMenu(item: data.value?.item ?? initial, skips: ["Play", "Resume", "Shuffle"], opensLeft: !metrics.isCompact, textSize: metrics.nav).frame(height: 38)
                        }
                        .padding(metrics.isCompact ? .leading : .trailing, metrics.isCompact ? -11 : -14)
                    }
                }
                if let overview = data.value?.item.overview, !overview.isEmpty {
                    Text(overview).font(.ui(metrics.reading * 0.85, 480)).lineSpacing(5).foregroundStyle(Theme.ink).frame(maxWidth: 900, alignment: .leading).padding(.bottom, 12)
                }
                if let items = data.value?.items {
                    if items.isEmpty { EmptyMessage(text: "There's nothing in this collection yet.") }
                    CardGrid(width: metrics.poster) { ForEach(items) { item in Card(item: item, shape: .poster, extra: model.canEditCollections ? [ItemAction(title: "Remove from this collection") { remove(item) }] : []) } }
                }
            }
            .padding(.horizontal, metrics.margin)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .task(id: model.revision) {
            guard let client = model.client else { return }
            await data.load("set/" + client.userID + initial.id) {
                async let item = client.item(initial.id)
                async let items = client.items(["parentId": initial.id, "sortBy": "PremiereDate,ProductionYear,SortName"]).items
                return try await Contents(item: item, items: items)
            }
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
    @State private var data = Loaded<Work>()

    struct Work: Codable, Equatable, Sendable { var item: Item; var movies: [Item]; var shows: [Item]; var episodes: [Item] }

    var body: some View {
        let item = data.value?.item ?? initial
        PageScroll {
            VStack(alignment: .leading, spacing: metrics.rowSpacing) {
                AdaptiveStack(alignment: .top, spacing: metrics.gap * 1.6) {
                    if let client = model.client, item.imageTags?["Primary"] != nil {
                        Picture(url: Artwork.poster(item, client: client, width: 900), alignment: .top)
                            .frame(width: metrics.poster * 1.15, height: metrics.poster * 1.15 * 1.5).clipShape(RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
                    }
                    VStack(alignment: .leading, spacing: 14) {
                        HStack(spacing: 8) {
                            PageTitle(item.title)
                            IconButton(model.isFavorite(item) ? "heart.fill" : "heart", "Favorite", size: 20, box: 48, isOn: model.isFavorite(item)) { model.setFavorite(!model.isFavorite(item), item) }
                        }
                        .frame(height: metrics.title * 1.25)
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
                    if !work.movies.isEmpty { Row(data: work.movies, cellWidth: metrics.poster, label: { RowTitle("Movies") }) { Card(item: $0, shape: .poster, width: metrics.poster) } }
                    if !work.shows.isEmpty { Row(data: work.shows, cellWidth: metrics.poster, label: { RowTitle("Shows") }) { Card(item: $0, shape: .poster, width: metrics.poster) } }
                    if !work.episodes.isEmpty { Row(data: work.episodes, cellWidth: metrics.still, label: { RowTitle("Episodes") }) { WatchCard(item: $0, width: metrics.still) } }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .task(id: model.revision) {
            guard let client = model.client else { return }
            await data.load("person/" + client.userID + initial.id) {
                @Sendable func work(_ type: String) async -> [Item] {
                    (try? await client.items(["personIds": initial.id, "recursive": "true", "includeItemTypes": type, "sortBy": "PremiereDate,ProductionYear", "sortOrder": "Descending", "limit": "100"]).items) ?? []
                }
                async let movies = work("Movie")
                async let shows = work("Series")
                async let episodes = work("Episode")
                return try await Work(item: client.item(initial.id), movies: movies, shows: shows, episodes: episodes)
            }
        }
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

struct GenrePage: View {
    let genre: Item
    var library: Item?
    var body: some View {
        let isMusic = genre.type == "MusicGenre"
        LibraryPage(library: { var item = Item(id: genre.id, name: genre.title, type: genre.type); item.collectionType = "favorites"; return item }(),
                    fixed: ["genreIds": genre.id, "parentId": library?.id, "recursive": "true", "includeItemTypes": isMusic ? "MusicAlbum" : "Movie,Series"], key: "genre")
    }
}

struct FavoritesPage: View {
    @Environment(AppModel.self) private var model
    @Environment(\.metrics) private var metrics
    @State private var data = Loaded<[HomeData.Shelf]>()

    var body: some View {
        PageScroll {
            VStack(alignment: .leading, spacing: metrics.rowSpacing) {
                PlaceTitle("Favorites").padding(.horizontal, metrics.margin)
                if let shelves = data.value {
                    if shelves.isEmpty { EmptyMessage(text: "Anything you mark with a heart shows up here.").padding(.horizontal, metrics.margin) }
                    ForEach(shelves) { shelf in
                        let shape: Artwork.Shape = shelf.id == "Episode" || shelf.id == "Video,MusicVideo" ? .wide : Artwork.shape(shelf.items[0]), width = shelf.id == "People" ? metrics.person : metrics.card(shape)
                        Row(data: shelf.items, cellWidth: width, label: { RowTitle(shelf.library.title) }) { item in
                            if item.type == "Episode" { WatchCard(item: item, width: width) } else { Card(item: item, shape: shape, width: width, plays: item.type == "Video" || item.type == "MusicVideo", context: shelf.items) }
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .task(id: model.revision) {
            guard let client = model.client else { return }
            await data.load("favorites/" + client.userID) {
                let kinds = [("Movies", "Movie"), ("Shows", "Series"), ("Episodes", "Episode"), ("Collections", "BoxSet"), ("Videos", "Video,MusicVideo"), ("Albums", "MusicAlbum"), ("Artists", "Artists"),
                             ("Songs", "Audio"), ("Playlists", "Playlist"), ("Books", "Book,AudioBook"), ("Photos", "Photo"), ("Channels", "Channels"), ("People", "People")]
                return try await withThrowingTaskGroup(of: (Int, HomeData.Shelf).self) { group in
                    for (index, kind) in kinds.enumerated() {
                        group.addTask {
                            let items: [Item]
                            switch kind.1 {
                            case "Artists": items = (try? await client.artists(parent: nil, albumArtistsOnly: false, query: ["isFavorite": "true"]).items) ?? []
                            case "Channels": items = (try? await client.channels(favorites: true)) ?? []
                            case "People": items = (try? await client.get("/Persons", ["userId": client.userID, "isFavorite": "true"], as: ItemsResult.self).items) ?? []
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
