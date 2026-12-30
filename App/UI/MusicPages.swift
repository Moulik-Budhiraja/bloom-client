import SwiftUI

struct SongRow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.metrics) private var metrics
    let item: Item?
    let number: Int?
    var showsArt = false
    var showsArtist = true
    var showsAlbum = true
    var extra: [ItemAction] = []
    let play: () -> Void
    @State private var hovering = false

    var body: some View {
        let isCurrent = item != nil && model.playback.entry?.item.id == item?.id
        Button(action: play) {
            HStack(spacing: 16) {
                if showsArt, let item {
                    ZStack {
                        Cover(item: item, url: model.client.flatMap { client in Artwork.poster(item, client: client, width: 240) }, hash: nil)
                    }
                    .frame(width: 44, height: 44).clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                } else if let number {
                    ZStack {
                        if hovering { Image(systemName: isCurrent && !model.playback.offersPlay ? "pause.fill" : "play.fill").font(.system(size: 14)) }
                        else if isCurrent { Image(systemName: "speaker.wave.2.fill").font(.system(size: 14)) }
                        else { Text("\(number)").monospacedDigit().foregroundStyle(Theme.soft) }
                    }
                    .frame(width: 30)
                }
                if metrics.isCompact {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(item?.title ?? " ").fontWeight(.semibold).lineLimit(1)
                        if showsArtist, let artist = item?.artistLine, !artist.isEmpty { Text(artist).foregroundStyle(Theme.soft).lineLimit(1) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                } else { Text(item?.title ?? " ").fontWeight(.semibold).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading) }
                if showsArtist, !metrics.isCompact { artist.foregroundStyle(Theme.soft).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading) }
                if showsAlbum, metrics.width > 1000 { album.foregroundStyle(Theme.soft).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading) }
                let isFavorite = item.map(model.isFavorite) == true
                if !metrics.isCompact || isFavorite { Image(systemName: "heart.fill").font(.system(size: 12)).foregroundStyle(Theme.soft).opacity(isFavorite ? 1 : 0).accessibilityLabel("Favorite").accessibilityHidden(!isFavorite) }
                Text(item.map { Format.clock($0.runtime) } ?? "").monospacedDigit().foregroundStyle(Theme.soft).frame(width: metrics.isCompact ? 50 : 58, alignment: .trailing)
            }
            .font(.ui(metrics.body))
            .foregroundStyle(Theme.ink)
            .padding(.horizontal, 12)
            .frame(height: showsArt || metrics.isCompact ? 58 : 46)
            .background(Color.white.opacity(hovering ? 0.06 : 0), in: RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(PlainPress(scale: 1) { if let item { model.prefetcher.press(item, whilePlaying: true) } })
        .padding(.horizontal, -12)
        .onHover { hovering = $0; if let item { model.prefetcher.hoverPlay(item, $0, whilePlaying: true) } }
        .contextMenu { if let item { ItemMenu(items: [item], extra: extra) } }
    }

    // The names lead to their pages under a pointer. A finger would hit them by accident, and has them in the menu.
    // Only the row that's pointed at has links, so a long list is no more work to scroll.

    @ViewBuilder private var artist: some View {
        if hovering, Platform.isMac, let item, item.isAudio { ArtistLinks(item: item) } else { Text(item?.artistLine ?? "") }
    }

    @ViewBuilder private var album: some View {
        if hovering, Platform.isMac, let item, let id = item.albumId { WordLink(text: item.album ?? "") { model.open(id: id, name: item.album, type: "MusicAlbum") } } else { Text(item?.album ?? "") }
    }
}

/// Who a song is by. Each name leads to its own page.
struct ArtistLinks: View {
    @Environment(AppModel.self) private var model
    let item: Item

    var body: some View {
        let artists = item.linkedArtists
        if artists.isEmpty { Text(item.artistLine) } else {
            HStack(spacing: 0) {
                ForEach(Array(artists.enumerated()), id: \.offset) { index, artist in
                    WordLink(text: (artist.name ?? "") + (index < artists.count - 1 ? ", " : "")) { model.open(id: artist.id, name: artist.name, type: "MusicArtist") }
                        // With too many for the line, the last ones give way.
                        .layoutPriority(-Double(index))
                }
            }
        }
    }
}

