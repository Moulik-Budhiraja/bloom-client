import SwiftUI

struct LiveTVPage: View {
    @Environment(AppModel.self) private var model
    @Environment(\.metrics) private var metrics
    let library: Item
    private enum Tab: String, CaseIterable { case now = "On now", guide = "Guide", recordings = "Recordings", scheduled = "Scheduled" }
    @State private var tab = Tab.now
    private var place: String { (model.accounts.current?.id ?? "") + "/" + library.id }

    var body: some View {
        // Not a Group, which would appear again with every change from one part to another.
        VStack(spacing: 0) { page }
            .onAppear { tab = model.preferences.lastTab[place].flatMap(Tab.init) ?? tab }
            .onChange(of: tab) { model.preferences.lastTab[place] = tab.rawValue }
    }

    @ViewBuilder private var page: some View {
        let header = AdaptiveStack(alignment: .firstTextBaseline, spacing: metrics.isCompact ? 4 : 18) {
            PlaceTitle(library.title)
            TabLine(tab: $tab).padding(.leading, metrics.isCompact ? -11 : 0)
        }
        .padding(.horizontal, metrics.margin)
        if tab == .guide {
            VStack(alignment: .leading, spacing: metrics.isCompact ? 6 : 18) { header; GuideView() }.padding(.top, metrics.bar + (metrics.isCompact ? 14 : 34))
        } else if tab == .recordings, !Platform.isMac {
            // The grid has margins of its own. It covers the part it comes after, or the names of the parts would be drawn twice on the way and flash.
            Recordings { header.padding(.horizontal, -metrics.margin) }.background(Theme.background).transition(.asymmetric(insertion: .identity, removal: .opacity)).zIndex(1)
        } else {
            PageScroll {
                VStack(alignment: .leading, spacing: 26) {
                    header
                    switch tab {
                    case .now, .guide: OnNow()
                    case .recordings: Recordings {}
                    case .scheduled: Scheduled()
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

private struct OnNow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.metrics) private var metrics
    @State private var rows = Loaded<[HomeData.Shelf]>("live/" + PageStore.shared.user)

    var body: some View {
        VStack(alignment: .leading, spacing: metrics.rowSpacing) {
            if let shelves = rows.value {
                if shelves.isEmpty { EmptyMessage(text: "There are no channels on this server.").padding(.horizontal, metrics.margin) }
                ForEach(shelves) { shelf in
                    let isChannels = shelf.id == "channels", width = isChannels ? metrics.square : metrics.still
                    Row(data: shelf.items, cellWidth: width, label: { RowTitle(shelf.library.title) }) { item in
                        isChannels ? Card(item: item, shape: .square, width: width, subtitle: item.currentProgram?.value.title ?? "", plays: true) : .program(item, width: width, model)
                    }
                }
            }
        }
        .loads(id: model.revision) {
            // Programs change while the page is open.
            while let client = model.client, !Task.isCancelled {
                await rows.load("live/" + client.userID) {
                    let kinds: [(String, Query)] = [
                        ("Playing now", ["isAiring": "true"]), ("Movies", ["isMovie": "true", "hasAired": "false"]), ("Shows", ["isSeries": "true", "hasAired": "false", "isNews": "false", "isKids": "false", "isSports": "false"]),
                        ("Sports", ["isSports": "true", "hasAired": "false"]), ("Kids", ["isKids": "true", "hasAired": "false"]), ("News", ["isNews": "true", "hasAired": "false"]),
                    ]
                    let channels = try await client.channels(), old = rows.value ?? []
                    // What can't be had stays, except for what's over by now.
                    @Sendable func before(_ row: String) -> [Item] { (old.first { $0.id == row }?.items ?? []).filter { ($0.programEnd ?? .distantFuture) > .now } }
                    return await withTaskGroup(of: (Int, HomeData.Shelf).self) { group in
                        group.addTask { (1, .init(library: Item(id: "channels", name: "Channels"), items: channels)) }
                        for (index, kind) in kinds.enumerated() { group.addTask { (index * 2, .init(library: Item(id: kind.0, name: kind.0), items: (try? await client.programs(kind.1)) ?? before(kind.0))) } }
                        var found: [(Int, HomeData.Shelf)] = []
                        for await entry in group where !entry.1.items.isEmpty { found.append(entry) }
                        return found.sorted { $0.0 < $1.0 }.map(\.1)
                    }
                }
                await Reach.rest(60)
            }
        }
    }
}

extension Card {
    @MainActor static func program(_ program: Item, width: CGFloat, _ model: AppModel) -> Card {
        let start = program.programStart, isOn = (start ?? .distantFuture) <= .now
        let when = start.map { isOn ? "Until \((program.programEnd ?? .now).formatted(date: .omitted, time: .shortened))" : $0.formatted(Calendar.current.isDateInToday($0) ? .dateTime.hour().minute() : .dateTime.weekday().hour().minute()) }
        return Card(item: program, shape: .wide, width: width, subtitle: [program.channelName, when].compactMap { $0 }.joined(separator: " · "), plays: isOn, action: {
            if isOn, let id = program.channelId { model.play(Item(id: id, name: program.channelName, type: "TvChannel")) } else { model.open(.detail(program)) }
        }, isRecording: program.timerId != nil)
    }
}

/// Channels down the side and time across the top.
struct GuideView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.metrics) private var metrics
    @State private var channels: [Item] = []
    @State private var programs: [String: [Item]] = [:]
    @State private var start = Self.halfHour(.now)
    @State private var now = Date.now
    @State private var followsNow = true
    @State private var selected: Item?
    @State private var failure: String?
    @State private var isLoaded = false
    /// Stands in for VoiceOver being on or off, which a test can't change.
    private let isReadAloud: Bool?
    /// The hours it goes over, and the size of a minute and of a line.
    fileprivate static let hours = 12.0, minute: CGFloat = 6, width: CGFloat = hours * 60 * minute, rowHeight: CGFloat = 74, gap: CGFloat = 6
    private var side: CGFloat { metrics.isCompact ? 84 : 190 }

    init(isReadAloud: Bool? = nil) { self.isReadAloud = isReadAloud }

    static func halfHour(_ date: Date) -> Date { Date(timeIntervalSinceReferenceDate: (date.timeIntervalSinceReferenceDate / 1800).rounded(.down) * 1800) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            FadingLine { HStack(spacing: 0) {
                ForEach(0 ..< 7, id: \.self) { day in
                    let date = Calendar.current.date(byAdding: .day, value: day, to: Calendar.current.startOfDay(for: .now))!
                    TextOption(title: day == 0 ? "Today" : date.formatted(.dateTime.weekday(.wide)), isOn: Calendar.current.isDate(start, inSameDayAs: date), size: metrics.nav) { followsNow = day == 0; start = day == 0 ? Self.halfHour(.now) : date.addingTimeInterval(18 * 3600) }
                }
            } }
            .padding(.horizontal, metrics.margin - 11).padding(.bottom, 10)
            if let failure { EmptyMessage(text: failure).padding(.horizontal, metrics.margin) }
            else if isLoaded, channels.isEmpty { EmptyMessage(text: "There are no channels on this server.").padding(.horizontal, metrics.margin) }
            ScrollView(.vertical) {
                HStack(alignment: .top, spacing: 0) {
                    // The lazy stack guesses where far channels are from the ones it has made. They're only level with their programmes if all are equally high, so each has its own gap and the space beside the times is outside.
                    VStack(spacing: 0) {
                        Color.clear.frame(height: 26)
                        LazyVStack(spacing: 0) { ForEach(channels) { channel in ChannelName(channel: channel).frame(width: side, height: Self.rowHeight).padding(.top, Self.gap) } }
                    }
                    .frame(width: side)
                    ScrollView(.horizontal) {
                        VStack(alignment: .leading, spacing: Self.gap) {
                            times
                            GuideLines(channels: channels, programs: programs, start: start, isReadAloud: isReadAloud, selected: $selected).environment(\.guideNow, now)
                        }
                        .overlay(alignment: .topLeading) { nowMark }
                        .padding(.trailing, metrics.margin)
                    }
                    .scrollIndicators(.never)
                }
                .padding(.leading, metrics.margin).padding(.bottom, 80 + model.footerHeight).scrollsWithKeys()
            }
            .scrollIndicators(.never)
            .safeAreaInset(edge: .bottom, spacing: 0) { if let selected { ProgramLine(program: selected) { withAnimation(.easeOut(duration: 0.2)) { self.selected = nil } } } }
        }
        .unfolds(selected != nil) { withAnimation(.easeOut(duration: 0.2)) { selected = nil } }
        .loads(id: "\(start)\(model.revision)") { await load() }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(20))
                now = .now
                if followsNow, Self.halfHour(now) != start { start = Self.halfHour(now) }
            }
        }
    }

    /// How far across the guide the present is.
    private var nowOffset: CGFloat { now.timeIntervalSince(start) / 60 * Self.minute }

    private var times: some View {
        HStack(spacing: 0) {
            ForEach(0 ..< Int(Self.hours * 2), id: \.self) { slot in
                Text(start.addingTimeInterval(Double(slot) * 1800).formatted(date: .omitted, time: .shortened)).font(.ui(15, 550)).monospacedDigit().foregroundStyle(Theme.soft)
                    .frame(width: 30 * Self.minute, alignment: .leading)
            }
        }
        .frame(height: 26)
    }

    /// The present is a short mark among the times. A line down the whole guide would run through the titles, so each programme's own shading shows how far along it is.
    @ViewBuilder private var nowMark: some View {
        if nowOffset >= 0, nowOffset < Self.width { Capsule().fill(Theme.ink).frame(width: 3, height: 8).padding(.top, 24).offset(x: nowOffset - 1.5).allowsHitTesting(false) }
    }

    private func load() async {
        guard let client = model.client else { return }
        do {
            let all = try await client.channels()
            withAnimation(Motion.arrive) { channels = all; isLoaded = true }
            let found = try await client.programs(channels: channels.map(\.id), from: start, to: start.addingTimeInterval(Self.hours * 3600))
            guard !Task.isCancelled else { return }
            withAnimation(Motion.arrive) { programs = Dictionary(grouping: found) { $0.channelId ?? "" }; failure = nil }
        } catch is CancellationError {
        } catch { withAnimation(Motion.arrive) { failure = error.localizedDescription } }
    }
}

