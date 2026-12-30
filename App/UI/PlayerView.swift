import AVKit
import MPVUI
import SwiftUI

/// What's open above the timeline.
enum Tray: Equatable { case tracks, timing, look, findSubtitles, more, browse
    /// Whether the subtitles button opened it.
    var isAboutTracks: Bool { [.tracks, .timing, .look, .findSubtitles].contains(self) }
}

@MainActor @Observable
final class PlayerControls {
    var isVisible = true
    var tray: Tray? { didSet { if tray != nil { wake() } } }
    var showsStats = false
    var isScrubbing = false { didSet { wake() } }
    /// Whether a place on the timeline is being looked at, which its picture and time need the room for.
    var isPeeking = false
    var trayHeight: CGFloat = 0
    /// Time that keyboard skips have added up to, shown briefly in place of the controls.
    private(set) var skipText: String?
    /// The side of the picture that was tapped twice, which is where the time shows.
    private(set) var skipSide: HorizontalEdge?
    /// Where a finger sliding across the picture has got to.
    var slideTime: Double?
    /// Ignores touches until it's held down, for watching in bed or handing the phone to a child.
    var isLocked = false { didSet { if isLocked { tray = nil; hide() } } }
    @ObservationIgnored private var hideTask: Task<Void, Never>?
    @ObservationIgnored private var skipTask: Task<Void, Never>?
    @ObservationIgnored var isPointerOnControls = false
    /// How long the controls stay by themselves.
    @ObservationIgnored var stay = 3.0

    func wake() {
        guard !isLocked else { return }
        if !isVisible { withAnimation(.easeOut(duration: 0.2)) { isVisible = true } }
        hideTask?.cancel()
        hideTask = Task {
            try? await Task.sleep(for: .seconds(stay))
            guard !Task.isCancelled else { return }
            guard tray == nil, !isScrubbing, !isPointerOnControls else { return wake() }
            hide()
        }
    }

    func hide() {
        hideTask?.cancel()
        guard isVisible else { return }
        withAnimation(.easeOut(duration: 0.35)) { isVisible = false }
        Platform.hidePointer()
    }

    func toggle(_ new: Tray) { withAnimation(.easeOut(duration: 0.22)) { tray = tray == new ? nil : new } }
    func close() { withAnimation(.easeOut(duration: 0.18)) { tray = nil } }

    func flash(_ text: String, side: HorizontalEdge? = nil) {
        skipTask?.cancel()
        withAnimation(.easeOut(duration: 0.12)) { skipText = text; skipSide = side }
        skipTask = Task {
            try? await Task.sleep(for: .seconds(0.8))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.3)) { skipText = nil }
        }
    }
}

struct PlayerView: View {
    @State private var overTitle = false
    #if os(iOS)
    @State private var overCenter = false
    @State private var centerPressed = false
    #endif
    @Environment(AppModel.self) private var model
    @Environment(\.metrics) private var metrics
    #if os(macOS)
    /// When the picture was last clicked, by the clock that events have.
    @State private var lastClick = 0.0
    #endif
    @Bindable var controls: PlayerControls

    private var playback: PlaybackManager { model.playback }
    private var isShort: Bool { metrics.height < 500 }

