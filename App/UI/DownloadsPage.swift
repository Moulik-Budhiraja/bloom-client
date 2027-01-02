import SwiftUI

struct DownloadsPage: View {
    @Environment(\.metrics) private var metrics

    var body: some View {
        let downloads = Downloads.shared
        let loads = Load.all(downloads.entries), here = downloads.entries.filter(\.isComplete)
        PageScroll {
            VStack(alignment: .leading, spacing: metrics.isCompact ? 34 : 44) {
                PlaceTitle("Downloads")
                if downloads.entries.isEmpty {
                    EmptyMessage(text: "Movies, episodes and music you download play here without a connection.")
                }
                let active = loads.filter { !$0.hasFailed }, failed = loads.filter(\.hasFailed)
                if !active.isEmpty {
                    VStack(alignment: .leading, spacing: 20) {
                        RowTitle("In progress")
                        LazyVStack(spacing: 24) { ForEach(active) { LoadRow(load: $0) } }
                    }
                    .frame(maxWidth: 1440, alignment: .leading)
                }
                if !failed.isEmpty {
                    VStack(alignment: .leading, spacing: 16) {
                        RowTitle("Needs attention")
                        LazyVStack(spacing: 24) { ForEach(failed) { LoadRow(load: $0) } }
                    }
                    .frame(maxWidth: 1440, alignment: .leading)
                }
                if !here.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(alignment: .firstTextBaseline, spacing: 14) {
                            RowTitle("On \(Platform.thisDevice.lowercasedFirst)")
                            Text(Format.bytes(downloads.totalBytes)).font(.ui(metrics.body)).monospacedDigit().foregroundStyle(Theme.soft)
                        }
                        LazyVStack(spacing: 0) { ForEach(here) { KeptRow(entry: $0) } }
                    }
                }
            }
            .padding(.horizontal, metrics.margin)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct ServerDownloadsPage: View {
    @Environment(AppModel.self) private var model
    @Environment(\.metrics) private var metrics
    @Environment(\.isActivePage) private var isActive
    @Environment(\.barHasTitle) private var barHasTitle

    var body: some View {
        let requests = model.requests, wishes = requests.isOn ? requests.wished : []
        let recent = wishes.filter(\.recentlyImported)
        let coming = Wish.coming(wishes), waiting = Wish.waiting(wishes, release: requests.release)
        let active = coming.filter { !$0.isQueued }, queued = Wish.upNext(coming)
        // Something that has been deleted since isn't in the library, whatever Seerr thinks.
        let done = requests.isOn ? Wish.once((recent.map(\.title) + Wish.titles(requests.visible(requests.finished)))
            .filter { title in !coming.contains { $0.title == title } }
            .compactMap(requests.item).filter { !$0.isListed || !requests.knowsLibrary }) : []
        let trouble = requests.isOn ? requests.trouble ?? (requests.transferError ? "Live progress is unavailable." : nil) : nil, isEmpty = coming.isEmpty && waiting.isEmpty && done.isEmpty
        PageScroll {
            VStack(alignment: .leading, spacing: metrics.isCompact ? 40 : 52) {
                if !barHasTitle || trouble != nil || isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        PlaceTitle("Server downloads")
                        // What's below is from the last time it could be reached.
                        if let trouble { Text(trouble).font(.ui(metrics.body * 1.05, 500)).foregroundStyle(Theme.soft) }
                        if isEmpty {
                            if requests.isOn, !requests.hasLoaded, requests.trouble == nil { Spinner().frame(maxWidth: .infinity).padding(.top, 60) }
                            else { EmptyMessage(text: requests.isOn ? "There are no server downloads or requests." : "Connect to Seerr to see server downloads.") }
                        }
                    }
                }
                if !active.isEmpty {
                    VStack(alignment: .leading, spacing: 20) {
                        RowTitle("In progress")
                        LazyVStack(alignment: .leading, spacing: metrics.isCompact ? 36 : 28) {
                            ForEach(active) { WishRow(wish: $0) }
                        }
                    }
                    .frame(maxWidth: 1440, alignment: .leading)
                }
                compactSection("Up next", queued)
                compactSection("Requested", waiting)
                if !done.isEmpty {
                    VStack(alignment: .leading, spacing: 18) {
                        RowTitle("Recently added")
                        CardGrid(width: metrics.poster, ids: done.map(\.id)) { Card(item: done[$0], shape: .poster) }
                    }
                }
            }
            .padding(.horizontal, metrics.margin)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .task(id: isActive && requests.isOn ? requests.client.map(ObjectIdentifier.init) : nil) {
            guard isActive, requests.isOn else { requests.stopTransfers(); return }
            await requests.followTransfers()
        }
        .onDisappear { requests.stopTransfers() }
        .loads(id: isActive && requests.isOn) {
            guard isActive, requests.isOn else { return }
            await requests.loadLibrary()
            await requests.follow(all: true)
        }
    }

