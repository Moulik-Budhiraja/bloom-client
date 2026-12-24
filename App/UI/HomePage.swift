import SwiftUI

struct HomeData: Codable, Equatable, Sendable {
    struct Shelf: Codable, Equatable, Sendable, Identifiable { var library: Item; var items: [Item]; var id: String { library.id } }
    var resume: [Item] = []
    var next: [Item] = []
    var listen: [Item] = []
    var latest: [Shelf] = []
    var recording: [Item] = []
    var onNow: [Item] = []
    var isEmpty: Bool { resume.isEmpty && next.isEmpty && listen.isEmpty && latest.isEmpty && recording.isEmpty && onNow.isEmpty }
}

struct HomePage: View {
    @Environment(AppModel.self) private var model
    @Environment(\.metrics) private var metrics
    @Environment(\.isActivePage) private var isActive
    @State private var home = Loaded<HomeData>("home/" + PageStore.shared.account)

    private struct Key: Hashable { var account: String?; var revision: Int; var libraries: [String]; var sections: [HomeSection]; var days: Int; var rewatch: Bool }
    private var key: Key {
        Key(account: model.accounts.current?.id, revision: model.revision, libraries: model.libraries.map(\.id), sections: model.preferences.homeSections,
            days: model.preferences.nextUpDays, rewatch: model.preferences.nextUpRewatching)
    }