    var body: some View {
        ZStack {
            Color.black
            picture
            if playback.airPlay.isActive {
                Text("Playing over AirPlay").font(.ui(metrics.reading, 560)).foregroundStyle(Theme.ink)
            }
            shades
            captions
            #if os(macOS)
            if playback.sync.isShared {
                // Decide whether this is a double click before pausing everyone. A new item discards the first click.
                Color.clear.contentShape(Rectangle())
                    .gesture(TapGesture(count: 2).exclusively(before: TapGesture()).onEnded { click in
                        guard playback.showsPlayer, playback.sync.isShared else { return }
                        guard controls.tray == nil else { return controls.close() }
                        guard playback.error == nil, !playback.asksStillWatching else { return }
                        switch click {
                        case .first: NSApp.keyWindow?.toggleFullScreen(nil)
                        case .second: playback.togglePlay(); controls.wake()
                        }
                    })
                    .id(playback.entry?.id)
            } else {
                Color.clear.contentShape(Rectangle())
                    .onTapGesture(count: 1) { point in tap(point) }
            }
            // The top moves and maximizes the window, with or without the controls on the screen. A double click on the rest of the picture goes to full screen.
            if !model.isFullScreen { WindowHandle().frame(height: Theme.barHeight).frame(maxHeight: .infinity, alignment: .top) }
            #else
            TouchSurface(model: model, controls: controls)
            #endif
            let waits = playback.isBuffering && playback.error == nil && !playback.asksStillWatching
            ZStack { if waits { Spinner(size: 44).artShadow(0.6).transition(.opacity) } }.animation(Motion.arrive, value: waits).allowsHitTesting(false)
            if let text = controls.skipText, !controls.isVisible || controls.skipSide != nil { Text(text).font(.ui(metrics.heading * 1.1, 640)).monospacedDigit().foregroundStyle(Theme.ink).artShadow(0.8).frame(maxWidth: metrics.width * 0.68, alignment: controls.skipSide.map { $0 == .leading ? .leading : .trailing } ?? .center).transition(.opacity).allowsHitTesting(false) }
            // On a phone the options need the whole picture, so what lies under them steps aside.
            if controls.showsStats, !(isShort && controls.tray != nil && controls.isVisible) {
                RadialGradient(gradient: .eased(.black, from: 0.8, to: 0), center: UnitPoint(x: 0.08, y: 0.18), startRadius: 60, endRadius: 520).allowsHitTesting(false)
                StatsView().frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).padding(.leading, metrics.margin).padding(.top, metrics.bar + (isShort ? 4 : 40)).allowsHitTesting(false)
            }
            if let error = playback.error { failure(error) }
            if playback.asksStillWatching { stillWatching }
            offers
            if playback.showsPlayer || !playback.isInPictureInPicture { hud.opacity(controls.isVisible ? 1 : 0).allowsHitTesting(controls.isVisible).accessibilityHidden(!controls.isVisible) }
        }
        .environment(\.softInk, Theme.softOnArt)
        .onChange(of: model.preferences.controlsSeconds, initial: true) { _, new in controls.stay = new }
        .onAppear { controls.isLocked = false; controls.slideTime = nil; controls.wake() }
        .onChange(of: playback.entry?.id) { _, _ in controls.tray = nil; if !playback.isSteered { controls.wake() } }
        .onChange(of: playback.isPaused) { _, paused in if paused, !playback.isSteered { controls.wake() } }
    }

    // MARK: The picture

    @ViewBuilder private var picture: some View {
        if let player = playback.player ?? playback.leaving?.player {
            MPVVideoPlayer(player: player).id(ObjectIdentifier(player)).allowsHitTesting(false)
        }
        let waits = !playback.hasStarted && playback.error == nil && (playback.airPlay.isActive ? playback.isPreparing : !playback.hasPicture)
        ZStack {
            if waits, let item = playback.item, let client = model.client {
                // The title's own art, dimmed, until the first frame.
                Picture(url: Artwork.wide(item, client: client, width: 1920), hash: Artwork.hash(item, .wide)).overlay(Color.black.opacity(0.55)).transition(.opacity)
            }
        }
        .animation(Motion.arrive, value: waits)
    }

    private var captions: some View {
        let size = playback.player?.mediaInformation.presentationDimensions
        let preferences = model.preferences.settings
        // Subtitles rise to stay clear of the controls.
        let lift: CGFloat = controls.isVisible ? max(Platform.isMac ? 150 : 96 + metrics.safe.bottom, controls.tray == nil ? 0 : controls.trayHeight + 24) : 0
        // On an upright screen the picture is a band in the middle, and the subtitles belong right under it.
        let scale = min(metrics.height, metrics.width * 0.75)
        var base: CGFloat = metrics.height * 0.055
        if metrics.height > metrics.width {
            let shape: CGFloat = size.map { CGFloat($0.height) / max(CGFloat($0.width), 1) } ?? 9 / 16
            let band = (metrics.height - metrics.width * shape) / 2
            base = max(base, band - max(18, scale * 0.044) * 3.2)
        }
        base += metrics.height * preferences.subtitlePosition / 100 * 0.6
        return MPVTextSubtitleOverlay(
            snapshot: playback.captions, videoSize: size.map { CGSize(width: $0.width, height: $0.height) }, automaticPlacement: .container,
            insets: EdgeInsets(top: controls.isVisible ? 90 : metrics.height * 0.055, leading: metrics.margin, bottom: max(base, lift), trailing: metrics.margin)
        ) { region in CaptionText(text: region.text, settings: preferences, height: scale, isSecond: region.role == .secondary) }
            .opacity(controls.isPeeking || (isShort && lift > metrics.height * 0.64) ? 0 : 1)
            .animation(.easeOut(duration: 0.3), value: lift)
            .animation(.easeOut(duration: 0.12), value: controls.isPeeking)
    }

    /// Plain shade behind the controls. The video itself is never blurred.
    private var shades: some View {
        // Overlays, so that tall shades can't push the controls out of place in a short window.
        Color.clear
            .overlay(alignment: .top) { LinearGradient(gradient: .eased(.black, from: 0.62, to: 0), startPoint: .top, endPoint: .bottom).frame(height: 160) }
            .overlay(alignment: .bottom) { LinearGradient(gradient: .eased(.black, from: 0, to: 0.8), startPoint: .top, endPoint: .bottom).frame(height: 230) }
            .overlay(alignment: .bottom) {
                if controls.tray != nil {
                    LinearGradient(gradient: .eased(.black, from: 0, to: 0.88), startPoint: .top, endPoint: UnitPoint(x: 0.5, y: 0.45)).frame(height: min(metrics.height, controls.trayHeight + 340)).transition(.opacity)
                }
            }
        .opacity(controls.isVisible ? 1 : 0)
        .allowsHitTesting(false)
    }

    #if os(macOS)
    private func tap(_: CGPoint) {
        let click = NSApp.currentEvent, last = lastClick
        lastClick = click?.timestamp ?? 0
        // The first of the two can have been on the button that opened this, and doesn't ask for anything here.
        if click?.clickCount == 2, lastClick - last > NSEvent.doubleClickInterval * 2 { return }
        guard controls.tray == nil else { return controls.close() }
        guard playback.error == nil, !playback.asksStillWatching else { return }
        if click?.clickCount == 2 { playback.togglePlay(); return NSApp.keyWindow?.toggleFullScreen(nil) ?? () }
        playback.togglePlay()
        controls.wake()
    }
    #endif

    // MARK: Controls

    private var hud: some View {
        ZStack {
            #if os(iOS)
            // A question or a message takes their place in the middle.
            if playback.error == nil, !playback.asksStillWatching { transport.opacity(controls.tray == nil && !controls.isScrubbing ? 1 : 0).allowsHitTesting(controls.tray == nil) }
            #endif
            edges
        }
    }

    /// How tall the options can be before they'd reach the title.
    private var trayRoom: CGFloat { metrics.height - metrics.bar - 118 - metrics.safe.bottom }

    private var edges: some View {
        VStack(alignment: .leading, spacing: 0) {
            head
            Spacer(minLength: 0)
            VStack(alignment: .leading, spacing: 0) {
                if controls.tray != nil {
                    tray
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { controls.trayHeight = $0 + 130 }
                        .frame(maxWidth: .infinity, alignment: Platform.isMac ? .trailing : .leading)
                        .transition(.opacity.combined(with: .offset(y: 12)))
                        .padding(.bottom, 10)
                }
                Timeline(controls: controls)
                buttons
            }
            .padding(.horizontal, metrics.margin)
            .padding(.bottom, max(metrics.safe.bottom, min(34, max(14, metrics.height * 0.022))))
            .onHover { controls.isPointerOnControls = Platform.isMac && $0 }
        }
    }

    @ViewBuilder private var tray: some View {
        #if os(macOS)
        TrayView(controls: controls)
        #else
        ViewThatFits(in: .vertical) {
            TrayView(controls: controls)
            FadingColumn { TrayView(controls: controls) }
        }
        .frame(maxHeight: trayRoom)
        .fixedSize(horizontal: false, vertical: true)
        #endif
    }

    #if os(iOS)
    /// The big buttons in the middle of the picture, where thumbs reach from either side.
    private var transport: some View {
        // The sizes and the spacing are Swiftfin's, a bit larger on an iPad.
        let scale: CGFloat = min(metrics.width, metrics.height) < 500 ? 1 : 1.3
        return HStack(spacing: 0) {
            if !playback.isLive { SkipButton(seconds: model.preferences.skipBack, isForward: false, scale: scale) { playback.skip(-Double(model.preferences.skipBack)); controls.wake() } }
            IconFace(symbol: playback.offersPlay ? "play.fill" : "pause.fill", size: 36 * scale, box: 92 * scale, weight: .bold, isBright: overCenter)
                .accessibilityHidden(true)
                .scaleEffect(centerPressed ? 0.93 : 1)
                .animation(.easeOut(duration: 0.15), value: centerPressed)
                .opacity(playback.isBuffering ? 0 : 1)
                .frame(minWidth: 50, maxWidth: 150 * scale)
                .overlay { CenterButton(model: model, controls: controls, height: metrics.height, pressed: $centerPressed) }
                .onHover { overCenter = $0 }
                .help(playback.offersPlay ? "Play" : "Pause")
            if !playback.isLive { SkipButton(seconds: model.preferences.skipForward, isForward: true, scale: scale) { playback.skip(Double(model.preferences.skipForward)); controls.wake() } }
        }
        .padding(.horizontal, 50)
        .touchRow()
    }
    #endif

    private var head: some View {
        HStack(spacing: 6) {
            Button { model.closePlayer() } label: {
                HStack(spacing: 6) {
                    IconFace(symbol: "chevron.left", size: 20, isBright: overTitle)
                    title
                }
                .padding(.leading, model.isFullScreen ? metrics.margin - 12 : 12)
                .padding(.trailing, model.isFullScreen ? 0 : 18)
                .frame(maxWidth: model.isFullScreen ? .infinity : nil, alignment: .leading)
                .frame(height: Theme.barHeight)
                .padding(.top, metrics.safe.top)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Back")
            .accessibilityLabel("Back")
            .accessibilityValue((playback.item ?? playback.entry?.item)?.title ?? "")
            .onHover { overTitle = $0 }
            // The window buttons and the empty part of a Mac title bar keep their own clicks and drags.
            if !model.isFullScreen { Spacer(minLength: 0) }
            HStack(spacing: 6) {
                if playback.sync.isActive { Text(playback.sync.isWaiting ? "Waiting for everyone" : "Watching together, \(playback.sync.participants.count)").font(.ui(16, 550)).foregroundStyle(Theme.softOnArt).padding(.trailing, 10) }
                AirPlayButton(engine: playback.airPlay).frame(width: 40, height: 40).help("AirPlay")
                if playback.player?.pictureInPicture.isSupported == true {
                    IconButton("pip.enter", "Picture in picture", size: 19) { playback.togglePictureInPicture() }
                }
            }
            .padding(.top, metrics.safe.top)
        }
        .padding(.leading, model.isFullScreen ? 0 : 72).padding(.trailing, metrics.margin - 9)
        .frame(height: metrics.bar).background(WindowHandle()).touchRow()
    }

    private var title: some View {
        let item = playback.item ?? playback.entry?.item
        let size = min(25, max(18, metrics.width * 0.013))
        let isNarrow = metrics.width < 500
        let layout = isNarrow ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0)) : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 12))
        return layout {
            Text(item?.title ?? "").font(.ui(size, 640)).foregroundStyle(Theme.ink)
            if let item, item.type == "Episode" {
                Text([item.seriesName, item.parentIndexNumber.map { $0 == 0 ? "special" : "season \($0)" }, item.indexNumber.map { "episode \($0)" }].compactMap { $0 }.joined(separator: ", ")).font(.ui(size)).foregroundStyle(Theme.ink.opacity(0.72))
            } else if let program = item?.currentProgram?.value { Text(program.title).font(.ui(size)).foregroundStyle(Theme.ink.opacity(0.72)) }
        }
        .lineLimit(1).artShadow()
    }

    private var buttons: some View {
        let box = min(60, max(46, metrics.width * 0.029)), size = min(30, max(Platform.isMac ? 21 : 23, metrics.width * 0.0142))
        return HStack(spacing: 4) {
            #if os(macOS)
            IconButton(playback.offersPlay ? "play.fill" : "pause.fill", playback.offersPlay ? "Play" : "Pause", size: size * 1.25, box: box + 6) { playback.togglePlay() }
            if playback.hasPrevious {
                IconButton("backward.end.fill", "Previous", size: size * 0.86, box: box,
                           hovered: { if $0, playback.hasPrevious { playback.getReady(for: playback.queue[playback.index - 1].item, opens: !playback.isInPictureInPicture, afterThis: true) } },
                           pressed: { if playback.hasPrevious { playback.getReady(for: playback.queue[playback.index - 1].item, opens: !playback.isInPictureInPicture, afterThis: true) } }) { playback.goPrevious() }
            }
            if playback.hasNext {
                IconButton("forward.end.fill", "Next", size: size * 0.86, box: box,
                           hovered: { if $0, let next = playback.nextEntry?.item { playback.getReady(for: next, opens: !playback.isInPictureInPicture, afterThis: true) } },
                           pressed: { if let next = playback.nextEntry?.item { playback.getReady(for: next, opens: !playback.isInPictureInPicture, afterThis: true) } }) { playback.next() }
            }
            VolumeControl(volume: playback.volume, isMuted: playback.isMuted, iconSize: size * 0.9, box: box, showsSlider: metrics.width > 1000, set: playback.setVolume, mute: { playback.setMuted(!playback.isMuted) })
            #endif
            PlayerClock(controls: controls).padding(.leading, Platform.isMac ? 12 : 9)
            Spacer()
            #if os(iOS)
            // An upright phone only has room for the next one. The one before is in the list of episodes.
            if playback.hasPrevious, metrics.width >= 500 {
                IconButton("backward.end.fill", "Previous", size: size * 0.82, box: box,
                           pressed: { if playback.hasPrevious { playback.getReady(for: playback.queue[playback.index - 1].item, opens: !playback.isInPictureInPicture, afterThis: true) } }) { playback.goPrevious(); controls.wake() }
            }
            if playback.hasNext {
                IconButton("forward.end.fill", "Next", size: size * 0.82, box: box,
                           pressed: { if let next = playback.nextEntry?.item { playback.getReady(for: next, opens: !playback.isInPictureInPicture, afterThis: true) } }) { playback.next() }
            }
            #endif
            IconButton("rectangle.stack", playback.isLive ? "Channels" : "Episodes and chapters", size: size * 0.9, box: box, isOn: controls.tray == .browse) { controls.toggle(.browse) }
            IconButton("captions.bubble", "Audio and subtitles", size: size * 0.92, box: box, isOn: controls.tray?.isAboutTracks == true) {
                controls.toggle(controls.tray?.isAboutTracks == true ? controls.tray! : .tracks)
            }
            IconButton("ellipsis", "More", size: size, box: box, isOn: controls.tray == .more) { controls.toggle(.more) }
            #if os(macOS)
            IconButton(model.isFullScreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right", "Full screen", size: size * 0.84, box: box) { NSApp.keyWindow?.toggleFullScreen(nil) }
            #endif
        }
        .touchRow()
        .padding(.horizontal, -9)
    }

    static func symbol(_ name: String, _ seconds: Int) -> String { [5, 10, 15, 30, 45, 60, 75, 90].contains(seconds) ? "\(name).\(seconds)" : name }

    // MARK: Offers over the picture

    @ViewBuilder private var offers: some View {
        VStack(alignment: .trailing) {
            Spacer()
            if playback.showsUpNext, let next = playback.nextEntry?.item { upNext(next).transition(.opacity.combined(with: .offset(x: 20))) }
            else if let segment = playback.currentSegment {
                SolidButton(title: Self.segmentTitle(segment, isLast: playback.nextEntry != nil)) { playback.skipSegment() }.transition(.opacity.combined(with: .offset(x: 20)))
            }
        }
        .animation(.easeOut(duration: 0.3), value: playback.currentSegment)
        .animation(.easeOut(duration: 0.3), value: playback.showsUpNext)
        .padding(.trailing, metrics.margin)
        // Always clear of the timeline: reaching for the button brings the controls up, and it mustn't move away or leave the line under the pointer.
        .padding(.bottom, Platform.isMac ? 150 : 100 + metrics.safe.bottom)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
        .opacity(controls.tray == nil ? 1 : 0)
    }

    static func segmentTitle(_ segment: Segment, isLast hasNext: Bool) -> String {
        switch segment.type {
        case "Intro": "Skip intro"
        case "Recap": "Skip recap"
        case "Outro": "Skip credits"
        case "Preview": "Skip preview"
        case "Commercial": "Skip ad"
        default: "Skip"
        }
    }

    @ViewBuilder private func upNext(_ next: Item) -> some View {
        let title = [next.indexNumber.map { "\($0)." }, next.title].compactMap { $0 }.joined(separator: " ")
        if isShort {
            // One line, between the play button and the timeline.
            HStack(spacing: 6) {
                VStack(alignment: .trailing, spacing: 2) {
                    NextIn()
                    Text(title).font(.ui(19, 640)).foregroundStyle(Theme.ink).lineLimit(1).artShadow(0.8)
                }
                .padding(.trailing, 10)
                SolidButton(title: "Play now", symbol: "play.fill",
                            pressed: { playback.getReady(for: next, opens: !playback.isInPictureInPicture, afterThis: true) }) { playback.next() }
                TextOption(title: "Dismiss", dim: 0.85) { playback.dismissedUpNext = true }.padding(.trailing, -10)
            }
            .background { RadialGradient(colors: [.black.opacity(0.6), .clear], center: .center, startRadius: 0, endRadius: 300).frame(width: 700, height: 300).allowsHitTesting(false) }
        } else { wideUpNext(next, title: title) }
    }

    private func wideUpNext(_ next: Item, title: String) -> some View {
        HStack(alignment: .bottom, spacing: 20) {
            VStack(alignment: .leading, spacing: 6) {
                NextIn()
                Text(title).font(.ui(metrics.heading, 640)).foregroundStyle(Theme.ink).lineLimit(2).artShadow(0.8)
                HStack(spacing: 6) {
                    SolidButton(title: "Play now", symbol: "play.fill",
                                pressed: { playback.getReady(for: next, opens: !playback.isInPictureInPicture, afterThis: true) }) { playback.next() }
                    TextOption(title: "Dismiss", dim: 0.85) { playback.dismissedUpNext = true }
                }
                .padding(.top, 8)
            }
            .frame(width: 280, alignment: .leading)
            if min(metrics.width, metrics.height) > 500, let client = model.client {
                Button { playback.next() } label: { Picture(url: Artwork.wide(next, client: client, width: 600), hash: Artwork.hash(next, .wide)).frame(width: 248, height: 139.5).clipShape(RoundedRectangle(cornerRadius: Theme.radius, style: .continuous)) }
                    .buttonStyle(PlainPress { playback.getReady(for: next, opens: !playback.isInPictureInPicture, afterThis: true) })
            }
        }
        .background { RadialGradient(colors: [.black.opacity(0.6), .clear], center: .center, startRadius: 0, endRadius: 440).frame(width: 900, height: 620).allowsHitTesting(false) }
    }

    private var stillWatching: some View {
        ZStack {
            Color.black.opacity(0.72)
            VStack(spacing: 26) {
                Text("Still watching?").font(.ui(metrics.title, 640)).foregroundStyle(Theme.ink)
                HStack(spacing: 10) {
                    SolidButton(title: "Keep watching", symbol: "play.fill",
                                pressed: { if let next = playback.nextEntry?.item { playback.getReady(for: next, opens: !playback.isInPictureInPicture, afterThis: true) } }) { playback.keepWatching() }
                    TextOption(title: "Stop", dim: 0.85) { model.closePlayer() }
                }
            }
        }
        .contentShape(Rectangle())
    }

    private func failure(_ text: String) -> some View {
        ZStack {
            Color.black.opacity(0.72)
            VStack(spacing: 26) {
                Text(text).font(.ui(metrics.reading, 560)).foregroundStyle(Theme.ink).multilineTextAlignment(.center).frame(maxWidth: 640)
                HStack(spacing: 10) {
                    SolidButton(title: "Try again") { playback.tryAgain() }
                    TextOption(title: "Close", dim: 0.85) { model.closePlayer() }
                }
            }
        }
    }
}

