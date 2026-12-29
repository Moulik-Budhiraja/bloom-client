import SwiftUI

/// Pages of a long list, fetched as they come into view, so that any part of it can be reached at once.
@MainActor @Observable
final class PagedItems {
    private(set) var count: Int?
    private(set) var items: [Int: Item] = [:]
    private(set) var failure: String?
    /// The list that's about, which doesn't have to be the one that's shown.
    private(set) var failed: String?
    /// Goes up when titles have come, gone, moved or changed names.
    private(set) var moves = 0
    @ObservationIgnored private var fetch: ((Int, Int) async throws -> ItemsResult)?
    @ObservationIgnored private var again: (([String]) async throws -> [Item])?
    @ObservationIgnored private var loading = Set<Int>()
    @ObservationIgnored private var generation = 0 { didSet { asked.forEach { $0.task.cancel() }; asked = []; goal = nil } }
    /// The list that's shown, which is the one before for as long as a new one is on its way.
    @ObservationIgnored private(set) var key: String?
    /// Pages from before the list was last fetched. They stay, and are fetched again when they come into view.
    @ObservationIgnored private var old = Set<Int>()
    /// The pages on their way because someone went there, the latest last.
    @ObservationIgnored private var asked: [(page: Int, task: Task<Void, Never>)] = []
    /// The page of the letter someone went to last.
    @ObservationIgnored private var goal: Int?
    /// The places in view, a page's worth in the direction of the scrolling, and the wait for the places to stay there.
    @ObservationIgnored private var seen = 0 ..< 0
    @ObservationIgnored private var ahead = 0
    @ObservationIgnored private var settling: Task<Void, Never>?
    /// The page that shows it, which asks again for what the server couldn't be reached for.
    @ObservationIgnored private var reach: Reach?
    private var size: Int { Self.size }
    static let size = 100
    private static let wholeListLimit = 2000

    /// Shows a list. What's on screen stays until what takes its place is in, unless there's a copy of the list that's wanted.
    /// When it's the one that's shown already, the pages in view are fetched along with the first, and all of them take their places in one go.
    /// - Parameters:
    ///   - root: what the keys of the same titles in any other order begin with.
    ///   - again: fetches titles by their IDs. It's for lists the server makes up anew each time, which keep their titles for as long as there are as many.
    func reset(key: String, root: String = "", again: (([String]) async throws -> [Item])? = nil, _ fetch: @escaping (Int, Int) async throws -> ItemsResult) async {
        reach = Reach.current ?? reach
        if self.key == key, !items.isEmpty { (self.fetch, self.again) = (fetch, again) } else {
            generation += 1
            loading = []
            let current = generation
            await recall(key)
            guard current == generation, !Task.isCancelled else { return }
            // Someone who asks for a random order while the same titles are there in another one wants a new one.
            let isReordered = self.key?.hasPrefix(root) == true
            if again == nil || !isReordered, let saved: ItemsResult = PageStore.shared.value(key) { show(saved, key, again, fetch) }
        }
        let isShown = self.key == key && !items.isEmpty
        // When the page asks again and the beginning did come, only something further down is missing, or the letters.
        if isShown, Reach.isAgain ? failure(of: key) == nil && !loading.contains(0) : PageStore.shared.isFresh(key, within: 60) {
            failure = nil
            return ask()
        }
        // What's still on its way since the last try stays.
        if isShown, Reach.isAgain { loading.insert(0) } else {
            generation += 1
            loading = isShown ? [0] : []
        }
        if isShown {
            old = Set(items.keys.map { $0 / size })
            // What's missing in view doesn't wait for the first page.
            ask()
        }
        let current = generation
        do {
            let first = try await get { try await fetch(0, size) }, total = max(first.totalRecordCount ?? 0, first.items.count)
            guard current == generation, !Task.isCancelled else { return }
            if !isShown || again != nil && total != count { show(first, key, again, fetch) } else if again == nil {
                var found = [0: first.items]
                for page in pages(seen) where old.contains(page) && !asked.contains(where: { $0.page == page }) && first.items.count ..< total ~= page * size {
                    let next = try? await get { try await fetch(page * size, size) }.items
                    guard current == generation, !Task.isCancelled else { return }
                    found[page] = next
                }
                // The first page ages out sooner than its letters. Keep the old counts only as a fallback.
                let before = moves
                put(found, total)
                if moves != before { PageStore.shared.expire("letters/" + key) }
            }
            failure = nil
            PageStore.shared.set(first, key)
            Task { await DiskCache.shared.write(first, key) }
        } catch is CancellationError { return
        } catch {
            guard current == generation else { return }
            withAnimation(Motion.arrive) { (failure, failed) = (error.localizedDescription, key) }
        }
        loading.remove(0)
        // Without the server there's no use in asking for what's in view a second time. The page asks for all of it again.
        if isShown, Reach.isShort, failure(of: key) != nil { return }
        ask()
    }