extension EnvironmentValues {
    /// The present in the guide. Only what shows it reads it, so nothing else is worked out again as time goes by.
    @Entry fileprivate var guideNow = Date.now
}

/// The programmes of all channels, of which only those in view and just around it are made. A lazy stack would make every one, because it's in two scroll views, one in the other.
private struct GuideLines: View {
    @Environment(\.accessibilityVoiceOverEnabled) private var isVoiceOverOn
    let channels: [Item]
    let programs: [String: [Item]]
    let start: Date
    let isReadAloud: Bool?
    @Binding var selected: Item?
    /// What's in view, in whole lines and in tenths of half an hour.
    @State private var seen = CGRect.zero

    private static let line = GuideView.rowHeight + GuideView.gap, slot = 30 * GuideView.minute

    var body: some View {
        // VoiceOver goes from one programme to the next without scrolling, so it needs all of them.
        let area = isReadAloud ?? isVoiceOverOn ? CGRect(x: 0, y: 0, width: GuideView.width, height: CGFloat(channels.count) * Self.line) : seen
        let shown = (Int(area.minY / Self.line) - 1 ..< Int(area.maxY / Self.line) + 2).clamped(to: channels.indices)
        VStack(alignment: .leading, spacing: GuideView.gap) {
            ForEach(shown, id: \.self) { row in
                // The lines take turns with the next half hour, so that going across never makes a programme for each of them at once.
                let turn = Self.slot * CGFloat(row % 10) / 10, from = ((area.minX + turn) / Self.slot).rounded(.down) * Self.slot - turn
                GuideLine(programs: programs[channels[row].id] ?? [], start: start, from: from - Self.slot, to: from + area.width + 2 * Self.slot, selected: $selected)
                    .frame(height: GuideView.rowHeight)
            }
        }
        .padding(.top, CGFloat(shown.lowerBound) * Self.line)
        .frame(width: GuideView.width, height: max(0, CGFloat(channels.count) * Self.line - GuideView.gap), alignment: .topLeading)
        .onGeometryChange(for: CGRect.self) { place in
            let down = place.bounds(of: .scrollView(axis: .vertical)) ?? .zero, across = place.bounds(of: .scrollView(axis: .horizontal)) ?? .zero
            return CGRect(x: (across.minX / Self.slot * 10).rounded(.down) * Self.slot / 10, y: (down.minY / Self.line).rounded(.down) * Self.line, width: across.width, height: (down.height / Self.line).rounded(.up) * Self.line)
        } action: { seen = $0 }
    }
}