    @ViewBuilder private func compactSection(_ heading: String, _ wishes: [Wish]) -> some View {
        if !wishes.isEmpty {
            VStack(alignment: .leading, spacing: 20) {
                RowTitle(heading)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: metrics.isCompact ? 290 : 470), spacing: 64, alignment: .top)], alignment: .leading, spacing: metrics.isCompact ? 18 : 24) {
                    ForEach(wishes) { WishRow(wish: $0) }
                }
            }
            .frame(maxWidth: 1440, alignment: .leading)
        }
    }
}

private extension String {
    /// "This Mac" in the middle of a sentence.
    var lowercasedFirst: String { prefix(1).lowercased() + dropFirst() }
}

private struct DownloadTitle<Status: View>: View {
    @Environment(\.metrics) private var metrics
    @Environment(AppModel.self) private var model
    let item: Item?
    var opens: Item?
    let title: String
    let about: String
    var cover: URL?
    var isSquare = false
    var compact = false
    @ViewBuilder let status: Status

    var body: some View {
        let width: CGFloat = metrics.isCompact ? 60 : compact ? 64 : 80
        Button { if let item = opens ?? item { model.open(item) } } label: {
            HStack(spacing: metrics.isCompact ? 14 : 18) {
                ZStack { if let item { Cover(item: item, url: cover) } else { Theme.ink.opacity(0.08) } }
                    .frame(width: width, height: isSquare ? width : width * 1.5).clipShape(RoundedRectangle(cornerRadius: 6))
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.ui(metrics.body * 1.1, 620)).foregroundStyle(Theme.ink).lineLimit(2)
                    if !about.isEmpty { Text(about).foregroundStyle(Theme.soft).lineLimit(2) }
                    status
                }.multilineTextAlignment(.leading).font(.ui(metrics.body, 500)).foregroundStyle(Theme.ink)
                Spacer(minLength: 0)
            }.contentShape(Rectangle())
        }
        .buttonStyle(PlainPress(scale: 1))
        .onHover { if let item { model.prefetcher.point(at: item, $0) } }
    }
}

/// All active transfers reserve the same space for the title and actions, even when there are no buttons.
struct TransferLayout {
    let metrics: Metrics
    var stacked: Bool { metrics.width < 900 * max(1, metrics.text) }
    var titleWidth: CGFloat { min(498, metrics.width * 0.35) }
    static let actionsWidth: CGFloat = 86
    static let thickness: CGFloat = 5
}

struct ActiveRow<Identity: View, Readings: View, Actions: View>: View {
    @Environment(\.metrics) private var metrics
    var compact = false
    @ViewBuilder let identity: Identity
    @ViewBuilder let readings: Readings
    @ViewBuilder let actions: Actions

    var body: some View {
        let layout = TransferLayout(metrics: metrics)
        if compact || layout.stacked {
            VStack(alignment: .leading, spacing: 12) {
                HStack { identity; actions }
                readings.frame(maxWidth: .infinity, alignment: .leading)
            }
        } else {
            HStack(spacing: 18) {
                identity.frame(width: layout.titleWidth)
                readings.frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                HStack(spacing: 2) { actions }.frame(width: TransferLayout.actionsWidth, alignment: .trailing)
            }
        }
    }
}

