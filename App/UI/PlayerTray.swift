import MPVUI
import SwiftUI
import UniformTypeIdentifiers

/// The player's menus: lines of text on the shade above the timeline.
struct TrayView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.metrics) private var metrics
    let controls: PlayerControls
    #if os(iOS)
    @State private var choosesFile = false
    #endif

    private var playback: PlaybackManager { model.playback }
    private var isTight: Bool { !Platform.isMac }

    var body: some View {
        switch controls.tray {
        case .tracks: tracks
        case .timing: timing
        case .look: look
        case .findSubtitles: FindSubtitles(controls: controls)
        case .more: more
        case .browse: BrowseTray()
        case nil: EmptyView()
        }
    }

    // MARK: Building blocks

    private func lines(@ViewBuilder _ content: () -> some View) -> some View {
        Lines { content() }.fixedSize(horizontal: false, vertical: true)
    }

    private func line(_ title: String, @ViewBuilder _ content: () -> some View) -> some View {
        LabelledRow(title: title, tint: Theme.softOnArt) {
            FadingLine { HStack(spacing: 0) { content() } }.frame(minHeight: 44)
        }
        .artShadow()
    }

    private func turn(_ title: String, back: Bool = false, _ action: @escaping () -> Void) -> some View {
        Button { withAnimation(.easeOut(duration: 0.18)) { action() } } label: {
            HStack(spacing: 6) {
                if back { Image(systemName: "chevron.left").font(.system(size: 14, weight: .semibold)) }
                Text(title).font(.ui(metrics.menu, 550))
                if !back { Image(systemName: "chevron.right").font(.system(size: 14, weight: .semibold)) }
            }
            .foregroundStyle(Theme.softOnArt).frame(height: 44)
        }
        .buttonStyle(PlainPress())
    }

    // MARK: Audio and subtitles

    private var tracks: some View {
        let source = playback.source, subtitles = source?.subtitles ?? []
        return VStack(alignment: .leading, spacing: 2) {
            lines {
                if let audio = source?.audio, !audio.isEmpty {
                    line("Audio") {
                        ForEach(audio, id: \.index) { stream in
                            TextOption(title: [stream.menuTitle, audio.count > 1 ? stream.channelLabel : nil].compactMap { $0 }.joined(separator: ", "), isOn: playback.audioIndex == stream.index) { if let index = stream.index { playback.selectAudio(index) } }
                        }
                    }
                }
                line("Subtitles") {
                    TextOption(title: "Off", isOn: playback.subtitleIndex == nil) { playback.selectSubtitle(nil) }
                    ForEach(subtitles, id: \.index) { stream in TextOption(title: stream.menuTitle, isOn: playback.subtitleIndex == stream.index) { playback.selectSubtitle(stream.index) } }
                }
                if subtitles.count > 1, playback.subtitleIndex != nil {
                    line("Second subtitles") {
                        TextOption(title: "Off", isOn: playback.secondSubtitleIndex == nil) { playback.selectSecondSubtitle(nil) }
                        ForEach(subtitles.filter { $0.index != playback.subtitleIndex }, id: \.index) { stream in
                            TextOption(title: stream.menuTitle, isOn: playback.secondSubtitleIndex == stream.index) { playback.selectSecondSubtitle(stream.index) }
                        }
                    }
                }
            }
            HStack(spacing: 28) {
                turn("Look") { controls.tray = .look }
                turn("Timing") { controls.tray = .timing }
                if model.user?.policy?.enableSubtitleManagement == true || model.user?.policy?.isAdministrator == true { turn("Find subtitles") { controls.tray = .findSubtitles } }
                turn("Open a subtitle file") { openFile() }
            }
        }
        .frame(maxWidth: isTight ? .infinity : metrics.width * 0.7, alignment: isTight ? .leading : .trailing).fixedSize(horizontal: false, vertical: true)
        #if os(iOS)
        .fileImporter(isPresented: $choosesFile, allowedContentTypes: Self.subtitleTypes) { result in
            guard case let .success(url) = result, url.startAccessingSecurityScopedResource() else { return }
            defer { url.stopAccessingSecurityScopedResource() }
            // The file can only be read now, so the player gets a copy.
            let copy = FileManager.default.temporaryDirectory.appending(path: url.lastPathComponent)
            try? FileManager.default.removeItem(at: copy)
            guard (try? FileManager.default.copyItem(at: url, to: copy)) != nil else { return model.show("That file can't be opened.") }
            playback.addSubtitleFile(copy)
            controls.close()
        }
        #endif
    }

    private static let subtitleTypes = ["srt", "ass", "ssa", "vtt", "sup", "sub"].compactMap { UTType(filenameExtension: $0) }

    private func openFile() {
        #if os(iOS)
        choosesFile = true
        #else
        let panel = NSOpenPanel()
        panel.allowedContentTypes = Self.subtitleTypes
        panel.message = "Choose a subtitle file"
        if panel.runModal() == .OK, let url = panel.url { playback.addSubtitleFile(url); controls.close() }
        #endif
    }

    private var timing: some View {
        VStack(alignment: .leading, spacing: 2) {
            lines {
                line("Audio") { stepper(playback.audioDelay, step: 0.05, name: "Audio") { playback.setAudioDelay($0) } }
                line("Subtitles") { stepper(playback.subtitleDelay, step: 0.1, name: "Subtitles") { playback.setSubtitleDelay($0) } }
            }
            turn("Tracks", back: true) { controls.tray = .tracks }
        }
        .fixedSize()
    }

    private func stepper(_ value: Double, step: Double, name: String, set: @escaping (Double) -> Void) -> some View {
        StepperLine(name: name, text: value == 0 ? "0 s" : "\(value > 0 ? "+" : "−")\(abs(value).formatted(.number.precision(.fractionLength(step < 0.1 ? 2 : 1)))) s",
                    less: "earlier", more: "later", isUsual: value == 0) { set(value + $0 * step) } reset: { set(0) }
    }

    /// How subtitles look, with a line of them to go by while nobody's talking.
    private var look: some View {
        VStack(alignment: .leading, spacing: 2) {
            CaptionText(text: "This is how they look", settings: model.preferences.settings, height: min(metrics.height, metrics.width * 0.75)).lineLimit(1).fixedSize()
                // It takes no width of its own, so the buttons stay put while it grows.
                .frame(width: 0, alignment: Platform.isMac ? .trailing : .leading).frame(maxWidth: .infinity, alignment: Platform.isMac ? .trailing : .leading).padding(.bottom, 8)
            lines {
                line("Size") { PercentStepper(name: "Size", path: \.subtitleSize, range: Settings.subtitleSizes, by: 10) }
                line("Height") { PercentStepper(name: "Height", path: \.subtitlePosition, range: Settings.subtitleHeights, by: 4, less: "lower", more: "higher") }
                line("Background") { PercentStepper(name: "Background", path: \.subtitleBackground, range: 0 ... 100, by: 10, less: "lighter", more: "darker") }
            }
            turn("Tracks", back: true) { controls.tray = .tracks }
        }
        .fixedSize()
    }

    // MARK: Everything else

    static let qualities: [(String, Int?)] = [("Original", nil), ("40 Mbps", 40_000_000), ("20 Mbps", 20_000_000), ("10 Mbps", 10_000_000), ("6 Mbps", 6_000_000), ("3 Mbps", 3_000_000), ("1.5 Mbps", 1_500_000), ("720 kbps", 720_000)]

    private var more: some View {
        VStack(alignment: .leading, spacing: 2) {
            lines {
                if !playback.isLive, !playback.sync.isShared {
                    line("Speed") {
                        SpeedOptions(playback: playback)
                    }
                }
                line("Quality") {
                    ForEach(Self.qualities, id: \.0) { name, bits in TextOption(title: name, isOn: playback.bitrateLimit == bits) { playback.setBitrate(bits) } }
                }
                if let sources = playback.item?.mediaSources, sources.count > 1 {
                    let names = AppModel.versionNames(sources)
                    line("Version") {
                        ForEach(Array(sources.enumerated()), id: \.offset) { index, source in TextOption(title: names[index], isOn: playback.source?.id == source.id) { playback.reload(source: source.id) } }
                    }
                }
                line("Picture") { ForEach(VideoFit.allCases, id: \.self) { fit in TextOption(title: fit.title, isOn: playback.fit == fit) { playback.fit = fit; playback.applyFit() } } }
                line("Sleep timer") { SleepOptions(playback: playback) }
                if !playback.isLive { line("Repeat") {
                    TextOption(title: "Off", isOn: playback.repeatMode == .none) { playback.setRepeat(.none) }
                    TextOption(title: "This", isOn: playback.repeatMode == .one) { playback.setRepeat(.one) }
                    if playback.queue.count > 1 { TextOption(title: "Everything", isOn: playback.repeatMode == .all) { playback.setRepeat(.all) } }
                } }
                line("Playback info") {
                    TextOption(title: "Off", isOn: !controls.showsStats) { controls.showsStats = false }
                    TextOption(title: "On", isOn: controls.showsStats) { controls.showsStats = true }
                }
                #if os(iOS)
                line("Touch") {
                    TextOption(title: "On", isOn: true) {}
                    TextOption(title: "Locked") { controls.isLocked = true; controls.flash("Hold to unlock") }
                }
                #endif
            }
        }
        .frame(maxWidth: isTight ? .infinity : metrics.width * 0.62, alignment: isTight ? .leading : .trailing).fixedSize(horizontal: false, vertical: true)
    }
}

