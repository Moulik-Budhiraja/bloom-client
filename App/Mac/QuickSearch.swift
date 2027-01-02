import SwiftUI

extension AppModel {
    var canQuickSearch: Bool {
        client != nil && accounts.locked == nil && sizes == nil && requests.seasons == nil
            && notice?.placeholder == nil && notice?.answers.isEmpty != false
    }

    func toggleQuickSearch() {
        guard canQuickSearch, quickSearch == nil else { return quickSearch = nil }
        wantsToType = false
        let search = QuickSearch()
        search.showRecent(in: self)
        quickSearch = search
    }
}

/// One invocation of ⌘K. A new query immediately retires the old selection, even before its first answer.
@MainActor @Observable final class QuickSearch {
    struct Row: Identifiable {
        let title: String
        let item: Item?
        var id: String { item?.id ?? "words/" + title }
    }

    var text = "" {
        didSet {
            let oldWords = oldValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard words != oldWords else { return }
            // Keep the list in place through consecutive edits, even if the last search never answered.
            let oldRows = oldWords.isEmpty ? recent : results
            if words.isEmpty { previous = nil }
            else if !oldRows.isEmpty || finished { previous = (oldRows, selected, failed) }
            local = []; library = []; beyond = []; results = []
            selected = nil; submitted = false; finished = false; failed = false
        }
    }
    var words: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
    var recent: [Row] = []
    @ObservationIgnored private var local: [Item] = []
    @ObservationIgnored private var library: [Item] = []
    @ObservationIgnored private var beyond: [Item] = []
    private var selected: String?
    private var submitted = false
    private(set) var finished = false
    private(set) var failed = false

    private var results: [Row] = []
    var rows: [Row] { words.isEmpty ? recent : results }

    // Old rows are for display only. Return and clicks must never open a stale match.
    private var previous: (rows: [Row], selected: String?, failed: Bool)?
    var waiting: Bool { !words.isEmpty && rows.isEmpty && !finished }
    var displayedRows: [Row] { waiting ? previous?.rows ?? [] : rows }
    var highlightedID: String? { waiting ? previous?.selected ?? previous?.rows.first?.id : choice?.id }
    var emptyMessage: String? {
        guard !words.isEmpty, displayedRows.isEmpty, finished || previous != nil else { return nil }
        return (finished ? failed : previous?.failed == true) ? "Couldn’t finish searching." : "No results"
    }

    func showRecent(in model: AppModel, items: [Item] = []) {
        recent = model.remembered.memory.recent.map { entry in
            let item = entry.item.flatMap { id in items.first { $0.id == id } ?? model.requests.copies[id] }
            return Row(title: entry.words ?? entry.name ?? "", item: item ?? entry.placeholder)
        }
    }

    private func update(in model: AppModel) {
        // A listing may now have a Jellyfin ID. Keep the same film selected.
        if let selected, let item = results.first(where: { $0.id == selected })?.item {
            self.selected = model.requests.resolve(item).id
        }
        var seen = Set<String>()
        results = (local + library + beyond.map(model.requests.resolve)).compactMap {
            seen.insert($0.id).inserted ? Row(title: $0.title, item: $0) : nil
        }
    }

    var choice: Row? {
        let rows = rows
        return rows.first { $0.id == selected } ?? rows.first
    }

    func move(_ delta: Int) {
        let rows = rows
        guard !rows.isEmpty else { return }
        submitted = false
        let index = rows.firstIndex { $0.id == selected } ?? 0
        selected = rows[min(rows.count - 1, max(0, index + delta))].id
    }

    func open(_ row: Row?, in model: AppModel) {
        guard model.quickSearch === self, model.canQuickSearch else { return }
        guard let id = row?.id else { submitted = waiting; return }
        guard let row = rows.first(where: { $0.id == id }) else { return }
        guard let item = row.item else { text = row.title; return }
        if model.playback.showsPlayer { model.closePlayer() }
        model.trailer = nil; model.photo = nil; model.book = nil; model.wrapped = nil; model.enlarged = nil
        model.rememberSearch(item, words: words)
        model.open(item)
        withAnimation(Motion.turn) { model.quickSearch = nil }
    }

    /// Scan the cached catalog away from the text field's event loop.
    nonisolated private static func matches(_ term: String, in catalog: [Item]) async -> [Item] {
        SearchPage.matches(term, in: catalog) { _ in true }
    }

