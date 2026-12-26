import SwiftUI

/// Pages of a long list, fetched as they come into view, so that any part of it can be reached at once.
@MainActor @Observable
final class PagedItems {
    private(set) var count: Int?
    private(set) var items: [Int: Item] = [:]
    private(set) var failure: String?
    @ObservationIgnored private var fetch: ((Int, Int) async throws -> ItemsResult)?
    @ObservationIgnored private var loading = Set<Int>()
    /// Goes up each time it starts again.
    private(set) var generation = 0
    @ObservationIgnored private var key: String?
    private var size: Int { Self.size }
    static let size = 100

    /// Starts again with a new query. What's on screen stays until the first page is in, unless there's a copy of the page that's wanted.
    func reset(key: String, _ fetch: @escaping (Int, Int) async throws -> ItemsResult) async {
        generation += 1
        self.fetch = fetch
        loading = [0]
        let current = generation
        if let saved: ItemsResult = PageStore.shared.value(key), items.isEmpty || self.key != key { show(saved) }
        self.key = key
        if !items.isEmpty, PageStore.shared.isFresh(key, within: 60) { return loading = [] }
        do {
            let first = try await fetch(0, size)
            guard current == generation else { return }
            failure = nil
            show(first)
            PageStore.shared.set(first, key)
            loading = []
        } catch is CancellationError {
        } catch { if current == generation { withAnimation(Motion.arrive) { failure = error.localizedDescription }; loading = [] } }
    }

    private func show(_ first: ItemsResult) {
        let new = Dictionary(uniqueKeysWithValues: first.items.enumerated().map { ($0, $1) }), total = max(first.totalRecordCount ?? 0, first.items.count)
        withAnimation(Motion.arrive) {
            if items != new { items = new }
            if count != total { count = total }
        }
    }

    /// Brings in the rest of a list of a usual length a page at a time, so that scrolling through it never catches up.
    func needRest() async {
        guard let count, count <= 2000 else { return }
        let current = generation
        for start in stride(from: size, to: count, by: size) {
            guard current == generation, !Task.isCancelled else { return }
            need(start)
            while loading.contains(start / size), current == generation, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(30)) }
        }
    }

    func need(_ index: Int) {
        let page = index / size
        guard items[index] == nil, let count, index < count, !loading.contains(page), let fetch else { return }
        loading.insert(page)
        let current = generation
        Task {
            let result = try? await fetch(page * size, size)
            guard current == generation else { return }
            loading.remove(page)
            guard let found = result?.items, !found.isEmpty else { return }
            // In one go, or everything that shows the list is worked out again for each of them.
            var all = items
            for (offset, item) in found.enumerated() { all[page * size + offset] = item }
            withAnimation(Motion.arrive) { items = all }
        }
    }

    var loaded: [Item] { items.keys.sorted().compactMap { items[$0] } }
}

/// What a library's page asks for.
struct LibraryQuery: Sendable {
    enum MusicTab: String, CaseIterable, Sendable { case albums = "Albums", artists = "Artists", songs = "Songs", genres = "Genres" }
    let library: Item
    var options: LibraryOptions
    /// Overrides the library's own query, for favourites, genres and people.
    var fixed: Query = [:]
    /// Whether the list is limited to what's in the library itself.
    var isOwn = true
    var tab = MusicTab.albums

    var kind: String { library.collectionType ?? library.type ?? "" }
    var isMusic: Bool { kind == "music" }
    /// Folders are shown as they are on disk; everything else lists its films, shows and so on directly.
    var types: String? {
        switch kind {
        case "movies": "Movie"
        case "tvshows": "Series"
        case "musicvideos": "MusicVideo"
        case "boxsets": "BoxSet"
        case "playlists": "Playlist"
        case "books": "Book,AudioBook,Folder"
        case "music": tab == .songs ? "Audio" : "MusicAlbum"
        default: nil
        }
    }
    private var isFolderView: Bool { types == nil || kind == "books" }

    /// The shape of its pictures, when that doesn't depend on what's in it.
    var shape: Artwork.Shape? {
        switch kind {
        case "movies", "tvshows", "boxsets", "books": .poster
        case "favorites": fixed["includeItemTypes"] == "MusicAlbum" ? .square : .poster
        case "music", "playlists": .square
        case "homevideos", "musicvideos": .wide
        default: nil
        }
    }