#if os(iOS)
/// Skips some seconds. The arrow turns around the number with every tap, the way it does in Swiftfin.
private struct SkipButton: View {
    @Environment(\.accessibilityReduceMotion) private var reducesMotion
    let seconds: Int
    let isForward: Bool
    let scale: CGFloat
    let action: () -> Void
    @State private var turns = 0.0

    var body: some View {
        let name = PlayerView.symbol(isForward ? "goforward" : "gobackward", seconds), hasNumber = name.contains(".")
        let arrow = Image(systemName: name), center = UnitPoint(x: 0.5, y: 0.545)
        Button {
            action()
            guard !reducesMotion else { return }
            withAnimation(.interpolatingSpring(mass: 2, stiffness: 270, damping: 36)) { turns += isForward ? 1 : -1 }
        } label: {
            Group {
                if hasNumber {
                    arrow.foregroundStyle(.clear, Theme.ink).rotationEffect(.degrees(turns * 360), anchor: center)
                        .overlay { arrow.foregroundStyle(Theme.ink, .clear) }
                } else { arrow.foregroundStyle(Theme.ink).rotationEffect(.degrees(turns * 360), anchor: center) }
            }
            .symbolRenderingMode(.palette).font(.system(size: 28 * scale)).artShadow(0.5)
            .frame(width: 64 * scale, height: 64 * scale).contentShape(Rectangle())
        }
        .buttonStyle(PlainPress(scale: 0.93))
        .accessibilityLabel("\(isForward ? "Forward" : "Back") \(seconds) seconds")
    }
}
#endif