/// An album or a playlist.
struct AlbumPage: View {
    @Environment(AppModel.self) private var model
    @Environment(\.metrics) private var metrics
    let initial: Item
    @State private var data: Loaded<CollectionPage.Contents>
    @State private var isEditing = false

    init(initial: Item) {
        self.initial = initial
        _data = State(initialValue: Loaded(PageRequest.album(initial, user: PageStore.shared.user).key))
    }

    private var item: Item { data.value?.item ?? initial }
    private var songs: [Item] { data.value?.items ?? [] }
    private var isPlaylist: Bool { item.type == "Playlist" }

    var body: some View {
        let art = metrics.isCompact ? min(260, metrics.width * 0.6) : metrics.poster * 1.35
        PageScroll {
            AdaptiveStack(alignment: .top, spacing: metrics.isCompact ? 20 : metrics.gap * 2) {
                if metrics.isCompact || metrics.width > 820 {
                    let url = model.client.flatMap { client in Artwork.poster(item, client: client, width: Artwork.pixels(art)) }
                    ZStack { Cover(item: item, url: url, hash: Artwork.hash(item, .square)) }
                        .frame(width: art, height: art).clipShape(RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
                        .enlarges(item.title, url)
                }
                VStack(alignment: .leading, spacing: 0) {
                    PageTitle(item.title).textSelection(.enabled)
                    HStack(spacing: 0) {
                        if let artist = item.albumArtists?.first ?? item.artistItems?.first {
                            WordLink(text: artist.name ?? "") { model.open(id: artist.id, name: artist.name, type: "MusicArtist") }.foregroundStyle(Theme.ink)
                            Text("   ")
                        }
                        Text([item.yearLine, songs.isEmpty ? nil : "\(songs.count) \(songs.allSatisfy(\.isAudio) ? "song" : "item")\(songs.count == 1 ? "" : "s")", total].compactMap { $0 }.joined(separator: "    ")).foregroundStyle(Theme.soft)
                    }
                    .font(.ui(metrics.body * 1.1, 550)).padding(.top, 8)
                    HStack(spacing: 6) {
                        SolidButton(title: "Play", symbol: "play.fill", isEnabled: !songs.isEmpty,
                                    hovered: { if let first = songs.first { model.prefetcher.hoverPlay(first, $0, whilePlaying: true) } },
                                    pressed: { if let first = songs.first { model.prefetcher.press(first, whilePlaying: true) } }) { model.play(songs) }.padding(.trailing, 10)
                        IconButton("shuffle", "Shuffle", size: 19, box: 48) { model.play(songs, shuffled: true) }
                        IconButton(model.isFavorite(item) ? "heart.fill" : "heart", "Favorite", size: 20, box: 48, isOn: model.isFavorite(item)) { model.setFavorite(!model.isFavorite(item), item) }
                        ActionMenu(item: item, skips: ["Play", "Shuffle", "Add to favorites", "Remove from favorites"])
                    }
                    .padding(.vertical, metrics.isCompact ? 16 : 24)
                    list
                    if let overview = item.overview, !overview.isEmpty { LongText(text: overview, lines: 4).frame(maxWidth: 860, alignment: .leading).padding(.top, 34) }
                }
            }
            .padding(.horizontal, metrics.margin)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .loads(id: model.revision) {
            guard let client = model.client else { return }
            await data.load(.album(initial, user: client.userID), from: client)
        }
        .onChange(of: songs.first?.id, initial: true) { _, _ in
            if let first = songs.first { model.playback.getReady(for: first, opens: false, afterThis: true) }
        }
    }

    private var total: String? {
        let seconds = songs.reduce(0) { $0 + $1.runtime }
        return seconds > 0 ? Format.runtime(seconds) : nil
    }

    @ViewBuilder private var list: some View {
        if data.value != nil, songs.isEmpty { EmptyMessage(text: "There's nothing here yet.") }
        if isPlaylist {
            // A list, because playlists can be reordered by dragging.
            LazyVStack(spacing: 0) {
                ForEach(Array(songs.enumerated()), id: \.element.rowID) { index, song in
                    SongRow(item: song, number: nil, showsArt: true, showsAlbum: song.isAudio, extra: (song.isAudio ? [] : [ItemAction(title: "Details") { model.open(song) }]) + [ItemAction(title: "Remove from this playlist") { remove(song) }]) { model.play(songs, at: index) }
                        .draggable(song.rowID)
                        .dropDestination(for: String.self) { dropped, _ in move(dropped.first, to: index) }
                }
            }
        } else {
            let discs = Dictionary(grouping: songs) { $0.parentIndexNumber ?? 1 }
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(discs.keys.sorted(), id: \.self) { disc in
                    if discs.count > 1 { Text("Disc \(disc)").font(.ui(metrics.body * 1.1, 640)).foregroundStyle(Theme.ink).padding(.top, 18).padding(.bottom, 8) }
                    ForEach(discs[disc] ?? []) { song in
                        SongRow(item: song, number: song.indexNumber ?? 0, showsArtist: song.artistLine != (item.albumArtist ?? ""), showsAlbum: false) {
                            if model.playback.entry?.item.id == song.id { model.playback.togglePlay() } else { model.play(songs, at: songs.firstIndex { $0.id == song.id } ?? 0) }
                        }
                    }
                }
            }
        }
    }

    private func remove(_ song: Item) {
        guard let entry = song.playlistItemId else { return }
        data.edit { $0.items.removeAll { $0.playlistItemId == entry } }
        Task { do { try await model.client?.removeFromPlaylist(item.id, entries: [entry]) } catch { model.show("The server didn't remove that."); model.libraryChanged() } }
    }

    private func move(_ entry: String?, to index: Int) -> Bool {
        guard let entry, let from = songs.firstIndex(where: { $0.rowID == entry }), from != index else { return false }
        data.edit { contents in let song = contents.items.remove(at: from); contents.items.insert(song, at: min(index, contents.items.count)) }
        Task { do { try await model.client?.movePlaylistItem(item.id, entry: entry, to: index) } catch { model.show("The server didn't move that."); model.libraryChanged() } }
        return true
    }
}

/// Loads a page that goes by what's been played again: at once while it's in front, and otherwise when someone is back at it.
private struct AfterPlays: ViewModifier {
    @Environment(AppModel.self) private var model
    @Environment(\.isActivePage) private var isActive
    let isNeeded: Bool
    let load: () async -> Void
    /// How far the plays had come when it was last loaded.
    @State private var seen: Int?

