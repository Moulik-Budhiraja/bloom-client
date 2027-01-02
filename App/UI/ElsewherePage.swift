import SwiftUI

/// The names of the devices that something is on, in place of a title.
struct DeviceNames: View {
    @Environment(AppModel.self) private var model
    @Environment(\.metrics) private var metrics
    /// While the page goes away it still says where that was.
    @State private var last = ""

    var body: some View {
        let devices = model.devices, size: CGFloat = metrics.isCompact ? 24 : metrics.nav
        Group {
            if devices.playing.count > 1 {
                FadingLine {
                    HStack(spacing: 0) {
                        ForEach(devices.playing) { player in
                            TextOption(title: player.deviceName, isOn: player.id == devices.shown?.id, size: size, dim: 0.42) { devices.show(player) }
                        }
                    }
                }
                .padding(.leading, metrics.isCompact ? -11 : -6).padding(.trailing, metrics.isCompact ? -metrics.margin : 0)
            } else {
                Text(devices.shown?.deviceName ?? last).font(.ui(size, 650)).tracking(-0.4).foregroundStyle(Theme.ink).lineLimit(1).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
            }
        }
        .onChange(of: devices.shown?.deviceName, initial: true) { _, name in if let name { last = name } }
    }
}

/// Where it is on the other device, counting on between two answers of the server.
private struct RemoteScrubber: View {
    @Environment(AppModel.self) private var model
    let player: RemotePlayer

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { _ in
            Scrubber(position: player.position(), duration: player.duration) { model.devices.seek(player, to: $0) }.allowsHitTesting(player.canSeek)
        }
    }
}

/// Back, play and forward for a film, and the song before and after for music.
private struct RemoteKeys: View {
    @Environment(AppModel.self) private var model
    let player: RemotePlayer
    /// Larger, and with all of them.
    var isFull = false

    var body: some View {
        let devices = model.devices, item = player.item, back = model.preferences.skipBack, forward = model.preferences.skipForward
        let isSong = item?.isAudio == true && item?.type != "AudioBook", hasNext = isSong || isFull && item?.type == "Episode"
        let side: CGFloat = isFull ? 27 : 20, box: CGFloat = isFull ? 54 : 40
        HStack(spacing: isFull ? 4 : 0) {
            if hasNext { IconButton("backward.fill", "Previous", size: isFull ? 24 : 17, box: box) { devices.previous(player) } }
            if !isSong, player.canSeek { IconButton(PlayerView.symbol("gobackward", back), "Back \(back) seconds", size: side, box: box) { devices.skip(player, by: -Double(back)) } }
            IconButton(player.isPaused ? "play.fill" : "pause.fill", player.isPaused ? "Play" : "Pause", size: isFull ? 36 : 23, box: isFull ? 66 : 46) { devices.togglePlay(player) }
            if !isSong, player.canSeek { IconButton(PlayerView.symbol("goforward", forward), "Forward \(forward) seconds", size: side, box: box) { devices.skip(player, by: Double(forward)) } }
            if hasNext { IconButton("forward.fill", "Next", size: isFull ? 24 : 17, box: box) { devices.next(player) } }
        }
    }
}

/// What's on another device, at the foot of every page.
struct RemoteBar: View {
    @Environment(AppModel.self) private var model
    @Environment(\.metrics) private var metrics
    let player: RemotePlayer

    var body: some View {
        let devices = model.devices, item = player.item
        HStack(spacing: metrics.isCompact ? 2 : 18) {
            Button { devices.show(player); model.open(.elsewhere) } label: { title(item) }
                .buttonStyle(PlainPress()).disabled(item == nil)
                .frame(maxWidth: metrics.isCompact ? .infinity : 340, alignment: .leading).help("Playing on \(player.deviceName)")
            if item != nil {
                if player.canControl {
                    if metrics.isCompact { IconButton(player.isPaused ? "play.fill" : "pause.fill", player.isPaused ? "Play" : "Pause", size: 23, box: 46) { devices.togglePlay(player) } }
                    else { RemoteKeys(player: player) }
                }
                if !metrics.isCompact {
                    if player.duration > 0 { RemoteScrubber(player: player) } else { Spacer(minLength: 0) }
                    if metrics.width > 1000, player.takes("SetVolume"), let volume = player.volume {
                        VolumeControl(volume: Double(volume), isMuted: player.isMuted, set: { devices.setVolume(player, Int($0)) }, mute: { devices.toggleMute(player) })
                    }
                }
            } else { Spacer(minLength: 0) }
            IconButton("xmark", devices.target == nil ? "Hide" : "Disconnect", size: 15) { devices.putAway() }.padding(.trailing, metrics.isCompact ? -10 : 0)
        }
    }

