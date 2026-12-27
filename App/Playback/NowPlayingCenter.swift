import MediaPlayer
import SwiftUI

/// Control Center, media keys and headphone buttons.
@MainActor
final class NowPlayingCenter {
    private unowned let manager: PlaybackManager
    private var artworkTask: Task<Void, Never>?

    init(_ manager: PlaybackManager) {
        self.manager = manager
        let center = MPRemoteCommandCenter.shared()
        func handle(_ command: MPRemoteCommand, _ action: @escaping @MainActor (PlaybackManager, MPRemoteCommandEvent) -> Void) {
            command.addTarget { [weak manager] event in
                MainActor.assumeIsolated {
                    guard let manager, manager.isActive else { return .noActionableNowPlayingItem }
                    action(manager, event)
                    return .success
                }
            }
        }
        handle(center.playCommand) { manager, _ in manager.resume() }
        handle(center.pauseCommand) { manager, _ in manager.pause() }
        handle(center.togglePlayPauseCommand) { manager, _ in manager.togglePlay() }
        handle(center.nextTrackCommand) { manager, _ in manager.next() }
        handle(center.previousTrackCommand) { manager, _ in manager.previous() }
        handle(center.stopCommand) { manager, _ in manager.stop() }
        handle(center.changePlaybackPositionCommand) { manager, event in
            if let event = event as? MPChangePlaybackPositionCommandEvent { manager.seek(to: event.positionTime) }
        }
        handle(center.skipForwardCommand) { manager, _ in manager.skip(Double(manager.preferences.skipForward)) }
        handle(center.skipBackwardCommand) { manager, _ in manager.skip(-Double(manager.preferences.skipBack)) }
        handle(center.changePlaybackRateCommand) { manager, event in
            if let event = event as? MPChangePlaybackRateCommandEvent { manager.setSpeed(Double(event.playbackRate)) }
        }
    }

    func itemChanged() {
        guard let item = manager.item else { return clear() }
        let center = MPRemoteCommandCenter.shared()
        // Control Center shows either track or skip buttons, so give videos skip buttons.
        center.skipForwardCommand.isEnabled = !item.isAudio
        center.skipBackwardCommand.isEnabled = !item.isAudio
        center.skipForwardCommand.preferredIntervals = [manager.preferences.skipForward as NSNumber]
        center.skipBackwardCommand.preferredIntervals = [manager.preferences.skipBack as NSNumber]
        center.nextTrackCommand.isEnabled = manager.hasNext
        center.previousTrackCommand.isEnabled = item.isAudio || manager.hasPrevious

        var info: [String: Any] = [
            MPMediaItemPropertyTitle: item.title,
            MPNowPlayingInfoPropertyMediaType: (item.isAudio ? MPNowPlayingInfoMediaType.audio : .video).rawValue,
            MPNowPlayingInfoPropertyIsLiveStream: manager.isLive,
        ]
        info[MPMediaItemPropertyArtist] = item.isAudio ? item.artistLine : item.subtitle
        info[MPMediaItemPropertyAlbumTitle] = item.album ?? item.seriesName
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        stateChanged()

        artworkTask?.cancel()
        guard let url = manager.cover(of: item, width: 600) else { return }
        artworkTask = Task { [weak self] in
            guard let image = await ImageLoader.shared.image(url), !Task.isCancelled, self?.manager.item?.id == item.id else { return }
            MPNowPlayingInfoCenter.default().nowPlayingInfo?[MPMediaItemPropertyArtwork] = Self.artwork(image)
        }
    }

    /// MediaPlayer calls the handler on its own queue, so the closure can't belong to the main actor.
    nonisolated private static func artwork(_ image: CGImage) -> MPMediaItemArtwork {
        let size = CGSize(width: image.width, height: image.height)
        return MPMediaItemArtwork(boundsSize: size) { _ in
            #if os(macOS)
            NSImage(cgImage: image, size: size)
            #else
            UIImage(cgImage: image)
            #endif
        }
    }

    func stateChanged() {
        guard manager.isActive else { return }
        let center = MPNowPlayingInfoCenter.default()
        center.nowPlayingInfo?[MPMediaItemPropertyPlaybackDuration] = manager.duration
        center.nowPlayingInfo?[MPNowPlayingInfoPropertyElapsedPlaybackTime] = manager.position
        center.nowPlayingInfo?[MPNowPlayingInfoPropertyPlaybackRate] = manager.isPaused ? 0 : manager.effectiveSpeed
        center.playbackState = manager.isPaused ? .paused : .playing
    }

    func clear() {
        artworkTask?.cancel()
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        MPNowPlayingInfoCenter.default().playbackState = .stopped
    }
}