    func body(content: Content) -> some View {
        content
            .task(id: isActive && isNeeded ? model.plays : nil) {
                let plays = model.plays
                guard let last = seen else { return seen = plays }
                guard isActive, isNeeded, last != plays else { return }
                await load()
                if !Task.isCancelled { seen = plays }
            }
            // It loads for that already.
            .onChange(of: isNeeded) { seen = model.plays }
    }
}

extension View {
    func afterPlays(_ isNeeded: Bool = true, load: @escaping () async -> Void) -> some View { modifier(AfterPlays(isNeeded: isNeeded, load: load)) }
}

struct ArtistPage: View {
    @Environment(AppModel.self) private var model
    @Environment(\.metrics) private var metrics
    let initial: Item
    @State private var data: Loaded<Music>
    @State private var tracks: [Item]?
    @State private var loadingTracks = false

    init(initial: Item) {
        self.initial = initial
        _data = State(initialValue: Loaded(PageRequest.artist(initial, user: PageStore.shared.user).key))
    }

    struct Music: Codable, Equatable, Sendable { var item: Item; var albums: [Item]; var songs: [Item]; var similar: [Item] }

    private func prepareTracks(open: Bool) {
        if let first = tracks?.first {
            if open { model.prefetcher.press(first, whilePlaying: true) } else { model.prefetcher.hoverPlay(first, true, whilePlaying: true) }
            return
        }
        guard !loadingTracks, let client = model.client else { return }
        loadingTracks = true
        Task {
            defer { loadingTracks = false }
            guard let list = try? await QueueBuilder(client: client).contents(of: initial), !list.isEmpty else { return }
            tracks = list
            if let first = list.first {
                if open { model.prefetcher.press(first, whilePlaying: true) } else { model.prefetcher.hoverPlay(first, true, whilePlaying: true) }
            }
        }
    }