    func key(_ client: JellyfinClient) -> String {
        let query = options.query.merging(fixed) { $1 }.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value ?? "")" }.joined(separator: "&")
        return "library/" + client.userID + library.id + "/" + (isMusic ? tab.rawValue : "") + "/" + query
    }

    func fetch(_ client: JellyfinClient, _ start: Int, _ limit: Int) async throws -> ItemsResult {
        var query = options.query
        query.merge(["startIndex": "\(start)", "limit": "\(limit)"]) { $1 }
        if isMusic, tab == .artists { return try await client.artists(parent: library.id, albumArtistsOnly: true, query: query) }
        if isMusic, tab == .genres {
            let genres = try await client.musicGenres(parent: library.id)
            return ItemsResult(items: genres, totalRecordCount: genres.count)
        }
        if isOwn { query["parentId"] = library.id }
        // A song's sort name starts with its track number.
        if isMusic, tab == .songs { query["sortBy"] = options.sort.rawValue.replacingOccurrences(of: "SortName", with: "Name") }
        // A show is as new as its newest episode, as it is on the home page.
        if kind == "tvshows", options.sort == .added { query["sortBy"] = "DateLastContentAdded,SortName" }
        if isFolderView {
            // A folder's own order, with folders before the files next to them.
            query["sortBy"] = "IsFolder," + options.sort.rawValue
            query["sortOrder"] = "Ascending," + (query["sortOrder"].flatMap { $0 } ?? "Ascending")
            if options.filterCount > 0 { query["recursive"] = "true" }
        } else {
            query["recursive"] = "true"
            query["includeItemTypes"] = types
        }
        query.merge(fixed) { $1 }
        return try await client.items(query)
    }
}

extension LibraryOptions {
    static func usual(for library: Item) -> Self { .init(sort: library.collectionType == "homevideos" ? .released : .name, descending: false) }
}

struct LibraryPage: View {
    @Environment(AppModel.self) private var model
    @Environment(\.metrics) private var metrics
    let library: Item
    /// Overrides the library's own query, for favourites, genres and people.
    var fixed: Query = [:]
    var key: String?

    private typealias MusicTab = LibraryQuery.MusicTab
    @State private var list = PagedItems()
    @State private var options = LibraryOptions()
    @State private var filters: Filters?
    @State private var showsFilters = false
    /// The order it was opened in from the home page. It only becomes the library's own once something is changed.
    @State private var passing: LibraryOptions?
    @State private var isReady = false
    @State private var tab = MusicTab.albums
    @State private var place = GridPlace()
    @State private var letters: [(letter: String, index: Int)] = []

    private var query: LibraryQuery { LibraryQuery(library: library, options: options, fixed: fixed, isOwn: key == nil, tab: tab) }
    private var kind: String { query.kind }
    private var isMusic: Bool { query.isMusic }
    private var types: String? { query.types }

    private struct Key: Hashable { var id: String; var options: String; var tab: String; var revision: Int; var ready: Bool }
    private var account: String { model.accounts.current?.id ?? "" }
    private var tabKey: String { account + "/" + library.id }
    private var loadKey: Key { Key(id: library.id, options: "\(options.query.sorted { $0.key < $1.key })", tab: tab.rawValue, revision: model.revision, ready: isReady) }

    var body: some View {
        Group {
            if isMusic, tab == .songs {
                PageScroll {
                    VStack(alignment: .leading, spacing: 22) { top; songs }.padding(.horizontal, metrics.margin).frame(maxWidth: .infinity, alignment: .leading)
                }
            } else { grid }
        }
        .afterPlays([.played, .playCount].contains(options.sort) || options.played || options.unplayed) { await load() }
        .overlay(alignment: .trailing) {
            if letters.count > 4, showsLetters {
                LetterPicker(letters: letters) { index in
                    list.need(index)
                    place.go(to: index)
                }
                .padding(.trailing, metrics.isCompact ? 0 : max(4, (metrics.margin - 26) / 2 - 2))
                .padding(.top, metrics.bar).padding(.bottom, metrics.isCompact ? model.footerHeight : 0)
            }
        }
        .onAppear { if isMusic { tab = model.preferences.lastTab[tabKey].flatMap(MusicTab.init) ?? tab } }
        .task(id: library.id) {
            options = model.preferences.libraryOptions(key ?? library.id, account: account) ?? .usual(for: library)
            showNewest()
            isReady = true
            await loadFilters()
        }
        .onChange(of: model.newestFirst) { if isReady { showNewest() } }
        .unfolds(showsFilters) { toggleFilters() }
        .task(id: loadKey) { await load() }
        .onChange(of: options) { _, new in if isReady, new != passing { model.preferences.setLibraryOptions(new, key ?? library.id, account: account) } }
        .onChange(of: tab) { _, new in
            guard isReady else { return }
            model.preferences.lastTab[tabKey] = new.rawValue
            Task { await loadFilters() }
        }
    }

    private func showNewest() {
        guard key == nil, model.newestFirst == library.id else { return }
        model.newestFirst = nil
        passing = LibraryOptions(sort: .added, descending: true)
        options = LibraryOptions(sort: .added, descending: true)
    }