struct SpeedOptions: View {
    let playback: PlaybackManager
    var body: some View {
        ForEach([0.25, 0.5, 0.75, 1, 1.25, 1.5, 1.75, 2, 2.5, 3, 4], id: \.self) { speed in
            TextOption(title: "\(speed.formatted(.number.precision(.fractionLength(0 ... 2))))×", isOn: playback.speed == speed) { playback.setSpeed(speed) }
        }
    }
}

struct SleepOptions: View {
    let playback: PlaybackManager
    var body: some View {
        TextOption(title: "Off", isOn: playback.sleepTimer == nil) { playback.setSleepTimer(nil) }
        ForEach([15, 30, 45, 60, 90], id: \.self) { minutes in
            TextOption(title: "\(minutes) min", isOn: isOn(minutes)) { playback.setSleepTimer(.at(.now.addingTimeInterval(Double(minutes) * 60), minutes: minutes)) }
        }
        TextOption(title: "End of this", isOn: playback.sleepTimer == .endOfItem) { playback.setSleepTimer(.endOfItem) }
    }

    private func isOn(_ minutes: Int) -> Bool { if case .at(_, minutes) = playback.sleepTimer { true } else { false } }
}

/// Searches the server's subtitle providers.
private struct FindSubtitles: View {
    @Environment(AppModel.self) private var model
    @Environment(\.metrics) private var metrics
    let controls: PlayerControls
    @State private var language = "eng"
    @State private var results: [RemoteSubtitle]?
    @State private var failure: String?
    @State private var busy: String?