extension AppModel {
    func closePlayer() { withAnimation(.easeOut(duration: 0.25)) { playback.stop() } }
}

struct CaptionText: View {
    let text: String
    let settings: Settings
    let height: CGFloat
    var isSecond = false

    var body: some View {
        let size = max(18, height * 0.044) * settings.subtitleSize / 100 * (isSecond ? 0.8 : 1)
        let font: Font = settings.subtitleFont.isEmpty ? .ui(size, settings.subtitleBold ? 700 : 560) : .custom(settings.subtitleFont, size: size).weight(settings.subtitleBold ? .bold : .medium)
        Text(text).font(font).lineSpacing(size * 0.06)
            .foregroundStyle(Color(hex: settings.subtitleColor).opacity(settings.subtitleOpacity / 100))
            .shadow(color: .black.opacity(settings.subtitleOutline ? 1 : 0), radius: 1)
            .shadow(color: .black.opacity(settings.subtitleOutline ? 0.95 : 0), radius: 1.5)
            .shadow(color: .black.opacity(settings.subtitleOutline ? 0.8 : 0), radius: 6, y: 2)
            .padding(.horizontal, settings.subtitleBackground > 0 ? size * 0.4 : 0).padding(.vertical, settings.subtitleBackground > 0 ? size * 0.12 : 0)
            .background(Color.black.opacity(settings.subtitleBackground / 100), in: RoundedRectangle(cornerRadius: size * 0.16, style: .continuous))
            .drawnOnce()
    }
}

