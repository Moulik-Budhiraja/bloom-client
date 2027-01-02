import SwiftUI

extension Item {
    /// Describe a single version, including the sound track that starts with it.
    func formatBadges(local: MediaSource? = nil) -> [String] {
        guard isVideo, !isListed, !isMissing else { return [] }
        var source = local ?? mediaSources?.first ?? MediaSource()
        if local == nil, source.mediaStreams?.isEmpty != false { source.mediaStreams = mediaStreams }
        let video = source.video
        let audio = source.defaultAudioStreamIndex.flatMap { index in source.audio.first { $0.index == index } } ?? source.audio.first
        let resolution = (video?.height ?? 0) > 0 ? video?.resolution : nil
        let range = video?.rangeLabel
        let sound: String?
        switch audio?.codecLabel {
        case "Atmos", "DTS:X": sound = audio?.codecLabel
        default: sound = audio?.channelLabel ?? audio?.codecLabel
        }
        return [resolution, range == "Dolby Vision" ? "DV" : range, sound].compactMap { $0 }
    }
}

struct TitleFacts: View {
    @Environment(AppModel.self) private var model
    @Environment(\.metrics) private var metrics
    @Environment(\.isActivePage) private var isActive
    let item: Item
    let target: Item
    let seasons: Int?
    @State private var scores = Loaded<TitleRatings>()
    @State private var extra = Loaded<Double>()
    @State private var showingRatings = false

    private var size: CGFloat { min(22, max(17, metrics.width * 0.0125)) }
    private var badges: [String] {
        let local = model.devices.target == nil && model.preferences.externalPlayer.isEmpty && Downloads.shared.file(for: target.id) != nil
        return target.formatBadges(local: local ? Downloads.shared.entry(for: target.id)?.kept : nil)
    }

    private var title: TitleID? { item.titleID ?? model.requests.copies[item.id]?.titleID }
    private var imdbID: String? { item.providerIds?["Imdb"] }
    private var client: SeerrClient? { model.requests.isOn && model.requests.isReached ? model.requests.client : nil }
    private var ratings: TitleRatings {
        var result = scores.value ?? TitleRatings()
        if result.imdb == nil { result.imdb = extra.value }
        return result
    }