    var body: some View {
        let item = data.value?.item ?? initial
        PageScroll {
            VStack(alignment: .leading, spacing: metrics.rowSpacing) {
                AdaptiveStack(alignment: .center, spacing: metrics.gap * 1.6) {
                    if let client = model.client, item.imageTags?["Primary"] != nil {
                        let url = Artwork.poster(item, client: client, width: 600), size = metrics.poster * 1.1
                        Picture(url: url).frame(width: size, height: size).clipShape(Circle()).enlarges(item.title, url, radius: size / 2)
                    }
                    VStack(alignment: .leading, spacing: 18) {
                        PageTitle(item.title).textSelection(.enabled)
                        HStack(spacing: 6) {
                            SolidButton(title: "Play", symbol: "play.fill",
                                        hovered: { on in if on { prepareTracks(open: false) } else if let first = tracks?.first { model.prefetcher.hoverPlay(first, false, whilePlaying: true) } },
                                        pressed: { prepareTracks(open: true) }) {
                                if let tracks, !tracks.isEmpty { model.play(tracks) } else { model.play(item) }
                            }.padding(.trailing, 10)
                            IconButton("shuffle", "Shuffle", size: 19, box: 48) {
                                if let tracks, !tracks.isEmpty { model.play(tracks, shuffled: true) } else { model.play(item, shuffled: true) }
                            }
                            IconButton(model.isFavorite(item) ? "heart.fill" : "heart", "Favorite", size: 20, box: 48, isOn: model.isFavorite(item)) { model.setFavorite(!model.isFavorite(item), item) }
                            ActionMenu(item: item, skips: ["Play", "Shuffle", "Add to favorites", "Remove from favorites"])
                        }
                    }
                }
                .padding(.horizontal, metrics.margin)
                if let music = data.value {
                    if !music.songs.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            RowTitle("Most played")
                            VStack(spacing: 0) { ForEach(Array(music.songs.enumerated()), id: \.element.id) { index, song in SongRow(item: song, number: nil, showsArt: true, showsArtist: false) { model.play(music.songs, at: index) } } }
                        }
                        .padding(.horizontal, metrics.margin)
                    }
                    if !music.albums.isEmpty { Row(data: music.albums, cellWidth: metrics.square, label: { RowTitle("Albums") }) { Card(item: $0, width: metrics.square, subtitle: $0.yearLine ?? "") } }
                    if !music.similar.isEmpty { Row(data: music.similar, cellWidth: metrics.square, label: { RowTitle("Similar artists") }) { Card(item: $0, width: metrics.square) } }
                }
                if let overview = item.overview, !overview.isEmpty { LongText(text: overview, lines: 5).frame(maxWidth: 900, alignment: .leading).padding(.horizontal, metrics.margin) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .loads(id: model.revision) {
            guard let client = model.client else { return }
            await data.load(.artist(initial, user: client.userID), from: client)
        }
        .afterPlays { if let client = model.client { await data.load(.artist(initial, user: client.userID), from: client) } }
    }
}

// MARK: - Playing music

/// What's playing, at the foot of every page, here or on another device.
struct PlayingBar: View {
    @Environment(AppModel.self) private var model
    @Environment(\.metrics) private var metrics
    /// While the bar goes away it still shows what was on.
    @State private var last: RemotePlayer?

    var body: some View {
        let height = model.playingBarHeight + 40 + model.bottomInset + (model.isImmersive ? 0 : model.tabBarHeight)
        ZStack(alignment: .bottom) {
            // Solid from where the bar's own text starts.
            Rectangle().fill(Material.ultraThin).materialActiveAppearance(.active)
                .mask(LinearGradient(gradient: .eased(.black, from: 0, to: 1), startPoint: .top, endPoint: UnitPoint(x: 0.5, y: 50 / height)))
                .allowsHitTesting(false)
            Group { if let player = remote { RemoteBar(player: player) } else { music } }
                .environment(\.isActivePage, !model.pagesAreCovered)
                .padding(.horizontal, metrics.margin).frame(height: model.playingBarHeight).touchRow()
                .padding(.bottom, model.isImmersive ? model.bottomInset : model.tabBarHeight + model.bottomInset)
        }
        .frame(height: height)
        .frame(maxHeight: .infinity, alignment: .bottom)
        .onChange(of: model.devices.bar, initial: true) { _, new in if let new { last = new } }
    }

    private var remote: RemotePlayer? { model.showsElsewhere ? model.devices.bar : model.playback.isActive ? nil : last }

