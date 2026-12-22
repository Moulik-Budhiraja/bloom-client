import AVFoundation
import Foundation
import ObjectiveC

/// mpv sends Dolby audio through an `AVPlayer`, and asks the item for its time
/// before handing over each piece of audio. An item that is still opening can't
/// answer until it has that audio, so on about half of all seeks the two wait for
/// each other: ten seconds of nothing, sometimes for good.
///
/// An item that isn't ready is always at zero, so on mpv's own audio queue this
/// says so without asking. Every other use of `AVPlayerItem` is left alone.
enum MPVCompressedAudioFix {
    static let install: Void = {
        let selector = #selector(AVPlayerItem.currentTime)
        guard let method = class_getInstanceMethod(AVPlayerItem.self, selector) else { return }

        typealias Original = @convention(c) (AVPlayerItem, Selector) -> CMTime
        let original = unsafeBitCast(method_getImplementation(method), to: Original.self)

        let replacement: @convention(block) (AVPlayerItem) -> CMTime = { item in
            if isAudioQueue(), item.status != .readyToPlay { return .zero }
            return original(item, selector)
        }
        method_setImplementation(method, imp_implementationWithBlock(replacement))
    }()

    private static func isAudioQueue() -> Bool {
        strcmp(__dispatch_queue_get_label(nil), "avfoundation event") == 0
    }
}