    private var showsLetters: Bool { options.sort == .name && !options.descending && (list.count ?? 0) > 60 && (metrics.isCompact || metrics.height > 560) && !(isMusic && (tab == .genres || tab == .songs)) }

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            if metrics.isCompact {
                PlaceTitle(library.title)
                if isMusic { TabLine(tab: $tab).padding(.leading, -11) }
            }
            line
        }
    }

    private var line: some View {
        HStack(alignment: .firstTextBaseline, spacing: metrics.isCompact ? 0 : 18) {
            if !metrics.isCompact { PlaceTitle(library.title) }
            if let count = list.count, count > 0, !isMusic || metrics.isCompact { Text(count.formatted()).font(.ui(metrics.nav, 500)).foregroundStyle(Theme.soft).contentTransition(.numericText()) }
            if isMusic, !metrics.isCompact { TabLine(tab: $tab) }
            Spacer(minLength: 12)
            if !(isMusic && tab == .genres) {
                HStack(spacing: 0) {
                    if ["movies", "music", "tvshows", "musicvideos", "homevideos"].contains(kind) {
                        TextOption(title: "Shuffle", size: metrics.nav) { shuffle() }
                    }
                    TextOption(title: options.sort.title, isOn: false, size: metrics.nav) { toggleFilters() }.help("Sort")
                    TextOption(title: options.filterCount > 0 ? "Filters, \(options.filterCount)" : "Filter", isOn: showsFilters || options.filterCount > 0, size: metrics.nav) { toggleFilters() }
                }
                .padding(.trailing, -11)
            }
        }
    }

    private func toggleFilters() { withAnimation(.easeOut(duration: 0.22)) { showsFilters.toggle() } }

    private func shuffle() {
        guard let client = model.client else { return }
        let types = kind == "tvshows" ? "Episode" : kind == "music" ? "Audio" : types ?? "Video"
        Task {
            var query = options.query
            query["sortBy"] = "Random"
            if kind == "tvshows" { for key in ["genres", "tags", "years", "officialRatings"] { query[key] = nil } }
            query.merge(["parentId": library.id, "recursive": "true", "includeItemTypes": types, "limit": "200"]) { $1 }
            if let items = try? await client.items(query).items, !items.isEmpty { model.play(items) } else { model.show("There's nothing to play here.") }
        }
    }

    // MARK: Content

    /// Everything over the list itself.
    private var top: some View {
        VStack(alignment: .leading, spacing: 22) {
            header
            if showsFilters { FilterPanel(options: $options, filters: filters, kind: kind).transition(.opacity.combined(with: .offset(y: -10))) }
            if list.count == 0 {
                EmptyMessage(text: options.filterCount > 0 ? "Nothing matches those filters." : "There's nothing here yet.",
                             button: options.filterCount > 0 ? "Clear filters" : nil) { options.clearFilters() }.padding(.top, 20)
            } else if list.count == nil, let failure = list.failure {
                EmptyMessage(text: failure, button: "Try again") { model.libraryChanged() }.padding(.top, 20)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var songs: some View {
        LazyVStack(spacing: 0) {
            ForEach(0 ..< (list.count ?? 0), id: \.self) { index in
                // A row that's on the screen while the list starts again is wanted again.
                SongRow(item: list.items[index], number: nil, showsArt: true) { playSong(index) }.task(id: list.items[index] == nil ? list.generation : nil) { list.need(index) }
            }
        }
    }

    private var grid: some View {
        let shape = shape, items = list.items
        // Empty places until it's known how many there are.
        return GridPage(width: metrics.card(shape), shape: shape, count: list.count ?? (list.failure == nil ? 24 : 0), goTo: place) { top } cell: { index in
            guard let item = items[index] else {
                Task { list.need(index) }
                return nil
            }
            return Card(item: item, shape: shape, plays: item.type == "MusicVideo" || item.type == "Video", context: { item.isPhoto || item.isAudio ? list.loaded : [] })
        }
    }

    private var shape: Artwork.Shape { query.shape ?? list.items[0].map(Artwork.shape) ?? .poster }

    private func playSong(_ index: Int) {
        let songs = list.loaded
        guard let item = list.items[index], let place = songs.firstIndex(where: { $0.id == item.id }) else { return }
        model.play(songs, at: place)
    }

    // MARK: Loading

    private func load() async {
        guard isReady, let client = model.client else { return }
        let query = query
        await list.reset(key: query.key(client)) { start, limit in try await query.fetch(client, start, limit) }
        Stopwatch.note("library there")
        async let rest: Void = needRest()
        await loadLetters(client)
        await rest
    }

    private func loadFilters() async {
        let found = try? await model.client?.filters(parent: key == nil ? library.id : nil, types: types)
        withAnimation(Motion.arrive) { filters = found }
    }

    /// Everything further down, and its covers.
    private func needRest() async {
        guard !model.prefetcher.isMetered else { return }
        await list.needRest()
        if !Task.isCancelled { model.prefetcher.further(list.loaded, shape, width: Artwork.pixels(metrics.poster), pages: false) }
    }

    /// Where each letter starts, found by counting what sorts before it.
    private func loadLetters(_ client: JellyfinClient) async {
        guard showsLetters else { return letters = [] }
        let saved = "letters/" + query.key(client)
        if let known: [(letter: String, index: Int)] = PageStore.shared.value(saved) {
            withAnimation(Motion.arrive) { letters = known }
            if PageStore.shared.isFresh(saved, within: 600) { return }
        }
        let options = options, id = library.id, types = types, fixed = fixed, own = key == nil, isArtists = isMusic && tab == .artists
        var found: [(String, Int)] = []
        await withTaskGroup(of: (String, Int)?.self) { group in
            for letter in ["#"] + "ABCDEFGHIJKLMNOPQRSTUVWXYZ".map(String.init) {
                group.addTask {
                    if letter == "#" { return ("#", 0) }
                    var query = options.query
                    query.merge(["nameLessThan": letter, "limit": "0", "enableTotalRecordCount": "true", "recursive": "true", "includeItemTypes": types]) { $1 }
                    if own { query["parentId"] = id }
                    query.merge(fixed) { $1 }
                    let result = isArtists ? try? await client.artists(parent: id, albumArtistsOnly: true, query: query) : try? await client.items(query)
                    return result?.totalRecordCount.map { (letter, $0) }
                }
            }
            for await item in group { if let item { found.append(item) } }
        }
        guard !Task.isCancelled, let count = list.count else { return }
        let sorted = found.sorted { $0.1 == $1.1 ? $0.0 < $1.0 : $0.1 < $1.1 }
        // Drop letters that nothing starts with.
        let kept: [(letter: String, index: Int)] = sorted.enumerated().compactMap { place, entry in
            let next = place + 1 < sorted.count ? sorted[place + 1].1 : count
            return next > entry.1 ? (entry.0, entry.1) : nil
        }
        withAnimation(Motion.arrive) { letters = kept }
        PageStore.shared.set(letters, saved)
    }
}

struct Placeholder: View {
    @Environment(\.metrics) private var metrics
    let shape: Artwork.Shape
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            RoundedRectangle(cornerRadius: Theme.radius, style: .continuous).fill(Color.white.opacity(0.055)).aspectRatio(shape.ratio, contentMode: .fit)
            Text(" \n ").font(.ui(metrics.body)).lineLimit(2, reservesSpace: true).padding(.top, 14)
        }
    }
}