private extension View {
    /// Draws the text with its shadows into one picture, rather than blurring the shadows again under every frame of the video.
    @ViewBuilder func drawnOnce() -> some View {
        #if os(iOS)
        padding(14).drawingGroup().padding(-14)
        #else
        self
        #endif
    }
}

extension Color {
    init(hex: String) {
        let value = UInt32(hex.trimmingCharacters(in: CharacterSet(charactersIn: "#")), radix: 16) ?? 0xFFFFFF
        self.init(red: Double(value >> 16 & 255) / 255, green: Double(value >> 8 & 255) / 255, blue: Double(value & 255) / 255)
    }
}

extension PlaybackManager {
    /// The button always goes to the previous item; keys and headphones go to the start first.
    func goPrevious() { if index > 0 { jump(to: queue[index - 1]) } else { seek(to: 0) } }
}

/// Holds on to the last time shown, so that nothing redraws while the controls are hidden and nothing jumps while they fade.
private final class HeldTime { var position = 0.0, buffered = 0.0 }

private struct PlayerClock: View {
    @Environment(AppModel.self) private var model
    @Environment(\.metrics) private var metrics
    let controls: PlayerControls
    @State private var held = HeldTime()

    var body: some View {
        let playback = model.playback
        if controls.isVisible { held.position = playback.position }
        let position = held.position, duration = playback.duration
        return Button { model.preferences.showsRemainingTime.toggle() } label: {
            Text(playback.isLive ? Self.live(playback.program) : model.preferences.showsRemainingTime ? "\(Format.clock(position)) / −\(Format.clock(max(0, duration - position)))" : "\(Format.clock(position)) / \(Format.clock(duration))")
                .font(.ui(min(22, max(17, metrics.width * 0.011)), 550)).monospacedDigit().foregroundStyle(Theme.ink.opacity(0.9)).lineLimit(1).fixedSize()
        }
        .buttonStyle(PlainPress()).help("Show the time left")
    }