struct TransferTrack: View {
    static let blue = Color(red: 0.52, green: 0.72, blue: 0.98)
    let share: Double?
    var stopped = false

    var body: some View {
        GeometryReader { frame in
            Capsule().fill(Theme.ink.opacity(0.15))
            if let share {
                Capsule().fill(stopped ? Theme.ink.opacity(0.55) : Self.blue)
                    .frame(width: frame.size.width * min(1, max(0, share)))
            } else {
                MovingSegment(width: frame.size.width)
            }
        }
        .frame(height: TransferLayout.thickness).animation(.easeOut(duration: 0.35), value: share).accessibilityHidden(true)
    }
}

private struct TransferReading: View {
    @Environment(\.metrics) private var metrics
    var label: String
    var share: Double?
    var amount: String?
    var rate: String = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(label)
                Spacer(minLength: 8)
                if let share { Text(DownloadWords.percent(share)).fixedSize() }
            }
            .font(.ui(metrics.body, 600)).foregroundStyle(Theme.ink)
            if let share { TransferTrack(share: share) }
            if amount != nil || !rate.isEmpty {
                ViewThatFits(in: .horizontal) {
                    HStack { Text(amount ?? "").fixedSize(); Spacer(minLength: 10); Text(rate).fixedSize() }
                    VStack(alignment: .leading, spacing: 3) {
                        if let amount { Text(amount) }
                        if !rate.isEmpty { Text(rate) }
                    }
                }
                .font(.ui(metrics.body)).foregroundStyle(Theme.soft)
            }
        }
        .monospacedDigit().accessibilityElement(children: .combine)
    }
}

private struct MovingSegment: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var forward = false
    let width: CGFloat

    var body: some View {
        Capsule().fill(TransferTrack.blue)
            .frame(width: width * 0.4)
            .offset(x: width * (reduceMotion ? 0.3 : forward ? 0.6 : 0))
            .opacity(reduceMotion && forward ? 0.4 : 1)
            .animation(.easeInOut(duration: 1.2).repeatForever(), value: forward)
            .onAppear { forward = true }
    }
}

private struct ServerReading: View {
    @Environment(\.metrics) private var metrics
    let transfer: Transfer
    let name: String?

    var body: some View {
        let rate = [transfer.rate, transfer.remaining].compactMap { $0 }.joined(separator: " · ")
        let fields = [name] + transfer.measurements
        let words = fields.compactMap { $0 }
        let detail = Text(words.first ?? "").font(.ui(metrics.body, 600)).foregroundColor(Theme.ink) +
            Text(words.dropFirst().map { " · " + $0 }.joined()).foregroundColor(Theme.soft)
        VStack(alignment: .leading, spacing: 8) {
            Text(transfer.stage.label).font(.ui(metrics.body, 600)).foregroundStyle(Theme.ink)
            TransferTrack(share: transfer.trackShare, stopped: [.paused, .stalled, .blocked].contains(transfer.stage))
                .id(transfer.stage)
            ViewThatFits(in: .horizontal) {
                HStack { detail.fixedSize(); Spacer(minLength: 8); Text(rate).fixedSize() }
                VStack(alignment: .leading, spacing: 3) {
                    detail
                    if !rate.isEmpty { Text(rate) }
                }
            }
            .font(.ui(metrics.body, 500)).monospacedDigit().foregroundStyle(Theme.soft)
            .frame(minHeight: metrics.body * 1.2)
        }
        .accessibilityElement(children: .combine)
    }
}