/// A to Z down the edge of a long list.
struct LetterPicker: View {
    let letters: [(letter: String, index: Int)]
    let pick: (Int) -> Void
    @State private var hovered: String?
    @Environment(\.metrics) private var metrics
    #if os(iOS)
    @State private var height: CGFloat = 1
    #endif

    var body: some View {
        VStack(spacing: 0) {
            ForEach(letters, id: \.letter) { entry in
                Button { pick(entry.index) } label: {
                    Text(entry.letter).font(.ui(14, 600)).foregroundStyle(Theme.ink.opacity(hovered == entry.letter ? 1 : 0.5))
                        .frame(width: metrics.isCompact ? 20 : 26).frame(maxHeight: metrics.isCompact ? 21 : 24).contentShape(Rectangle())
                }
                .buttonStyle(PlainPress(scale: 0.9))
                .onHover { hovered = $0 ? entry.letter : nil }
            }
        }
        #if os(iOS)
        // Sliding along the letters goes through them.
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
        .highPriorityGesture(DragGesture(minimumDistance: 4).onChanged { value in
            let place = Int(value.location.y / max(1, height) * CGFloat(letters.count)), entry = letters[min(letters.count - 1, max(0, place))]
            guard hovered != entry.letter else { return }
            hovered = entry.letter
            UISelectionFeedbackGenerator().selectionChanged()
            pick(entry.index)
        }.onEnded { _ in hovered = nil })
        #endif
        .padding(.vertical, metrics.isCompact ? 10 : 80)
    }
}

// MARK: - Sorting and filtering

struct FilterPanel: View {
    @Environment(\.metrics) private var metrics
    @Binding var options: LibraryOptions
    let filters: Filters?
    let kind: String

    private var isCompact: Bool { metrics.isCompact }

    private var sorts: [SortKey] {
        switch kind {
        case "music": [.name, .artist, .added, .released, .played, .playCount, .rating, .random]
        case "movies", "tvshows", "favorites": [.name, .added, .released, .rating, .critics, .runtime, .played, .parental, .random]
        default: [.name, .added, .released, .rating, .played, .random]
        }
    }