    private var music: some View {
        let playback = model.playback, item = playback.item ?? playback.entry?.item
        return HStack(spacing: metrics.isCompact ? 2 : 18) {
            Button { model.open(.nowPlaying) } label: {
                HStack(spacing: 14) {
                    ZStack {
                        if let item {
                            Cover(item: item, url: playback.cover(of: item, width: 240))
                        }
                    }
                    .frame(width: 52, height: 52).clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                    VStack(alignment: .leading, spacing: 1) {
                        Text(item?.title ?? "").font(.ui(16, 600)).foregroundStyle(Theme.ink).lineLimit(1)
                        Text(item?.artistLine ?? "").font(.ui(15)).foregroundStyle(Theme.softOnArt).lineLimit(1)
                    }
                }
            }
            .buttonStyle(PlainPress()).frame(maxWidth: metrics.isCompact ? .infinity : 300, alignment: .leading).help("Now playing")
            HStack(spacing: 0) {
                let back = model.preferences.skipBack, forward = model.preferences.skipForward
                if playback.isAudiobook { IconButton(PlayerView.symbol("gobackward", back), "Back \(back) seconds", size: 20) { playback.skip(-Double(back)) } }
                else if !metrics.isCompact {
                    IconButton("backward.fill", "Previous", size: 17,
                               hovered: { if $0, playback.hasPrevious { playback.getReady(for: playback.queue[playback.index - 1].item, opens: true, afterThis: true) } },
                               pressed: { if playback.hasPrevious { playback.getReady(for: playback.queue[playback.index - 1].item, opens: true, afterThis: true) } }) { playback.previous() }
                }
                IconButton(playback.offersPlay ? "play.fill" : "pause.fill", playback.offersPlay ? "Play" : "Pause", size: 23, box: 46) { playback.togglePlay() }
                if playback.isAudiobook { IconButton(PlayerView.symbol("goforward", forward), "Forward \(forward) seconds", size: 20) { playback.skip(Double(forward)) } }
                else {
                    IconButton("forward.fill", "Next", size: 17,
                               hovered: { if $0, let next = playback.nextEntry?.item { playback.getReady(for: next, opens: true, afterThis: true) } },
                               pressed: { if let next = playback.nextEntry?.item { playback.getReady(for: next, opens: true, afterThis: true) } }) { playback.next() }
                }
            }
            if !metrics.isCompact { Scrubber(position: playback.position, duration: playback.duration) { playback.seek(to: $0) } }
            if Platform.isMac, metrics.width > 1000 { VolumeControl(volume: playback.volume, isMuted: playback.isMuted, set: playback.setVolume, mute: { playback.setMuted(!playback.isMuted) }) }
            IconButton("xmark", "Stop", size: 15) { playback.stop() }.padding(.trailing, metrics.isCompact ? -10 : 0)
        }
    }
}

/// The time, a line to drag, and the length.
struct Scrubber: View {
    let position: Double
    let duration: Double
    var showsTimes = true
    let seek: (Double) -> Void
    @State private var dragged: Double?
    @State private var hovering = false

    var body: some View {
        let shown = dragged ?? position
        HStack(spacing: 12) {
            if showsTimes { Text(Format.clock(shown)).frame(minWidth: 36, alignment: .leading) }
            GeometryReader { geometry in
                let width = geometry.size.width, share = duration > 0 ? min(1, max(0, shown / duration)) : 0
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.24))
                    Capsule().fill(Theme.ink).frame(width: width * share)
                }
                .frame(height: hovering || dragged != nil ? 7 : 4)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { dragged = min(1, max(0, $0.location.x / width)) * duration }
                    .onEnded { _ in if let dragged { seek(dragged) }; dragged = nil })
            }
            .frame(height: 24)
            .onHover { hovering = $0 }
            .animation(.easeOut(duration: 0.15), value: hovering)
            if showsTimes { Text(Format.clock(duration)).frame(minWidth: 36, alignment: .trailing) }
        }
        .font(.ui(15)).monospacedDigit().foregroundStyle(Theme.softOnArt)
        .accessibilityElement().accessibilityLabel("Position").accessibilityValue(Format.clock(shown))
        .accessibilityAdjustableAction { seek(position + ($0 == .increment ? 10 : -10)) }
    }
}

struct VolumeControl: View {
    let volume: Double
    let isMuted: Bool
    var iconSize: CGFloat = 19
    var box: CGFloat = 40
    var showsSlider = true
    /// As long as there's room, for a page that's about nothing else.
    var isWide = false
    let set: (Double) -> Void
    let mute: () -> Void