/// Something that was asked for, or that comes into the library without that.
private struct WishRow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.metrics) private var metrics
    let wish: Wish

    @State private var expanded = false
    private var stacked: Bool { TransferLayout(metrics: metrics).stacked }
    private var titleWidth: CGFloat { min(440, (metrics.width * 0.278).rounded()) }
    private let actionsWidth: CGFloat = 66
    private let parts: [Arrival]

    init(wish: Wish) {
        self.wish = wish
        parts = wish.displayParts
    }

    private var multiple: Bool { parts.count > 1 }

    var body: some View {
        let item = model.requests.item(wish.title)
        let cover = item.flatMap { item in model.client.flatMap { Artwork.poster(item, client: $0, width: 240) } }
        let title = item?.title ?? (wish.title.isShow ? "Show" : "Movie")
        let identity = DownloadTitle(item: item, title: title, about: subtitle(item), cover: cover) { EmptyView() }
        Group {
            if parts.isEmpty || wish.isQueued {
                compact(item, cover, title)
            } else if stacked {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 4) {
                        identity
                        if !multiple { bolt(parts.first?.transfer) }
                        actions
                    }
                    readings
                    pending
                }
            } else {
                HStack(alignment: .top, spacing: 28) {
                    identity.frame(width: titleWidth)
                    VStack(alignment: .leading, spacing: 12) {
                        readings
                        pending
                    }
                    .frame(maxWidth: .infinity, minHeight: 120, alignment: .leading)
                    .padding(.top, multiple ? 28 : 0)
                }
            }
        }
        .contextMenu { if let item { ItemMenu(items: [item]) } }
    }

    private func compact(_ item: Item?, _ cover: URL?, _ title: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 4) {
                DownloadTitle(item: item, title: title, about: subtitle(item), cover: cover, compact: true) {
                    if parts.isEmpty {
                        TimelineView(.periodic(from: .now, by: 15)) { time in
                            Text((wish.isPartlyDecided ? wish.decided : wish).reason(release: model.requests.release(of: wish.title), now: time.date))
                        }
                    } else if !multiple, let part = parts.first {
                        Text(part.progress(for: wish.title, now: .now).queueDetail)
                    }
                }
                if !multiple { bolt(parts.first?.transfer) }
                actions
            }
            if multiple {
                ForEach(shown) { part in
                    let row = part.progress(for: wish.title, now: .now), name = partName(part)
                    HStack {
                        Text(name + " · " + row.queueDetail).font(.ui(metrics.body)).foregroundStyle(Theme.soft)
                        Spacer(minLength: 2)
                        bolt(row)
                    }
                }
                expand
            }
            pending
        }
    }

    private var shown: ArraySlice<Arrival> { parts.prefix(expanded ? parts.count : 1) }

    private func partName(_ part: Arrival) -> String {
        if !part.episodes.isEmpty { return part.name(withSeason: wish.seasons.count > 1) }
        return "Download \((parts.firstIndex(of: part) ?? 0) + 1)"
    }

    @ViewBuilder private var expand: some View {
        if multiple {
            Button(expanded ? "Show less" : "Show \(parts.count - 1) more") { withAnimation(Motion.arrive) { expanded.toggle() } }
                .buttonStyle(.plain).font(.ui(metrics.body, 500)).foregroundStyle(Theme.soft)
                .padding(.vertical, 5).contentShape(Rectangle())
        }
    }

    private var readings: some View {
        VStack(alignment: .leading, spacing: stacked ? 20 : 24) {
            ForEach(shown) { part in
                TimelineView(.periodic(from: .now, by: 15)) { time in
                    let row = part.progress(for: wish.title, now: time.date)
                    let name = multiple ? partName(part) : nil
                    if stacked {
                        VStack(alignment: .leading, spacing: 8) {
                            if let name {
                                HStack {
                                    Text(name).font(.ui(metrics.body, 600)).foregroundStyle(Theme.ink)
                                    Spacer()
                                    bolt(row)
                                }.frame(height: max(24, metrics.body * 1.3))
                            }
                            ServerReading(transfer: row, name: nil)
                        }
                    } else {
                        HStack(spacing: 28) {
                            ServerReading(transfer: row, name: name).frame(minWidth: 0, maxWidth: .infinity)
                            HStack(spacing: 0) {
                                bolt(row)
                                Spacer(minLength: 0)
                                if part.id == parts.first?.id { actions }
                            }.frame(width: actionsWidth)
                        }
                    }
                }
            }
            expand
        }
    }

    private func subtitle(_ item: Item?) -> String {
        let qualities = Set(parts.compactMap { $0.transfer?.quality })
        return ([about(item)] + qualities.sorted()).joined(separator: " · ")
    }

    private var manages: Bool { model.requests.user?.manages == true }
    private var eligible: [Arrival] {
        guard manages && model.requests.seesAll else { return [] }
        return parts.filter { $0.transfer?.canPrioritize == true }
    }
    private var cancellable: [SeerrRequest] {
        (manages ? wish.decided.requests : wish.requests).filter(model.requests.canCancel)
    }
    private var failed: [SeerrRequest] { manages ? wish.requests.filter { $0.standing == .failed } : [] }
    private var mayAnswer: Bool { manages && !wish.undecided.isEmpty }
    private var hasActions: Bool { mayAnswer || !failed.isEmpty || !cancellable.isEmpty || !eligible.isEmpty }

    private func isHigh(_ row: Transfer) -> Bool {
        (row.priority == true) != model.requests.changingPriority.contains(row.id)
    }

    @ViewBuilder private func bolt(_ row: Transfer?) -> some View {
        if let row, row.canPrioritize, manages, model.requests.seesAll, isHigh(row) {
            Image(systemName: "bolt.fill").font(.system(size: 15)).foregroundStyle(TransferTrack.blue)
                .accessibilityLabel("High priority").help("High priority")
        }
    }

    @ViewBuilder private var priorityOptions: some View {
        ForEach(eligible) { part in
            if let row = part.transfer {
                let high = isHigh(row)
                let name = multiple ? partName(part) : "download"
                Button {
                    Task { await model.requests.togglePriority(row) }
                } label: {
                    Label(high ? "Return \(name) to normal priority" : "Prioritize \(name)", systemImage: high ? "bolt.slash" : "bolt")
                }
                .disabled(model.requests.changingPriority.contains(row.id))
            }
        }
    }

    @ViewBuilder private var actions: some View {
        if hasActions {
            Menu {
                if eligible.count > 3 {
                    Menu("Download priority", systemImage: "bolt") { priorityOptions }
                } else { priorityOptions }
                if mayAnswer {
                    let forSeason = part(wish.undecided).map { " " + $0.lowercasedFirst } ?? " request"
                    Button("Approve" + forSeason, systemImage: "checkmark") { model.requests.answer(wish.undecided, approves: true) }
                    Button("Decline" + forSeason, systemImage: "xmark", role: .destructive) { model.requests.answer(wish.undecided, approves: false) }
                }
                if !failed.isEmpty {
                    Button("Try again", systemImage: "arrow.clockwise") { for request in failed { model.requests.retry(request) } }
                }
                if !cancellable.isEmpty {
                    let what = part(cancellable)?.lowercasedFirst ?? "request"
                    Button("Cancel " + what, systemImage: "xmark.circle", role: .destructive) { model.requests.cancel(cancellable) }
                }
            } label: {
                Image(systemName: "ellipsis").font(.system(size: 17, weight: .bold)).foregroundStyle(Theme.soft)
                    .frame(width: 44, height: 44).contentShape(Rectangle())
            }
            #if os(macOS)
            .menuStyle(.borderlessButton)
            #endif
            .menuIndicator(.hidden).fixedSize().frame(width: 44, height: 44)
            .accessibilityLabel("Actions for " + (model.requests.item(wish.title)?.title ?? "request"))
        }
    }

    @ViewBuilder private var pending: some View {
        if wish.isPartlyDecided {
            let seasons = part(wish.undecided)
            let plural = Set(wish.undecided.flatMap(\.seasonNumbers)).count > 1
            let status = seasons.map { $0 + (plural ? " need approval" : " needs approval") } ?? "Waiting for approval"
            Text(([status] + names(wish.undecided)).joined(separator: " · ")).font(.ui(metrics.body, 500)).foregroundStyle(Theme.soft)
        }
    }

    /// Which seasons some requests are for.
    private func part(_ requests: [SeerrRequest]) -> String? {
        let seasons = Set(requests.flatMap(\.seasonNumbers)).sorted()
        return wish.title.isShow && !seasons.isEmpty ? Wish.name(seasons) : nil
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
    private func names(_ requests: [SeerrRequest]) -> [String] { guard manages else { return [] }; return Set(requests.compactMap { $0.requestedBy?.id == model.requests.user?.id ? nil : $0.requestedBy?.displayName }).sorted() }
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
        ActiveRow(compact: load.hasFailed) {
            DownloadTitle(item: item, opens: item.type == "Episode" && !isOne ? item.seriesId.map { Item(id: $0, name: item.seriesName, type: "Series") } : item.isAudio ? item.albumId.map { Item(id: $0, name: item.album, type: "MusicAlbum") } : nil,
                      title: isOne ? item.title : Downloads.name(load.entries.map(\.item)), about: [place, isOne ? item.type == "Movie" ? nil : item.subtitle : count].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "),
                      cover: model.client.flatMap { Artwork.poster(item, client: $0, width: 240) } ?? downloads.picture(for: item.id), isSquare: item.isAudio) {
                EmptyView()
            }.contextMenu { ItemMenu(items: [item]) }
        } readings: {
            VStack(alignment: .leading, spacing: 14) {
                TimelineView(.periodic(from: .now, by: 1)) { time in
                    let words = downloads.words(for: load, at: time.date)
                    let share = isMoving ? downloads.share(of: load) : nil
                    let paused = words.first == DownloadWords.afterVideo
                    let amount = share == nil || paused || words.first == share.map(DownloadWords.percent) ? nil : words.first
                    TransferReading(label: share == nil || paused ? words.first ?? "Waiting" : "Downloading", share: share,
                                    amount: amount, rate: words.dropFirst().joined(separator: " · "))
                }
                if !isOne {
                    let shown = load.entries.filter { $0.failed != nil || (downloads.progress(for: $0.item.id) ?? 0) > 0 }
                    ForEach(shown) { entry in
                        let share = downloads.progress(for: entry.item.id) ?? 0
                        let name = entry.item.indexNumber.map { entry.item.isAudio ? entry.item.title : "Episode \($0)" } ?? entry.item.title
                        HStack(spacing: 4) {
                            Text(name).lineLimit(1)
                            Spacer(minLength: 4)
                            Text(entry.failed == nil ? DownloadWords.percent(share) : entry.isInterrupted == true ? DownloadWords.forServer : "Failed")
                            if entry.failed != nil && entry.isInterrupted != true {
                                IconButton("arrow.clockwise", "Try again", size: 13, box: 32) { again([entry]) }
                            }
                            IconButton("xmark", "Cancel \(name)", size: 11, box: 32) { downloads.remove(entry) }.opacity(0.7)
                        }
                        .font(.ui(metrics.body)).foregroundStyle(Theme.soft)
                        if !load.hasFailed && entry.failed == nil { TransferTrack(share: share) }
                    }
                    if load.entries.count > shown.count { Text("\(load.entries.count - shown.count) more queued").font(.ui(metrics.body)).foregroundStyle(Theme.soft) }
                }
            }
        } actions: {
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
        let loads = Load.all(Downloads.shared.entries).filter { !$0.hasFailed }
        if !loads.isEmpty {
            parts.append(BarPart(title: "To \(Platform.thisDevice.lowercasedFirst)", entries: loads.prefix(10).map { load in
                BarEntry("\(Downloads.name(load.entries.map(\.item))): \(Downloads.shared.words(for: load, brief: true).joined(separator: ", "))", id: load.id) { self.jump(to: .downloads) }
            }))
        }
        if parts.isEmpty { parts.append(BarPart(entries: [BarEntry("Nothing is downloading")])) }
        return parts + [BarPart(entries: [BarEntry("All downloads") { self.jump(to: .downloads) }])]
    }

    /// How far everything is that's coming in now, from 0 to 1. Nothing while nothing moves.
    var downloadShare: Double? {
        let loads = Load.all(Downloads.shared.entries).filter { Downloads.shared.isMoving($0) }.compactMap { Downloads.shared.share(of: $0) }
        return loads.isEmpty ? nil : loads.reduce(0, +) / Double(loads.count)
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
