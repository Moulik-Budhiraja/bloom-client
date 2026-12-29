import SwiftUI

// MARK: - Marks

/// Says on a cover that a title isn't in the library, and how far along it is once someone has asked for it.
enum CardMark: Hashable {
    case missing, sending, requested, failed
    /// In fiftieths, so that a cover is only drawn again when there's something to see.
    case downloading(Int)

    init?(_ standing: Standing?) {
        switch standing {
        case nil, .there: return nil
        case .missing: self = .missing
        case .sending: self = .sending
        case .waiting, .requested: self = .requested
        case .failed: self = .failed
        case let .downloading(part, _): self = .downloading(Int((min(1, max(0, part)) * 50).rounded()))
        }
    }

    var symbol: String? { switch self { case .missing: "plus"; case .sending: "ellipsis"; case .requested: "clock"; case .failed: "exclamationmark"; case .downloading: nil } }
    var label: String {
        switch self {
        case .missing: "Not in your library"
        case .sending: "Sending request"
        case .requested: "Requested"
        case .failed: "The request failed"
        case let .downloading(part): "\(part * 2) percent downloaded"
        }
    }

    static let size: CGFloat = 26, line: CGFloat = 2.2, ring: CGFloat = 13
    static let back = Color(red: 0.169, green: 0.173, blue: 0.184).opacity(0.85)
}

#if os(macOS)
struct MarkBadge: View {
    let mark: CardMark
    var body: some View {
        ZStack {
            if let symbol = mark.symbol { Image(systemName: symbol).font(.system(size: 13, weight: .bold)).foregroundStyle(Theme.ink) }
            if case let .downloading(part) = mark {
                Circle().stroke(Theme.ink.opacity(0.28), lineWidth: CardMark.line).frame(width: CardMark.ring, height: CardMark.ring)
                Circle().trim(from: 0, to: max(0.04, Double(part) / 50)).stroke(Theme.ink, style: StrokeStyle(lineWidth: CardMark.line, lineCap: .round)).rotationEffect(.degrees(-90)).frame(width: CardMark.ring, height: CardMark.ring)
            }
        }
        .frame(width: CardMark.size, height: CardMark.size).background(CardMark.back, in: Circle())
        .accessibilityElement().accessibilityLabel(mark.label)
    }
}
#endif

// MARK: - The button

extension Standing {
    /// - Parameter release: when it can first be had, if that's still ahead.
    func text(release: Date? = nil, now: Date = .now) -> String {
        switch self {
        case .missing: return "Request"
        case .sending: return "Sending request…"
        case .waiting: return "Waiting for approval"
        case .requested:
            guard let release, release > now else { return "Requested" }
            return "Requested, out \(Self.day(release, now: now))"
        case let .downloading(part, until):
            guard part < 0.999 else { return DownloadWords.adding }
            let percent = "\(Int(part * 100))%"
            guard let until, until > now else { return percent }
            return "\(percent), \(Format.left(until.timeIntervalSince(now)))"
        case .failed: return "The request failed"
        case .there: return "Play"
        }
    }

    static func day(_ date: Date, now: Date = .now) -> String {
        let isThisYear = Calendar.current.isDate(date, equalTo: now, toGranularity: .year) || date.timeIntervalSince(now) < 86400 * 90
        return date.formatted(isThisYear ? .dateTime.day().month(.wide) : .dateTime.day().month(.wide).year())
    }
}

/// The main thing to do with a title that isn't there. Once it's asked for, it says how far along that is, and fills up as it comes in.
struct RequestButton: View {
    @Environment(AppModel.self) private var model
    @Environment(\.metrics) private var metrics
    let item: Item
    var release: Date?
    var isWide = false

    var body: some View {
        let requests = model.requests, owned = requests.resolve(item), standing = requests.standing(item) ?? .there(nil)
        ZStack {
            switch standing {
            case .missing: SolidButton(title: "Request", symbol: "plus", isEnabled: requests.asking == nil || requests.asking != item.titleID, isWide: isWide) { requests.request(item) }
            case .sending: SolidButton(title: standing.text(), isEnabled: false, isWide: isWide) {}
            case .there:
                SolidButton(title: "Play", symbol: "play.fill", isWide: isWide,
                            hovered: { if !owned.isListed, owned.type != "Series" { model.prefetcher.hoverPlay(owned, $0) } },
                            pressed: { if !owned.isListed, owned.type != "Series" { model.prefetcher.press(owned) } }) { play(owned, standing) }
            case .failed:
                // Seerr counts the one that failed as asked for, so only someone who may have it tried again can do something.
                if let failure = requests.failure(of: item.titleID) { SolidButton(title: "Request failed, try again", symbol: "arrow.clockwise", isWide: isWide) { requests.retry(failure) } } else { state(standing) }
            default: state(standing)
            }
        }
        .animation(Motion.arrive, value: standing)
    }