    var body: some View {
        HStack(spacing: 2) {
            IconButton(isMuted || volume == 0 ? "speaker.slash.fill" : volume < 40 ? "speaker.wave.1.fill" : "speaker.wave.2.fill", isMuted ? "Unmute" : "Mute", size: iconSize, box: box, action: mute)
            if showsSlider {
                GeometryReader { geometry in
                    let width = geometry.size.width, share = isMuted ? 0 : volume / 100
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.white.opacity(0.24)).frame(height: 4)
                        Capsule().fill(Theme.ink).frame(width: width * share, height: 4)
                        Circle().fill(Theme.ink).frame(width: 13, height: 13).offset(x: (width - 13) * share)
                    }
                    .frame(maxHeight: .infinity).contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0).onChanged { set(100 * Double(min(1, max(0, $0.location.x / width)))) })
                }
                .frame(maxWidth: isWide ? .infinity : 92).frame(height: 28)
                .accessibilityElement().accessibilityLabel("Volume").accessibilityValue("\(Int(volume)) percent")
                .accessibilityAdjustableAction { set(volume + ($0 == .increment ? 5 : -5)) }
            }
        }
    }
}

/// A cover that's blurred past recognition, behind everything about what's playing.
struct OutOfFocus: View {
    let url: URL?
    let hash: String?

    var body: some View {
        Picture(url: url, hash: hash)
            .overlay { Rectangle().fill(Material.regular).materialActiveAppearance(.active) }
            .overlay { Color.black.opacity(0.18) }
    }
}

/// The song, its words and what's coming.
struct NowPlayingPage: View {
    @Environment(AppModel.self) private var model
    @Environment(\.metrics) private var metrics
    @State private var tab = Tab.queue
    @State private var showsSide = false

    private enum Tab: String { case chapters = "Chapters", lyrics = "Lyrics", queue = "Queue", options = "Options" }

    var body: some View {
        let playback = model.playback, item = playback.item ?? playback.entry?.item
        let art = min(metrics.width * 0.36, metrics.height * 0.52)
        ZStack {
            Theme.background
            if let item {
                OutOfFocus(url: playback.cover(of: item, width: 600), hash: Artwork.hash(item, .square))
                    .id(item.albumId ?? item.id).transition(.opacity)
            }
            if let item {
                if metrics.isCompact { upright(item) } else {
                    HStack(alignment: .center, spacing: metrics.margin * 1.5) {
                        VStack(alignment: .leading, spacing: 0) {
                            cover(item, art)
                            controls(item)
                        }
                        .frame(width: art)
                        side
                    }
                    .padding(.horizontal, metrics.margin).padding(.top, metrics.bar).padding(.bottom, 30 + metrics.safe.bottom)
                }
            }
        }
        .onAppear { tab = playback.isAudiobook && playback.chapters.count > 1 ? .chapters : playback.lyrics == nil ? .queue : .lyrics }
    }

    /// On a phone the picture gives way to the words, the queue or the options.
    private func upright(_ item: Item) -> some View {
        VStack(spacing: 0) {
            if showsSide { side.transition(.opacity) } else {
                Spacer(minLength: 0)
                cover(item, min(metrics.width - 2 * metrics.margin, metrics.height * 0.42)).transition(.opacity)
                Spacer(minLength: 0)
            }
            controls(item)
            HStack(spacing: 0) {
                ForEach(tabs, id: \.self) { entry in
                    TextOption(title: entry.rawValue, isOn: showsSide && tab == entry, size: metrics.nav) { withAnimation(.easeOut(duration: 0.22)) { showsSide = !(showsSide && tab == entry); tab = entry } }
                }
            }
            .padding(.top, 10)
        }
        .padding(.horizontal, metrics.margin).padding(.top, metrics.bar + 6).padding(.bottom, metrics.safe.bottom + 6)
    }

