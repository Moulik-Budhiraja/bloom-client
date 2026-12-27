import Foundation

/// What the keys do while a video is on, for a Mac and for an iPad with a keyboard.
@MainActor
final class PlayerKeys {
    enum Key { case space, enter, left, right, up, down, letter(String) }
    private let model: AppModel
    private let controls: PlayerControls
    private var lastSubtitle: Int?

    init(_ model: AppModel, _ controls: PlayerControls) { self.model = model; self.controls = controls }

    /// Whether the key meant anything.
    func press(_ key: Key, shift: Bool = false) -> Bool {
        let playback = model.playback, forward = Double(model.preferences.skipForward), back = Double(model.preferences.skipBack)
        // With a question on screen, Return and Space answer it and the playback keys wait.
        if playback.asksStillWatching || playback.error != nil {
            switch key {
            case .space, .enter: if playback.asksStillWatching { playback.keepWatching() } else { playback.tryAgain() }
            case .letter("f"): Platform.toggleFullScreen()
            default: break
            }
            return true
        }
        switch key {
        case .space, .letter("k"): playback.togglePlay(); controls.wake()
        case .enter: if playback.showsUpNext { playback.next() } else if playback.currentSegment != nil { playback.skipSegment() } else { Platform.toggleFullScreen() }
        case .left: skip(-(shift ? 60 : back))
        case .right: skip(shift ? 60 : forward)
        case .up: playback.setVolume(playback.volume + 5); controls.flash("Volume \(Int(playback.volume))%")
        case .down: playback.setVolume(playback.volume - 5); controls.flash("Volume \(Int(playback.volume))%")
        case let .letter(letter):
            switch letter {
            case "j": skip(-10)
            case "l": skip(10)
            case "f": Platform.toggleFullScreen()
            case "m": playback.setMuted(!playback.isMuted); controls.flash(playback.isMuted ? "Muted" : "Sound on")
            case "n": playback.next()
            case "p": playback.goPrevious()
            case "s": if playback.currentSegment != nil { playback.skipSegment() }
            case "c": toggleSubtitles()
            case "-", "_": resizeSubtitles(-10)
            case "=", "+": resizeSubtitles(10)
            case "i": controls.showsStats.toggle()
            case "a": let all = VideoFit.allCases; playback.fit = all[(all.firstIndex(of: playback.fit)! + 1) % all.count]; playback.applyFit(); controls.flash(playback.fit.title)
            case ".", ">": if shift { speed(0.25) } else { playback.stepFrame(forward: true) }
            case ",", "<": if shift { speed(-0.25) } else { playback.stepFrame(forward: false) }
            case "]": playback.nextChapter()
            case "[": playback.previousChapter()
            case let key where key.count == 1 && key.first!.isNumber && !playback.isLive: playback.seek(to: playback.duration * Double(key)! / 10); controls.wake()
            default: return false
            }
        }
        return true
    }

    func skip(_ seconds: Double) {
        guard !model.playback.isLive else { return }
        model.playback.skip(seconds)
        controls.flash("\(seconds > 0 ? "+" : "−")\(Int(abs(seconds))) s")
    }

    private func resizeSubtitles(_ change: Double) { model.preferences.settings.resizeSubtitles(by: change); controls.flash("Subtitles \(Int(model.preferences.subtitleSize))%") }

    private func speed(_ change: Double) { guard !model.playback.sync.isShared else { return }; model.playback.setSpeed(model.playback.speed + change); controls.flash("\(model.playback.speed.formatted())×") }

    private func toggleSubtitles() {
        let playback = model.playback
        if playback.subtitleIndex != nil { lastSubtitle = playback.subtitleIndex; playback.selectSubtitle(nil); controls.flash("Subtitles off") }
        else if let stream = playback.source?.subtitles.first(where: { $0.index == lastSubtitle }) ?? playback.source?.subtitles.first { playback.selectSubtitle(stream.index); controls.flash(stream.menuTitle) }
    }
}