    func match(_ catalog: [Item], in model: AppModel) async {
        let term = words
        guard !term.isEmpty else { return }
        let hits = await Self.matches(term, in: catalog)
        guard !Task.isCancelled, term == words, model.quickSearch === self else { return }
        local = hits
        update(in: model)
        if submitted, let choice { open(choice, in: model) }
    }

    func search(in model: AppModel) async {
        let term = words
        guard !term.isEmpty, let client = model.client else { return }
        try? await Task.sleep(for: .milliseconds(150))
        guard !Task.isCancelled, term == words, model.quickSearch === self else { return }
        let seerr = model.requests.isOn ? model.requests.client : nil
        finished = false; failed = false
        if seerr == nil { beyond = [] }
        enum Part: Sendable {
            case library([Item]?), people([Item]), artists([Item]), listings([SeerrTitle]?)
        }
        await withTaskGroup(of: Part.self) { group in
            group.addTask {
                let types = "Movie,Series,BoxSet,Episode,Video,MusicVideo,MusicAlbum,Audio,Playlist,Book,AudioBook,LiveTvChannel"
                return .library(try? await client.items(["searchTerm": term, "recursive": "true", "includeItemTypes": types, "limit": "24"]).items)
            }
            group.addTask { .artists((try? await client.artists(parent: nil, albumArtistsOnly: false, query: ["searchTerm": term, "limit": "6"]).items) ?? []) }
            if let seerr { group.addTask { .listings(try? await seerr.search(term)) } }
            else { group.addTask { .people((try? await client.people(search: term, limit: 6)) ?? []) } }
            var items: [Item]?, people: [Item] = [], artists: [Item] = []
            for await part in group {
                guard !Task.isCancelled, model.quickSearch === self, term == words else { group.cancelAll(); return }
                switch part {
                case .library(let found): items = found ?? []; failed = failed || found == nil
                case .people(let found): people = found
                case .artists(let found): artists = found
                case .listings(let found):
                    failed = failed || found == nil
                    let safe = (found ?? []).filter { $0.adult != true }
                    model.requests.learn(safe)
                    beyond = SeerrClient.groups(safe, term).flatMap(\.items)
                }
                library = (items ?? []) + artists + people
                update(in: model)
                if submitted, items != nil, let choice {
                    open(choice, in: model)
                    group.cancelAll()
                    return
                }
            }
        }
        guard !Task.isCancelled, model.quickSearch === self, term == words else { return }
        finished = true
        if submitted { open(choice, in: model) }
    }
}

struct QuickSearchMenu: View {
    @Environment(AppModel.self) private var model
    @Environment(\.metrics) private var metrics
    @Bindable var search: QuickSearch
    @FocusState private var focused: Bool
    @State private var hovered: String?
    @State private var previewed: Item?
    @State private var showProgress = false
    private var rowHeight: CGFloat { max(62, 42 * metrics.text + 16) }
    private var top: CGFloat { min(180, metrics.height * 0.16) }

    private var previewTarget: Item? {
        let candidate = hovered.flatMap { id in search.displayedRows.first { $0.id == id }?.item } ?? search.choice?.item
        guard let candidate, !candidate.isListed, candidate.isVideo || candidate.isAudio || candidate.type == "Series" else { return nil }
        return candidate
    }

