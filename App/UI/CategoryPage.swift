import SwiftUI

/// Everything of one kind, which goes on for as long as someone scrolls.
struct CategoryPage: View {
    @Environment(AppModel.self) private var model
    @Environment(\.metrics) private var metrics
    let category: Category
    @State private var shows: Bool?
    @State private var feeds = Feeds()
    /// Whether the last titles that are there are nearly in view.
    @State private var isNearEnd = true

    init(_ category: Category) { self.category = category }

    /// The lists that were looked at, so that nobody loses their place by looking at only the films for a moment.
    @MainActor private final class Feeds {
        private var all: [Bool?: CategoryFeed] = [:]
        /// How far into the list someone has scrolled.
        var end = 0
        func feed(_ category: Category, _ shows: Bool?, _ requests: Requests) -> CategoryFeed {
            if let feed = all[shows] { return feed }
            let feed = CategoryFeed(category, shows: shows, start: requests.items(of: category))
            all[shows] = feed
            return feed
        }
    }
    private struct Load: Hashable { let shows: Bool?; let isNearEnd: Bool; let isOn: Bool }

    var body: some View {
        let requests = model.requests, feed = feeds.feed(category, shows, requests), items = feed.items
        GridPage(width: metrics.poster, shape: .poster, count: items.count + (feed.isDone || feed.failure != nil && items.isEmpty || !requests.isOn ? 0 : items.isEmpty ? 24 : 12),
                 looked: { places in feeds.end = places.upperBound; look(feed) },
                 header: { header(feed) }) { place in place < items.count ? Card(item: requests.resolve(items[place]), shape: .poster) : nil }
            .loads(id: Load(shows: shows, isNearEnd: isNearEnd, isOn: requests.isOn)) {
                await requests.loadLibrary()
                var pauses = [4, 15, 60]
                while !Task.isCancelled, requests.isOn, requests.client != nil, !feed.isDone, feeds.end > feed.items.count - Self.ahead {
                    await feed.more(requests)
                    guard feed.failure != nil else { continue }
                    // Without any titles there's a button for that.
                    if feed.items.isEmpty || pauses.isEmpty { return }
                    try? await Task.sleep(for: .seconds(pauses.removeFirst()))
                }
                if !Task.isCancelled { look(feed) }
            }
            .onChange(of: shows) { feeds.end = 0; isNearEnd = true }
    }

    /// How many titles there should be below the ones in view.
    private static let ahead = 45

    private func look(_ feed: CategoryFeed) {
        let isNear = feeds.end > feed.items.count - Self.ahead
        if isNear != isNearEnd { isNearEnd = isNear }
    }

    @ViewBuilder private func header(_ feed: CategoryFeed) -> some View {
        AdaptiveStack(alignment: .firstTextBaseline, spacing: metrics.isCompact ? 6 : 24) {
            PageTitle(category.name, lines: metrics.isCompact ? 3 : 1)
            if category.hasBoth || category.isTaste {
                HStack(spacing: 0) {
                    if category.hasBoth {
                        ForEach([nil, false, true] as [Bool?], id: \.self) { kind in
                            TextOption(title: kind.map { $0 ? "Shows" : "Movies" } ?? "All", isOn: shows == kind, size: metrics.nav) { withAnimation(Motion.arrive) { shows = kind } }
                        }
                    }
                    Spacer(minLength: 0)
                    if category.isTaste { Thumbs(category: category) }
                }
                .padding(.leading, category.hasBoth ? -11 : 0)
                .frame(minHeight: metrics.isCompact ? 44 : nil)
            }
        }
        if !model.requests.isOn { SeerrDoor() }
        else if feed.items.isEmpty, let failure = feed.failure { EmptyMessage(text: failure, button: "Try again") { Task { await feed.more(model.requests) } } }
        else if feed.items.isEmpty, feed.isDone { EmptyMessage(text: "Nothing here right now.") }
    }
}

/// Whether someone wants more or less of a kind of titles.
struct Thumbs: View {
    @Environment(AppModel.self) private var model
    let category: Category
    var body: some View {
        let requests = model.requests, likes = requests.choices.value.likes(category)
        HStack(spacing: Platform.isMac ? 8 : 2) {
            IconButton(likes == true ? "hand.thumbsup.fill" : "hand.thumbsup", "More like this", size: 20, box: 44, isOn: likes == true) { requests.say(likes == true ? nil : true, category) }
            IconButton(likes == false ? "hand.thumbsdown.fill" : "hand.thumbsdown", "Not for me", size: 20, box: 44, isOn: likes == false) { requests.say(likes == false ? nil : false, category) }
        }
        .padding(.trailing, -10)
    }
}

/// What someone likes, going by what they watch and what they've said.
struct TastePage: View {
    @Environment(AppModel.self) private var model
    @Environment(\.metrics) private var metrics
    @Environment(\.isActivePage) private var isActive

    private static let groups: [(title: String, kinds: Set<Category.Kind>)] = [("Themes", [.theme]), ("Genres", [.genre]), ("People", [.person]), ("Studios", [.studio]), ("Decades and languages", [.decade, .language])]

    var body: some View {
        let requests = model.requests, disliked = requests.choices.value.disliked
        PageScroll {
            VStack(alignment: .leading, spacing: 22) {
                PageTitle("Your taste")
                if !requests.isOn { SeerrDoor() }
                else if requests.tastes.isEmpty, disliked.isEmpty {
                    if requests.hasGathered { EmptyMessage(text: "What you like shows up here once you've watched a few films and shows.") } else { Spinner().frame(maxWidth: .infinity).padding(.top, 60) }
                }
                ForEach(Self.groups, id: \.title) { group in
                    let tiles = requests.tastes.filter { group.kinds.contains($0.category.kind) }, width = group.title == "People" ? metrics.person : metrics.still
                    if !tiles.isEmpty {
                        VStack(alignment: .leading, spacing: 18) {
                            RowTitle(group.title)
                            CardGrid(width: width, ids: tiles.map(\.id)) { .taste(tiles[$0], width: nil, model) }
                        }
                        .padding(.bottom, 22)
                    }
                }
                if !disliked.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        RowTitle("Not for me")
                        ForEach(disliked) { category in
                            HStack(spacing: 6) {
                                Button { model.open(category) } label: { Text(category.name).font(.ui(metrics.body * 1.05, 560)).foregroundStyle(Theme.ink).lineLimit(1).frame(minHeight: 44).contentShape(Rectangle()) }.buttonStyle(PlainPress(scale: 1))
                                IconButton("xmark", "Allow \(category.name) again", size: 14, box: 40) { requests.say(nil, category) }.opacity(0.7)
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, metrics.margin)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .task(id: "\(model.revision) \(isActive) \(requests.isOn)") { if isActive { await requests.prepare() } }
    }
}