    var body: some View {
        PageScroll {
            VStack(alignment: .leading, spacing: metrics.rowSpacing) {
                if let data = home.value.map(shown), !data.isEmpty {
                    RowStack(lines(data)) { row($0, data) }.onAppear { Stopwatch.launch("home has its rows") }
                } else if let failure = home.failure {
                    EmptyMessage(text: failure, button: "Try again") { model.libraryChanged() }.padding(.horizontal, metrics.margin)
                    if !Downloads.shared.entries.isEmpty {
                        TextOption(title: "Open downloads", isOn: true) { model.jump(to: .downloads) }.padding(.horizontal, metrics.margin - 11)
                    }
                } else if home.value != nil {
                    EmptyMessage(text: "This server has nothing to watch yet.").padding(.horizontal, metrics.margin)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .onAppear { Stopwatch.launch("home there, \(home.value == nil ? "empty" : "filled")") }
        .onChange(of: isActive ? home.value.map { Self.likely(shown($0)) } ?? [] : [], initial: true) { _, items in model.prefetcher.offer(items) }
        .onDisappear { model.prefetcher.offer([]) }
        .task(id: key) {
            await load()
            noteCovers()
            Stopwatch.launch("home up to date")
            prefetch()
            // Programs change by themselves, and titles arrive from other places.
            while !Task.isCancelled {
                let isLive = home.value.map { !$0.onNow.isEmpty || !$0.recording.isEmpty } ?? false
                try? await Task.sleep(for: .seconds(isLive ? 60 : 300))
                if !Task.isCancelled, !model.playback.showsPlayer { await load() }
            }
        }
    }

    /// What someone who opens the app is most likely to carry on with.
    nonisolated static func likely(_ data: HomeData) -> [Item] { Array((data.resume.prefix(3) + data.next.prefix(3)).filter(\.isVideo)) }

    /// Remembers which covers are on the first screen, for the next start.
    private func noteCovers() {
        guard !Platform.isMac, let account = model.accounts.current?.id, let data = home.value.map(shown) else { return }
        let cards = lines(data).prefix(3).flatMap { line -> [Card] in
            switch line {
            case .resume: data.resume.prefix(3).map { .watch($0, width: metrics.wide, model) }
            case .next: data.next.prefix(4).map { .watch($0, width: metrics.still, model) }
            case let .latest(shelf):
                shelf.items.prefix(5).map { let shape = Artwork.shape(shelf.items[0]); return Card(item: $0, shape: shape, width: metrics.card(shape)) }
            default: []
            }
        }
        let covers = cards.compactMap { $0.url(model, metrics) }
        Task { await DiskCache.shared.write(covers, HeadStart.coversKey(account)) }
    }

    /// Without what was taken out of it.
    private func shown(_ data: HomeData) -> HomeData {
        var data = data
        data.resume.removeAll { !model.isShown($0, in: .watching) }
        data.next.removeAll { !model.isShown($0, in: .next) }
        data.listen.removeAll { !model.isShown($0, in: .listening) }
        return data
    }

    private enum Line: Identifiable {
        case resume, next, recording, onNow, listen
        case latest(HomeData.Shelf)
        var id: String { if case let .latest(shelf) = self { "latest/" + shelf.id } else { "\(self)" } }
    }

    private func lines(_ data: HomeData) -> [Line] {
        model.preferences.homeSections.flatMap { section -> [Line] in
            switch section {
            case .continueWatching: (data.resume.isEmpty ? [] : [.resume]) + (data.next.isEmpty ? [] : [.next])
            case .latest: data.latest.map { .latest($0) }
            case .recordings: data.recording.isEmpty ? [] : [.recording]
            case .liveTV: data.onNow.isEmpty ? [] : [.onNow]
            case .resumeAudio: data.listen.isEmpty ? [] : [.listen]
            }
        }
    }

    @ViewBuilder private func row(_ line: Line, _ data: HomeData) -> some View {
        switch line {
        case .resume: Row(data: data.resume, cellWidth: metrics.wide, label: { RowTitle("Continue watching") }) { .watch($0, width: metrics.wide, model, extra: model.withdrawing($0, from: .watching)) }
        case .next: Row(data: data.next, cellWidth: metrics.still, label: { RowTitle("Next up") }) { .watch($0, width: metrics.still, model, extra: model.withdrawing($0, from: .next)) }
        case let .latest(shelf):
            let shape = Artwork.shape(shelf.items[0]), width = metrics.card(shape)
            Row(data: shelf.items, cellWidth: width, label: {
                Button { model.jumpToNewest(shelf.library) } label: { RowTitle("Recently added in \(shelf.library.title)") }.buttonStyle(PlainPress(scale: 1))
            }) { item in Card(item: item, shape: shape, width: width, subtitle: Self.latestLine(item)) }
        case .recording: Row(data: data.recording, cellWidth: metrics.still, label: { RowTitle("Recording now") }) { Card(item: $0, shape: .wide, width: metrics.still, plays: true) }
        case .onNow:
            Row(data: data.onNow, cellWidth: metrics.still, label: { RowTitle("On now") }) { item in
                Card(item: item, shape: .wide, width: metrics.still, subtitle: item.channelName, plays: true, action: { if let id = item.channelId { model.play(Item(id: id, name: item.channelName, type: "TvChannel")) } })
            }
        case .listen: Row(data: data.listen, cellWidth: metrics.square, label: { RowTitle("Continue listening") }) { Card(item: $0, shape: .square, width: metrics.square, plays: true, extra: model.withdrawing($0, from: .listening)) }
        }
    }

    /// "9 unwatched" for shows, and the year for everything else.
    nonisolated static func latestLine(_ item: Item) -> String {
        let unwatched = item.userData?.unplayedItemCount.flatMap { $0 > 0 ? "\($0) unwatched" : nil }
        if item.type == "Season", item.seriesName != nil { return [item.title, unwatched].compactMap { $0 }.joined(separator: " · ") }
        if item.type == "Series", let unwatched { return unwatched }
        if item.isBook { return item.albumArtist ?? item.people?.first?.name ?? item.yearLine ?? "" }
        return item.subtitle
    }

    private static func shelves(_ libraries: [Item], _ client: JellyfinClient) async -> [HomeData.Shelf] {
        await withTaskGroup(of: (Int, HomeData.Shelf?).self) { group in
            // Something to watch comes before things to read or hear.
            let order = ["movies": 0, "tvshows": 1, "homevideos": 3, "music": 4, "musicvideos": 5, "books": 6]
            for (place, library) in libraries.enumerated() where !["livetv", "boxsets", "playlists", "folders"].contains(library.collectionType ?? "") {
                let index = (order[library.collectionType ?? ""] ?? 2) * 1000 + place
                group.addTask {
                    let items = (try? await client.latest(in: library)) ?? []
                    return (index, items.isEmpty ? nil : HomeData.Shelf(library: library, items: items))
                }
            }
            var found: [(Int, HomeData.Shelf)] = []
            for await (index, shelf) in group { if let shelf { found.append((index, shelf)) } }
            return found.sorted { $0.0 < $1.0 }.map(\.1)
        }
    }

    /// Jellyfin 10.8 lists a title once for each of its files that was started, and again for the title itself. The one with the progress is the one to carry on.
    nonisolated static func withoutVersions(_ items: [Item]) -> [Item] {
        var best: [[String]: Item] = [:], order: [[String]] = []
        for item in items {
            let key = titleKey(item)
            if let other = best[key] {
                if (other.userData?.playbackPositionTicks ?? 0) == 0, (item.userData?.playbackPositionTicks ?? 0) > 0 { best[key] = item }
            } else { best[key] = item; order.append(key) }
        }
        return order.compactMap { best[$0] }
    }

    private nonisolated static func titleKey(_ item: Item) -> [String] {
        guard item.type == "Episode" else { return [item.type ?? "", item.title, "\(item.productionYear ?? 0)"] }
        return item.indexNumber == nil ? [item.id] : [item.seriesId ?? item.seriesName ?? item.id, "\(item.parentIndexNumber ?? -1)", "\(item.indexNumber ?? -1)"]
    }
    nonisolated static func isSameTitle(_ a: Item, _ b: Item) -> Bool { titleKey(a) == titleKey(b) }

    /// What's further along the rows, then the other places.
    private func prefetch() {
        guard let data = home.value else { return }
        let prefetcher = model.prefetcher
        prefetcher.further(data.resume, .wide, width: Artwork.pixels(metrics.wide), pages: true)
        prefetcher.further(data.next, .wide, width: Artwork.pixels(metrics.still), pages: true)
        for shelf in data.latest {
            let shape = Artwork.shape(shelf.items[0])
            prefetcher.further(shelf.items, shape, width: Artwork.pixels(metrics.card(shape)), pages: true)
        }
        prefetcher.preparePlaces(metrics)
    }

    private func load() async {
        guard let client = model.client, let account = model.accounts.current else { return }
        let sections = Set(model.preferences.homeSections), libraries = model.visibleLibraries, preferences = model.preferences
        let excluded = Set((model.user?.configuration?.latestItemsExcludes ?? []))
        await home.load("home/" + account.id) {
            let watching = sections.contains(.continueWatching), hasLive = libraries.contains { $0.collectionType == "livetv" }
            async let resume = watching ? client.resume() : []
            async let next = watching ? client.nextUp(cutoffDays: preferences.nextUpDays, rewatching: preferences.nextUpRewatching) : []
            async let listen = sections.contains(.resumeAudio) ? try? client.resume(mediaType: "Audio") : []
            async let recording = sections.contains(.recordings) && hasLive ? try? client.recordings(inProgress: true) : []
            async let onNow = sections.contains(.liveTV) && hasLive ? try? client.programs(["isAiring": "true"]) : []
            let shelves = sections.contains(.latest) ? await Self.shelves(libraries.filter { !excluded.contains($0.id) }, client) : []
            let resumed = Self.withoutVersions(try await resume), seen = Set(resumed.map(\.id))
            return HomeData(resume: resumed, next: try await next.filter { !seen.contains($0.id) }, listen: await listen ?? [], latest: shelves,
                            recording: await recording ?? [], onNow: await onNow ?? [])
        }
        guard !Task.isCancelled, home.failure == nil, let data = home.value else { return }
        model.settle(.watching, data.resume)
        model.settle(.next, data.next)
        model.settle(.listening, data.listen)
    }
}

extension Card {
    /// A film or episode to carry on with. The picture plays it and the name opens it.
    @MainActor static func watch(_ item: Item, width: CGFloat, _ model: AppModel, extra: [ItemAction] = []) -> Card {
        Card(item: item, shape: .wide, width: width, title: item.type == "Episode" ? item.seriesName ?? item.title : item.title, subtitle: line(item, model), plays: true, extra: extra)
    }

    @MainActor private static func line(_ item: Item, _ model: AppModel) -> String {
        var parts: [String] = []
        if item.type == "Episode" { parts += [item.episodeCode, item.name].compactMap { $0 } }
        if let data = model.data(item), let ticks = data.playbackPositionTicks, ticks > 0, item.runtime > 0 {
            parts.append(Format.left(item.runtime - Double(ticks) / ticksPerSecond))
        } else if item.type != "Episode", let year = item.yearLine { parts.append(year) }
        return parts.joined(separator: " · ")
    }
}

enum Format {
    static func runtime(_ seconds: Double) -> String {
        let minutes = max(1, Int((seconds / 60).rounded()))
        guard minutes >= 60 else { return "\(minutes)m" }
        return minutes % 60 == 0 ? "\(minutes / 60)h" : "\(minutes / 60)h \(minutes % 60)m"
    }

    static func left(_ seconds: Double) -> String {
        let minutes = max(1, Int((seconds / 60).rounded(.up)))
        guard minutes >= 60 else { return "\(minutes) min left" }
        return minutes % 60 == 0 ? "\(minutes / 60) hr left" : "\(minutes / 60) hr \(minutes % 60) min left"
    }

    static func clock(_ seconds: Double) -> String {
        let total = Int(max(0, seconds.isFinite ? seconds : 0)), hours = total / 3600
        return hours > 0 ? String(format: "%d:%02d:%02d", hours, total / 60 % 60, total % 60) : String(format: "%d:%02d", total / 60, total % 60)
    }

    static func bytes(_ count: Int64) -> String { count.formatted(.byteCount(style: .file)) }
    /// An estimate, without decimals nobody can count on.
    static func aboutBytes(_ count: Int64) -> String {
        count >= 999_500_000 ? "\((Double(count) / 1e9).formatted(.number.precision(.fractionLength(count < 9_950_000_000 ? 1 : 0)))) GB" : "\(max(1, Int((Double(count) / 1e6).rounded()))) MB"
    }
    static func speed(_ bytes: Double) -> String {
        bytes < 999_500 ? "\(max(1, Int((bytes / 1e3).rounded()))) KB/s" : "\((bytes / 1e6).formatted(.number.precision(.fractionLength(bytes < 9_950_000 ? 1 : 0)))) MB/s"
    }
    static func bitrate(_ bits: Int) -> String { bits >= 1_000_000 ? "\((Double(bits) / 1_000_000).formatted(.number.precision(.fractionLength(0 ... 1)))) Mbps" : "\(bits / 1000) kbps" }
}