/// What one channel shows between two places across.
private struct GuideLine: View {
    let programs: [Item]
    let start: Date
    let from: CGFloat
    let to: CGFloat
    @Binding var selected: Item?

    var body: some View {
        let places: [GuidePlace] = programs.compactMap { program in
            guard let on = program.programStart, let off = program.programEnd else { return nil }
            let place = GuidePlace(program: program, on: on, off: off, start: start)
            return place.right > 0 && place.left < GuideView.width ? place : nil
        }
        // A keyboard can only go to a programme that's there. So the next one on each side is, however far away it is, and so are the line's first and last, which it goes to from the lines above and below.
        let reachable: [String?] = [places.first?.id, places.last { $0.right <= from }?.id, places.first { $0.left >= to }?.id, places.last?.id]
        ZStack(alignment: .topLeading) {
            Color.clear
            ForEach(places.filter { $0.right > from && $0.left < to || reachable.contains($0.id) }) { place in
                let width = max(8, place.right - place.left - 4)
                GuideCell(place: place, width: width, selected: $selected).frame(width: width).offset(x: place.left)
            }
        }
    }
}

/// A programme, and where it is in the guide.
private struct GuidePlace: Identifiable {
    let program: Item
    let on: Date
    let off: Date
    let start: Date
    var id: String { program.id }
    var left: CGFloat { max(0, on.timeIntervalSince(start) / 60) * GuideView.minute }
    var right: CGFloat { min(GuideView.hours * 60, off.timeIntervalSince(start) / 60) * GuideView.minute }
}