    private func cover(_ item: Item, _ size: CGFloat) -> some View {
        let url = model.playback.cover(of: item, width: 1280)
        return ZStack { Cover(item: item, url: url, hash: Artwork.hash(item, .square)) }
            .frame(width: size, height: size).clipShape(RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
            .enlarges(item.album ?? item.title, url)
    }

    private func controls(_ item: Item) -> some View {
        let playback = model.playback
        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Group { if let album = item.albumId { WordLink(text: item.title) { model.open(id: album, name: item.album, type: "MusicAlbum") } } else { Text(item.title) } }
                        .font(.ui(metrics.heading * 1.1, 640)).foregroundStyle(Theme.ink).lineLimit(2).multilineTextAlignment(.leading)
                    ArtistLinks(item: item)
                        .font(.ui(metrics.body * 1.1)).foregroundStyle(Theme.softOnArt).lineLimit(1)
                }
                Spacer()
                IconButton(model.isFavorite(item) ? "heart.fill" : "heart", "Favorite", size: 20, isOn: model.isFavorite(item)) { model.setFavorite(!model.isFavorite(item), item) }
            }
            .padding(.top, 22)
            Scrubber(position: playback.position, duration: playback.duration) { playback.seek(to: $0) }.padding(.top, 12)
            HStack(spacing: 4) {
                if playback.isAudiobook {
                    let back = model.preferences.skipBack, forward = model.preferences.skipForward
                    Spacer()
                    IconButton(PlayerView.symbol("gobackward", back), "Back \(back) seconds", size: 27, box: 54) { playback.skip(-Double(back)) }
                    IconButton(playback.offersPlay ? "play.fill" : "pause.fill", playback.offersPlay ? "Play" : "Pause", size: 36, box: 66) { playback.togglePlay() }
                    IconButton(PlayerView.symbol("goforward", forward), "Forward \(forward) seconds", size: 27, box: 54) { playback.skip(Double(forward)) }
                    Spacer()
                } else {
                    IconButton("shuffle", "Shuffle", size: 18, isOn: playback.isShuffled) { playback.toggleShuffle() }.opacity(playback.isShuffled ? 1 : 0.55)
                    Spacer()
                    IconButton("backward.fill", "Previous", size: 24, box: 54) { playback.previous() }
                    IconButton(playback.offersPlay ? "play.fill" : "pause.fill", playback.offersPlay ? "Play" : "Pause", size: 36, box: 66) { playback.togglePlay() }
                    IconButton("forward.fill", "Next", size: 24, box: 54) { playback.next() }
                    Spacer()
                    IconButton(playback.repeatMode == .one ? "repeat.1" : "repeat", "Repeat", size: 18, isOn: playback.repeatMode != .none) { playback.cycleRepeat() }.opacity(playback.repeatMode == .none ? 0.55 : 1)
                }
            }
            .padding(.top, 8)
        }
    }

    private var tabs: [Tab] {
        let playback = model.playback
        return playback.isAudiobook ? (playback.chapters.count > 1 ? [.chapters, .queue, .options] : [.queue, .options]) : [.lyrics, .queue, .options]
    }

    private func options(_ title: String, @ViewBuilder _ content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.ui(metrics.menu, 550)).foregroundStyle(Theme.softOnArt)
            FadingLine { HStack(spacing: 0) { content() } }.padding(.leading, -11)
        }
    }

    private var side: some View {
        let playback = model.playback, hasLyrics = playback.lyrics?.lyrics?.isEmpty == false
        return VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 0) {
                if !metrics.isCompact { ForEach(tabs, id: \.self) { item in TextOption(title: item.rawValue, isOn: tab == item, size: metrics.nav) { tab = item } } }
                Spacer()
                if tab == .queue, playback.nextEntry != nil { TextOption(title: "Clear", size: metrics.nav) { playback.clearUpcoming() } }
            }
            .padding(.leading, -11)
            if tab == .queue { QueueList() }
            else if tab == .chapters { ChapterList() }
            else if tab == .options {
                VStack(alignment: .leading, spacing: 26) {
                    if !playback.sync.isShared { options("Speed") { SpeedOptions(playback: playback) } }
                    options("Sleep timer") { SleepOptions(playback: playback) }
                }
                .padding(.top, 14)
            }
            else if hasLyrics { LyricsView(lines: playback.lyrics?.lyrics ?? []) }
            else { Text("No lyrics for this song").font(.ui(metrics.reading, 480)).foregroundStyle(Theme.softOnArt).frame(maxHeight: .infinity, alignment: .center) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

struct ChapterList: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        let playback = model.playback, chapters = playback.chapters
        ScrollViewReader { reader in
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(Array(chapters.enumerated()), id: \.offset) { index, chapter in
                        let isCurrent = index == playback.chapterIndex
                        Button { playback.seek(to: chapter.start) } label: {
                            HStack(spacing: 14) {
                                Text(chapter.name ?? "Chapter \(index + 1)").font(.ui(17, isCurrent ? 680 : 560)).foregroundStyle(Theme.ink).lineLimit(1)
                                Spacer()
                                if isCurrent { Image(systemName: "speaker.wave.2.fill").font(.system(size: 14)).foregroundStyle(Theme.ink) }
                                Text(Format.clock(chapter.start)).font(.ui(16)).monospacedDigit().foregroundStyle(Theme.softOnArt)
                            }
                            .frame(height: 46).contentShape(Rectangle())
                        }
                        .buttonStyle(PlainPress()).id(index)
                    }
                }
            }
            .scrollIndicators(.never)
            .onAppear { if let index = playback.chapterIndex { reader.scrollTo(index, anchor: .center) } }
        }
    }
}

