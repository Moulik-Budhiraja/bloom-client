import SwiftUI

/// What to look through on the Explore page.
enum SearchScope: String, CaseIterable { case everything = "Everything", library = "Library" }

/// What there is beyond the library, before anything is typed. It goes on for as long as someone scrolls.
struct EverythingRows: View {
    @Environment(AppModel.self) private var model
    @Environment(\.metrics) private var metrics
    /// Whether the end of the page is nearly in view.
    let isNearEnd: Bool

    private enum Line: Identifiable {
        case titles(TitleRow), taste
        var id: String { switch self { case let .titles(row): row.id; case .taste: "taste" } }
    }
    private struct End: Hashable { let isNear: Bool; let count: Int; let isOn: Bool }

    private var lines: [Line] {
        let requests = model.requests
        let rows = (requests.rows + requests.explorer.rows).map { row in var row = row; row.items = requests.current(row.items); return row }.filter { !$0.items.isEmpty }
        guard !requests.tastes.isEmpty, !rows.isEmpty else { return rows.map(Line.titles) }
        // What they like comes right below what's picked for them.
        let first = rows.prefix { $0.category == .forYou }.count
        return rows.prefix(first).map(Line.titles) + [.taste] + rows.dropFirst(first).map(Line.titles)
    }

    var body: some View {
        let requests = model.requests, explorer = requests.explorer
        if !requests.isOn { SeerrDoor().padding(.horizontal, metrics.margin) } else {
            VStack(alignment: .leading, spacing: 0) {
                RowStack(lines, isEndless: true) { line in
                    switch line {
                    case let .titles(row): titles(row)
                    case .taste: TasteRow()
                    }
                }
                if requests.rows.isEmpty, requests.hasGathered { Text("No recommendations right now.").font(.ui(metrics.reading, 560)).foregroundStyle(Theme.soft).padding(.horizontal, metrics.margin) }
                else if requests.rows.isEmpty || !explorer.isDone { Spinner().frame(maxWidth: .infinity).padding(.top, 60) }
            }
            .loads(id: End(isNear: isNearEnd && !requests.rows.isEmpty, count: explorer.rows.count, isOn: requests.isOn)) {
                guard isNearEnd, !requests.rows.isEmpty else { return }
                for pause in [4, 15, 60] {
                    await explorer.more()
                    guard explorer.isStuck, !Task.isCancelled else { return }
                    try? await Task.sleep(for: .seconds(pause))
                }
            }
        }
    }

    private func titles(_ row: TitleRow) -> some View {
        let open = row.category.map { category in { model.open(category) } }
        return Row(data: row.items, cellWidth: metrics.poster, more: open, label: {
            if let open { RowLink(row.title, action: open) } else { RowTitle(row.title) }
        }) { item in Card(item: item, shape: .poster, width: metrics.poster) }
    }
}

/// What someone likes, as pictures that lead to more of it.
private struct TasteRow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.metrics) private var metrics
    var body: some View {
        // People have portraits instead, which don't go with these.
        let tiles = model.requests.tastes.filter { $0.category.kind != .person && $0.backdrop != nil }.prefix(16)
        if !tiles.isEmpty {
            Row(data: Array(tiles), cellWidth: metrics.still, more: { model.open(.taste) }, label: { RowLink("Your taste") { model.open(.taste) } }) { .taste($0, width: metrics.still, model) }
        }
    }
}

extension Card {
    /// Something someone likes.
    @MainActor static func taste(_ tile: TasteTile, width: CGFloat?, _ model: AppModel) -> Card {
        let isPerson = tile.category.kind == .person
        var item = Item(id: "taste/" + tile.id, name: tile.category.name)
        item.listing = Listing(id: 0, poster: tile.category.picture, backdrop: tile.backdrop)
        return Card(item: item, shape: isPerson ? .poster : .wide, width: width, title: tile.category.name, subtitle: tile.about, action: { model.open(tile.category) }, isFromTop: isPerson, isNamed: true, hasMenu: false)
    }
}

extension AppModel {
    /// Everything of one kind. A person has a page already.
    func open(_ category: Category) {
        guard category.kind == .person, let number = Int(category.key) else { return open(.category(category)) }
        open(.person(Item(SeerrPerson(id: number, name: category.name, profilePath: category.picture))))
    }
}

extension SeerrClient {
    /// Everything that matches, in groups, with the one that has the best match first.
    func everything(_ words: String) async throws -> (groups: [(title: String, items: [Item])], found: [SeerrTitle]) {
        async let first = search(words)
        async let second = try? search(words, page: 2)
        var seen = Set<String>()
        let found = try await (first + (second ?? [])).filter { $0.adult != true && seen.insert("\($0.mediaType ?? "")\($0.id)").inserted }
        return (Self.groups(found, words), found)
    }

    static func groups(_ found: [SeerrTitle], _ words: String) -> [(title: String, items: [Item])] {
        // One without a cover is hardly ever what someone looks for, unless it has the very name.
        let shown = found.filter { $0.posterPath != nil || $0.profilePath != nil || $0.called.localizedCaseInsensitiveCompare(words) == .orderedSame }
        var groups = [("Movies", "movie"), ("Shows", "tv"), ("People", "person")].map { title, kind in (title: title, kind: kind, items: shown.filter { $0.mediaType == kind }.compactMap { Item($0) }) }.filter { !$0.items.isEmpty }
        if let best = shown.first?.mediaType, let place = groups.firstIndex(where: { $0.kind == best }) { groups.insert(groups.remove(at: place), at: 0) }
        return groups.map { ($0.title, $0.items) }
    }
}