private struct ChannelName: View {
    @Environment(AppModel.self) private var model
    let channel: Item
    @Environment(\.metrics) private var metrics
    @State private var hovering = false
    var body: some View {
        Button { model.play(channel) } label: {
            HStack(spacing: 12) {
                ZStack {
                    if hovering { Image(systemName: "play.fill").font(.system(size: 20)).foregroundStyle(Theme.ink) }
                    else if let client = model.client, channel.imageTags?["Primary"] != nil { Picture(url: Artwork.poster(channel, client: client, width: 240), contentMode: .fit) }
                    else { Text(channel.number ?? channel.channelNumber ?? "").font(.ui(18, 640)).foregroundStyle(Theme.ink) }
                }
                .frame(width: metrics.isCompact ? 64 : 48, height: 40)
                if !metrics.isCompact { Text(channel.title).font(.ui(16, 600)).foregroundStyle(Theme.ink).lineLimit(2) }
                Spacer(minLength: 0)
            }
            .frame(maxHeight: .infinity)
        }
        .buttonStyle(PlainPress()).onHover { hovering = $0 }
        .accessibilityLabel("Play \(channel.title)")
        .contextMenu { ItemMenu(items: [channel]) }
    }
}

private struct GuideCell: View {
    let place: GuidePlace
    let width: CGFloat
    @Binding var selected: Item?
    @State private var hovering = false
    private var program: Item { place.program }
    var body: some View {
        Button { withAnimation(.easeOut(duration: 0.2)) { selected = selected?.id == program.id ? nil : program } } label: {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 7) {
                    if program.timerId != nil { Circle().fill(Color(red: 0.86, green: 0.25, blue: 0.22)).frame(width: 9, height: 9) }
                    Text(program.title).font(.ui(16, 600)).lineLimit(1)
                }
                Text(program.episodeTitle ?? program.programStart?.formatted(date: .omitted, time: .shortened) ?? "").font(.ui(15)).foregroundStyle(Theme.soft).lineLimit(1)
            }
            // The name of a long programme stays in view for as long as any of it does.
            .visualEffect { [width] content, proxy in
                content.offset(x: min(max(0, 12 - proxy.frame(in: .scrollView(axis: .horizontal)).minX), max(0, width - 24 - proxy.size.width)))
            }
            .foregroundStyle(Theme.ink).padding(.horizontal, 12)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .background { GuideShade(place: place, isSelected: selected?.id == program.id, hovering: hovering) }
            .clipShape(RoundedRectangle(cornerRadius: Theme.radius, style: .continuous)).contentShape(Rectangle())
        }
        .buttonStyle(PlainPress(scale: 1)).onHover { hovering = $0 }
        .contextMenu { RecordMenu(program: program) }
    }
}

/// Behind a programme: brighter while it's on, and more so for the part that has been shown.
private struct GuideShade: View {
    @Environment(\.guideNow) private var now
    let place: GuidePlace
    let isSelected: Bool
    let hovering: Bool
    var body: some View {
        let isOn = place.on <= now && place.off > now
        Color.white.opacity(isSelected ? 0.2 : hovering ? 0.13 : isOn ? 0.08 : 0.05)
            .overlay(alignment: .leading) { if isOn { Color.white.opacity(0.09).frame(width: max(0, now.timeIntervalSince(place.start) / 60 * GuideView.minute - place.left)) } }
    }
}

