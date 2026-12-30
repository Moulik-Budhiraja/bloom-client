import SwiftUI

/// Everything that's on its way, to the library or to this device, and what's on this device already.
struct DownloadsPage: View {
    @Environment(AppModel.self) private var model
    @Environment(\.metrics) private var metrics
    @Environment(\.isActivePage) private var isActive
    @Environment(\.barHasTitle) private var barHasTitle

    /// The two kinds share the sections, because it's the same question where someone looks: how far is it?
    private enum Line: Identifiable {
        case wish(Wish), load(Load)
        var id: String { switch self { case let .wish(wish): wish.title.path; case let .load(load): load.id } }
    }

    var body: some View {
        let requests = model.requests, downloads = Downloads.shared, wishes = requests.isOn ? requests.wished : []
        let loads = Load.all(downloads.entries), here = downloads.entries.filter(\.isComplete)
        let coming = Wish.coming(wishes).map(Line.wish) + loads.filter { !$0.hasFailed }.map(Line.load)
        let waiting = loads.filter(\.hasFailed).map(Line.load) + Wish.waiting(wishes, release: requests.release).map(Line.wish)
        // Something that has been deleted since isn't in the library, whatever Seerr thinks.
        let done = requests.isOn ? Wish.once(Wish.titles(requests.finished).compactMap(requests.item).filter { !$0.isListed || !requests.knowsLibrary }) : []
        let trouble = requests.isOn ? requests.trouble : nil, isEmpty = coming.isEmpty && waiting.isEmpty && here.isEmpty && done.isEmpty
        PageScroll {
            VStack(alignment: .leading, spacing: metrics.isCompact ? 34 : 44) {
                if !barHasTitle || trouble != nil || isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        PlaceTitle("Downloads")
                        // What's below is from the last time it could be reached.
                        if let trouble { Text(trouble).font(.ui(metrics.body * 1.05, 500)).foregroundStyle(Theme.soft) }
                        if isEmpty {
                            if requests.isOn, !requests.hasLoaded, requests.trouble == nil { Spinner().frame(maxWidth: .infinity).padding(.top, 60) }
                            else { EmptyMessage(text: requests.isOn ? "Films and shows you ask for, and what you download to \(Platform.thisDevice.lowercasedFirst), show up here." : "Movies, episodes and music you download play here without a connection.") }
                        }
                    }
                }
                section("Downloading", coming)
                section("Waiting", waiting)
                if !here.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(alignment: .firstTextBaseline, spacing: 14) {
                            RowTitle("On \(Platform.thisDevice.lowercasedFirst)")
                            Text(Format.bytes(downloads.totalBytes)).font(.ui(metrics.body)).monospacedDigit().foregroundStyle(Theme.soft)
                        }
                        LazyVStack(spacing: 0) { ForEach(here) { KeptRow(entry: $0) } }
                    }
                }
                if !done.isEmpty {
                    VStack(alignment: .leading, spacing: 18) {
                        RowTitle("In your library")
                        CardGrid(width: metrics.poster, ids: done.map(\.id)) { Card(item: done[$0], shape: .poster) }
                    }
                }
            }
            .padding(.horizontal, metrics.margin)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .loads(id: isActive && requests.isOn) {
            guard isActive, requests.isOn else { return }
            await requests.loadLibrary()
            await requests.follow(all: true)
        }
    }

    @ViewBuilder private func section(_ title: String, _ lines: [Line]) -> some View {
        if !lines.isEmpty {
            VStack(alignment: .leading, spacing: 16) {
                RowTitle(title)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: metrics.isCompact ? 300 : 460), spacing: metrics.gap * 3, alignment: .top)], alignment: .leading, spacing: metrics.isCompact ? 20 : 28) {
                    ForEach(lines) { line in
                        switch line {
                        case let .wish(wish): WishRow(wish: wish)
                        case let .load(load): LoadRow(load: load)
                        }
                    }
                }
            }
            .animation(Motion.arrive, value: lines.map(\.id))
        }
    }
}

private extension String {
    /// "This Mac" in the middle of a sentence.
    var lowercasedFirst: String { prefix(1).lowercased() + dropFirst() }
}