    /// Asks the server. When it can't be reached, the page that shows the list asks again.
    private func get(_ work: () async throws -> ItemsResult) async throws -> ItemsResult { try await (reach ?? Reach()).later(work) }

    /// Why this list didn't come. What went wrong with another one says nothing about it.
    func failure(of key: String?) -> String? { failed == key ? failure : nil }

    /// Has the last copy in memory, if there's one on the disk.
    private func recall(_ key: String) async {
        // Not in the line for the disk, where all titles for the search can be ahead of it just after a start.
        guard !PageStore.shared.has(key), let saved = await Task.detached(operation: { DiskCache.shared.readNow(key) as ItemsResult? }).value, !PageStore.shared.has(key) else { return }
        // Only the server can say that there's nothing.
        guard !saved.items.isEmpty else { return }
        PageStore.shared.set(saved, key, date: .distantPast)
    }

    /// Starts another list, or this one when there was nothing in it.
    private func show(_ first: ItemsResult, _ key: String, _ again: (([String]) async throws -> [Item])?, _ fetch: @escaping (Int, Int) async throws -> ItemsResult) {
        self.key = key
        (self.fetch, self.again) = (fetch, again)
        generation += 1
        loading = []
        old = []
        let new = Dictionary(uniqueKeysWithValues: first.items.enumerated().map { ($0, $1) }), total = max(first.totalRecordCount ?? 0, first.items.count)
        withAnimation(Motion.arrive) {
            if items != new { items = new }
            if count != total { count = total }
        }
    }

    /// Puts pages that were fetched again in the place of what was there. When titles have come or gone, the ones from before move along with those that are
    /// known now, so that none is there twice or a place off until its own page is in.
    private func put(_ found: [Int: [Item]], _ total: Int) {
        let new = found.flatMap { page, list in list.enumerated().map { (place: page * size + $0, item: $1) } }
        // What a longer list has more than before can belong to the page that was the last, when that one wasn't full.
        if let count, total > count, count % size > 0 { old.insert(count / size) }
        old.subtract(new.map { $0.place / size })
        guard total != count || new.contains(where: { $0.item.id != items[$0.place]?.id }) else { return take(new) }
        let ids = Set(new.map(\.item.id)), here = Set(new.map { $0.place / size }), before = Dictionary(items.map { ($1.id, $0) }, uniquingKeysWith: max)
        // What's up to date stays where it is, also when the server has a title on two pages. Without it there'd be an empty place.
        var all = items.filter { !old.contains($0 / size) && !(here.contains($0 / size) && ids.contains($1.id)) }, shift = 0, moved = old
        for (place, item) in new { all[place] = item }
        for page in Set(items.keys.map { $0 / size }).union(found.keys).sorted() {
            var start = page * size
            // The end of a page says how far everything behind it has moved. That's the last title but one, because the last can have come from anywhere.
            // What's behind a page that's up to date moved when that one came.
            if let list = found[page], !list.isEmpty {
                shift = list.enumerated().compactMap { offset, item in before[item.id].map { start + offset - $0 } }.suffix(2).first ?? shift
                start += size - max(0, min(size, shift))
            } else if !old.contains(page) { shift = 0; continue }
            for place in start ..< (page + 1) * size {
                guard let item = items[place], !ids.contains(item.id), place + shift >= 0, all[place + shift] == nil else { continue }
                all[place + shift] = item
                moved.insert((place + shift) / size)
            }
        }
        old = moved
        withAnimation(Motion.arrive) {
            items = all.filter { 0 ..< total ~= $0.key }
            count = total
            moves += 1
        }
    }

    /// The same titles where they were, with what's new about them.
    private func take(_ new: [(place: Int, item: Item)]) {
        let changed = new.filter { $0.item != items[$0.place] }
        // Jellyfin can file a film under another letter without changing its ID or position.
        if again == nil, changed.contains(where: { place, item in
            let previous = items[place]
            return previous?.name != item.name || previous?.sortName != item.sortName
        }) { moves += 1 }
        withAnimation(Motion.arrive) { for (place, item) in changed { items[place] = item } }
    }