    var body: some View {
        ZStack(alignment: .top) {
            Color.black.opacity(0.42).onTapGesture { model.quickSearch = nil }
            VStack(spacing: 0) {
                field
                if !search.displayedRows.isEmpty {
                    Divider()
                    results
                        .accessibilityHidden(search.waiting)
                        .opacity(search.waiting && showProgress ? 0.55 : 1)
                } else if let message = search.emptyMessage {
                    Divider()
                    Text(search.waiting && showProgress ? "Searching…" : message)
                        .font(.ui(metrics.body, 500)).foregroundStyle(Theme.soft).padding(20)
                }
            }
            .padding(.horizontal, 8).frame(width: min(580, metrics.width - 48))
            .background(Color(white: 0.14), in: RoundedRectangle(cornerRadius: 18))
            .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(Theme.ink.opacity(0.12)))
            .shadow(color: .black.opacity(0.3), radius: 22, y: 8)
            .padding(.top, top)
        }
        .onAppear { focused = true; model.remembered.refresh() }
        .accessibilityAction(.escape) { model.quickSearch = nil }
        .task { await model.requests.loadLibrary() }
        .task(id: model.remembered.memory.recent) {
            let ids = model.remembered.memory.recent.compactMap(\.item)
            search.showRecent(in: model)
            if !ids.isEmpty, let items = try? await model.client?.items(["ids": ids.joined(separator: ","), "enableTotalRecordCount": "false"]).items, !Task.isCancelled {
                search.showRecent(in: model, items: items)
            }
        }
        .task(id: Catalog(words: search.words, titles: model.requests.catalog)) { await search.match(model.requests.catalog, in: model) }
        .task(id: Query(words: search.words, address: model.client?.base, includesSeerr: model.requests.isOn)) {
            await search.search(in: model)
        }
        .onChange(of: previewTarget?.id, initial: true) { _, _ in
            if let old = previewed, old.id != previewTarget?.id { model.prefetcher.point(at: old, false, plays: false) }
            previewed = previewTarget
            if let target = previewTarget { model.prefetcher.point(at: target, true, plays: false) }
        }
        .onDisappear {
            if let old = previewed { model.prefetcher.point(at: old, false, plays: false); previewed = nil }
        }
    }

    private struct Query: Equatable { let words: String; let address: URL?; let includesSeerr: Bool }
    private struct Catalog: Equatable { let words: String; let titles: [Item] }

    private var field: some View {
        HStack(spacing: 14) {
            Image(systemName: "magnifyingglass").font(.system(size: 20, weight: .medium)).foregroundStyle(Theme.soft)
            TextField("Search", text: $search.text)
                .textFieldStyle(.plain).font(.ui(22 * metrics.text, 500)).foregroundStyle(Theme.ink)
                .focused($focused).autocorrectionDisabled().onSubmit { search.open(search.choice, in: model) }
            if search.waiting && showProgress { ProgressView().controlSize(.small) }
        }
        .frame(height: 65).padding(.horizontal, 14)
        .task(id: search.waiting) {
            showProgress = false
            guard search.waiting else { return }
            try? await Task.sleep(for: .milliseconds(250))
            if !Task.isCancelled { showProgress = true }
        }
    }

    private var results: some View {
        let rows = search.displayedRows, selected = search.highlightedID
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(rows) { row in
                        Button { search.open(row, in: model); focused = true } label: {
                            HStack(spacing: 13) {
                                picture(row.item).frame(width: 32, height: 46)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(row.title).font(.ui(16 * metrics.text, 600)).foregroundStyle(Theme.ink)
                                    if let item = row.item { Text(item.searchDetail).font(.ui(14 * metrics.text, 500)).foregroundStyle(Theme.soft) }
                                }.lineLimit(1)
                                Spacer(minLength: 0)
                                if row.item?.isListed == true { Image(systemName: "plus") }
                                if row.id == selected { Image(systemName: "return") }
                            }
                            .foregroundStyle(Theme.soft).padding(.horizontal, 12).frame(height: rowHeight)
                            .background(Theme.ink.opacity(row.id == selected ? 0.12 : hovered == row.id ? 0.06 : 0), in: RoundedRectangle(cornerRadius: 11))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).accessibilityAddTraits(row.id == selected ? .isSelected : [])
                        .onHover { inside in if inside { hovered = row.id } else if hovered == row.id { hovered = nil } }
                    }
                }
            }
            .frame(height: min(CGFloat(rows.count) * rowHeight, metrics.height - top - 120, 7 * rowHeight))
            .onChange(of: rows.firstIndex { $0.id == selected }) { if let selected { proxy.scrollTo(selected) } }
        }
        .padding(.vertical, 8)
    }

    @ViewBuilder private func picture(_ item: Item?) -> some View {
        if let item, let client = model.client {
            let square = Artwork.shape(item) == .square || item.type == "Person"
            ZStack { Cover(item: item, url: Artwork.poster(item, client: client, width: 100)) }
                .frame(width: 32, height: square ? 32 : 46)
                .clipShape(RoundedRectangle(cornerRadius: item.type == "Person" || item.type == "MusicArtist" ? 16 : 5))
        } else { Image(systemName: "clock.arrow.circlepath") }
    }
}