    var body: some View {
        Lines {
            line("Sort") {
                ForEach(sorts, id: \.self) { sort in
                    TextOption(title: sort.title, isOn: options.sort == sort) {
                        if options.sort == sort { options.descending.toggle() } else { options.sort = sort; options.descending = sort.defaultsToDescending }
                    }
                }
                TextOption(title: options.descending ? "Descending" : "Ascending", isOn: true) { options.descending.toggle() }.padding(.leading, 18)
            }
            line("Show") {
                TextOption(title: "Unwatched", isOn: options.unplayed) { options.unplayed.toggle(); options.played = false }
                TextOption(title: "Watched", isOn: options.played) { options.played.toggle(); options.unplayed = false }
                TextOption(title: "In progress", isOn: options.resumable) { options.resumable.toggle() }
                TextOption(title: "Favorites", isOn: options.favorite) { options.favorite.toggle() }
                if kind == "movies" { TextOption(title: "4K", isOn: options.only4K) { options.only4K.toggle() } }
                if kind == "movies" || kind == "tvshows" { TextOption(title: "Has subtitles", isOn: options.hasSubtitles) { options.hasSubtitles.toggle() } }
            }
            choices("Genre", filters?.genres, $options.genres)
            choices("Age rating", filters?.officialRatings, $options.ratings)
            if let years = filters?.years, years.count > 1 {
                line("Year", isLong: years.count > 40) {
                    ForEach(years.sorted(by: >), id: \.self) { year in
                        TextOption(title: String(year), isOn: options.years.contains(year)) { if options.years.remove(year) == nil { options.years.insert(year) } }
                    }
                }
            }
            choices("Tag", filters?.tags, $options.tags)
            if options.filterCount > 0 { GridRow { if !isCompact { Text("") }; TextOption(title: "Clear filters", isOn: true) { options.clearFilters() } } }
        }
        .padding(.bottom, 14)
    }

    @ViewBuilder private func choices(_ title: String, _ values: [String]?, _ chosen: Binding<Set<String>>) -> some View {
        if let values, !values.isEmpty {
            line(title, isLong: values.count > 40) {
                ForEach(values, id: \.self) { value in
                    TextOption(title: value, isOn: chosen.wrappedValue.contains(value)) { if chosen.wrappedValue.remove(value) == nil { chosen.wrappedValue.insert(value) } }
                }
            }
        }
    }

    private func line(_ title: String, isLong: Bool = false, @ViewBuilder _ content: () -> some View) -> some View {
        LabelledRow(title: title, tint: Theme.soft) {
            FadingLine(isLong: isLong) { if isLong { LazyHStack(spacing: 0) { content() }.frame(height: 38) } else { HStack(spacing: 0) { content() } } }
        }
    }
}

// MARK: - Search

struct SearchPage: View {
    typealias Group = (title: String, items: [Item])
    @Environment(AppModel.self) private var model
    @Environment(\.metrics) private var metrics
    @Environment(\.isActivePage) private var isActive
    @State private var text = ""
    @State private var scope = SearchScope.library
    @State private var results: [Group] = []
    /// What was found in either of them, for going back and forth.
    @State private var kept: [SearchScope: (words: String, results: [Group])] = [:]
    /// Every film and show, so that the first results are there while the server is still searching.
    @State private var titles = Loaded<[Item]>(PageRequest.titles(user: PageStore.shared.user).key)
    @State private var searched: Search?
    @State private var failure: String?
    @State private var tries = 0
    @FocusState private var focused: Bool
    private var words: String { text.trimmingCharacters(in: .whitespaces) }
    /// At another address of the server it starts again, because the old one may never answer.
    private struct Search: Equatable { let words: String; let scope: SearchScope; let isOn: Bool; let tries: Int; let address: URL? }
    private var wanted: Search { Search(words: words, scope: scope, isOn: scope == .library || model.requests.isOn, tries: tries, address: model.client?.base) }

    var body: some View {
        PageScroll {
            VStack(alignment: .leading, spacing: metrics.rowSpacing) {
                VStack(alignment: .leading, spacing: metrics.isCompact ? 4 : 8) {
                    field
                    HStack(spacing: 0) { ForEach(SearchScope.allCases, id: \.self) { option in TextOption(title: option.rawValue, isOn: scope == option, size: metrics.heading, dim: 0.5) { choose(option) } } }.padding(.leading, metrics.margin - 11)
                }
                // On a phone it takes the line where the other places have their title.
                .padding(.top, model.usesTabs ? -62 : 0)
                if !words.isEmpty, wanted.isOn { found } else if scope == .everything { EverythingRows().transition(.opacity) } else { library.transition(.opacity) }
            }
            .animation(Motion.arrive, value: words.isEmpty)
        }
        .task(id: isActive) { if isActive, !model.usesTabs { try? await Task.sleep(for: .milliseconds(150)); focused = true } }
        .onChange(of: model.topRequests) { if isActive, model.usesTabs { focused = true } }
        .onChange(of: isActive, initial: true) {
            model.requests.look(isActive)
            // Otherwise the keyboard comes back up along with the page.
            if isActive { model.remembered.refresh() } else { focused = false }
        }
        .onDisappear { model.requests.look(false) }
        .task {
            guard let client = model.client else { return }
            await titles.load(.titles(user: client.userID), from: client)
        }
        .task(id: "\(model.revision) \(isActive)") { if isActive { await model.requests.prepare() } }
        .task(id: isActive && scope == .everything && !model.requests.open.isEmpty) { if isActive, scope == .everything, !model.requests.open.isEmpty { await model.requests.follow() } }
        .task(id: wanted) { await search() }
    }