    private func play(_ owned: Item, _ standing: Standing) {
        if !owned.isListed { return start(owned) }
        // It has only just arrived.
        Task { do { start(try await model.requests.ownCopy(of: item)) } catch is CancellationError {} catch { model.show(error.localizedDescription) } }
    }

    private func start(_ owned: Item) { owned.type == "Series" ? model.open(owned) : model.play(owned) }

    private func state(_ standing: Standing) -> some View {
        let height = min(66, max(50, metrics.width * 0.033)), size = min(23, max(17, metrics.width * 0.012))
        var part = 0.0
        if case let .downloading(value, _) = standing { part = value }
        return HStack(spacing: 10) {
            if !standing.isDownloading { Image(systemName: standing == .failed ? "exclamationmark.circle" : "clock").font(.system(size: size * 0.95, weight: .semibold)) }
            // A number that grows shouldn't move the words around it.
            TimelineView(.periodic(from: .now, by: 15)) { time in Text(standing.text(release: release, now: time.date)).monospacedDigit().contentTransition(.numericText()) }.font(.ui(size, 640)).lineLimit(1).minimumScaleFactor(0.85)
        }
        .foregroundStyle(Theme.ink)
        .padding(.leading, standing.isDownloading ? 26 : 22).padding(.trailing, 26)
        .frame(minWidth: standing.isDownloading ? 250 : nil).frame(maxWidth: isWide ? .infinity : nil).frame(height: isWide ? 54 : height)
        .background {
            GeometryReader { box in
                ZStack(alignment: .leading) {
                    Theme.background.opacity(0.45)
                    Theme.ink.opacity(0.14)
                    Theme.ink.opacity(0.24).frame(width: box.size.width * min(1, max(0, part))).animation(.easeOut(duration: 0.6), value: part)
                }
            }
            .clipShape(Capsule())
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Seasons

/// Which seasons to ask for, along the foot of the window like the sizes of a download.
struct SeasonsPanel: View {
    @Environment(AppModel.self) private var model
    @Environment(\.metrics) private var metrics

    var body: some View {
        ZStack(alignment: .bottom) {
            if let choice = model.requests.seasons {
                Color.black.opacity(0.35).contentShape(Rectangle()).onTapGesture { model.requests.closeSeasons() }.accessibilityHidden(true).transition(.opacity)
                VStack(alignment: .leading, spacing: 0) {
                    HStack(alignment: .firstTextBaseline, spacing: 20) {
                        Text("Request \(choice.item.title)").font(.ui(metrics.heading * 1.1, 620)).foregroundStyle(Theme.ink).lineLimit(2)
                        if metrics.isCompact, choice.open.count > 1 { Spacer(minLength: 0); all(choice) }
                    }
                    .padding(.bottom, metrics.isCompact ? 10 : 18)
                    if metrics.isCompact { list(choice) } else { line(choice) }
                }
                .padding(.horizontal, metrics.margin)
                .padding(.top, 120).padding(.bottom, max(metrics.safe.bottom + 6, metrics.isCompact ? 20 : 40))
                .frame(maxWidth: .infinity, alignment: .leading)
                .background {
                    VStack(spacing: 0) {
                        LinearGradient(gradient: .eased(Theme.background, from: 0, to: 1), startPoint: .top, endPoint: .bottom).frame(height: 112)
                        Theme.background
                    }
                }
                #if os(iOS)
                .modifier(PulledDown(behind: .nothing) { model.requests.closeSeasons() })
                #endif
                .accessibilityElement(children: .contain).accessibilityAddTraits(.isModal)
                .transition(.opacity.combined(with: .offset(y: 14)))
                .id(choice.id)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
    }

    private func toggle(_ season: SeasonChoice.Season) {
        guard season.state == nil else { return }
        if model.requests.seasons?.chosen.remove(season.number) == nil { model.requests.seasons?.chosen.insert(season.number) }
    }

    /// Every season at once, and back to the first with another press.
    private func all(_ choice: SeasonChoice) -> some View {
        let isOn = choice.chosen == choice.open
        return TextOption(title: "All seasons", isOn: isOn, dim: isOn ? 1 : 0.78, padding: 0) { model.requests.seasons?.chosen = isOn ? Set([choice.open.filter { $0 > 0 }.min() ?? choice.open.min()].compactMap { $0 }) : choice.open }
    }

    private func title(_ choice: SeasonChoice) -> String { choice.chosen.count < 2 ? "Request 1 season" : "Request \(choice.chosen.count) seasons" }

    private func note(_ season: SeasonChoice.Season) -> String { season.state ?? (season.episodes == 0 ? "Not out yet" : season.episodes == 1 ? "1 episode" : "\(season.episodes) episodes") }

    @ViewBuilder private func list(_ choice: SeasonChoice) -> some View {
        let rows = VStack(spacing: 0) { ForEach(choice.seasons) { row($0, isChosen: choice.chosen.contains($0.number)) } }
        // A show that has been on for thirty years scrolls, and starts at what's likely wanted.
        let room = metrics.height * 0.5
        if CGFloat(choice.seasons.count) * 52 > room {
            ScrollViewReader { reader in
                ScrollView(.vertical) { rows }.scrollIndicators(.never).frame(height: room)
                    .mask { VStack(spacing: 0) { Color.black; LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: 30) } }
                    .onAppear { if let first = choice.chosen.min() { reader.scrollTo(first, anchor: .center) } }
            }
        } else { rows }
        SolidButton(title: title(choice), isEnabled: !choice.chosen.isEmpty, isWide: true) { model.requests.send(choice) }.padding(.top, 16)
        TextOption(title: "Cancel", size: metrics.menu * 1.1, dim: 0.78, padding: 0) { model.requests.closeSeasons() }.frame(height: 56)
    }

    private func row(_ season: SeasonChoice.Season, isChosen: Bool) -> some View {
        Button { toggle(season) } label: {
            HStack(spacing: 15) {
                Text(season.name).font(.ui(metrics.menu * 1.15, 600)).foregroundStyle(Theme.ink.opacity(season.state == nil ? 1 : 0.64))
                Spacer(minLength: 0)
                Text(note(season)).font(.ui(metrics.menu)).monospacedDigit().foregroundStyle(Theme.soft)
                SeasonCheck(isOn: isChosen).opacity(season.state == nil ? 1 : 0)
            }
            .lineLimit(1).frame(height: 52).contentShape(Rectangle())
        }
        .buttonStyle(PlainPress(scale: 1)).disabled(season.state != nil).id(season.number)
        .accessibilityAddTraits(isChosen ? .isSelected : [])
    }

    @ViewBuilder private func line(_ choice: SeasonChoice) -> some View {
        ScrollViewReader { reader in
            FadingLine {
                HStack(alignment: .top, spacing: metrics.gap * 1.8) {
                    ForEach(choice.seasons) { season in
                        Button { toggle(season) } label: {
                            HStack(alignment: .top, spacing: 11) {
                                if season.state == nil { SeasonCheck(isOn: choice.chosen.contains(season.number)).padding(.top, 1) }
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(season.name).font(.ui(metrics.menu * 1.12, 600)).foregroundStyle(Theme.ink.opacity(season.state == nil ? 1 : 0.64))
                                    Text(note(season)).font(.ui(metrics.menu)).monospacedDigit().foregroundStyle(Theme.soft)
                                }
                            }
                            .lineLimit(1).fixedSize().padding(.vertical, 6).contentShape(Rectangle())
                        }
                        .buttonStyle(PlainPress()).disabled(season.state != nil).id(season.number)
                        .accessibilityAddTraits(choice.chosen.contains(season.number) ? .isSelected : [])
                    }
                }
            }
            // Of a long show the one that's wanted can be far along.
            .onAppear { if let first = choice.chosen.min() { reader.scrollTo(first, anchor: .center) } }
        }
        HStack(spacing: 14) {
            SolidButton(title: title(choice), isEnabled: !choice.chosen.isEmpty) { model.requests.send(choice) }
            TextOption(title: "Cancel", dim: 0.78) { model.requests.closeSeasons() }
            if choice.open.count > 1 { all(choice) }
        }
        .padding(.top, 24)
    }
}

private struct SeasonCheck: View {
    let isOn: Bool
    var body: some View {
        ZStack {
            Circle().strokeBorder(Theme.ink.opacity(0.4), lineWidth: 2).opacity(isOn ? 0 : 1)
            Circle().fill(Theme.ink).opacity(isOn ? 1 : 0)
            Image(systemName: "checkmark").font(.system(size: 12, weight: .bold)).foregroundStyle(Theme.darkInk).opacity(isOn ? 1 : 0)
        }
        .frame(width: 25, height: 25)
        .animation(.easeOut(duration: 0.12), value: isOn)
    }
}

// MARK: - Connecting

/// What's shown in place of Seerr while the app isn't connected to one.
struct SeerrDoor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.metrics) private var metrics
    @State private var isBusy = false

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            switch model.requests.connection {
            case .on: EmptyView()
            case .looking: HStack(spacing: 14) { Spinner(size: 20); text("Looking for Seerr") }
            case .none:
                text("Connect Seerr to find films and shows that aren't in your library, and to ask for them.")
                button("Connect") { model.connectSeerr() }
            case let .suggested(url):
                text("There's a Seerr at \(url.host() ?? url.absoluteString). Is it yours?")
                HStack(spacing: 10) {
                    button("Connect") { connect(url.absoluteString) }
                    TextOption(title: "Another address…") { model.connectSeerr() }
                }
            case let .locked(url):
                text("Seerr at \(url.host() ?? url.absoluteString) needs your Jellyfin password once.")
                HStack(spacing: 10) {
                    button("Sign in") { model.unlockSeerr(url) }
                    TextOption(title: "Another address…") { model.connectSeerr() }
                }
            }
        }
        .frame(maxWidth: 640, alignment: .leading)
        .transition(.opacity)
    }

    private func text(_ words: String) -> some View { Text(words).font(.ui(metrics.reading * 0.9, 480)).lineSpacing(4).foregroundStyle(Theme.ink) }
    private func button(_ title: String, _ run: @escaping () -> Void) -> some View { SolidButton(title: title, isEnabled: !isBusy, action: run) }

    private func connect(_ address: String) {
        isBusy = true
        Task { await model.connect(seerr: address); isBusy = false }
    }
}