struct QueueList: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        let playback = model.playback
        ScrollViewReader { reader in
            List {
                ForEach(playback.queue.filter { !$0.isIntro }) { entry in
                    let isCurrent = entry.id == playback.entry?.id
                    HStack(spacing: 14) {
                        ZStack {
                            Cover(item: entry.item, url: model.client.flatMap { client in entry.item.isAudio ? Artwork.poster(entry.item, client: client, width: 240) : Artwork.wide(entry.item, client: client, width: 240) })
                        }
                        .frame(width: entry.item.isAudio ? 44 : 78, height: 44).clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                        VStack(alignment: .leading, spacing: 1) {
                            Text(entry.item.title).font(.ui(16, isCurrent ? 680 : 580)).foregroundStyle(Theme.ink).lineLimit(1)
                            if !entry.item.subtitle.isEmpty { Text(entry.item.subtitle).font(.ui(15)).foregroundStyle(Theme.softOnArt).lineLimit(1) }
                        }
                        Spacer()
                        if isCurrent { Image(systemName: "speaker.wave.2.fill").font(.system(size: 14)).foregroundStyle(Theme.ink) }
                        else { Text(Format.clock(entry.item.runtime)).font(.ui(15)).monospacedDigit().foregroundStyle(Theme.softOnArt) }
                    }
                    .padding(.vertical, 5).contentShape(Rectangle())
                    .onTapGesture { playback.jump(to: entry) }
                    .contextMenu { if !isCurrent { Button("Remove from queue") { playback.remove(entry) } } }
                    #if os(iOS)
                    .swipeActions(edge: .trailing) { if !isCurrent { Button("Remove", role: .destructive) { playback.remove(entry) }.tint(Theme.recording) } }
                    #endif
                    .listRowBackground(Color.clear).listRowSeparator(.hidden).listRowInsets(.init(top: 0, leading: 0, bottom: 0, trailing: 10))
                    .id(entry.id)
                }
                .onMove { playback.move(from: $0, to: $1) }
            }
            .listStyle(.plain).scrollContentBackground(.hidden).scrollIndicators(.never)
            .padding(.horizontal, Platform.isMac ? -8 : 0) // the list's own inset
            .onAppear { if let id = playback.entry?.id { reader.scrollTo(id, anchor: .top) } }
        }
    }
}

struct LyricsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.metrics) private var metrics
    let lines: [Lyrics.Line]

    var body: some View {
        let isTimed = lines.contains { ($0.start ?? 0) > 0 }
        let now = Int64((model.playback.position + 0.2) * ticksPerSecond)
        let current = isTimed ? lines.lastIndex { ($0.start ?? 0) <= now } : nil
        ScrollViewReader { reader in
            ScrollView {
                VStack(alignment: .leading, spacing: metrics.reading * 0.55) {
                    ForEach(Array(lines.enumerated()), id: \.offset) { index, line in
                        Text(line.text?.isEmpty == false ? line.text! : "♪")
                            .font(.ui(metrics.reading * 1.12, 620)).foregroundStyle(Theme.ink).opacity(!isTimed || index == current ? 1 : 0.38)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                            .onTapGesture { if let start = line.start, isTimed { model.playback.seek(to: Double(start) / ticksPerSecond) } }
                            .id(index)
                    }
                }
                .padding(.vertical, metrics.height * 0.28)
            }
            .scrollIndicators(.never)
            .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.14), .init(color: .black, location: 0.86), .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom))
            .onChange(of: current) { _, index in if let index { withAnimation(.easeInOut(duration: 0.45)) { reader.scrollTo(index, anchor: .center) } } }
            .onAppear { if let current { reader.scrollTo(current, anchor: .center) } }
            .animation(.easeOut(duration: 0.3), value: current)
        }
    }
}
