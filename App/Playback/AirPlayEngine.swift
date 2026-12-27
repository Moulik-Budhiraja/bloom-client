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
    /// The one of them that's held but not at its place yet.
    @ObservationIgnored private var opening = 0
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

    /// iOS sends the whole phone's sound to the chosen receiver. One with a screen also takes the video once something plays to it; a speaker never does, and mpv keeps playing.
    private func receiverChanged() {
        let isOnReceiver = AVAudioSession.sharedInstance().currentRoute.outputs.contains { $0.portType == .airPlay }
        defer { wasOnReceiver = isOnReceiver }
        guard isOnReceiver, !wasOnReceiver, !isActive, let manager, manager.isVideo, let item = manager.item else { return }
        Task {
            preparedItem = item.id
            player.isMuted = true
            await open(item, at: manager.resumePlace, playing: true)
            for _ in 0 ..< 20 where !isActive { try? await Task.sleep(for: .milliseconds(250)) }
            player.isMuted = isActive && manager.isMuted
            if !isActive { player.pause(); player.replaceCurrentItem(with: nil); preparedItem = nil; held = nil }
        }
    }
    #endif

    /// Loads the current item, paused, so that a receiver chosen from the menu has something to play.
    func prepare() {
        guard let manager, let item = manager.item, !isActive, preparedItem != item.id else { return }
        preparedItem = item.id
        Task { if await !open(item, at: manager.resumePlace, playing: false), preparedItem == item.id { preparedItem = nil } }
    }

    /// Until something else is here, the place is where it will begin.
    func expect(at start: Double, paused: Bool) {
        guard isActive else { return }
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
        guard let manager, let client = manager.client else { return false }
        guard let info = try? await manager.playbackInfo(client, item: item, source: manager.source?.id, start: start,
                                                         audio: manager.audioIndex, subtitle: manager.subtitleIndex, profile: .airPlay(bitrate: 0, startsClockAgain: !client.isModern)),
              mine == generation, let source = info.mediaSources?.first else { return false }
        let url: URL
        if source.supportsDirectPlay == true {
            url = client.url("/\(item.isAudio ? "Audio" : "Videos")/\(item.id)/stream.\(source.container?.split(separator: ",").first ?? "mp4")",
                             ["static": "true", "mediaSourceId": source.id, "ApiKey": client.token])
        } else if let path = source.transcodingUrl, let resolved = client.resolve(path) {
            url = resolved
        } else { return false }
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
            let neverOpened = manager.error != nil && manager.openedID != manager.item?.id, start = manager.handOver()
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
            // The player here can still hold what was on before, and what never opened has no tracks yet.
            guard held == manager.item?.id, !neverOpened else {
                expect(at: start, paused: pauses)
                // What's being looked up comes here by itself.
                if neverOpened { manager.tryAgain() } else if !manager.isLookingUp { manager.reopen(at: start, paused: pauses) }
                return
            }
            // A group may still be waiting for the command to play when the seek finishes.
            if opening == generation { willBePaused = pauses; return }
            // What the menu asked for may still be on its way, and would come paused.
            generation += 1
            seek(to: start)
            if pauses { pause() } else { play() }
        } else if !player.isExternalPlaybackActive, isActive {
            let end = position, isChanging = willBePaused != nil, paused = isPaused
            cancelHandoff()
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
            // Something else may have come on since, and the player here never opened that.
            guard !isChanging, manager.openedID == manager.item?.id else {
                preparedItem = nil
                return manager.reopen(at: end, paused: paused)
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