    static let languages = ["eng", "spa", "fre", "ger", "ita", "por", "dut", "pol", "swe", "dan", "nor", "fin", "tur", "ara", "hin", "jpn", "kor", "chi", "rus", "ukr", "gre", "heb", "vie", "tha", "ind"]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            FadingLine {
                HStack(spacing: 0) {
                    ForEach(Self.languages, id: \.self) { code in TextOption(title: Locale.current.localizedString(forLanguageCode: code) ?? code, isOn: language == code) { language = code } }
                }
            }
            .padding(.leading, -11)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if let failure { Text(failure).font(.ui(metrics.menu)).foregroundStyle(Theme.softOnArt).padding(.vertical, 9) }
                    else if let results {
                        if results.isEmpty { Text("No subtitles found.").font(.ui(metrics.menu)).foregroundStyle(Theme.softOnArt).padding(.vertical, 9) }
                        ForEach(results) { result in
                            Button { add(result) } label: {
                                HStack(spacing: 14) {
                                    Text(result.name ?? "Subtitles").foregroundStyle(Theme.ink).lineLimit(1).truncationMode(.middle)
                                    if result.isHashMatch == true { Text("Exact match").foregroundStyle(Theme.softOnArt) }
                                    Spacer()
                                    if busy == result.id { Spinner(size: 18) } else { Text(result.downloadCount.map { "\($0.formatted()) downloads" } ?? result.providerName ?? "").foregroundStyle(Theme.softOnArt) }
                                }
                                .font(.ui(metrics.menu, 550)).frame(height: 42).contentShape(Rectangle())
                            }
                            .buttonStyle(PlainPress(scale: 1))
                        }
                    } else { Spinner(size: 24).padding(.vertical, 14) }
                }
            }
            .frame(height: min(260, metrics.height * 0.3, max(1, CGFloat(results?.count ?? 1)) * 42)).scrollIndicators(.never)
            Button { withAnimation(.easeOut(duration: 0.18)) { controls.tray = .tracks } } label: {
                HStack(spacing: 6) { Image(systemName: "chevron.left").font(.system(size: 14, weight: .semibold)); Text("Tracks") }.font(.ui(metrics.menu, 550)).foregroundStyle(Theme.softOnArt).frame(height: 44)
            }
            .buttonStyle(PlainPress())
        }
        .artShadow()
        .frame(width: Platform.isMac ? min(900, metrics.width * 0.62) : min(900, metrics.width - 2 * metrics.margin))
        .task(id: language) { await search() }
        .onAppear { if let wanted = model.user?.configuration?.subtitleLanguagePreference, !wanted.isEmpty { language = wanted } }
    }

    private func search() async {
        guard let id = model.playback.entry?.item.id, let client = model.client else { return }
        results = nil
        failure = nil
        do {
            let found = try await client.searchSubtitles(id, language: language)
            withAnimation(Motion.arrive) { results = found }
        } catch is CancellationError {} catch { if !Task.isCancelled { failure = "The server couldn't search for subtitles." } }
    }

    private func add(_ result: RemoteSubtitle) {
        guard let id = model.playback.entry?.item.id, let subtitle = result.id, busy == nil else { return }
        busy = subtitle
        Task {
            do {
                try await model.client?.downloadSubtitle(subtitle, for: id)
                // The server scans the new file before it lists it.
                for _ in 0 ..< 8 {
                    try? await Task.sleep(for: .seconds(1))
                    if await model.playback.refreshStreams(selectNewSubtitle: true) { break }
                }
                controls.close()
            } catch { failure = "The server couldn't download those subtitles." }
            busy = nil
        }
    }
}