/// One title that's on its way: its cover, what it is, how it's going and what can be done about it.
private struct ComingRow<Status: View, Parts: View, Buttons: View>: View {
    @Environment(AppModel.self) private var model
    @Environment(\.metrics) private var metrics
    let item: Item?
    /// The show or album itself, where the item is only a part of it.
    var opens: Item?
    let title: String
    let about: String
    var cover: URL?
    var isSquare = false
    var share: Double?
    @ViewBuilder let status: Status
    @ViewBuilder let parts: Parts
    @ViewBuilder let buttons: Buttons

    var body: some View {
        let width: CGFloat = metrics.isCompact ? 60 : 80, height = isSquare ? width : width * 1.5, gap: CGFloat = metrics.isCompact ? 14 : 18
        HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 4) {
                Button { if let item = opens ?? item { model.open(item) } } label: {
                    HStack(spacing: gap) {
                        ZStack { if let item { Cover(item: item, url: cover) } else { Theme.ink.opacity(0.08) } }
                            .frame(width: width, height: height).clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(title.isEmpty ? " " : title).font(.ui(metrics.body * 1.05, 600)).foregroundStyle(Theme.ink).lineLimit(2).multilineTextAlignment(.leading)
                            if !about.isEmpty { Text(about).font(.ui(metrics.body, 500)).foregroundStyle(Theme.soft).lineLimit(1) }
                            status.font(.ui(metrics.body, 500)).foregroundStyle(Theme.ink).lineLimit(1)
                            if let share { ProgressLine(value: share, done: "downloaded").frame(maxWidth: 400).padding(.top, 6).accessibilityHidden(true) }
                        }
                        Spacer(minLength: 0)
                    }
                    .frame(minHeight: height).contentShape(Rectangle())
                }
                .buttonStyle(PlainPress(scale: 1))
                .onHover { if let item { model.prefetcher.point(at: item, $0) } }
                parts.padding(.leading, width + gap)
            }
            HStack(spacing: 2) { buttons }.frame(minWidth: 42).padding(.trailing, -12).frame(height: height)
        }
        .contextMenu { if let item { ItemMenu(items: [item]) } }
    }
}

/// The parts of a show that come in one by one.
private struct PartLines: View {
    struct Part: Identifiable { let id: String; let name: String; let share: Double; let text: String; var again: (() -> Void)?; var cancel: (() -> Void)? }
    @Environment(\.metrics) private var metrics
    let parts: [Part]
    /// How many more there are that haven't begun.
    let more: Int

    var body: some View {
        if !parts.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                Grid(alignment: .leading, horizontalSpacing: metrics.isCompact ? 12 : 16, verticalSpacing: 0) {
                    ForEach(parts) { part in
                        GridRow {
                            Text(part.name)
                            ProgressLine(value: part.share, done: "downloaded").frame(width: metrics.isCompact ? 84 : 170).accessibilityHidden(true)
                            HStack(spacing: 0) {
                                Text(part.text)
                                if let again = part.again { IconButton("arrow.clockwise", "Try again", size: 13, box: 32, action: again) }
                                if let cancel = part.cancel { IconButton("xmark", "Cancel \(part.name)", size: 11, box: 32, action: cancel).opacity(0.7) }
                            }
                        }
                        .frame(height: 32)
                    }
                }
                if more > 0 { Text("\(more) more queued").frame(height: 32) }
            }
            .font(.ui(metrics.body, 500)).monospacedDigit().foregroundStyle(Theme.soft).lineLimit(1)
        }
    }
}