    private func title(_ item: Item?) -> some View {
        HStack(spacing: 14) {
            if let item, let client = model.client {
                let isSquare = Artwork.shape(item) == .square
                Picture(url: Artwork.url(item, isSquare ? .square : .wide, client: client, width: 240))
                    .frame(width: isSquare ? 52 : 84, height: isSquare ? 52 : 48)
                    .overlay(alignment: .bottom) { if metrics.isCompact, !isSquare, player.duration > 0 { progress } }
                    .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(item.map { $0.seriesName ?? $0.title } ?? "Nothing playing").font(.ui(16, 600)).foregroundStyle(Theme.ink).lineLimit(1)
                Text("On \(player.deviceName)").font(.ui(15)).foregroundStyle(Theme.softOnArt).lineLimit(1)
            }
        }
        .contentShape(Rectangle())
    }

    private var progress: some View {
        TimelineView(.periodic(from: .now, by: 5)) { _ in
            Capsule().fill(Color.white.opacity(0.4))
                .overlay(alignment: .leading) { Capsule().fill(Theme.ink).frame(width: 72 * player.position() / player.duration) }
                .frame(width: 72, height: 3).padding(.bottom, 5)
        }
    }
}

/// What's playing on another device, with everything it can be told from here.
struct ElsewherePage: View {
    @Environment(AppModel.self) private var model
    @Environment(\.metrics) private var metrics
    @Environment(\.isActivePage) private var isActive
    /// While the page goes away it still shows what was on.
    @State private var last: RemotePlayer?
    /// On a phone the picture gives way to the tracks.
    @State private var side: Side?

    private enum Side: String { case subtitles = "Subtitles", audio = "Audio" }

    var body: some View {
        ZStack {
            Theme.background
            if let player = model.devices.shown ?? last, let item = player.item, let client = model.client {
                OutOfFocus(url: Artwork.poster(item, client: client, width: 600), hash: Artwork.hash(item, Artwork.shape(item) == .square ? .square : .poster)).id(item.seriesId ?? item.albumId ?? item.id).transition(.opacity)
                if metrics.isCompact { upright(player, item, client) } else { wide(player, item, client) }
            }
        }
        .onChange(of: model.devices.shown, initial: true) { old, new in
            if let new { last = new }
            if old?.id != new?.id { side = nil }
        }
        .onChange(of: isActive, initial: true) { _, isActive in
            model.devices.isWatched = isActive
            if isActive, let item = (model.devices.shown ?? last)?.item {
                model.playback.getReady(for: item, opens: false, warmBytes: !Platform.isMac && !model.prefetcher.isMetered)
            }
        }
        .onDisappear { model.devices.isWatched = false }
    }

    private func upright(_ player: RemotePlayer, _ item: Item, _ client: JellyfinClient) -> some View {
        let sides = sides(player), open = side.flatMap { sides.contains($0) ? $0 : nil }
        return VStack(spacing: 0) {
            if let open { tracks(player, open).transition(.opacity) } else {
                Spacer(minLength: 0)
                // Under the picture there's always the same, so what's left is for that.
                cover(item, client, width: metrics.width - 2 * metrics.margin, height: min(metrics.height * 0.42, metrics.height - metrics.bar - metrics.safe.bottom - 350)).transition(.opacity)
                Spacer(minLength: 0)
            }
            name(player, item).padding(.top, 22)
            if player.duration > 0 { RemoteScrubber(player: player).padding(.top, 12) }
            if player.canControl { RemoteKeys(player: player, isFull: true).padding(.top, 8) }
            if player.takes("SetVolume"), let volume = player.volume {
                VolumeControl(volume: Double(volume), isMuted: player.isMuted, isWide: true, set: { model.devices.setVolume(player, Int($0)) }, mute: { model.devices.toggleMute(player) })
                    .padding(.leading, -9).padding(.top, 4)
            }
            HStack(spacing: 0) {
                SolidButton(title: "Play here",
                            hovered: { model.prefetcher.hoverPlay(item, $0) },
                            pressed: { model.prefetcher.press(item) }) { model.devices.playHere(player) }.padding(.trailing, 11)
                ForEach(sides, id: \.self) { one in
                    TextOption(title: one.rawValue, isOn: open == one, size: metrics.nav) { withAnimation(.easeOut(duration: 0.22)) { side = open == one ? nil : one } }
                }
                Spacer(minLength: 0)
            }
            .padding(.top, 14)
        }
        .padding(.horizontal, metrics.margin).padding(.top, metrics.bar + 6).padding(.bottom, metrics.safe.bottom + 6)
    }