/// Episodes, chapters, the queue and what this is about, as pictures along the timeline.
private struct BrowseTray: View {
    @Environment(AppModel.self) private var model
    @Environment(\.metrics) private var metrics
    private enum Tab: String { case episodes = "Episodes", channels = "Channels", queue = "Queue", chapters = "Chapters", about = "About" }
    @State private var tab: Tab?

    private var tabs: [Tab] {
        var list: [Tab] = []
        if model.playback.queue.count > 1 { list.append(model.playback.isLive ? .channels : model.playback.entry?.item.type == "Episode" ? .episodes : .queue) }
        if model.playback.chapters.count > 1 { list.append(.chapters) }
        return list + [.about]
    }

    var body: some View {
        let playback = model.playback, current = tab ?? tabs[0], width = cardWidth
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 0) { ForEach(tabs, id: \.self) { item in TextOption(title: item.rawValue, isOn: current == item, size: metrics.heading * 0.92) { tab = item } } }.padding(.leading, -11).artShadow()
            switch current {
            case .episodes, .queue:
                strip(playback.queue.filter { !$0.isIntro }, current: playback.entry?.id, cardWidth: width) { entry in
                    TrayCard(url: model.client.flatMap { Artwork.wide(entry.item, client: $0, width: 600) }, hash: Artwork.hash(entry.item, .wide), width: width,
                             title: (entry.item.type == "Episode" ? entry.item.indexNumber.map { "\($0). " } ?? "" : "") + entry.item.title,
                             subtitle: entry.item.type == "Episode" ? "Season \(entry.item.parentIndexNumber ?? 1)" : entry.item.subtitle, isCurrent: entry.id == playback.entry?.id, progress: model.progress(entry.item), item: entry.item) { playback.jump(to: entry) }
                }
            case .channels:
                strip(playback.queue, current: playback.entry?.id, cardWidth: width * 0.8) { entry in
                    let isCurrent = entry.id == playback.entry?.id
                    TrayCard(url: model.client.flatMap { Artwork.poster(entry.item, client: $0, width: 400) }, fallback: entry.item.number ?? entry.item.channelNumber ?? entry.item.title, isLogo: true, width: width * 0.8,
                             title: entry.item.title, subtitle: (isCurrent ? playback.program : entry.item.currentProgram?.value)?.title ?? "", isCurrent: isCurrent) { playback.jump(to: entry) }
                }
            case .chapters:
                let chapters = playback.chapters.enumerated().map { ChapterEntry(id: $0, chapter: $1) }
                let hasPictures = playback.previews != nil || playback.chapters.contains { $0.imageTag != nil }
                strip(chapters, current: playback.chapterIndex, cardWidth: hasPictures ? width : width * 0.62, hasPictures: hasPictures) { entry in
                    TrayCard(url: entry.chapter.imageTag.flatMap { tag in playback.item.flatMap { item in model.client?.url("/Items/\(item.id)/Images/Chapter/\(entry.id)", ["tag": tag, "maxWidth": "600", "quality": "90"]) } }, time: entry.chapter.start,
                             hasPicture: hasPictures, width: hasPictures ? width : width * 0.62, title: entry.chapter.name ?? "Chapter \(entry.id + 1)", subtitle: Format.clock(entry.chapter.start), isCurrent: entry.id == playback.chapterIndex) { playback.seek(to: entry.chapter.start) }
                }
            case .about:
                VStack(alignment: .leading, spacing: 10) {
                    if let item = playback.program ?? playback.item {
                        Text(item.overview ?? "There's no description for this.").font(.ui(metrics.reading * 0.86, 480)).lineSpacing(5).foregroundStyle(Theme.ink).frame(maxWidth: 980, alignment: .leading).lineLimit(8)
                        let cast = DetailPage.oneTileEach(item.people ?? []).prefix(8).compactMap(\.person.name)
                        if !cast.isEmpty { Text(cast.joined(separator: ", ")).font(.ui(metrics.body * 1.05)).foregroundStyle(Theme.softOnArt).lineLimit(2).frame(maxWidth: 980, alignment: .leading) }
                    }
                }
                .artShadow().padding(.bottom, 16)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var cardWidth: CGFloat { metrics.height < 500 ? 168 : min(300, max(200, metrics.width * 0.17)) }

    private struct ChapterEntry: Identifiable { let id: Int; let chapter: Chapter }

    private func strip<Entry: Identifiable>(_ entries: [Entry], current: Entry.ID?, cardWidth: CGFloat, hasPictures: Bool = true, @ViewBuilder card: @escaping (Entry) -> some View) -> some View {
        ScrollViewReader { reader in
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: metrics.gap) { ForEach(entries) { card($0).id($0.id) } }.padding(.vertical, 6)
            }
            .contentMargins(.horizontal, metrics.margin, for: .scrollContent)
            .scrollIndicators(.never).padding(.horizontal, -metrics.margin)
            .frame(height: (hasPictures ? self.cardWidth * 9 / 16 : 0) + 74)
            .onAppear {
                // Stays at the start while the current card is already in view there.
                guard let current, let index = entries.firstIndex(where: { $0.id == current }), CGFloat(index + 1) * (cardWidth + metrics.gap) > metrics.width - 2 * metrics.margin else { return }
                reader.scrollTo(current, anchor: UnitPoint(x: metrics.margin / max(1, metrics.width - 2 * metrics.margin - self.cardWidth), y: 0.5))
            }
        }
    }
}