/// Something that was asked for, or that comes into the library without that.
private struct WishRow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.metrics) private var metrics
    let wish: Wish

    var body: some View {
        let requests = model.requests, item = requests.item(wish.title), arrivals = wish.arrivals
        ComingRow(item: item, title: item?.title ?? "", about: about(item), cover: item.flatMap { item in model.client.flatMap { Artwork.poster(item, client: $0, width: 240) } }, share: arrivals.share.flatMap { $0 > 0 ? $0 : nil }) {
            TimelineView(.periodic(from: .now, by: 15)) { time in
                Text(arrivals.isEmpty ? (wish.isPartlyDecided ? wish.decided : wish).reason(release: requests.release(of: wish.title), now: time.date) : arrivals.text(now: time.date)).monospacedDigit().contentTransition(.numericText())
            }
        } parts: {
            // One download says all there is to say above.
            if wish.title.isShow, arrivals.count > 1 {
                let going = arrivals.filter { $0.state != .queued || $0.share > 0 }, isLong = Set(arrivals.flatMap { $0.episodes.map(\.season) }).count > 1
                PartLines(parts: going.map { part in
                    .init(id: part.id, name: part.name(withSeason: isLong), share: part.share, text: part.state == .adding ? "Adding" : part.state == .moving ? DownloadWords.percent(part.share) : [part].text())
                }, more: arrivals.filter { $0.state == .queued && $0.share == 0 }.reduce(0) { $0 + max(1, $1.episodes.count) })
            }
            if wish.isPartlyDecided {
                HStack(spacing: 4) {
                    Text(([part(wish.undecided).map { $0 + (wish.undecided.flatMap(\.seasonNumbers).count > 1 ? " need approval" : " needs approval") } ?? "Waiting for approval"] + names(wish.undecided)).joined(separator: " · ")).font(.ui(metrics.body, 500)).foregroundStyle(Theme.soft).lineLimit(1).padding(.trailing, 8)
                    if manages { answers(size: 15, box: 36) } else { cancel(wish.undecided, size: 13, box: 36) }
                }
                .frame(minHeight: 36)
            }
        } buttons: {
            if manages, !wish.undecided.isEmpty, !wish.isPartlyDecided { answers(size: 18, box: 42) } else {
                let failed = wish.requests.filter { $0.standing == .failed }
                if manages, !failed.isEmpty { IconButton("arrow.clockwise", "Try again", size: 17, box: 42) { for request in failed { model.requests.retry(request) } } }
                cancel(wish.isPartlyDecided ? wish.decided.requests : wish.requests, size: 15, box: 42)
            }
        }
    }

    private var manages: Bool { model.requests.user?.manages == true }

    /// Which seasons some requests are for.
    private func part(_ requests: [SeerrRequest]) -> String? {
        let seasons = Set(requests.flatMap(\.seasonNumbers)).sorted()
        return wish.title.isShow && !seasons.isEmpty ? Wish.name(seasons) : nil
    }

    @ViewBuilder private func answers(size: CGFloat, box: CGFloat) -> some View {
        let all = wish.undecided, name = part(all).map { " " + $0.lowercasedFirst } ?? ""
        IconButton("checkmark", "Approve" + name, size: size, box: box) { model.requests.answer(all, approves: true) }
        IconButton("xmark", "Decline" + name, size: size - 1, box: box) { model.requests.answer(all, approves: false) }
    }

    @ViewBuilder private func cancel(_ all: [SeerrRequest], size: CGFloat, box: CGFloat) -> some View {
        let own = all.filter(model.requests.canCancel)
        if !own.isEmpty { IconButton("xmark", "Cancel " + (part(own)?.lowercasedFirst ?? "the request"), size: size, box: box) { model.requests.cancel(own) }.opacity(0.7) }
    }

    /// What was asked for, when it's from, and who asked if that was someone else.
    private func about(_ item: Item?) -> String {
        // What still waits for approval has a line of its own.
        let wish = wish.isPartlyDecided ? wish.decided : wish
        let only = wish.seasons.count == 1 && wish.arrivals.count == 1 && wish.arrivals[0].episodes.count == 1 ? wish.arrivals[0].episodes[0] : nil
        let what = !wish.title.isShow ? "Movie" : wish.seasons.isEmpty ? "Show" : Wish.name(wish.seasons) + (only.map { ", episode \($0.number)" } ?? "")
        // The year a show began says nothing about a season.
        return ([what, wish.title.isShow && !wish.seasons.isEmpty ? nil : item?.productionYear.map(String.init)] + names(wish.requests).map(Optional.some)).compactMap { $0 }.joined(separator: " · ")
    }

    /// Who else asked for it.
    private func names(_ requests: [SeerrRequest]) -> [String] { Set(requests.compactMap { $0.requestedBy?.id == model.requests.user?.id ? nil : $0.requestedBy?.displayName }).sorted() }
}

extension Wish {
    static func name(_ seasons: [Int]) -> String {
        guard let first = seasons.first, let last = seasons.last, seasons.count > 1 else { return seasons.first == 0 ? "Specials" : "Season \(seasons.first ?? 1)" }
        // "Seasons 1 to 4" instead of naming each.
        if seasons.count > 2, last - first == seasons.count - 1 { return "Seasons \(first) to \(last)" }
        return "Seasons " + seasons.map(String.init).formatted(.list(type: .and))
    }
}