    private var field: some View {
        HStack(spacing: 0) {
            TextField("", text: $text, prompt: Text("Search").foregroundStyle(Theme.ink.opacity(0.32)))
                .textFieldStyle(.plain).font(.ui(min(64, max(34, metrics.width * 0.036)), 620)).foregroundStyle(Theme.ink).tint(Theme.ink)
                .focused($focused)
                .autocorrectionDisabled().submitLabel(.search)
                .onSubmit(submit)
            if !Platform.isMac, !text.isEmpty { IconButton("xmark", "Clear", size: 18) { text = ""; focused = true }.padding(.trailing, -10) }
        }
        .frame(minHeight: 44).padding(.horizontal, metrics.margin)
    }

    // MARK: Before anything is typed

    private var library: some View {
        VStack(alignment: .leading, spacing: metrics.rowSpacing) {
            let recent = model.remembered.memory.recent.prefix(metrics.isCompact ? 8 : Memory.mostRecent), suggested = model.requests.current(model.requests.suggested)
            if !recent.isEmpty { RecentList(entries: Array(recent)) { text = $0 }.padding(.horizontal, metrics.margin).transition(.opacity) }
            if !suggested.isEmpty {
                VStack(alignment: .leading, spacing: 18) {
                    RowTitle("Suggested")
                    CardGrid(width: metrics.poster, ids: suggested.map(\.id)) { index in Card(item: suggested[index], shape: .poster, opened: { note(suggested[index]) }) }
                }
                .padding(.horizontal, metrics.margin)
            }
        }
    }

    // MARK: Results

    @ViewBuilder private var found: some View {
        ForEach(results, id: \.title) { group in
            let shape: Artwork.Shape = group.title == "Episodes" || group.title == "Videos" || group.title == "On TV" ? .wide : ["Albums", "Artists", "Songs", "Playlists", "Channels"].contains(group.title) ? .square : .poster
            let isPeople = group.title == "People", width = isPeople ? metrics.person : metrics.card(shape)
            Row(data: group.items.map(model.requests.resolve), cellWidth: width, label: { RowTitle(group.title) }) { item in
                item.isProgram ? .program(item, width: width, model) : Card(item: item, shape: shape, width: width, plays: item.type == "Episode" || item.isChannel, context: { item.isAudio ? [item] : [] }, opened: { note(item) }, isFromTop: isPeople, isNamed: isPeople, hasMenu: !(isPeople && item.isListed))
            }
        }
        if results.isEmpty, searched == wanted {
            // Not having it is the reason to look further.
            if let failure { EmptyMessage(text: failure, button: "Try again") { tries += 1 }.padding(.horizontal, metrics.margin) }
            else if scope == .library { EmptyMessage(text: "“\(words)” isn't in your library.", button: "Search everything") { choose(.everything) }.padding(.horizontal, metrics.margin) }
            else { EmptyMessage(text: "Nothing found for “\(words)”.").padding(.horizontal, metrics.margin) }
        }
    }

    private func choose(_ new: SearchScope) {
        guard new != scope else { return }
        model.requests.look(isActive)
        withAnimation(Motion.arrive) {
            kept[scope] = (words, results)
            scope = new
            results = kept[new].flatMap { $0.words == words ? $0.results : nil } ?? []
        }
    }

    private func submit() {
        if !Platform.isMac {
            focused = false
            if !words.isEmpty, !results.isEmpty { model.remembered.change { $0.add(.init(words: words)) } }
        } else if let first = results.first?.items.first {
            if !first.isProgram { note(first) }
            model.open(first)
        }
    }

    /// Keeps what was opened, which says more than the words that led to it. What isn't in the library can't be looked up by its ID later, so there the words have to do.
    private func note(_ item: Item) {
        let item = model.requests.resolve(item), words = words
        if item.isListed { if !words.isEmpty { model.remembered.change { $0.add(.init(words: words)) } }; return }
        model.remembered.change { $0.add(.init(item), replacing: words) }
    }

    /// What matches among the titles that are already here, with the ones that start with it first.
    static func matches(_ term: String, in titles: [Item]) -> [(title: String, items: [Item])] {
        func place(_ name: String?) -> Int? {
            guard let name, let range = name.range(of: term, options: [.caseInsensitive, .diacriticInsensitive]) else { return nil }
            return range.lowerBound == name.startIndex ? 0 : name[name.index(before: range.lowerBound)].isLetter ? 2 : 1
        }
        return [("Movies", "Movie"), ("Shows", "Series"), ("Collections", "BoxSet")].compactMap { title, type in
            let found = titles.enumerated().compactMap { index, item in item.type == type ? (place(item.name) ?? place(item.originalTitle)).map { (rank: $0, index: index, item: item) } : nil }
                .sorted { ($0.rank, $0.index) < ($1.rank, $1.index) }.prefix(24)
            return found.isEmpty ? nil : (title, found.map(\.item))
        }
    }

