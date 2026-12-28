import AVFoundation
import MPVUI
import Observation

/// Plays through AVPlayer while an AirPlay receiver is showing the video, because mpv can't send video to one.
@MainActor @Observable
final class AirPlayEngine {
    private(set) var isActive = false
    /// Whether it's paused, or will be once what's on its way is here.
    var isPaused: Bool { willBePaused ?? pausedDuringHandoff ?? isStopped }
    private var isStopped = false
    private(set) var isBuffering = false
    private(set) var position = 0.0
    let player: AVPlayer

    @ObservationIgnored weak var manager: PlaybackManager?
    @ObservationIgnored private var observers: [NSKeyValueObservation] = []
    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var endObserver: NSObjectProtocol?
    @ObservationIgnored private var preparedItem: String?
    /// What the player holds, which can still be what was on before.
    @ObservationIgnored private var held: String?
    /// Counts what's opened. Whatever is still on its way when that has moved on leaves the player alone.
    @ObservationIgnored private var generation = 0 { didSet { seekInFlight = nil } }
    // The controls show the destination immediately. The group needs the frame the receiver reached.
    @ObservationIgnored private var seekInFlight: UUID?
    var isSeeking: Bool { isActive && (willBePaused != nil || seekInFlight != nil) }
    /// The receiver can be given its own tuner, separate from the one held by the app.
    @ObservationIgnored private var channel: (MediaSource, JellyfinClient)?

    private func closeChannel() {
        guard let (source, client) = channel else { return }
        channel = nil
        // What the player still has of it ends here.
        held = nil
        if let manager { Task { await manager.close(source, at: client) } }
    }

    /// The one of them that's held but not at its place yet.
    @ObservationIgnored private var opening = 0
    /// The last of them that's a channel only the receiver opens again. This device still has it.
    @ObservationIgnored private var reopening = 0
    /// A paused receiver does not report buffering while it waits for its own tuner.
    var isReopeningChannel: Bool { willBePaused != nil && !isHalted && generation <= reopening }
    /// Whether what's on its way will be paused. Nothing when nothing is.
    private var willBePaused: Bool?
    /// The receiver can finish seeking before the local player has finished pausing.
    private var pausedDuringHandoff: Bool?
    @ObservationIgnored private var handoff: Task<Void, Never>?
    private let waitForPause: @MainActor (MPVPlayer) async -> Void
    /// What was asked for last couldn't be opened.
    private(set) var isHalted = false

