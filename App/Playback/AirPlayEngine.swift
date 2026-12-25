import AVFoundation
import Observation

/// Plays through AVPlayer while an AirPlay receiver is showing the video, because mpv can't send video to one.
@MainActor @Observable
final class AirPlayEngine {
    private(set) var isActive = false
    private(set) var isPaused = false
    private(set) var isBuffering = false
    private(set) var position = 0.0
    let player = AVPlayer()

    @ObservationIgnored weak var manager: PlaybackManager?
    @ObservationIgnored private var observers: [NSKeyValueObservation] = []
    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var endObserver: NSObjectProtocol?
    @ObservationIgnored private var preparedItem: String?
    @ObservationIgnored private var openItem: String?
    /// The player has what was last asked for. Until then the item before plays on, and its place doesn't count.
    var isOpen: Bool { openItem != nil && openItem == preparedItem }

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
            await open(item, at: manager.position, playing: true)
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
        Task { await open(item, at: manager.position, playing: false) }
    }

    func load(item: Item, at start: Double) async {
        preparedItem = item.id
        openItem = nil
        position = start
        await open(item, at: start, playing: true)
    }

    private func open(_ item: Item, at start: Double, playing: Bool) async {
        guard let manager, let client = manager.client else { return }
        guard let info = try? await manager.playbackInfo(client, item: item, source: manager.source?.id, start: start,
                                                         audio: manager.audioIndex, subtitle: manager.subtitleIndex, profile: .airPlay(bitrate: 0, startsClockAgain: !client.isModern)),
              let source = info.mediaSources?.first else { return }
        let url: URL
        if source.supportsDirectPlay == true {
            url = client.url("/\(item.isAudio ? "Audio" : "Videos")/\(item.id)/stream.\(source.container?.split(separator: ",").first ?? "mp4")",
                             ["static": "true", "mediaSourceId": source.id, "ApiKey": client.token])
        } else if let path = source.transcodingUrl, let resolved = client.resolve(path) {
            url = resolved
        } else { return }
        let media = AVPlayerItem(url: url)
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: media, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isActive, let manager = self.manager else { return }
                if manager.sync.isActive { manager.sync.requestNext(automatic: true) } else { manager.next() }
            }
        }
        player.replaceCurrentItem(with: media)
        await player.seek(to: CMTime(seconds: start, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        openItem = item.id
        if isOpen { position = start }
        if playing { play() } else { player.pause() }
    }

    private func routeChanged() {
        guard let manager else { return }
        if player.isExternalPlaybackActive, !isActive, manager.isActive {
            let start = manager.position
            manager.player?.pause()
            isActive = true
            position = start
            if timeObserver == nil {
                timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 2), queue: .main) { [weak self] time in
                    MainActor.assumeIsolated { if let self, time.isNumeric, self.isOpen { self.position = time.seconds } }
                }
            }
            seek(to: start)
            play()
        } else if !player.isExternalPlaybackActive, isActive {
            let end = position, paused = isPaused
            isActive = false
            player.pause()
            // Something else may have come on since, and the player here never opened that.
            guard manager.openedID == manager.item?.id else {
                Task { await manager.load(manager.index, position: end, source: manager.source?.id, audio: manager.audioIndex, subtitle: manager.subtitleIndex, paused: paused) }
                return
            }
            manager.applySeek(end)
            if !paused { manager.player?.play() }
        }
    }

    private func statusChanged() {
        let pauses = player.timeControlStatus == .paused, buffers = player.timeControlStatus == .waitingToPlayAtSpecifiedRate
        guard pauses != isPaused || buffers != isBuffering else { return }
        isPaused = pauses
        isBuffering = buffers
        if isActive { manager?.report() }
    }

    func play() {
        player.play()
        // The player only says so a moment later, and until then this would count as paused.
        statusChanged()
    }
    func pause() { player.pause() }
    func setSpeed(_ speed: Double) { player.defaultRate = Float(speed); if !isPaused { player.rate = Float(speed) } }
    func setVolume(_ volume: Double) { player.volume = Float(volume) }
    func setMuted(_ muted: Bool) { player.isMuted = muted }

    func seek(to time: Double) {
        position = time
        player.seek(to: CMTime(seconds: time, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func stop() {
        isActive = false
        preparedItem = nil
        player.replaceCurrentItem(with: nil)
    }
}