    private func wide(_ player: RemotePlayer, _ item: Item, _ client: JellyfinClient) -> some View {
        let controls = min(560, metrics.width * 0.42)
        return HStack(alignment: .center, spacing: metrics.margin * 1.5) {
            cover(item, client, width: min(560, metrics.width * 0.36), height: metrics.height * 0.64)
            VStack(alignment: .leading, spacing: 0) {
                name(player, item)
                if player.duration > 0 { RemoteScrubber(player: player).padding(.top, 24) }
                if player.canControl {
                    HStack(spacing: 0) {
                        RemoteKeys(player: player, isFull: true).padding(.leading, -12)
                        Spacer(minLength: 12)
                        if player.takes("SetVolume"), let volume = player.volume {
                            VolumeControl(volume: Double(volume), isMuted: player.isMuted, set: { model.devices.setVolume(player, Int($0)) }, mute: { model.devices.toggleMute(player) })
                        }
                    }
                    .padding(.top, 10)
                }
                ForEach(sides(player), id: \.self) { one in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(one.rawValue).font(.ui(metrics.menu, 550)).foregroundStyle(Theme.softOnArt)
                        FadingLine { HStack(spacing: 0) { ForEach(choices(player, one)) { choice in TextOption(title: choice.title, isOn: choice.isOn, action: choice.pick) } } }.padding(.leading, -11)
                    }
                    .padding(.top, 20)
                }
                SolidButton(title: "Play here",
                            hovered: { model.prefetcher.hoverPlay(item, $0) },
                            pressed: { model.prefetcher.press(item) }) { model.devices.playHere(player) }.padding(.top, 28)
            }
            .frame(width: controls)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, metrics.margin).padding(.top, metrics.bar).padding(.bottom, 30 + metrics.safe.bottom)
    }

    // MARK: Pieces

    private func cover(_ item: Item, _ client: JellyfinClient, width: CGFloat, height: CGFloat) -> some View {
        let shape = Artwork.shape(item), size = min(width, height * shape.ratio)
        return ZStack { Cover(item: item, url: Artwork.url(item, shape, client: client, width: 1280), hash: Artwork.hash(item, shape)) }
            .frame(width: size, height: size / shape.ratio).clipShape(RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
    }

    private func name(_ player: RemotePlayer, _ item: Item) -> some View {
        let isEpisode = item.type == "Episode" && item.seriesName != nil
        let second = isEpisode ? [item.episodeCode, item.title].compactMap { $0 }.joined(separator: " · ") : item.subtitle
        return HStack(alignment: .top, spacing: 8) {
            Button { model.open(item) } label: {
                VStack(alignment: .leading, spacing: 4) {
                    Text(isEpisode ? item.seriesName! : item.title).font(.ui(metrics.isCompact ? metrics.heading * 1.1 : metrics.title, 640)).foregroundStyle(Theme.ink).lineLimit(2).multilineTextAlignment(.leading)
                    if !second.isEmpty { Text(second).font(.ui(metrics.body * 1.1)).foregroundStyle(Theme.softOnArt).lineLimit(1) }
                }
            }
            .buttonStyle(PlainPress())
            Spacer(minLength: 0)
            if player.canControl { IconButton("stop.fill", "Stop", size: 19) { model.devices.stop(player) }.padding(.trailing, metrics.isCompact ? -8 : 0) }
        }
    }

    private struct Choice: Identifiable { let id: Int; let title: String; let isOn: Bool; let pick: () -> Void }

    private func streams(_ player: RemotePlayer, _ type: String) -> [MediaStream] { (player.item?.mediaStreams ?? []).filter { $0.type == type && $0.index != nil } }

    private func sides(_ player: RemotePlayer) -> [Side] {
        guard player.item?.isVideo == true else { return [] }
        return (player.takes("SetSubtitleStreamIndex") && !streams(player, "Subtitle").isEmpty ? [.subtitles] : []) + (player.takes("SetAudioStreamIndex") && streams(player, "Audio").count > 1 ? [.audio] : [])
    }

    private func choices(_ player: RemotePlayer, _ side: Side) -> [Choice] {
        let devices = model.devices
        switch side {
        case .subtitles:
            return [Choice(id: -1, title: "Off", isOn: player.subtitle < 0) { devices.pickSubtitle(player, -1) }]
                + streams(player, "Subtitle").map { one in Choice(id: one.index!, title: one.menuTitle, isOn: player.subtitle == one.index) { devices.pickSubtitle(player, one.index!) } }
        case .audio:
            return streams(player, "Audio").map { one in Choice(id: one.index!, title: one.menuTitle, isOn: player.audio == one.index) { devices.pickAudio(player, one.index!) } }
        }
    }

    private func tracks(_ player: RemotePlayer, _ side: Side) -> some View {
        ScrollView {
            VStack(spacing: 0) {
                ForEach(choices(player, side)) { choice in
                    Button(action: choice.pick) {
                        Text(choice.title).font(.ui(17, choice.isOn ? 680 : 560)).foregroundStyle(Theme.ink).opacity(choice.isOn ? 1 : 0.68).lineLimit(1)
                            .frame(maxWidth: .infinity, minHeight: 46, alignment: .leading).contentShape(Rectangle())
                    }
                    .buttonStyle(PlainPress()).accessibilityAddTraits(choice.isOn ? .isSelected : [])
                }
            }
        }
        .scrollIndicators(.never).scrollBounceBehavior(.basedOnSize).defaultScrollAnchor(.center).frame(maxHeight: .infinity)
    }
}