    init(player: AVPlayer = AVPlayer(), waitForPause: @escaping @MainActor (MPVPlayer) async -> Void = { await $0.waitForPendingUpdates() }) {
        self.player = player
        self.waitForPause = waitForPause
        player.allowsExternalPlayback = true
        observers = [
            player.observe(\.isExternalPlaybackActive) { [weak self] _, _ in Task { @MainActor in self?.routeChanged() } },
            player.observe(\.timeControlStatus) { [weak self] _, _ in Task { @MainActor in self?.statusChanged() } },
        ]
        #if os(iOS)
        routeObserver = NotificationCenter.default.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.receiverChanged() } }
        #endif
    }

    #if os(iOS)
    @ObservationIgnored private var routeObserver: NSObjectProtocol?
    @ObservationIgnored private var wasOnReceiver = false
    /// Counts how often a receiver was tried for a screen. Each try takes a few seconds, and another can begin meanwhile.
    @ObservationIgnored private var tries = 0
    /// Whether the phone's sound goes to a receiver. There's none in the tests, so they say so themselves.
    @ObservationIgnored var isOnReceiver: () -> Bool = { AVAudioSession.sharedInstance().currentRoute.outputs.contains { $0.portType == .airPlay } }

    /// iOS sends the whole phone's sound to the chosen receiver. One with a screen also takes the video once something plays to it; a speaker never does, and mpv keeps playing.
    private func receiverChanged() {
        let isOnReceiver = self.isOnReceiver()
        defer { wasOnReceiver = isOnReceiver }
        guard isOnReceiver, !wasOnReceiver, !isActive, let manager, manager.isVideo, let item = manager.item else { return }
        Task {
            preparedItem = item.id
            player.isMuted = true
            tries += 1
            let (this, mine) = (tries, generation + 1)
            await openThere(item, at: manager.resumePlace, playing: true)
            for _ in 0 ..< 20 where !isActive { try? await Task.sleep(for: .milliseconds(250)) }
            // The next one is still playing without sound, and ends that itself.
            guard isActive || this == tries else { return }
            player.isMuted = isActive && manager.isMuted
            guard !isActive else { return }
            player.pause()
            // The menu may have asked again since, and that stays.
            if mine == generation { closeChannel(); player.replaceCurrentItem(with: nil); preparedItem = nil; held = nil }
        }
    }
    #endif

    /// Loads the current item, paused, so that a receiver chosen from the menu has something to play.
    func prepare() {
        guard let manager, let item = manager.item, !isActive, preparedItem != item.id else { return }
        preparedItem = item.id
        Task { await openThere(item, at: manager.resumePlace, playing: false) }
    }

    /// Opens it for the receiver alone. If that's on by then and doesn't get it, somebody has to be told.
    private func openThere(_ item: Item, at start: Double, playing: Bool) async {
        let mine = generation + 1, asked = Moment()
        // A late answer says nothing about what was asked for since.
        guard await !open(item, at: start, playing: playing), mine == generation else { return }
        if preparedItem == item.id { preparedItem = nil }
        guard isActive, let manager, !manager.isLookingUp else { return }
        manager.failThere(since: asked) { self.reopen(item, at: self.position, paused: $0) }
    }

    /// The receiver's stream of a channel was closed when it was left. This device still has its own, and opening all of it again would take another tuner.
    private func reopen(_ item: Item, at start: Double, paused: Bool) {
        if preparedItem == item.id {
            // The menu has already asked for it.
            (willBePaused, position) = (paused, start)
        } else {
            expect(at: start, paused: paused)
            preparedItem = item.id
            let before = generation
            Task { if before == generation { await openThere(item, at: start, playing: !paused) } }
        }
        reopening = generation + 1
    }

    /// Until something else is here, the place is where it will begin.
    func expect(at start: Double, paused: Bool) {
        guard isActive else { return }
        closeChannel()
        // Leave the old item on the receiver to keep the connection, but stop its clock.
        generation += 1
        willBePaused = paused
        isHalted = false
        position = start
        player.pause()
    }

    /// Whether it's on now.
    func load(item: Item, at start: Double, paused: Bool) async -> Bool {
        preparedItem = item.id
        expect(at: start, paused: paused)
        return await open(item, at: start, playing: !paused)
    }

    @discardableResult
    private func open(_ item: Item, at start: Double, playing: Bool) async -> Bool {
        generation += 1
        let mine = generation
        guard let manager else { return false }
        let (version, audio, subtitle) = (manager.source?.id, manager.audioIndex, manager.subtitleIndex), asked = Moment()
        let local = manager.source?.liveStreamId
        // Even if Stop cancels the wait, the reply can still contain an open channel.
        let unused: @MainActor (JellyfinClient, PlaybackInfo) -> Void = { client, answer in
            if let source = answer.mediaSources?.first, source.liveStreamId != local {
                Task { await manager.close(source, at: client) }
            }
        }
        let answer = try? await manager.askAtAddress({ client in
            try await manager.playbackInfo(client, item: item, source: version, start: start, audio: audio, subtitle: subtitle, profile: .airPlay(bitrate: 0, startsClockAgain: !client.isModern))
        }, unused: item.isChannel ? unused : nil)
        guard let (client, info) = answer, let source = info.mediaSources?.first else { return false }
        let separate = source.requiresClosing == true && source.liveStreamId != local
        guard mine == generation, !Task.isCancelled else {
            if separate { Task { await manager.close(source, at: client) } }
            return false
        }
        // The device may have slept until the answer came. This doesn't start by itself then either, but it may open paused.
        if asked.slept >= manager.startsOverWithin.asleep, willBePaused.map({ !$0 }) ?? playing {
            if separate { await manager.close(source, at: client) }
            return false
        }
        let url: URL
        if source.supportsDirectPlay == true {
            url = client.url("/\(item.isAudio ? "Audio" : "Videos")/\(item.id)/stream.\(source.container?.split(separator: ",").first ?? "mp4")",
                             ["static": "true", "mediaSourceId": source.id, "ApiKey": client.token])
        } else if let path = source.transcodingUrl, let resolved = client.resolve(path) {
            url = resolved
        } else {
            if separate { await manager.close(source, at: client) }
            return false
        }
        closeChannel()
        if separate { channel = (source, client) }
        let media = AVPlayerItem(url: url)
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: media, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isActive, self.willBePaused == nil, let manager = self.manager else { return }
                if manager.sync.isShared { manager.sync.requestNext(automatic: true) } else { manager.next() }
            }
        }
        player.replaceCurrentItem(with: media)
        held = item.id
        opening = mine
        // Somebody may have gone somewhere else in it since it was asked for, and may do so again before it's there.
        var place: Double
        repeat {
            place = willBePaused == nil ? start : position
            await player.seek(to: CMTime(seconds: place, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
            guard mine == generation else { return false }
        } while willBePaused != nil && position != place
        opening = 0
        // Somebody may have paused it in the meantime.
        let plays = willBePaused.map { !$0 } ?? playing
        willBePaused = nil
        if plays { play() } else { pause() }
        return true
    }

    /// What was asked for can't be played, so what was on before ends here too.
    func halt() {
        guard isActive else { return }
        generation += 1
        isHalted = true
        closeChannel()
        preparedItem = nil
        // The same item can be selected again after a failed reload. Its end observer ignores it while paused here.
        // The last one's place isn't this one's, and nothing plays.
        willBePaused = true
        // It stays there, as the receiver is let go once the player has nothing to show, and whatever comes next would play on this device.
        player.pause()
    }

    private func beginHandoff(from local: MPVPlayer) {
        // Stop any muted probe. Queue the local pause now so an immediate return queues play after it.
        player.pause()
        local.pause()
        pausedDuringHandoff = false
        handoff = Task { [weak self, waitForPause] in
            await waitForPause(local)
            guard !Task.isCancelled, let self else { return }
            // The notification that the route was lost can still be waiting on the main actor.
            guard self.player.isExternalPlaybackActive else { return self.routeChanged() }
            let ready = self.willBePaused == nil && self.pausedDuringHandoff == false
            self.handoff = nil
            self.pausedDuringHandoff = nil
            if ready { self.play() } else { self.statusChanged() }
        }
    }

    private func cancelHandoff() {
        handoff?.cancel()
        handoff = nil
        pausedDuringHandoff = nil
    }

    private func routeChanged() {
        guard let manager else { return }
        if player.isExternalPlaybackActive, !isActive, manager.isActive {
            // Something else is on its way, and the player here still has the one before. A group can go on with that one all the same.
            let isChanging = manager.isLookingUp && manager.showsStaleFrame && !manager.sync.isActive
            let neverOpened = manager.error != nil && (manager.isUnopened || manager.openedID != manager.item?.id)
            let start = neverOpened ? manager.resumePlace : manager.handOver()
            let pauses = manager.isPaused && manager.sync.isShared
            if let local = manager.player { beginHandoff(from: local) }
            isActive = true
            position = start
            player.defaultRate = Float(manager.effectiveSpeed)
            if timeObserver == nil {
                timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 2), queue: .main) { [weak self] time in
                    MainActor.assumeIsolated { if let self, time.isNumeric, self.willBePaused == nil { self.position = time.seconds } }
                }
            }
            if held == nil, !neverOpened, !manager.isLookingUp, let item = manager.item, item.isChannel, manager.openedID == item.id {
                return reopen(item, at: start, paused: pauses)
            }
            // The player here can still hold what was on before, and what never opened has no tracks yet.
            guard held == manager.item?.id, !neverOpened, !isChanging else {
                expect(at: start, paused: pauses)
                // What's being looked up comes here by itself.
                if neverOpened { manager.tryAgain() } else if !manager.isLookingUp { manager.switchPlayer(at: start, paused: pauses) }
                return
            }
            // A group may still be waiting for the command to play when the seek finishes.
            if opening == generation { willBePaused = pauses; return }
            // What the menu asked for may still be on its way, and would come paused.
            generation += 1
            seek(to: start)
            if pauses { pause() } else { play() }
        } else if !player.isExternalPlaybackActive, isActive {
            let end = position, isChanging = willBePaused != nil && generation > reopening, paused = isPaused
            cancelHandoff()
            closeChannel()
            // The menu has to open that again.
            if held == nil { preparedItem = nil }
            isActive = false
            willBePaused = nil
            isHalted = false
            generation += 1
            player.pause()
            guard manager.error == nil else {
                // Whoever sees that it can't be played tries again themselves, and from here.
                if manager.openedID == manager.item?.id { manager.applySeek(end) }
                return
            }
            // Leaving the receiver while the server finds a show must not reopen the previous film.
            if manager.isChoosingQueue { return }
            // Something else may have come on since, and the player here never opened that.
            guard !isChanging, manager.openedID == manager.item?.id else {
                preparedItem = nil
                return manager.switchPlayer(at: end, paused: paused)
            }
            manager.player?.setPlaybackRate(manager.effectiveSpeed)
            manager.applySeek(end)
            if !paused { manager.player?.play() }
        }
    }

    private func statusChanged() {
        let stops = player.timeControlStatus == .paused, buffers = player.timeControlStatus == .waitingToPlayAtSpecifiedRate
        guard stops != isStopped || buffers != isBuffering else { return }
        isStopped = stops
        isBuffering = buffers
        if isActive { manager?.report() }
    }

    /// How many seconds are loaded beyond what's shown. None if the receiver doesn't say.
    var ahead: Double {
        guard willBePaused == nil, !isHalted, let ranges = player.currentItem?.loadedTimeRanges.map(\.timeRangeValue) else { return 0 }
        return ranges.first { $0.start.seconds <= position + 1 && $0.end.seconds > position }.map { $0.end.seconds - position } ?? 0
    }

    func play() {
        guard willBePaused == nil else { return willBePaused = false }
        guard pausedDuringHandoff == nil else { return pausedDuringHandoff = false }
        player.play()
        // The player only says so a moment later, and until then this would count as paused.
        statusChanged()
    }
    func pause() {
        if willBePaused != nil { willBePaused = true }
        if pausedDuringHandoff != nil { pausedDuringHandoff = true }
        player.pause()
    }
    func setSpeed(_ speed: Double) { player.defaultRate = Float(speed); if willBePaused == nil, pausedDuringHandoff == nil, !isStopped { player.rate = Float(speed) } }
    func setVolume(_ volume: Double) { player.volume = Float(volume) }
    func setMuted(_ muted: Bool) { player.isMuted = muted }

    func seek(to time: Double) {
        position = time
        // The opening seek picks up this position, even if it is already in progress.
        guard willBePaused == nil else { return }
        let request = UUID()
        seekInFlight = request
        player.seek(to: CMTime(seconds: time, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.seekInFlight == request else { return }
                self.seekInFlight = nil
                self.manager?.sync.check()
            }
        }
    }

    func stop() {
        cancelHandoff()
        closeChannel()
        isActive = false
        willBePaused = nil
        isHalted = false
        generation += 1
        preparedItem = nil
        held = nil
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = nil
        player.replaceCurrentItem(with: nil)
    }
}