/// Something that comes to this device.
private struct LoadRow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.metrics) private var metrics
    let load: Load

    var body: some View {
        let downloads = Downloads.shared, item = load.entries[0].item, isOne = load.entries.count == 1, isMoving = downloads.isMoving(load)
        let place = "To \(Platform.thisDevice.lowercasedFirst)", count = "\(load.entries.count) \(item.isAudio ? "songs" : "episodes")"
        ComingRow(item: item, opens: item.type == "Episode" && !isOne ? item.seriesId.map { Item(id: $0, name: item.seriesName, type: "Series") } : item.isAudio ? item.albumId.map { Item(id: $0, name: item.album, type: "MusicAlbum") } : nil,
                  title: isOne ? item.title : Downloads.name(load.entries.map(\.item)), about: [place, isOne ? item.type == "Movie" ? nil : item.subtitle : count].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "),
                  cover: model.client.flatMap { Artwork.poster(item, client: $0, width: 240) } ?? downloads.picture(for: item.id), isSquare: item.isAudio, share: isMoving ? downloads.share(of: load) : nil) {
            TimelineView(.periodic(from: .now, by: 1)) { time in
                let words = downloads.words(for: load, at: time.date)
                // A phone hasn't always got room for all of it.
                ViewThatFits(in: .horizontal) { ForEach((1 ... max(1, words.count)).reversed(), id: \.self) { Text(words.prefix($0).joined(separator: ", ")).monospacedDigit() } }
            }
        } parts: {
            if !isOne {
                let shown = load.entries.filter { $0.failed != nil || (downloads.progress(for: $0.item.id) ?? 0) > 0 }
                PartLines(parts: shown.map { entry in
                    let share = downloads.progress(for: entry.item.id) ?? 0
                    return .init(id: entry.id, name: entry.item.indexNumber.map { entry.item.isAudio ? entry.item.title : "Episode \($0)" } ?? entry.item.title, share: share, text: entry.failed == nil ? DownloadWords.percent(share) : entry.isInterrupted == true ? DownloadWords.forServer : "Failed",
                                 again: entry.failed == nil || entry.isInterrupted == true ? nil : { again([entry]) }, cancel: { downloads.remove(entry) })
                }, more: load.entries.count - shown.count)
            }
        } buttons: {
            if load.hasFailed { IconButton("arrow.clockwise", "Try again", size: 17, box: 42) { again(load.failed) } }
            IconButton("xmark", "Cancel", size: 15, box: 42) { for entry in load.entries { downloads.remove(entry) } }.opacity(0.7)
        }
    }

    private func again(_ entries: [Downloads.Entry]) { if let client = model.client { for entry in entries { Downloads.shared.retry(entry, client: client) } } }
}

/// Something that's on this device and plays without a connection.
private struct KeptRow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.metrics) private var metrics
    let entry: Downloads.Entry
    @State private var hovering = false

    var body: some View {
        let item = entry.item
        HStack(spacing: metrics.isCompact ? 0 : 20) {
            Button { play(item) } label: {
                HStack(spacing: metrics.isCompact ? 14 : 20) {
                    ZStack {
                        Cover(item: item, url: Downloads.shared.picture(for: item.id) ?? model.client.flatMap { client in item.isAudio ? Artwork.poster(item, client: client, width: 400) : Artwork.wide(item, client: client, width: 400) }, hash: Artwork.hash(item, .wide))
                        if hovering { Image(systemName: "play.fill").font(.system(size: 20)).foregroundStyle(.white).artShadow(0.8) }
                    }
                    .frame(width: item.isAudio ? 72 : metrics.isCompact ? 112 : 128, height: metrics.isCompact && !item.isAudio ? 63 : 72).clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.title).font(.ui(metrics.body * 1.05, 600)).foregroundStyle(Theme.ink).lineLimit(1)
                        Text([item.subtitle, entry.size == nil ? "" : entry.conversion?.name ?? "", Format.bytes(entry.bytes)].filter { !$0.isEmpty }.joined(separator: " · ")).font(.ui(metrics.body)).monospacedDigit().foregroundStyle(Theme.soft).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(PlainPress(scale: 1) { model.prefetcher.press(item) })
            if metrics.isCompact { IconButton("trash", "Remove", size: 17, box: 44) { Downloads.shared.remove(entry) }.padding(.trailing, -12) }
            else { TextOption(title: "Remove", size: metrics.body) { Downloads.shared.remove(entry) }.padding(.trailing, -11) }
        }
        .frame(height: metrics.isCompact ? 80 : 96)
        .onHover { hovering = $0; model.prefetcher.hoverPlay(item, $0) }
    }

    /// The rest of the show or album follows, as far as it's downloaded.
    private func play(_ item: Item) {
        let all = Downloads.shared.companions(of: item)
        model.playback.play(all, at: all.firstIndex { $0.id == item.id } ?? 0)
    }
}