private struct TrayCard: View {
    @Environment(AppModel.self) private var model
    let url: URL?
    var hash: String?
    /// Shown when there's no picture.
    var fallback: String?
    var isLogo = false
    /// Chapters without a picture use the scrubbing preview at their start.
    var time: Double?
    var hasPicture = true
    let width: CGFloat
    let title: String
    let subtitle: String
    let isCurrent: Bool
    var progress: Double?
    var item: Item?
    let action: () -> Void
    @State private var hovering = false
    @State private var still: CGImage?

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 1) {
                if hasPicture {
                    ZStack {
                        Color(white: 0.13)
                        if let fallback, url == nil { Text(fallback).font(.ui(30, 640)).foregroundStyle(Theme.ink).lineLimit(1).padding(12) }
                        if let still { Image(decorative: still, scale: 1).resizable().aspectRatio(contentMode: .fill) } else { Picture(url: url, hash: hash, contentMode: isLogo ? .fit : .fill).padding(isLogo ? 18 : 0) }
                    }
                    .frame(width: width, height: width * 9 / 16)
                    .overlay(alignment: .bottom) { if let progress, !isCurrent { ProgressLine(value: progress).padding(9) } }
                    .clipShape(RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
                    .overlay { if isCurrent { RoundedRectangle(cornerRadius: Theme.radius, style: .continuous).strokeBorder(Theme.ink, lineWidth: 2) } }
                    .scaleEffect(hovering ? 1.03 : 1).animation(.spring(response: 0.36, dampingFraction: 0.82), value: hovering)
                }
                Text(title).font(.ui(16, isCurrent ? 680 : 600)).foregroundStyle(Theme.ink.opacity(hasPicture || isCurrent || hovering ? 1 : 0.75)).lineLimit(1).padding(.top, hasPicture ? 9 : 0)
                Text(subtitle).font(.ui(15)).monospacedDigit().foregroundStyle(Theme.softOnArt).lineLimit(1)
            }
            .frame(width: width, alignment: .leading)
        }
        .buttonStyle(PlainPress { if let item, !isCurrent { model.prefetcher.press(item, whilePlaying: true) } })
        .onHover { hovering = $0; if let item, !isCurrent { model.prefetcher.hoverPlay(item, $0, whilePlaying: true) } }
        // The previews can take a moment longer than the list.
        .task(id: model.playback.previews == nil) { if url == nil, let time { still = await model.playback.previews?.image(ofChapterAt: time) } }
    }
}