extension AppModel {
    func connectSeerr() { ask("Seerr's address", placeholder: "192.168.1.20:5055") { text in Task { await self.connect(seerr: text) } } }

    func connect(seerr address: String) async {
        do { try await requests.connect(to: address); show("Connected to Seerr") } catch is CancellationError {} catch {
            // Whether there's a Seerr at the address and it only wants a password.
            let isThere = switch error as? SeerrError { case nil, .notSeerr, .unreachable: false; default: true }
            if isThere, case let .locked(url) = requests.connection { unlockSeerr(url) } else { show(error.localizedDescription) }
        }
    }

    func unlockSeerr(_ url: URL) {
        guard let name = accounts.current?.userName else { return }
        ask("Jellyfin password for \(name)", placeholder: "Password", secret: true, isExact: true) { password in
            Task { do { try await self.requests.connect(to: url, name: name, password: password); self.show("Connected to Seerr") } catch is CancellationError {} catch { self.show(error.localizedDescription) } }
        }
    }

    /// What can be done to something that's only known from Seerr.
    func listedActions(for item: Item) -> [ItemAction] {
        guard let title = item.titleID else { return [] }
        var list: [ItemAction] = []
        let own = requests.requests(for: title)
        switch requests.standing(item) {
        case .missing: list.append(ItemAction(title: title.isShow ? "Request…" : "Request") { self.requests.request(item) })
        case .waiting, .requested, .downloading:
            if title.isShow { list.append(ItemAction(title: "Request more seasons…") { self.requests.request(item) }) }
        default: break
        }
        if !own.isEmpty { list.append(ItemAction(title: "Cancel the request") { self.requests.cancel(own) }) }
        if requests.standing(item) == .missing, !requests.isDismissed(item) { list.append(ItemAction(title: "Not interested") { self.requests.dismiss(item) }) }
        if let page = requests.page(title) { list.append(ItemAction(title: "Open in Seerr") { Platform.open(page) }) }
        return list
    }
}