// MARK: - In the bar

extension AppModel {
    /// What's on its way right now, for the menu under the icon.
    var downloadParts: [BarPart] {
        var parts: [BarPart] = []
        let wishes = requests.isOn ? requests.wished : [], loads = Load.all(Downloads.shared.entries).filter { !$0.hasFailed }
        let coming = Wish.coming(wishes), most = 10
        func name(_ wish: Wish) -> String { [requests.item(wish.title)?.title ?? "", wish.title.isShow && !wish.seasons.isEmpty ? Wish.name(wish.seasons) : nil].compactMap { $0 }.joined(separator: ", ") }
        func open(_ wish: Wish) -> (@MainActor () -> Void) { { if let item = self.requests.item(wish.title) { self.open(item) } else { self.jump(to: .downloads) } } }
        if !coming.isEmpty { parts.append(BarPart(title: "To your library", entries: coming.prefix(most).map { BarEntry("\(name($0.decided)): \($0.arrivals.text())", id: $0.title.path, run: open($0)) })) }
        if !loads.isEmpty {
            parts.append(BarPart(title: "To \(Platform.thisDevice.lowercasedFirst)", entries: loads.prefix(most).map { load in
                BarEntry("\(Downloads.name(load.entries.map(\.item))): \(Downloads.shared.words(for: load, brief: true).joined(separator: ", "))", id: load.id) { self.jump(to: .downloads) }
            }))
        }
        let waiting = requests.user?.manages == true ? wishes.filter { !$0.undecided.isEmpty }.map { Wish(title: $0.title, requests: $0.undecided) } : []
        if !waiting.isEmpty { parts.append(BarPart(title: "Waiting for approval", entries: waiting.prefix(most).map { BarEntry(name($0), id: "waiting/" + $0.title.path) { self.jump(to: .downloads) } })) }
        if parts.isEmpty { parts.append(BarPart(entries: [BarEntry("Nothing is downloading")])) }
        return parts + [BarPart(entries: [BarEntry("All downloads") { self.jump(to: .downloads) }])]
    }

    /// How far everything is that's coming in now, from 0 to 1. Nothing while nothing moves.
    var downloadShare: Double? {
        let coming = requests.isOn ? requests.arrivals.values.filter { $0.state == .moving }.compactMap(\.share) : []
        let loads = Load.all(Downloads.shared.entries).filter { Downloads.shared.isMoving($0) }.compactMap { Downloads.shared.share(of: $0) }
        let all = coming + loads
        return all.isEmpty ? nil : all.reduce(0, +) / Double(all.count)
    }
}

/// The arrow in the bar, with a ring around it that fills while something comes in.
struct DownloadsFace: View {
    @Environment(AppModel.self) private var model
    let isBright: Bool
    var body: some View {
        let share = model.downloadShare
        ZStack {
            Image(systemName: "arrow.down").font(.system(size: 11, weight: .bold))
            Circle().stroke(lineWidth: 2).opacity(share == nil ? 1 : 0.3)
            if let share { Circle().trim(from: 0, to: max(0.03, share)).stroke(style: StrokeStyle(lineWidth: 2, lineCap: .round)).rotationEffect(.degrees(-90)).animation(.easeOut(duration: 0.6), value: share) }
        }
        .foregroundStyle(Theme.ink).opacity(isBright || share != nil ? 1 : 0.8).artShadow(0.5)
        .frame(width: 21, height: 21).frame(width: 40, height: 40)
    }
}
