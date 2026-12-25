import AVFoundation
import Observation

/// Plays through AVPlayer while an AirPlay receiver is showing the video, because mpv can't send video to one.
@MainActor @Observable
final class AirPlayEngine {
    private(set) var isActive = false
    /// Whether it's paused, or will be once what's on its way is here.
    var isPaused: Bool { willBePaused ?? isStopped }
    private var isStopped = false
    private(set) var isBuffering = false
    private(set) var position = 0.0
    let player = AVPlayer()

    @ObservationIgnored weak var manager: PlaybackManager?
    @ObservationIgnored private var observers: [NSKeyValueObservation] = []
    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var endObserver: NSObjectProtocol?
    @ObservationIgnored private var preparedItem: String?
    /// Counts what's opened. Whatever is still on its way when that has moved on leaves the player alone.
    @ObservationIgnored private var generation = 0
    /// Whether what's on its way will be paused. Nothing when nothing is.
    private var willBePaused: Bool?

    init() {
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
            if !isActive { player.pause(); player.replaceCurrentItem(with: nil); preparedItem = nil }
        }
    }
    #endif

    /// Loads the current item, paused, so that a receiver chosen from the menu has something to play.
    func prepare() {
        guard let manager, let item = manager.item, !isActive, preparedItem != item.id else { return }
        preparedItem = item.id
        Task { await open(item, at: manager.resumePlace, playing: false) }
    }

    /// Until something else is here, the place is where it will begin.
    func expect(at start: Double, paused: Bool) {
        guard isActive else { return }
        willBePaused = paused
        position = start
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
                if manager.sync.isActive { manager.sync.requestNext(automatic: true) } else { manager.next() }
            }
        }
        player.replaceCurrentItem(with: media)
        // Somebody may have gone somewhere else in it since it was asked for.
        await player.seek(to: CMTime(seconds: willBePaused == nil ? start : position, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        guard mine == generation else { return false }
        // Somebody may have paused it in the meantime.
        let plays = willBePaused.map { !$0 } ?? playing
        willBePaused = nil
        if plays { play() } else { player.pause() }
        return true
    }

    /// What was asked for can't be played, so what was on before ends here too.
    func halt() {
        guard isActive else { return }
        generation += 1
        preparedItem = nil
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = nil
        // Without anything to play the player is at zero, and that's not where it was.
        if willBePaused == nil { willBePaused = true }
        player.pause()
        player.replaceCurrentItem(with: nil)
    }

    private func routeChanged() {
        guard let manager else { return }
        if player.isExternalPlaybackActive, !isActive, manager.isActive {
            let start = manager.handOver()
            manager.player?.pause()
            isActive = true
            position = start
            if timeObserver == nil {
                timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 2), queue: .main) { [weak self] time in
                    MainActor.assumeIsolated { if let self, time.isNumeric, self.willBePaused == nil { self.position = time.seconds } }
                }
            }
            seek(to: start)
            play()
        } else if !player.isExternalPlaybackActive, isActive {
            let end = position, isChanging = willBePaused != nil, paused = isPaused
            isActive = false
            willBePaused = nil
            generation += 1
            player.pause()
            // Whoever sees that it can't be played tries again themselves.
            guard manager.error == nil else { return }
            // Something else may have come on since, and the player here never opened that.
            guard !isChanging, manager.openedID == manager.item?.id else {
                preparedItem = nil
                let source = manager.source?.id
                Task { await manager.load(manager.index, position: end, source: source, audio: source == nil ? nil : manager.audioIndex, subtitle: source == nil ? nil : manager.subtitleIndex, paused: paused) }
                return
            }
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

    func play() {
        guard willBePaused == nil else { return willBePaused = false }
        player.play()
        // The player only says so a moment later, and until then this would count as paused.
        statusChanged()
    }
    func pause() {
        if willBePaused != nil { willBePaused = true }
        player.pause()
    }
    func setSpeed(_ speed: Double) { player.defaultRate = Float(speed); if !isStopped { player.rate = Float(speed) } }
    func setVolume(_ volume: Double) { player.volume = Float(volume) }
    func setMuted(_ muted: Bool) { player.isMuted = muted }

    func seek(to time: Double) {
        position = time
        player.seek(to: CMTime(seconds: time, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func stop() {
        isActive = false
        willBePaused = nil
        generation += 1
        preparedItem = nil
        player.replaceCurrentItem(with: nil)
    }
}