    /// From top to bottom.
    private static let order = ["Movies", "Shows", "Episodes", "Collections", "Videos", "Albums", "Songs", "Artists", "Playlists", "Books", "On TV", "Channels", "People"]

    private static func isExact(_ row: Group, _ term: String) -> Bool { row.items.contains { $0.title.localizedCaseInsensitiveCompare(term) == .orderedSame } }

    /// The rows in their order, the last one there is of each. One with an exact match goes first.
    static func arranged(_ rows: [Group], for term: String) -> [Group] {
        let found = order.compactMap { title in rows.last { $0.title == title } }.filter { !$0.items.isEmpty }
        let exact = found.first { isExact($0, term) }
        return [exact].compactMap { $0 } + found.filter { $0.title != exact?.title }
    }

    /// What's known of a new word, and what the server found for the last one, which would otherwise go and come back with every letter.
    static func early(_ known: [Group], on page: [Group], for term: String) -> [Group] {
        // Return opens what's first, so nothing for the last word can be above the new one's.
        let below = order.drop { $0 != known.first?.title }.filter { !["Movies", "Shows", "Collections"].contains($0) }
        return arranged(known + page.filter { below.contains($0.title) && !isExact($0, term) }, for: term)
    }

    private func search() async {
        let search = wanted, term = search.words
        guard !term.isEmpty, let client = model.client else { return results = [] }
        if search.scope == .everything { return await searchEverything(search) }
        let known = Self.matches(term, in: titles.value ?? [])
        if !known.isEmpty { withAnimation(Motion.arrive) { results = Self.early(known, on: results, for: term) } }
        try? await Task.sleep(for: .milliseconds(180))
        guard !Task.isCancelled else { return }
        let groups = [("Movies", "Movie"), ("Shows", "Series"), ("Episodes", "Episode"), ("Collections", "BoxSet"), ("Videos", "Video,MusicVideo"), ("Albums", "MusicAlbum"),
                      ("Songs", "Audio"), ("Playlists", "Playlist"), ("Books", "Book,AudioBook"), ("On TV", "LiveTvProgram"), ("Channels", "LiveTvChannel")]
        // What's known stays wherever the server doesn't answer.
        var found = known, answered = 0, failed = 0
        await withTaskGroup(of: (String, [Item]?)?.self) { group in
            for entry in groups {
                group.addTask {
                    let items = try? await client.items(["searchTerm": term, "includeItemTypes": entry.1, "recursive": "true", "limit": "24", "enableTotalRecordCount": "false", "minEndDate": entry.1 == "LiveTvProgram" ? isoString(.now) : nil, "sortBy": entry.1 == "LiveTvProgram" ? "StartDate" : nil, "fields": entry.1 == "LiveTvProgram" ? "ChannelInfo,PrimaryImageAspectRatio" : nil]).items
                    return (entry.0, items)
                }
            }
            group.addTask { ("People", try? await client.people(search: term)) }
            group.addTask { ("Artists", try? await client.artists(parent: nil, albumArtistsOnly: false, query: ["searchTerm": term, "limit": "12"]).items) }
            // One that hangs doesn't keep the others off the page: they get a second from the first answer on. Without any answer the last word's rows go after three.
            group.addTask { try? await Task.sleep(for: .seconds(3)); return nil }
            for await answer in group {
                guard !Task.isCancelled else { break }
                if let (title, items) = answer {
                    if let items { found.append((title, items)); answered += 1 } else { failed += 1 }
                    if answered + failed == groups.count + 2 { break }
                    if items == nil || answered > 1 { continue }
                } else {
                    withAnimation(Motion.arrive) { results = Self.arranged(found, for: term) }
                }
                group.addTask { try? await Task.sleep(for: .seconds(1)); return nil }
            }
            group.cancelAll()
        }
        guard !Task.isCancelled else { return }
        withAnimation(Motion.arrive) {
            results = Self.arranged(found, for: term)
            failure = failed == 0 ? nil : answered > 0 ? "Part of the search didn't work." : "Can't reach \(model.accounts.current?.serverName ?? "the server")."; searched = search
        }
    }

    private func searchEverything(_ search: Search) async {
        guard let seerr = model.requests.client, search.isOn else { return }
        try? await Task.sleep(for: .milliseconds(180))
        guard !Task.isCancelled else { return }
        do {
            async let ready: Void = model.requests.loadLibrary()
            let found = try await seerr.everything(search.words)
            await ready
            guard !Task.isCancelled else { return }
            model.requests.learn(found.found)
            withAnimation(Motion.arrive) { failure = nil; results = found.groups; searched = search }
        } catch {
            guard !Task.isCancelled else { return }
            withAnimation(Motion.arrive) { failure = error.localizedDescription; results = []; searched = search }
        }
    }
}