private struct RecordMenu: View {
    @Environment(AppModel.self) private var model
    let program: Item
    var body: some View {
        if program.timerId != nil { Button("Don't record") { model.cancelRecording(program) } } else { Button("Record") { model.record(program, series: false) } }
        if program.isSeries == true {
            if program.seriesTimerId != nil { Button("Stop recording the series") { model.cancelRecording(program, series: true) } } else { Button("Record the series") { model.record(program, series: true) } }
        }
    }
}

/// The chosen program, along the bottom of the guide.
private struct ProgramLine: View {
    @Environment(AppModel.self) private var model
    @Environment(\.metrics) private var metrics
    let program: Item
    let close: () -> Void
    @State private var full: Item?
    @State private var hovering = false

    var body: some View {
        let isOn = (program.programStart ?? .distantFuture) <= .now && (program.programEnd ?? .distantPast) > .now
        AdaptiveStack(alignment: .center, spacing: metrics.isCompact ? 12 : 26) {
            // Its page has the whole description.
            Button { model.open(.detail(program)) } label: { words }.buttonStyle(PlainPress(scale: 1)).onHover { hovering = $0 }
            if !metrics.isCompact { Spacer(minLength: 0) }
            HStack(spacing: 0) {
                TextOption(title: program.timerId == nil ? "Record" : "Don't record") { program.timerId == nil ? model.record(program, series: false) : model.cancelRecording(program); close() }
                if program.isSeries == true { TextOption(title: program.seriesTimerId == nil ? "Record series" : "Stop series") { program.seriesTimerId == nil ? model.record(program, series: true) : model.cancelRecording(program, series: true); close() } }
                if metrics.isCompact { Spacer(minLength: 0) }
                IconButton("xmark", "Close", size: 15, action: close)
            }
            .padding(.leading, metrics.isCompact ? -11 : 0)
            if isOn { SolidButton(title: "Watch", symbol: "play.fill", isWide: metrics.isCompact) { if let id = program.channelId { model.play(Item(id: id, name: program.channelName, type: "TvChannel")) } } }
        }
        .padding(.horizontal, metrics.margin).padding(.top, 46).padding(.bottom, 26 + model.footerHeight)
        .background { Rectangle().fill(Material.regular).materialActiveAppearance(.active).mask(LinearGradient(gradient: .eased(.black, from: 0, to: 1), startPoint: .top, endPoint: UnitPoint(x: 0.5, y: metrics.isCompact ? 0.17 : 0.35))) }
        .task(id: program.id) {
            let found = try? await model.client?.item(program.id)
            withAnimation(Motion.arrive) { full = found }
        }
    }

    private var words: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(program.title).font(.ui(metrics.heading, 640)).underline(hovering).foregroundStyle(Theme.ink).lineLimit(1)
            Text([program.episodeTitle, program.channelName, "\(program.programStart?.formatted(date: .omitted, time: .shortened) ?? "") to \(program.programEnd?.formatted(date: .omitted, time: .shortened) ?? "")"].compactMap { $0 }.joined(separator: " · "))
                .font(.ui(metrics.body)).foregroundStyle(Theme.softOnArt).lineLimit(1)
            if let overview = (full ?? program).overview { Text(overview).font(.ui(metrics.body)).foregroundStyle(Theme.ink).lineLimit(2).multilineTextAlignment(.leading).frame(maxWidth: 900, alignment: .leading) }
        }
    }
}

extension AppModel {
    func record(_ program: Item, series: Bool) {
        Task { do { try await client?.record(program: program.id, series: series); show(series ? "Every episode of \(program.title) will be recorded" : (program.programStart ?? .now) > .now ? "\(program.title) will be recorded" : "Recording \(program.title)"); libraryChanged() } catch { show("The server couldn't schedule that recording.") } }
    }

    func cancelRecording(_ program: Item, series: Bool = false) {
        Task {
            do {
                if series, let id = program.seriesTimerId { try await client?.cancelSeriesTimer(id) } else if let id = program.timerId { try await client?.cancelTimer(id) }
                show("Recording cancelled")
                libraryChanged()
            } catch { show("The server didn't cancel that recording.") }
        }
    }
}

/// There can be hundreds of them. On iOS only a grid that's a page of its own leaves out the cards nobody sees, so there what's over them goes into it.
struct Recordings<Header: View>: View {
    @Environment(AppModel.self) private var model
    @Environment(\.metrics) private var metrics
    #if os(iOS)
    @Environment(\.pageGlass) private var pageGlass
    #endif
    @ViewBuilder let header: Header
    @State private var items = Loaded<[Item]>()