    private static func live(_ program: Item?) -> String {
        guard let end = program?.programEnd else { return "Live" }
        return "Live, until \(end.formatted(date: .omitted, time: .shortened))"
    }
}

/// Counts down over the credits.
private struct NextIn: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        let left = max(0, model.playback.duration - model.playback.position)
        Text("Next in \(Int(left.rounded(.up)))s").font(.ui(17, 550)).monospacedDigit().foregroundStyle(Theme.softOnArt).artShadow(0.8)
    }
}

// MARK: - Timeline

struct Timeline: View {
    @Environment(AppModel.self) private var model
    let controls: PlayerControls
    @State private var hover: CGFloat?
    @State private var dragX: CGFloat?
    @State private var dragged: Double?
    /// How far the finger had gone when it last moved.
    @State private var pull = Pull()
    private struct Pull { var start: CGPoint?, distance: CGFloat = 0, hasMoved = false }
    @State private var preview: CGImage?
    @State private var held = HeldTime()

    var body: some View {
        let playback = model.playback, duration = playback.duration
        if controls.isVisible { held.position = playback.position; held.buffered = playback.bufferedEnd }
        let position = held.position, bufferedEnd = held.buffered
        return GeometryReader { geometry in
            let width = geometry.size.width
            let shown = dragged ?? controls.slideTime ?? position, share = playback.isLive ? playback.programProgress : duration > 0 ? min(1, max(0, shown / duration)) : 0
            let buffered = min(1, bufferedEnd / max(1, duration))
            let isActive = !playback.isLive && (pointer != nil || dragged != nil || controls.slideTime != nil)
            ZStack(alignment: .leading) {
                ZStack(alignment: .leading) {
                    Color.white.opacity(0.24)
                    if !playback.airPlay.isActive, !playback.isLive { Color.white.opacity(0.2).frame(width: width * max(share, buffered)) }
                    ForEach(playback.segments) { segment in
                        if duration > 0 { Color.white.opacity(0.2).frame(width: max(0, width * (segment.end - segment.start) / duration)).offset(x: width * segment.start / duration) }
                    }
                    Theme.ink.frame(width: width * share)
                    ForEach(Array(playback.chapters.dropFirst().enumerated()), id: \.offset) { _, chapter in
                        if duration > 0, chapter.start < duration { Color.black.opacity(0.6).frame(width: 2).offset(x: width * chapter.start / duration - 1) }
                    }
                }
                .frame(height: isActive ? 9 : 5).clipShape(Capsule())
                .animation(.easeOut(duration: 0.16), value: isActive)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { value in
                    guard !playback.isLive else { return }
                    #if os(iOS)
                    // Only how far a finger moves counts. Where it lands doesn't, so touching the line never jumps.
                    // A new touch is told by its start, because the system can end one without a word.
                    if pull.start != value.startLocation { pull = Pull(start: value.startLocation) }
                    let from = dragged ?? shown, time = Self.time(from: from, moved: value.translation.width - pull.distance, width: width, duration: duration)
                    pull.distance = value.translation.width
                    if time != from { pull.hasMoved = true }
                    #else
                    let time = min(1, max(0, value.location.x / width)) * duration
                    pull.hasMoved = true
                    #endif
                    dragged = time
                    if pull.hasMoved { playback.look(at: time, grain: duration / max(1, width)) }
                    dragX = Platform.isMac ? value.location.x : duration > 0 ? width * time / duration : 0
                    controls.isScrubbing = true
                    if pull.hasMoved, playback.previews == nil { playback.seek(to: time, exact: false) }
                }
                .onEnded { value in
                    // A finger that didn't move has nothing to go to.
                    let target = pull.hasMoved ? dragged : nil
                    pull = Pull()
                    let slack = Glide.slack(duration / max(1, width))
                    if let target { playback.seek(to: target, slack: slack) } else { dragged = nil }
                    // After that, so that what's on its way to this place isn't given up.
                    playback.look(at: nil)
                    // Stay where it was let go until the video gets there, rather than jumping back first.
                    Task {
                        for _ in 0 ..< 20 where abs(playback.position - (target ?? 0)) > 1 + slack && dragged == target { try? await Task.sleep(for: .milliseconds(100)) }
                        if dragged == target, !controls.isScrubbing { dragged = nil }
                    }
                    // Let go away from the line: nothing is under the pointer any more.
                    if hover != nil { hover = CGRect(origin: .zero, size: geometry.size).contains(value.location) ? value.location.x : nil }
                    dragX = nil
                    controls.isScrubbing = false
                })
            .onContinuousHover { phase in
                if case let .active(point) = phase { hover = point.x } else { hover = nil }
                if dragged == nil { playback.look(at: hover.map { min(1, max(0, $0 / max(1, width))) * duration }, grain: duration / max(1, width)) }
            }
            .overlay(alignment: .topLeading) {
                if let pointer, duration > 0, !playback.isLive, controls.tray == nil { peek(at: pointer, width: width, duration: duration) }
            }
        }
        .frame(height: 34)
        .onChange(of: pointer != nil && controls.isVisible) { _, new in controls.isPeeking = new }
        .onDisappear {
            controls.isPeeking = false
            if dragX != nil { controls.isScrubbing = false }
            pull = Pull()
            dragX = nil
            dragged = nil
            hover = nil
            playback.look(at: nil)
        }
        .task(id: Wanted(second: hoverSlot, source: playback.previews.map(ObjectIdentifier.init))) { await loadPreview() }
        .accessibilityElement().accessibilityLabel("Position").accessibilityValue(Format.clock(position))
        .accessibilityAdjustableAction { playback.skip($0 == .increment ? 10 : -10) }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { lineWidth = $0 }
    }

