import SwiftUI

/// What to look through while searching.
enum SearchScope: String, CaseIterable { case library = "Library", everything = "Everything" }

/// What there is beyond the library, before anything is typed.
struct EverythingRows: View {
    @Environment(AppModel.self) private var model
    @Environment(\.metrics) private var metrics
    var body: some View {
        let requests = model.requests
        if !requests.isOn { SeerrDoor().padding(.horizontal, metrics.margin) } else {
            let coming = RequestsPage.titles(requests.open).filter { requests.library[$0] == nil }.compactMap(requests.item)
            let rows = [TitleRow(title: Self.requested, items: coming)] + requests.rows.map { TitleRow(title: $0.title, items: requests.current($0.items)) }
            RowStack(rows.filter { !$0.items.isEmpty }) { row in
                Row(data: row.items, cellWidth: metrics.poster, label: {
                    if row.title == Self.requested { Button { model.open(.requests) } label: { RowTitle(row.title) }.buttonStyle(PlainPress(scale: 1)) } else { RowTitle(row.title) }
                }) { item in Card(item: item, shape: .poster, width: metrics.poster) }
            }
            if requests.rows.isEmpty {
                if requests.hasGathered { Text("No recommendations right now.").font(.ui(metrics.reading, 560)).foregroundStyle(Theme.soft).padding(.horizontal, metrics.margin) }
                else { Spinner().frame(maxWidth: .infinity).padding(.top, 60) }
            }
        }
    }

    /// What's on its way comes first, and its title leads to all of it.
    private static let requested = "Requested"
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