    var body: some View {
        // Not a Group: loading attached to one that starts empty never runs.
        VStack(alignment: .leading, spacing: 0) {
            #if os(macOS)
            if let list = items.value {
                if list.isEmpty { message }
                CardGrid(width: metrics.still, ids: list.map(\.id)) { card(list[$0]) }
            }
            #else
            let list = items.value ?? []
            GridPage(width: metrics.still, shape: .wide, count: list.count, ids: list.map(\.id)) {
                VStack(alignment: .leading, spacing: 26) {
                    header
                    if items.value?.isEmpty == true { message }
                }
                .frame(maxWidth: .infinity, alignment: .leading).padding(.bottom, 4)
            } cell: { card(list[$0]) }
            // It starts at the top, and the part before it may have left the bar as it was further down.
            .onAppear { if items.value == nil { pageGlass?.amount = 0; model.barGlass = 0 } }
            #endif
        }
        #if os(macOS)
        .padding(.horizontal, metrics.margin)
        #endif
        .task(id: model.revision) {
            // Servers don't say when a recording starts or ends.
            while let client = model.client, !Task.isCancelled {
                await items.load("recordings/" + client.userID) { try await client.recordings() }
                try? await Task.sleep(for: .seconds(10))
            }
        }
    }

    private var message: some View { EmptyMessage(text: "Nothing has been recorded yet.") }

    private func card(_ item: Item) -> Card {
        Card(item: item, shape: .wide, subtitle: [item.episodeTitle, item.status == "InProgress" ? "Recording now" : (item.programStart ?? item.added)?.formatted(.dateTime.day().month())].compactMap { $0 }.joined(separator: " · "), plays: true)
    }
}

private struct Scheduled: View {
    @Environment(AppModel.self) private var model
    @Environment(\.metrics) private var metrics
    @State private var timers: [RecordingTimer]?
    @State private var series: [RecordingTimer]?

    var body: some View {
        VStack(alignment: .leading, spacing: 34) {
            // Only the server can say that there's nothing.
            if timers?.isEmpty == true, series?.isEmpty == true { EmptyMessage(text: "Nothing is set to record. Choose a program in the guide to record it.") }
            if let timers, !timers.isEmpty { block("Coming up", timers, opens: true) { timer in timer.startDate.flatMap(parseDate).map { $0.formatted(.dateTime.weekday(.wide).day().month().hour().minute()) } ?? "" } cancel: { timer in if let id = timer.id { try await model.client?.cancelTimer(id) } } }
            if let series, !series.isEmpty { block("Series", series) { $0.recordNewOnly == true ? "New episodes" : "Every episode" } cancel: { timer in if let id = timer.id { try await model.client?.cancelSeriesTimer(id) } } }
        }
        .padding(.horizontal, metrics.margin)
        .task(id: model.revision) {
            while !Task.isCancelled {
                await load()
                try? await Task.sleep(for: .seconds(10))
            }
        }
    }

    private func load() async {
        guard let client = model.client else { return }
        async let one = try? client.timers()
        async let many = try? client.seriesTimers()
        let single = await one?.sorted { ($0.startDate ?? "") < ($1.startDate ?? "") }, repeated = await many
        // What didn't come stays as it was.
        withAnimation(Motion.arrive) { timers = single ?? timers; series = repeated ?? series }
    }

    private func block(_ title: String, _ list: [RecordingTimer], opens: Bool = false, when: @escaping (RecordingTimer) -> String, cancel: @escaping (RecordingTimer) async throws -> Void) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            RowTitle(title)
            ForEach(list) { timer in
                HStack(spacing: 20) {
                    AdaptiveStack(spacing: metrics.isCompact ? 1 : 20) {
                        Group { if let program = timer.programId, opens { WordLink(text: timer.name ?? "") { model.open(id: program, name: timer.name, type: "Program") } } else { Text(timer.name ?? "") } }
                            .font(.ui(metrics.body * 1.05, 600)).foregroundStyle(Theme.ink).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                        if !metrics.isCompact { Text(timer.channelName ?? "").foregroundStyle(Theme.soft).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading) }
                        Text(when(timer)).foregroundStyle(Theme.soft).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    TextOption(title: "Cancel", size: metrics.body) { Task { do { try await cancel(timer); await load() } catch { model.show("The server didn't cancel that recording.") } } }
                }
                .font(.ui(metrics.body)).frame(height: metrics.isCompact ? 58 : 44)
            }
        }
    }
}