    /// The place that's reached from another by moving along the line. Past either end nothing adds up, so turning back works at once.
    static func time(from: Double, moved: CGFloat, width: CGFloat, duration: Double) -> Double {
        guard width > 0 else { return from }
        return min(duration, max(0, from + moved / width * duration))
    }

    @State private var lineWidth: CGFloat = 1
    /// The previews can turn up while the pointer is already waiting for one.
    private struct Wanted: Equatable { let second: Int?; let source: ObjectIdentifier? }
    private var pointer: CGFloat? {
        if let known = dragX ?? hover { return known }
        guard let time = controls.slideTime else { return nil }
        return lineWidth * time / max(1, model.playback.duration)
    }
    private var hoverTime: Double? { pointer.map { min(1, max(0, $0 / lineWidth)) * model.playback.duration } }
    private var hoverSlot: Int? { hoverTime.map { Int($0) } }

    private func loadPreview() async {
        guard let time = hoverTime, let previews = model.playback.previews else { return preview = nil }
        let asked = ContinuousClock.now
        // Nothing is better than the picture of another place. One that's in memory comes right below, before anything is drawn.
        preview = previews.nearest(to: time)
        if let image = await previews.image(at: time), !Task.isCancelled, model.playback.previews === previews {
            preview = image
            Stopwatch.note("preview of \(Int(time)) took \(Int(asked.duration(to: .now) / .milliseconds(1))) ms")
        }
    }