/// What was opened from here or searched for before, newest first.
struct RecentList: View {
    @Environment(AppModel.self) private var model
    @Environment(\.metrics) private var metrics
    let entries: [Memory.Recent]
    let search: (String) -> Void
    @State private var items = Loaded<[Item]>("recent/" + PageStore.shared.user)

    private var ids: [String] { entries.compactMap(\.item) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                RowTitle("Recent")
                Spacer(minLength: 12)
                TextOption(title: "Clear", size: metrics.nav) { withAnimation(Motion.arrive) { model.remembered.change { $0.recent = [] } } }.padding(.trailing, -11)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: metrics.isCompact ? 260 : 330), spacing: metrics.gap * 1.6)], alignment: .leading, spacing: metrics.isCompact ? 10 : 12) {
                ForEach(entries) { entry in RecentLine(entry: entry, item: entry.item.flatMap { id in items.value?.first { $0.id == id } } ?? entry.placeholder, search: search) }
            }
        }
        .animation(Motion.arrive, value: entries)
        .task(id: "\(model.revision)" + ids.sorted().joined()) {
            guard let client = model.client, !ids.isEmpty else { return }
            let ids = ids
            await items.load("recent/" + client.userID) { try await client.items(["ids": ids.joined(separator: ","), "enableTotalRecordCount": "false"]).items }
        }
    }
}

private struct RecentLine: View {
    @Environment(AppModel.self) private var model
    @Environment(\.metrics) private var metrics
    let entry: Memory.Recent
    let item: Item?
    let search: (String) -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 4) {
            Button(action: open) {
                HStack(spacing: 14) {
                    picture.frame(width: 50, height: 70)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(entry.words ?? item?.title ?? "").font(.ui(metrics.body, 600)).foregroundStyle(Theme.ink).lineLimit(1)
                        if let line { Text(line).font(.ui(metrics.body, 500)).foregroundStyle(Theme.soft).lineLimit(1) }
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(PlainPress(scale: 0.985))
            .contextMenu { if let item { ItemMenu(items: [item], extra: [ItemAction(title: "Remove from Recent", run: remove)]) } else { Button("Remove from Recent", action: remove) } }
            IconButton("xmark", "Remove \(entry.words ?? item?.title ?? "") from Recent", size: 14, box: 36, action: remove).opacity(Platform.isMac ? hovering ? 0.8 : 0.35 : 0.6).padding(.trailing, metrics.isCompact ? -11 : 0)
        }
        .onHover { hovering = $0; if let item { model.prefetcher.point(at: item, $0) } }
    }

    @ViewBuilder private var picture: some View {
        if let item {
            let shape = Artwork.shape(item), isRound = ["Person", "MusicArtist"].contains(item.type ?? ""), isPoster = !isRound && shape != .square && !item.isChannel
            ZStack { Cover(item: item, url: model.client.flatMap { isPoster ? Artwork.poster(item, client: $0, width: 160) : Artwork.url(item, shape, client: $0, width: 160) }, contentMode: item.isChannel ? .fit : .fill, alignment: isRound ? .top : .center) }
                .frame(width: 50, height: isPoster ? 70 : 50)
                .clipShape(RoundedRectangle(cornerRadius: isRound ? 25 : 6, style: .continuous))
        } else {
            Image(systemName: "magnifyingglass").font(.system(size: 20, weight: .medium)).foregroundStyle(Theme.soft)
        }
    }

    private var line: String? {
        guard let item else { return nil }
        let kind: String? = switch item.type {
        case "Movie": "Movie"
        case "Series": "Show"
        case "Episode": item.seriesName ?? "Episode"
        case "Person": "Person"
        case "BoxSet": "Collection"
        case "MusicAlbum": item.albumArtist ?? "Album"
        case "MusicArtist": "Artist"
        case "Audio": item.albumArtist ?? "Song"
        case "Playlist": "Playlist"
        case "Book": "Book"
        case "AudioBook": "Audiobook"
        case "TvChannel", "LiveTvChannel": "Channel"
        case "Video", "MusicVideo": "Video"
        default: nil
        }
        let detail: String? = item.type == "Episode" ? item.episodeCode : ["Movie", "Series"].contains(item.type ?? "") ? item.productionYear.map(String.init) : nil
        return [kind, detail].compactMap { $0 }.joined(separator: " · ")
    }

    private func open() {
        if let words = entry.words {
            model.remembered.change { $0.add(.init(words: words)) }
            return search(words)
        }
        guard let item else { return }
        Card(item: item, plays: item.type == "Episode" || item.isChannel, context: { item.isAudio ? [item] : [] }).tap(picture: true, model)
        // Its turn to be first comes once the page is out of sight.
        Task { try? await Task.sleep(for: .milliseconds(600)); model.remembered.change { $0.add(entry) } }
    }

    private func remove() { withAnimation(Motion.arrive) { model.remembered.change { memory in memory.recent.removeAll { $0.id == entry.id } } } }
}