    /// Brings in the rest of a list of a usual length a page at a time, so that scrolling through it never catches up.
    func needRest() async {
        guard let count, count > size, count <= Self.wholeListLimit else { return }
        let current = generation
        // Songs and photos go on to the next one, so all of them have to be right.
        let isQueue = items.values.contains { $0.isAudio || $0.isPhoto }
        // What someone looks at goes before the next one.
        func turn() async { while !(loading.isEmpty && asked.isEmpty), current == generation, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(30)) } }
        await turn()
        for page in pages(size ..< count) where isMissing(page) || isQueue && old.contains(page) {
            guard current == generation, !Task.isCancelled else { return }
            let isNew = isMissing(page)
            loading.insert(page)
            await load(page)
            guard current == generation else { return }
            loading.remove(page)
            // It didn't come when this was called off, and it can be in view.
            if Task.isCancelled { return ask() }
            // Without the server there's no use in asking for the others.
            if Reach.isShort, old.contains(page) || isMissing(page) { return }
            if isNew, !isMissing(page) { Reach.current?.gained() }
            await turn()
        }
    }

    /// These places are in view now. A page that's only passed on the way to another isn't asked for, so each has to stay for a moment first,
    /// and until the scrolling there is over while the page of a letter is on its way.
    func look(at places: Range<Int>) {
        let before = pages(seen), now = pages(places)
        if places.lowerBound != seen.lowerBound { ahead = places.lowerBound > seen.lowerBound ? size : -size }
        seen = places
        if now == before { return ask() }
        settling?.cancel()
        let isPassing = asked.contains { $0.page == goal && !now.contains($0.page) }
        settling = Task {
            try? await Task.sleep(for: .milliseconds(isPassing ? 400 : 40))
            guard !Task.isCancelled else { return }
            settling = nil
            ask()
        }
    }

    /// Asks for what's in view and either missing or from before the list was last fetched. Once that's in, the page after it is asked for
    /// if it's missing, so that scrolling on doesn't catch up.
    private func ask() {
        guard settling == nil else { return }
        // While the first page is on its way, those from before come right after it anyway.
        let visible = pages(seen)
        let isStarting = loading.contains(0), due = visible.filter { old.contains($0) ? !isStarting : isMissing($0) }
        due.forEach(request)
        guard due.isEmpty, !isStarting else { return }
        pages(seen.lowerBound + min(0, ahead) ..< seen.upperBound + max(0, ahead)).filter(isMissing).forEach(request)

        // At a page edge, a small turn back can bring missing titles to the middle of the screen.
        // Wait for the visible page and the one ahead before looking half a screen behind.
        guard asked.isEmpty, loading.isEmpty, ahead != 0, visible.count == 1,
              let count, count > Self.wholeListLimit else { return }
        let margin = (seen.count + 1) / 2
        let behind = ahead > 0 ? seen.lowerBound - margin : seen.upperBound - 1 + margin
        // A short last page can still lie between the edge of the screen and that point.
        let page = min(max(behind, 0), count - 1) / size
        if !visible.contains(page), isMissing(page) { request(page) }
    }

    private func pages(_ places: Range<Int>) -> Range<Int> {
        let last = min(places.upperBound, count ?? 0), first = max(0, places.lowerBound)
        return first < last ? first / size ..< (last - 1) / size + 1 : 0 ..< 0
    }

    /// Titles come a page at a time, so the first of them says whether they're there. Only in a page from before can others be missing, when some have moved.
    /// When the server has fewer than it says, asking again wouldn't bring them.
    private func isMissing(_ page: Int) -> Bool {
        guard let count, page * size < count else { return false }
        return items[page * size] == nil || old.contains(page) && (page * size ..< min((page + 1) * size, count)).contains { items[$0] == nil }
    }

    /// Someone goes to this place, so its page is asked for before they get there.
    func need(_ index: Int) {
        goal = index / size
        if isMissing(index / size) { request(index / size) }
    }

    /// Only a few pages are on their way at a time, or the one someone stops at would share the line with all those before it.
    /// One more takes the place of the oldest that nobody looks at or goes to.
    private func request(_ page: Int) {
        guard !loading.contains(page), !asked.contains(where: { $0.page == page }) else { return }
        if asked.count >= 3 {
            guard let old = asked.firstIndex(where: { !pages(seen).contains($0.page) && $0.page != goal }) else { return }
            asked.remove(at: old).task.cancel()
        }
        asked.append((page, Task { await load(page) }))
    }

    /// Fetches a page that's missing or from before.
    private func load(_ page: Int) async {
        let current = generation, places = page * size ..< (page + 1) * size, isNew = isMissing(page)
        guard let fetch else { return }
        let found = try? await get { if let again, !isNew { try await ItemsResult(items: again(places.compactMap { items[$0]?.id })) } else { try await fetch(places.lowerBound, size) } }
        guard current == generation, !Task.isCancelled else { return }
        asked.removeAll { $0.page == page }
        guard let found, !found.items.isEmpty, let count else { return }
        if found.items.count == found.totalRecordCount {
            // Genres come all at once, whatever is asked for.
            put([0: found.items], found.items.count)
        } else if isNew {
            old.remove(page)
            // In one go, or everything that shows the list is worked out again for each of them.
            var all = items
            // The list can have become shorter since this was asked for.
            for (place, item) in zip(places, found.items) where place < count { all[place] = item }
            withAnimation(Motion.arrive) { items = all }
        } else if again == nil { put([page: found.items], found.totalRecordCount ?? count) } else {
            old.remove(page)
            take(found.items.compactMap { item in places.first { items[$0]?.id == item.id }.map { ($0, item) } })
        }
        if !isNew, failed == key { failure = nil }
        ask()
    }

    var loaded: [Item] { items.keys.sorted().compactMap { items[$0] } }

    /// The titles around this place as far as they're in without a gap, and which of them is the one there. Songs and photos go on to the next one,
    /// and what comes after a gap isn't the next one.
    func run(around place: Int) -> (items: [Item], index: Int) {
        let items = items
        guard items[place] != nil else { return ([], 0) }
        var start = place, end = place + 1
        while items[start - 1] != nil { start -= 1 }
        while items[end] != nil { end += 1 }
        return ((start ..< end).compactMap { items[$0] }, place - start)
    }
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

    /// What its key begins with, whatever the order and the filters.
    func root(_ client: JellyfinClient) -> String { "library/" + client.userID + library.id + "/" + (isMusic ? tab.rawValue : "") + "/" }

    func key(_ client: JellyfinClient) -> String {
        let query = options.query.merging(fixed) { $1 }.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value ?? "")" }.joined(separator: "&")
        return root(client) + query
    }

    /// Fetches titles by their IDs, for an order the server makes up anew each time. Genres always come in the same one, and only all together do they have their covers.
    func again(_ client: JellyfinClient) -> (([String]) async throws -> [Item])? {
        guard options.sort == .random, !(isMusic && tab == .genres) else { return nil }
        return { ids in try await client.items(["ids": ids.joined(separator: ","), "enableTotalRecordCount": "false"]).items }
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
    /// The list whose letters are shown, and how many of them could be counted.
    @State private var lettered = (list: "", count: 0)
    /// Which list and server changes the last complete letter counts cover.
    @State private var counted: (list: String, moves: Int, revision: Int)?

    private var query: LibraryQuery { LibraryQuery(library: library, options: options, fixed: fixed, isOwn: key == nil, tab: tab) }
    private var kind: String { query.kind }
    private var isMusic: Bool { query.isMusic }
    private var types: String? { query.types }

    private struct Key: Hashable { var id: String; var options: String; var tab: String; var revision: Int; var moves: Int; var ready: Bool }
    private var account: String { model.accounts.current?.id ?? "" }
    private var tabKey: String { account + "/" + library.id }
    private var loadKey: Key { Key(id: library.id, options: "\(options.query.sorted { $0.key < $1.key })", tab: tab.rawValue, revision: model.revision, moves: list.moves, ready: isReady) }

    var body: some View {
        Group {
            if isMusic, tab == .songs {
                PageScroll {
                    VStack(alignment: .leading, spacing: 22) { top; songs }.padding(.horizontal, metrics.margin).frame(maxWidth: .infinity, alignment: .leading)
                }
                .onPlacesInView { list.look(at: $0) }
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
        }
        .loads(id: [library.id, tab.rawValue, "\(isReady)"]) { if isReady { await loadFilters() } }
        .onChange(of: model.newestFirst) { if isReady { showNewest() } }
        .unfolds(showsFilters) { toggleFilters() }
        .loads(id: loadKey) { await load() }
        .onChange(of: options) { _, new in if isReady, new != passing { model.preferences.setLibraryOptions(new, key ?? library.id, account: account) } }
        .onChange(of: tab) { _, new in if isReady { model.preferences.lastTab[tabKey] = new.rawValue } }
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

    private var wanted: String? { model.client.map(query.key) }
    private var failure: String? { list.failure(of: wanted) }

    /// Everything over the list itself.
    private var top: some View {
        VStack(alignment: .leading, spacing: 22) {
            header
            if showsFilters { FilterPanel(options: $options, filters: filters, kind: kind).transition(.opacity.combined(with: .offset(y: -10))) }
            if let failure, list.key != wanted || list.items.count < min(list.count ?? 1, PagedItems.size + 1) {
                EmptyMessage(text: failure, button: "Try again") { model.refreshLibrary() }.padding(.top, 20)
            } else if list.count == 0 {
                EmptyMessage(text: options.filterCount > 0 ? "Nothing matches those filters." : "There's nothing here yet.",
                             button: options.filterCount > 0 ? "Clear filters" : nil) { options.clearFilters() }.padding(.top, 20)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var songs: some View {
        LazyVStack(spacing: 0) {
            ForEach(0 ..< (list.count ?? 0), id: \.self) { index in
                SongRow(item: list.items[index], number: nil, showsArt: true) { playSong(index) }
            }
        }
        .scrollTargetLayout()
    }

    private var grid: some View {
        let shape = shape, items = list.items
        // Empty places until it's known how many there are.
        return GridPage(width: metrics.card(shape), shape: shape, count: list.count ?? (failure == nil ? 24 : 0), goTo: place, looked: { list.look(at: $0) }) { top } cell: { index in
            guard let item = items[index] else { return nil }
            return Card(item: item, shape: shape, plays: item.type == "MusicVideo" || item.type == "Video", context: { item.isPhoto || item.isAudio ? list.run(around: index).items : [] })
        }
    }

    private var shape: Artwork.Shape { query.shape ?? list.items[0].map(Artwork.shape) ?? .poster }

    private func playSong(_ index: Int) {
        let songs = list.run(around: index)
        if !songs.items.isEmpty { model.play(songs.items, at: songs.index) }
    }

    // MARK: Loading

    private func load() async {
        guard isReady, let client = model.client else { return }
        let query = query, moves = list.moves
        await list.reset(key: query.key(client), root: query.root(client), again: query.again(client)) { start, limit in try await query.fetch(client, start, limit) }
        Stopwatch.note("library there")
        // This starts again when titles have moved.
        guard moves == list.moves else { return }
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
        if !Task.isCancelled, !Reach.isShort { model.prefetcher.further(list.loaded, shape, width: Artwork.pixels(metrics.poster), pages: false) }
    }

    /// Where each letter starts, found by counting what sorts before it.
    private func loadLetters(_ client: JellyfinClient) async {
        guard showsLetters else { (letters, lettered, counted) = ([], ("", 0), nil); return }
        let saved = "letters/" + query.key(client), now = (list: saved, moves: list.moves, revision: model.revision)
        if let counted, counted.list == saved {
            // A watched update alone needs no count. One count covers later pages of the same reload.
            if counted.moves == now.moves, counted.revision >= model.titleRevision { return }
            if counted.revision == now.revision, PageStore.shared.isFresh(saved, within: 600) { return self.counted = now }
        }
        if let known: [(letter: String, index: Int)] = PageStore.shared.value(saved) {
            withAnimation(Motion.arrive) { letters = known }
            lettered = (saved, 27)
            if counted?.list != saved, PageStore.shared.isFresh(saved, within: 600) { return counted = now }
        }
        if Reach.isShort { return }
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
        // When some of them didn't come, the last ones are better if there were more, and all of them are counted again the next time.
        if lettered.list == saved, found.count < lettered.count { return }
        lettered = (saved, found.count)
        let sorted = found.sorted { $0.1 == $1.1 ? $0.0 < $1.0 : $0.1 < $1.1 }
        // Drop letters that nothing starts with.
        let kept: [(letter: String, index: Int)] = sorted.enumerated().compactMap { place, entry in
            let next = place + 1 < sorted.count ? sorted[place + 1].1 : count
            return next > entry.1 ? (entry.0, entry.1) : nil
        }
        withAnimation(Motion.arrive) { letters = kept }
        guard found.count == 27 else { return }
        PageStore.shared.set(letters, saved)
        counted = now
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

// MARK: - Explore

/// Where someone looks around, or types what they're looking for.
struct SearchPage: View {
    typealias Group = (title: String, items: [Item])
    @Environment(AppModel.self) private var model
    @Environment(\.metrics) private var metrics
    @Environment(\.isActivePage) private var isActive
    @State private var text = ""
    /// What someone picked. Until then it's everything, as far as there's anything beyond the library.
    @State private var chosen: SearchScope?
    @State private var results: [Group] = []
    /// What was found in either of them, for going back and forth.
    @State private var kept: [SearchScope: (words: String, results: [Group])] = [:]
    /// Every film and show, so that the first results are there while the server is still searching.
    @State private var titles = Loaded<[Item]>(PageRequest.titles(user: PageStore.shared.user).key)
    @State private var librarySearch: LibrarySearch?
    @State private var searched: Search?
    @State private var failure: String?
    @State private var tries = 0
    /// The words someone pressed Return for before anything was found.
    @State private var returned: Search?
    /// Whether the last searches are on the page. They come with the cursor and stay, so that nothing moves away when that leaves.
    @State private var showsRecent = false
    @State private var isNearEnd = false
    @FocusState private var focused: Bool
    private var scope: SearchScope { chosen ?? (model.requests.isOn ? .everything : .library) }
    private var words: String { text.trimmingCharacters(in: .whitespaces) }
    /// At another address of the server it starts again, because the old one may never answer.
    private struct Search: Hashable { let words: String; let scope: SearchScope; let isOn: Bool; let tries: Int; let address: URL? }
    private var wanted: Search { Search(words: words, scope: scope, isOn: scope == .library || model.requests.isOn, tries: tries, address: model.client?.base) }

    /// Keep one answer per category through retries. An empty answer rules out even a matching local title.
    private final class LibrarySearch {
        let search: Search
        var hasTitles = false
        var categories: [String: [Item]] = [:]
        var rows: [Group] { categories.map { ($0.key, $0.value) } }
        init(_ search: Search) { self.search = search }
    }

    var body: some View {
        PageScroll {
            VStack(alignment: .leading, spacing: metrics.rowSpacing) {
                VStack(alignment: .leading, spacing: metrics.isCompact ? 4 : 8) {
                    field
                    HStack(spacing: 0) { ForEach(SearchScope.allCases, id: \.self) { option in TextOption(title: option.rawValue, isOn: scope == option, size: metrics.heading, dim: 0.5) { choose(option) } } }.padding(.leading, metrics.margin - 11)
                }
                // On a phone it takes the line where the other places have their title.
                .padding(.top, model.usesTabs ? -62 : 0)
                if !words.isEmpty, wanted.isOn { found } else if scope == .everything {
                    VStack(alignment: .leading, spacing: metrics.rowSpacing) {
                        if showsRecent, wanted.isOn { recent }
                        EverythingRows(isNearEnd: isNearEnd && isActive)
                    }
                    .transition(.opacity)
                } else { library.transition(.opacity) }
            }
            .animation(Motion.arrive, value: words.isEmpty)
        }
        .onScrollGeometryChange(for: Bool.self) { $0.contentSize.height - $0.visibleRect.maxY < $0.containerSize.height * 2 } action: { isNearEnd = $1 }
        .task(id: isActive && model.wantsToType) {
            guard isActive, model.wantsToType else { return }
            // Not while the page is still coming in.
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            focused = true
            model.wantsToType = false
        }
        .onChange(of: focused) { if focused, words.isEmpty { withAnimation(Motion.arrive) { showsRecent = true } } }
        // What's being looked through doesn't change under someone who has begun to type.
        .onChange(of: words.isEmpty) { if !words.isEmpty, chosen == nil { chosen = scope } }
        .onChange(of: model.topRequests) { if isActive, model.usesTabs { focused = true } }
        .onChange(of: isActive, initial: true) {
            model.requests.look(isActive)
            // Otherwise the keyboard comes back up along with the page.
            if isActive { model.remembered.refresh() } else {
                focused = false; showsRecent = false
                // Whoever has gone somewhere else meanwhile isn't waiting for the first result any more.
                returned = nil
            }
        }
        .onDisappear { model.requests.look(false) }
        .loads(id: 0) {
            guard let client = model.client else { return }
            await titles.load(.titles(user: client.userID), from: client)
        }
        .onChange(of: titles.value != nil) {
            if let found = librarySearch, found.search == wanted { includeTitles(in: found) }
        }
        .task(id: "\(model.revision) \(isActive)") { if isActive { await model.requests.prepare() } }
        .task(id: isActive && scope == .everything && !model.requests.open.isEmpty) { if isActive, scope == .everything, !model.requests.open.isEmpty { await model.requests.follow() } }
        .loads(id: wanted) { await search() }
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
            let suggested = model.requests.current(model.requests.suggested)
            recent
            if !suggested.isEmpty {
                VStack(alignment: .leading, spacing: 18) {
                    RowTitle("Suggested")
                    CardGrid(width: metrics.poster, ids: suggested.map(\.id)) { index in Card(item: suggested[index], shape: .poster, opened: { note(suggested[index]) }) }
                }
                .padding(.horizontal, metrics.margin)
            }
        }
    }

    @ViewBuilder private var recent: some View {
        let entries = model.remembered.memory.recent.prefix(metrics.isCompact ? 8 : Memory.mostRecent)
        if !entries.isEmpty { RecentList(entries: Array(entries)) { text = $0 }.padding(.horizontal, metrics.margin).transition(.opacity) }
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
        if searched == wanted, results.isEmpty || scope == .everything && failure != nil {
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
            chosen = new
            results = kept[new].flatMap { $0.words == words ? $0.results : nil } ?? []
        }
    }

    private func submit() {
        if !Platform.isMac {
            focused = false
            if !words.isEmpty, !results.isEmpty { model.remembered.change { $0.add(.init(words: words)) } }
        } else if scope == .everything, searched != wanted, results.first?.title != Self.own {
            // What's there is still for the words from before.
            returned = wanted
        } else { openFirst() }
    }

    private func openFirst() {
        returned = nil
        guard let first = results.first?.items.first else { return }
        if !first.isProgram { note(first) }
        model.open(first)
    }

    /// Keeps what was opened, which says more than the words that led to it. What isn't in the library can't be looked up by its ID later, so there the words have to do.
    private func note(_ item: Item) {
        let item = model.requests.resolve(item), words = words
        if item.isListed { if !words.isEmpty { model.remembered.change { $0.add(.init(words: words)) } }; return }
        model.remembered.change { $0.add(.init(item), replacing: words) }
    }

    /// What matches among the titles that are already here, with the ones that start with it first.
    static func matches(_ term: String, in titles: [Item]) -> [(title: String, items: [Item])] {
        [("Movies", "Movie"), ("Shows", "Series"), ("Collections", "BoxSet")].compactMap { title, type in
            let found = matches(term, in: titles) { $0.type == type }
            return found.isEmpty ? nil : (title, found)
        }
    }

    private static func matches(_ term: String, in titles: [Item], where isWanted: (Item) -> Bool) -> [Item] {
        func place(_ name: String?) -> Int? {
            guard let name, let range = name.range(of: term, options: [.caseInsensitive, .diacriticInsensitive]) else { return nil }
            return range.lowerBound == name.startIndex ? 0 : name[name.index(before: range.lowerBound)].isLetter ? 2 : 1
        }
        return titles.enumerated().compactMap { index, item in isWanted(item) ? (place(item.name) ?? place(item.originalTitle)).map { (rank: $0, index: index, item: item) } : nil }
            .sorted { ($0.rank, $0.index) < ($1.rank, $1.index) }.prefix(24).map(\.item)
    }

    /// The row with what's there already, among everything.
    private static let own = "In your library"

    /// What's in the library comes first, and then the rest there is without it.
    /// - Parameter copy: the library's own copy of a title, or the title itself.
    static func everything(_ term: String, titles: [Item], beyond: [Group], copy: (Item) -> Item) -> [Group] {
        var own = matches(term, in: titles) { ["Movie", "Series", "BoxSet"].contains($0.type) }, rest: [Group] = []
        var seen = Set(own.map(\.id))
        for group in beyond {
            var new: [Item] = []
            for item in group.items {
                let now = copy(item)
                if now.isListed { new.append(now) } else if seen.insert(now.id).inserted { own.append(now) }
            }
            if !new.isEmpty { rest.append((group.title, new)) }
        }
        return (own.isEmpty ? [] : [(Self.own, own)]) + rest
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

    /// Titles may arrive during a request or between attempts. Only search the list once for these words.
    private func includeTitles(in found: LibrarySearch) {
        guard !found.hasTitles, let titles = titles.value else { return }
        found.hasTitles = true
        let term = found.search.words
        let known = Self.matches(term, in: titles).filter { found.categories[$0.title] == nil }
        guard !known.isEmpty else { return }
        let hasAnswers = !found.categories.isEmpty
        for row in known { found.categories[row.title] = row.items }
        withAnimation(Motion.arrive) { results = hasAnswers ? Self.arranged(found.rows, for: term) : Self.early(known, on: results, for: term) }
    }

    private static func query(_ term: String, _ type: String) -> [String: String?] {
        let isOnTV = type == "LiveTvProgram"
        return ["searchTerm": term, "includeItemTypes": type, "recursive": "true", "limit": "24", "enableTotalRecordCount": "false", "minEndDate": isOnTV ? isoString(.now) : nil, "sortBy": isOnTV ? "StartDate" : nil, "fields": isOnTV ? "ChannelInfo,PrimaryImageAspectRatio" : nil]
    }

    private func search() async {
        let search = wanted, term = search.words
        if searched != search { searched = nil; librarySearch = nil }
        guard !term.isEmpty, let client = model.client else { return results = [] }
        if search.scope == .everything { return await searchEverything(search, client) }
        let found = librarySearch ?? LibrarySearch(search)
        librarySearch = found
        includeTitles(in: found)
        try? await Task.sleep(for: .milliseconds(180))
        guard !Task.isCancelled else { return }
        let groups = [("Movies", "Movie"), ("Shows", "Series"), ("Episodes", "Episode"), ("Collections", "BoxSet"), ("Videos", "Video,MusicVideo"), ("Albums", "MusicAlbum"),
                      ("Songs", "Audio"), ("Playlists", "Playlist"), ("Books", "Book,AudioBook"), ("On TV", "LiveTvProgram"), ("Channels", "LiveTvChannel")]
        // What's known stays wherever the server doesn't answer.
        var answered = 0, failed = 0
        await withTaskGroup(of: (String, [Item]?)?.self) { group in
            for entry in groups {
                group.addTask {
                    let items = try? await client.items(Self.query(term, entry.1)).items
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
                    if let items { found.categories[title] = items; answered += 1 } else { failed += 1 }
                    if answered + failed == groups.count + 2 { break }
                    if items == nil || answered > 1 { continue }
                } else {
                    withAnimation(Motion.arrive) { results = Self.arranged(found.rows, for: term) }
                }
                group.addTask { try? await Task.sleep(for: .seconds(1)); return nil }
            }
            group.cancelAll()
        }
        guard !Task.isCancelled else { return }
        withAnimation(Motion.arrive) {
            results = Self.arranged(found.rows, for: term)
            failure = failed == 0 ? nil : answered > 0 ? "Part of the search didn't work." : "Can't reach \(model.accounts.current?.serverName ?? "the server")."; searched = search
        }
    }

    private func searchEverything(_ search: Search, _ client: JellyfinClient) async {
        let requests = model.requests, term = search.words
        guard let seerr = requests.client, search.isOn else { return }
        func all(_ beyond: [Group]) -> [Group] { Self.everything(term, titles: titles.value ?? requests.catalog, beyond: beyond, copy: requests.resolve) }
        // What's in the library is known already. The rest of the last word's rows stay below it until the new ones are there.
        withAnimation(Motion.arrive) { results = all([]) + results.filter { $0.title != Self.own } }
        try? await Task.sleep(for: .milliseconds(180))
        guard !Task.isCancelled else { return }
        enum Part: Sendable { case beyond([SeerrTitle], [Group]), nothing(String), others([Group]), late }
        var beyond: [Group]?, others: [Group]?, trouble: String?, isLate = false
        await withTaskGroup(of: Part.self) { group in
            group.addTask {
                do {
                    async let ready: Void = requests.loadLibrary()
                    let found = try await seerr.everything(term)
                    await ready
                    return .beyond(found.found, found.groups)
                } catch { return .nothing(error.localizedDescription) }
            }
            group.addTask { .others(await Self.others(term, client)) }
            // Songs and episodes go below the rest, so they wait for it a little.
            group.addTask { try? await Task.sleep(for: .seconds(2.5)); return .late }
            for await part in group {
                guard !Task.isCancelled else { break }
                switch part {
                case let .beyond(found, groups): requests.learn(found); beyond = groups
                case let .nothing(message): trouble = message; beyond = []
                case let .others(groups): others = groups
                case .late: isLate = true
                }
                if beyond != nil || isLate { withAnimation(Motion.arrive) { failure = trouble; results = all(beyond ?? []) + (others ?? []) } }
                if beyond != nil, others != nil { break }
            }
            group.cancelAll()
        }
        guard !Task.isCancelled else { return }
        searched = search
        if returned == search { openFirst() }
    }

    /// What only a library has, such as songs. What doesn't come within a few seconds is left out.
    private static func others(_ term: String, _ client: JellyfinClient) async -> [Group] {
        let kinds = [("Episodes", "Episode"), ("Videos", "Video,MusicVideo"), ("Albums", "MusicAlbum"), ("Songs", "Audio"), ("Playlists", "Playlist"), ("Books", "Book,AudioBook"), ("On TV", "LiveTvProgram"), ("Channels", "LiveTvChannel")]
        return await withTaskGroup(of: Group?.self) { group in
            for (title, type) in kinds { group.addTask { (title, await (try? client.items(query(term, type)).items) ?? []) } }
            group.addTask { ("Artists", await (try? client.artists(parent: nil, albumArtistsOnly: false, query: ["searchTerm": term, "limit": "12"]).items) ?? []) }
            group.addTask { try? await Task.sleep(for: .seconds(4)); return nil }
            var found: [Group] = []
            for await answer in group {
                guard let answer else { break }
                found.append(answer)
                if found.count > kinds.count { break }
            }
            group.cancelAll()
            return order.compactMap { title in found.first { $0.title == title && !$0.items.isEmpty } }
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
        .loads(id: "\(model.revision)" + ids.sorted().joined()) {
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