// MARK: - Playback information

struct StatsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let playback = model.playback
        Grid(alignment: .leading, horizontalSpacing: 22, verticalSpacing: 5) {
            ForEach(rows(playback), id: \.0) { name, value in
                GridRow { Text(name).foregroundStyle(Theme.softOnArt); Text(value).fontWeight(.semibold).foregroundStyle(Theme.ink) }
            }
        }
        .font(.ui(16)).monospacedDigit().artShadow(1)
        .onAppear { playback.player?.setDiagnosticsEnabled(true) }
        .onDisappear { playback.player?.setDiagnosticsEnabled(false) }
    }

    private func rows(_ playback: PlaybackManager) -> [(String, String)] {
        guard let player = playback.player else { return [] }
        let info = player.mediaInformation, stats = player.playbackDiagnostics, source = playback.source
        var rows: [(String, String)] = []
        rows.append(("Playing", playback.method == .direct ? "Original file" : playback.method == .stream ? "Repackaged by the server" : "Converted by the server"))
        if let size = info.dimensions {
            var line = "\(Int(size.width)) × \(Int(size.height))"
            if let codec = info.videoCodec { line += ", " + codec.uppercased().prefix(24) }
            if let rate = info.framesPerSecond { line += ", \(rate.formatted(.number.precision(.fractionLength(0 ... 2)))) fps" }
            rows.append(("Picture", line))
        }
        rows.append(("Range", Self.range(player, source: source)))
        rows.append(("Decoding", stats.decoder.videoToolboxSessionUsesHardware == true || info.hardwareDecoder?.contains("videotoolbox") == true ? "Hardware" : "Software"))
        if let codec = info.audioCodec { rows.append(("Sound", [codec.uppercased(), stats.audio.outputChannels].compactMap { $0 }.joined(separator: ", "))) }
        if let original = source?.bitrate {
            let bitrate = playback.method == .transcode ? min(original, playback.bitrateLimit ?? original) : original
            rows.append(("Bitrate", Format.bitrate(bitrate)))
        }
        rows.append(("Buffered", "\(Int(player.bufferStatus.bufferedDurationAhead.seconds)) s"))
        if let dropped = stats.outputDroppedFrames { rows.append(("Dropped frames", "\(dropped + (stats.decoderDroppedFrames ?? 0))")) }
        return rows
    }

    /// What the file has, and whether this display is showing it.
    static func range(_ player: MPVPlayer, source: MediaSource?) -> String {
        let hdr = player.mediaInformation.hdr
        let isDolby = hdr.source.hasDolbyVisionMetadata || source?.video?.rangeLabel == "Dolby Vision"
        guard hdr.isHDRContent || isDolby else { return "SDR" }
        let name = isDolby ? "Dolby Vision" : source?.video?.rangeLabel ?? "HDR"
        if hdr.isHDRActive { return name }
        return hdr.isDisplayHDRCapable ? name : "\(name), shown in SDR on this display"
    }
}
