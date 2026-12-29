import SwiftUI

struct WrappedPage: View {
    @Environment(AppModel.self) private var model
    @Environment(\.metrics) private var metrics
    @Environment(\.isActivePage) private var active
    @State private var years: [WrappedYear]?
    @State private var selected: Int?
    @State private var failed = false
    @State private var retry = 0

    private var current: WrappedYear? { years?.first { $0.year == selected } ?? years?.first }

    var body: some View {
        PageScroll {
            VStack(alignment: .leading, spacing: metrics.isCompact ? 22 : 34) {
                HStack {
                    Text(model.accounts.current.map { "\($0.userName)’s Wrapped" } ?? "Wrapped")
                        .font(.ui(metrics.isCompact ? 24 : metrics.title, 650)).lineLimit(2).accessibilityAddTraits(.isHeader)
                    Spacer()
                    if let years, let current {
                        if years.count > 1 {
                            Menu {
                                ForEach(years, id: \.year) { entry in
                                    Button { withAnimation(Motion.arrive) { selected = entry.year } } label: {
                                        if current.year == entry.year { Label(String(entry.year), systemImage: "checkmark") }
                                        else { Text(String(entry.year)) }
                                    }
                                }
                            } label: {
                                HStack(spacing: 6) { Text(String(current.year)); Image(systemName: "chevron.down").font(.system(size: 13, weight: .semibold)) }
                                    .frame(minHeight: 44).contentShape(Rectangle())
                            }
                            #if os(macOS)
                            .menuStyle(.borderlessButton)
                            #endif
                            .menuIndicator(.hidden).fixedSize()
                            .accessibilityLabel("Year, \(String(current.year))")
                        } else { Text(String(current.year)) }
                    }
                }
                .font(.ui(metrics.heading, 600))
                if let current {
                    WrappedSummary(summary: current).id(current.year)
                } else if failed {
                    EmptyMessage(text: "Couldn’t load your watch history.", button: "Try again") { retry += 1 }
                } else if years != nil {
                    EmptyMessage(text: "No watched movies or episodes with a play date yet.")
                } else { ProgressView().accessibilityLabel("Loading watch history") }
            }
            .foregroundStyle(Theme.ink)
            .frame(maxWidth: 960, alignment: .leading).padding(.horizontal, metrics.margin).frame(maxWidth: .infinity)
        }
        .task(id: [active ? 1 : 0, model.revision, model.reconnections, model.accounts.connection, retry]) {
            guard active, let client = model.client else { return }
            failed = false
            do {
                let result = try await WrappedYear.load(from: client)
                guard !Task.isCancelled, model.client === client else { return }
                withAnimation(Motion.arrive) { years = result }
            } catch {
                guard !Task.isCancelled else { return }
                years = nil
                failed = true
            }
        }
    }
}

private struct WrappedSummary: View {
    @Environment(AppModel.self) private var model
    @Environment(\.metrics) private var metrics
    let summary: WrappedYear
    private let gold = Color(red: 245 / 255, green: 196 / 255, blue: 107 / 255)
    private var width: CGFloat { min(960, metrics.width - 2 * metrics.margin) }
    private var narrow: Bool { width < 680 }

    var body: some View {
        let shows = summary.shows, films = summary.films
        let pairs = [shows.map { $0.item }, films]
        let covers = (0 ..< 3).flatMap { index in pairs.compactMap { $0.indices.contains(index) ? $0[index] : nil } }
            .filter { $0.imageTags?["Primary"] != nil }
        VStack(alignment: .leading, spacing: narrow ? 26 : 34) {
            if narrow {
                posters(covers)
                counts
            } else {
                HStack { counts; Spacer(minLength: 0); posters(covers) }
            }
            HStack(alignment: .top, spacing: narrow ? 16 : 40) {
                fact("Busiest month", summary.month)
                if let genre = summary.genre { fact("Top genre", genre) }
            }
            let columns = narrow ? AnyLayout(VStackLayout(alignment: .leading, spacing: 24)) : AnyLayout(HStackLayout(alignment: .top, spacing: 40))
            columns {
                if !shows.isEmpty {
                    ranking("Top shows", shows.map { ($0.item, $0.count == 1 ? "1 episode" : "\($0.count) episodes") })
                }
                if !films.isEmpty {
                    ranking("Longest movies", films.map { ($0, Format.runtime($0.runtime)) })
                }
            }
            Text("Each watched movie or episode counts once, in the year Jellyfin last recorded a play.")
                .font(.ui(metrics.body)).foregroundStyle(Theme.soft).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var counts: some View {
        VStack(alignment: .leading, spacing: 4) {
            if summary.movies > 0 { count(summary.movies, "movie") }
            if summary.episodes > 0 { count(summary.episodes, "episode") }
            if summary.seconds > 0 {
                Text("\(Format.runtime(summary.seconds)) combined runtime").font(.ui(metrics.reading)).foregroundStyle(Theme.soft).padding(.top, 5)
            }
        }
    }

    private func count(_ number: Int, _ label: String) -> some View {
        (Text(number.formatted()).foregroundColor(gold) + Text(" " + label + (number == 1 ? "" : "s")))
            .font(.ui(narrow ? 44 : min(64, width * 0.067), 700)).tracking(-1.2).lineLimit(1).minimumScaleFactor(0.55)
    }

    @ViewBuilder private func posters(_ covers: [Item]) -> some View {
        let items = Array(covers.prefix(3))
        if !items.isEmpty, let client = model.client {
            let size = narrow ? min(130, width * 0.37) : width * 0.18
            ZStack {
                ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                    let side: CGFloat = index == 0 ? 0 : index == 1 ? -1 : 1
                    let shift: CGFloat = items.count == 2 ? 0.34 : 0
                    ZStack { Cover(item: item, url: Artwork.poster(item, client: client, width: 400)) }
                        .frame(width: size, height: size * 1.5).clipped().clipShape(RoundedRectangle(cornerRadius: Theme.radius))
                        .rotationEffect(.degrees(Double(side * 10)))
                        .offset(x: size * (side * 0.68 + shift), y: index == 0 ? -8 : 10).zIndex(index == 0 ? 1 : 0)
                }
            }
            .frame(width: narrow ? width : width * 0.46, height: size * 1.72).accessibilityHidden(true)
        }
    }

    private func fact(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.ui(metrics.body)).foregroundStyle(Theme.soft)
            Text(value).font(.ui(narrow ? 25 : 30, 620)).minimumScaleFactor(0.75).lineLimit(2)
        }.frame(maxWidth: .infinity, alignment: .leading).accessibilityElement(children: .combine)
    }

    private func ranking(_ title: String, _ rows: [(Item, String)]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            RowTitle(title).padding(.bottom, 8)
            ForEach(rows.indices, id: \.self) { index in
                let row = rows[index]
                Button { model.open(row.0) } label: {
                    HStack(spacing: 12) {
                        Text(String(index + 1)).foregroundStyle(gold).frame(width: 16)
                        Text(row.0.title).lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
                        Text(row.1).font(.ui(metrics.body)).foregroundStyle(Theme.soft).fixedSize()
                    }
                    .font(.ui(metrics.body + 2, 580)).frame(minHeight: 44)
                }.buttonStyle(PlainPress())
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}