    private func peek(at x: CGFloat, width: CGFloat, duration: Double) -> some View {
        let playback = model.playback, time = min(1, max(0, x / width)) * duration
        let aspect = playback.previews?.aspect ?? 16 / 9, frame: CGFloat = min(240, max(160, width * 0.27))
        let chapter = playback.chapters.count > 1 ? playback.chapters.last { $0.start <= time }?.name : nil
        return VStack(spacing: 7) {
            if let preview, playback.previews != nil {
                Image(decorative: preview, scale: 1).resizable().aspectRatio(contentMode: .fill).frame(width: frame, height: frame / aspect).clipShape(RoundedRectangle(cornerRadius: Theme.radius, style: .continuous)).shadow(color: .black.opacity(0.55), radius: 15, y: 4)
            }
            VStack(spacing: 0) {
                if let chapter { Text(chapter).font(.ui(15, 550)).foregroundStyle(Theme.softOnArt).lineLimit(1) }
                Text(Format.clock(time)).font(.ui(17, 620)).monospacedDigit().foregroundStyle(Theme.ink)
            }
            .artShadow(0.9)
        }
        .frame(width: frame)
        .fixedSize()
        // A line of no height that the content stands on, so it sits above the timeline whatever it holds.
        .frame(height: 0, alignment: .bottom)
        .offset(x: min(max(0, x - frame / 2), width - frame), y: -2)
        .allowsHitTesting(false)
        .transition(.opacity)
    }
}

// MARK: - AirPlay

/// The system's own AirPlay button, in the player's colours.
struct AirPlayButton: PlatformViewRepresentable {
    let engine: AirPlayEngine
    func makeCoordinator() -> Coordinator { Coordinator(engine) }

    #if os(iOS)
    func makeUIView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.prioritizesVideoDevices = true
        view.tintColor = UIColor(Theme.ink).withAlphaComponent(0.85)
        view.activeTintColor = .white
        view.delegate = context.coordinator
        return view
    }

    func updateUIView(_: AVRoutePickerView, context _: Context) {}
    #else
    func makeNSView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.player = engine.player
        view.isRoutePickerButtonBordered = false
        view.setRoutePickerButtonColor(NSColor(Theme.ink).withAlphaComponent(0.85), for: .normal)
        view.setRoutePickerButtonColor(NSColor(Theme.ink), for: .normalHighlighted)
        view.setRoutePickerButtonColor(.white, for: .active)
        view.delegate = context.coordinator
        return view
    }

    func updateNSView(_: AVRoutePickerView, context _: Context) {}
    #endif

    final class Coordinator: NSObject, AVRoutePickerViewDelegate {
        let engine: AirPlayEngine
        init(_ engine: AirPlayEngine) { self.engine = engine }
        func routePickerViewWillBeginPresentingRoutes(_: AVRoutePickerView) { MainActor.assumeIsolated { engine.prepare() } }
    }
}