    var body: some View {
        let badges = badges
        let canSwap = (item.type == "Movie" || item.type == "Series") && (!ratings.isEmpty || title != nil && client != nil || imdbID != nil)
        Group {
            if canSwap, !facts().isEmpty || !badges.isEmpty {
                Button {
                    withAnimation(.easeInOut(duration: 0.16)) { showingRatings.toggle() }
                } label: {
                    Group {
                        if showingRatings { ratingLine }
                        else { formatLine(badges) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint(showingRatings ? "Show details" : "Show ratings")
            } else { formatLine(badges) }
        }
        .font(.ui(size, 550)).foregroundStyle(Theme.ink)
        .lineLimit(1)
        .task(id: isActive && client != nil ? title : nil) {
            guard isActive, let title, let client else { return }
            await scores.load("ratings/\(PageStore.shared.account)\(title.path)", unlessYoungerThan: 3600) {
                try await within(seconds: 5) { try await client.ratings(title) }
            }
        }
        .task(id: needsIMDb ? imdbID : nil) {
            guard needsIMDb, let imdbID else { return }
            await extra.load("imdb/\(imdbID)", unlessYoungerThan: 3600) {
                try await TitleRatings.imdbScore(imdbID, isShow: item.type == "Series")
            }
        }
    }

    private var waiting: Bool { title != nil && client != nil && scores.value == nil && scores.failure == nil }
    private var needsIMDb: Bool { showingRatings && isActive && (item.type == "Series" || !waiting) && scores.value?.imdb == nil }

    private func formatLine(_ badges: [String]) -> some View {
        let facts = facts(), shortFacts = self.facts(compact: true)
        return ViewThatFits(in: .horizontal) {
            details(facts, badges, gap: metrics.isCompact ? 14 : 18, size: size)
            details(shortFacts, badges, gap: 8, size: 16)
            ScrollView(.horizontal) { details(shortFacts, badges, gap: 7, size: 15) }.scrollIndicators(.hidden)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel((facts + badges.map { $0 == "DV" ? "Dolby Vision" : $0 }).joined(separator: ", "))
        .rowSpace(metrics, size)
    }

    private func facts(compact: Bool = false) -> [String] {
        let isShow = item.type == "Series"
        var list: [String] = []
        if item.type == "Episode" {
            if let code = item.episodeCode { list.append(code) }
            if let date = item.premiereDate.flatMap(parseDate) { list.append(compact ? date.formatted(date: .numeric, time: .omitted) : date.formatted(.dateTime.day().month(.wide).year())) }
        } else if let year = item.yearLine { list.append(year) }
        if isShow, let count = item.isListed ? item.childCount : seasons, count > 1 { list.append("\(count) seasons") }
        if !isShow, !item.isBook, item.runtime > 0 { list.append(Format.runtime(item.runtime)) }
        if let rating = item.officialRating, !rating.isEmpty { list.append(rating) }
        // Whether it's any good matters most for something that isn't there yet.
        if item.isListed, let score = item.communityRating, score > 0 { list.append(score.formatted(.number.precision(.fractionLength(1)))) }
        return list
    }

    private func details(_ words: [String], _ badges: [String], gap: CGFloat, size: CGFloat) -> some View {
        HStack(spacing: gap) {
            ForEach(words.indices, id: \.self) { Text(words[$0]).artShadow() }
            if !badges.isEmpty {
                HStack(spacing: 5) {
                    ForEach(badges.indices, id: \.self) { badge(badges[$0], size: size) }
                }
            }
        }
        .font(.ui(size, 550)).fixedSize()
    }

    private func badge(_ label: String, size: CGFloat, color: Color = Theme.ink) -> some View {
        let pointSize = max(13, (size - 4).rounded())
        return Text(label).font(.ui(pointSize, 650)).tracking(pointSize * 0.025).foregroundStyle(Theme.darkInk)
            .padding(.horizontal, 5).padding(.vertical, 1)
            .background(color, in: RoundedRectangle(cornerRadius: 2))
    }

    private var ratingLine: some View {
        let ratings = ratings
        return HStack(spacing: 18) {
            if let critics = ratings.critics {
                HStack(spacing: 5) {
                    Image(.tomato).resizable().frame(width: size + 3, height: size + 3)
                    Text("\(critics)%").artShadow()
                }.accessibilityElement(children: .ignore).accessibilityLabel("Tomatometer \(critics) percent")
            }
            if let audience = ratings.audience {
                HStack(spacing: 5) {
                    Image(.popcorn).resizable().frame(width: size + 3, height: size + 3)
                    Text("\(audience)%").artShadow()
                }.accessibilityElement(children: .ignore).accessibilityLabel("Popcornmeter \(audience) percent")
            }
            if let imdb = ratings.imdb {
                let score = imdb.formatted(.number.precision(.fractionLength(1)))
                HStack(spacing: 5) {
                    badge("IMDb", size: size, color: Color(red: 245/255, green: 197/255, blue: 24/255))
                    Text(score).artShadow()
                }.accessibilityElement(children: .ignore).accessibilityLabel("IMDb \(score) out of 10")
            }
            if ratings.isEmpty {
                Text(waiting || needsIMDb && imdbID != nil && extra.failure == nil ? "Loading ratings…" : "No ratings yet").artShadow()
            }
        }
        .accessibilityElement(children: .combine)
        .rowSpace(metrics, size)
    }
}

private extension View {
    func rowSpace(_ metrics: Metrics, _ size: CGFloat) -> some View {
        frame(height: size + 5, alignment: .leading)
            .padding(.top, metrics.isCompact ? 14 : 22).padding(.bottom, metrics.isCompact ? 16 : 20)
    }
}
