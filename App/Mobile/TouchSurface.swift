import MediaPlayer
import SwiftUI

/// Everything a finger can do to the picture:
/// a tap shows the controls, two taps on a side skip and more taps add to it, holding plays faster, pinching fills or fits the screen,
/// sliding across looks through the video, swiping down in the middle closes it, and sliding up and down at the sides changes brightness and volume.
struct TouchSurface: UIViewRepresentable {
    let model: AppModel
    let controls: PlayerControls

    func makeCoordinator() -> Coordinator { Coordinator(model, controls) }

    func makeUIView(context: Context) -> Surface {
        let view = Surface(), coordinator = context.coordinator
        view.keys = PlayerKeys(model, controls)
        view.close = { [model, controls] in if controls.tray != nil { controls.close() } else { model.closePlayer() } }
        // The system's own volume slider is the only way to change the volume, and having it on screen keeps the system's display of it away.
        coordinator.volume.frame = CGRect(x: -400, y: -400, width: 100, height: 40)
        view.addSubview(coordinator.volume)
        for gesture in [UITapGestureRecognizer(target: coordinator, action: #selector(Coordinator.tapped)), PlayerPan(target: coordinator, action: #selector(Coordinator.slid)),
                        UILongPressGestureRecognizer(target: coordinator, action: #selector(Coordinator.held)), UIPinchGestureRecognizer(target: coordinator, action: #selector(Coordinator.pinched))] {
            if let pan = gesture as? UIPanGestureRecognizer { pan.maximumNumberOfTouches = 1 }
            view.addGestureRecognizer(gesture)
        }
        view.isAccessibilityElement = true
        view.accessibilityLabel = "Video"
        view.accessibilityHint = "Shows or hides the controls"
        return view
    }

    func updateUIView(_: Surface, context _: Context) {}

    /// Takes the keys of a keyboard while the video is on.
    final class Surface: UIView {
        var keys: PlayerKeys?
        var close: (() -> Void)?
        override var canBecomeFirstResponder: Bool { true }
        override func didMoveToWindow() { super.didMoveToWindow(); if window != nil { becomeFirstResponder() } }
        override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
            for press in presses {
                guard let key = press.key, key.modifierFlags.isSubset(of: [.shift, .alphaShift, .numericPad]) else { continue }
                let shift = key.modifierFlags.contains(.shift)
                let done: Bool
                switch key.keyCode {
                case .keyboardEscape: close?(); done = true
                case .keyboardSpacebar: done = keys?.press(.space) == true
                case .keyboardReturnOrEnter: done = keys?.press(.enter) == true
                case .keyboardLeftArrow: done = keys?.press(.left, shift: shift) == true
                case .keyboardRightArrow: done = keys?.press(.right, shift: shift) == true
                case .keyboardUpArrow: done = keys?.press(.up) == true
                case .keyboardDownArrow: done = keys?.press(.down) == true
                default: done = keys?.press(.letter(key.charactersIgnoringModifiers.lowercased()), shift: shift) == true
                }
                if done { return }
            }
            super.pressesBegan(presses, with: event)
        }
    }

    @MainActor final class Coordinator: NSObject {
        let volume = MPVolumeView()
        private let model: AppModel
        private let controls: PlayerControls
        private var playback: PlaybackManager { model.playback }
        private enum Slide { case time(Double), brightness(CGFloat), volume(Float), close }
        private var slide: Slide?
        private var lastTap: (side: HorizontalEdge?, date: Date)?
        private var toggleTask: Task<Void, Never>?
        private var skipped = 0.0
        /// Whether the controls were there before the first of two taps.
        private var wasVisible = false
        private var heldSpeed: Double?
        /// How many seconds a point stands for while sliding.
        private var grain = 1.0

        init(_ model: AppModel, _ controls: PlayerControls) { self.model = model; self.controls = controls }

        private var isAsking: Bool { playback.error != nil || playback.asksStillWatching }

        @objc func tapped(_ gesture: UITapGestureRecognizer) {
            guard !isAsking, let view = gesture.view else { return }
            if controls.isLocked { return controls.flash("Hold to unlock") }
            if controls.tray != nil { return controls.close() }
            let x = gesture.location(in: view).x - view.bounds.midX
            let side: HorizontalEdge? = abs(x) < 50 || playback.isLive ? nil : x < 0 ? .leading : .trailing
            let isAgain = lastTap.map { $0.side == side && Date().timeIntervalSince($0.date) < (skipped == 0 ? 0.3 : 0.75) } ?? false
            lastTap = (side, .now)
            toggleTask?.cancel()
            if let side, isAgain {
                if skipped == 0, !wasVisible { controls.hide() }
                return skip(side)
            }
            skipped = 0
            wasVisible = controls.isVisible
            // The controls show at once. Hiding them waits, because a second tap may still follow.
            guard side != nil, wasVisible else { return toggle() }
            toggleTask = Task {
                try? await Task.sleep(for: .milliseconds(240))
                if !Task.isCancelled { toggle() }
            }
        }

        private func toggle() { if controls.isVisible { controls.hide() } else { controls.wake() } }

        private func skip(_ side: HorizontalEdge) {
            let step = side == .leading ? -Double(model.preferences.skipBack) : Double(model.preferences.skipForward)
            skipped += step
            playback.skip(step)
            controls.flash("\(skipped < 0 ? "−" : "+")\(Int(abs(skipped))) s", side: side)
        }

        @objc func held(_ gesture: UILongPressGestureRecognizer) {
            switch gesture.state {
            case .began:
                if controls.isLocked { controls.isLocked = false; UIImpactFeedbackGenerator(style: .medium).impactOccurred(); return controls.wake() }
                guard !isAsking, controls.tray == nil, !playback.isPaused, !playback.isLive, !playback.sync.isShared, playback.speed < model.preferences.holdSpeed else { return }
                heldSpeed = playback.speed
                playback.setSpeed(model.preferences.holdSpeed)
                controls.hide()
                controls.flash("\(model.preferences.holdSpeed.formatted())×")
            case .ended, .cancelled, .failed:
                if let heldSpeed { playback.setSpeed(heldSpeed) }
                heldSpeed = nil
            default: break
            }
        }

        @objc func pinched(_ gesture: UIPinchGestureRecognizer) {
            guard gesture.state == .ended, !controls.isLocked, abs(gesture.scale - 1) > 0.12 else { return }
            playback.fit = gesture.scale > 1 ? .fill : .fit
            playback.applyFit()
            controls.flash(playback.fit.title)
        }

        @objc func slid(_ gesture: PlayerPan) {
            guard let view = gesture.view, !controls.isLocked, !isAsking, controls.tray == nil else {
                if case .time = slide { controls.isScrubbing = false; controls.slideTime = nil }
                slide = nil
                return
            }
            let moved = gesture.translation(in: view), size = view.bounds.size
            let closes = gesture.closes(height: size.height)
            switch gesture.state {
            case .began:
                let point = gesture.location(in: view), velocity = gesture.velocity(in: view)
                let start = CGPoint(x: point.x - moved.x, y: point.y - moved.y)
                // The edges belong to the system.
                guard start.y > 30, start.y < size.height - 30 else { return slide = nil }
                if abs(velocity.x) > abs(velocity.y) { slide = playback.isLive ? nil : .time(playback.position); if slide != nil { controls.isScrubbing = true } }
                else if velocity.y > 0, PlayerSwipe.inMiddle(start, of: size), !controls.isScrubbing { slide = .close }
                else if !model.preferences.slidesLevels { slide = nil }
                else if start.x < size.width / 2 { slide = .brightness(view.window?.screen.brightness ?? 0.5) }
                else { slide = .volume(slider?.value ?? 0.5) }
            case .changed:
                switch slide {
                case let .time(start):
                    // Ten minutes from edge to edge, so that a scene can be found by hand. The line below covers the rest.
                    let time = min(playback.duration, max(0, start + moved.x / size.width * min(600, playback.duration)))
                    controls.slideTime = time
                    grain = min(600, playback.duration) / max(1, size.width)
                    playback.look(at: time, grain: grain)
                    if playback.previews == nil { playback.seek(to: time, exact: false) }
                case let .brightness(start):
                    let value = min(1, max(0, start - moved.y / 300))
                    view.window?.screen.brightness = value
                    controls.flash("Brightness \(Int(value * 100))%")
                case let .volume(start):
                    let value = min(1, max(0, start - Float(moved.y) / 300))
                    slider?.value = value
                    slider?.sendActions(for: .valueChanged)
                    controls.flash("Volume \(Int(value * 100))%")
                case .close, nil: break
                }
            case .ended, .cancelled, .failed:
                if case .close = slide, closes, !controls.isScrubbing {
                    toggleTask?.cancel()
                    model.closePlayer()
                }
                if case .time = slide {
                    let target = controls.slideTime, slack = Glide.slack(grain)
                    if let target { playback.seek(to: target, slack: slack) }
                    // After that, so that what's on its way to this place isn't given up.
                    playback.look(at: nil)
                    controls.isScrubbing = false
                    // Stay at the new place until the video gets there.
                    Task {
                        for _ in 0 ..< 20 where abs(playback.position - (target ?? 0)) > 1 + slack { try? await Task.sleep(for: .milliseconds(100)) }
                        if controls.slideTime == target { controls.slideTime = nil }
                    }
                }
                slide = nil
            default: break
            }
        }

        private var slider: UISlider? { volume.subviews.compactMap { $0 as? UISlider }.first }
    }
}

/// The picture and the button above it use the same thresholds. A cancelled
/// gesture, including one that became a pinch, never closes the player.
final class PlayerPan: UIPanGestureRecognizer {
    private var swipe = PlayerSwipe()

    func closes(height: CGFloat) -> Bool {
        if state == .began { swipe = PlayerSwipe() }
        let distance = translation(in: view)
        switch state {
        case .began, .changed: swipe.move(distance)
        case .ended: return swipe.closes(distance, velocity: velocity(in: view).y, height: height)
        default: break
        }
        return false
    }
}

/// Recognizing a pan cancels the button press, even when the finger turns
/// around or lifts before it has gone far enough to leave.
struct CenterButton: UIViewRepresentable {
    let model: AppModel
    let controls: PlayerControls
    let height: CGFloat
    @Binding var pressed: Bool

    func makeUIView(context _: Context) -> Button {
        let button = Button()
        button.addTarget(button, action: #selector(Button.tap), for: .primaryActionTriggered)
        let pan = PlayerPan(target: button, action: #selector(Button.slide))
        pan.maximumNumberOfTouches = 1
        button.addGestureRecognizer(pan)
        return button
    }

    func updateUIView(_ button: Button, context _: Context) {
        let playback = model.playback
        button.accessibilityLabel = playback.offersPlay ? "Play" : "Pause"
        button.isAccessibilityElement = !playback.isBuffering
        button.height = height
        button.highlight = { pressed = $0 }
        button.action = { close in
            guard playback.showsPlayer, !controls.isLocked, !controls.isScrubbing, controls.tray == nil,
                  playback.error == nil, !playback.asksStillWatching else { return }
            if close { model.closePlayer() }
            else if !playback.isBuffering { playback.togglePlay(); controls.wake() }
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView _: Button, context _: Context) -> CGSize? { proposal.replacingUnspecifiedDimensions() }

    final class Button: UIButton {
        var height: CGFloat = 0
        var action: ((Bool) -> Void)?
        var highlight: ((Bool) -> Void)?
        override var isHighlighted: Bool { didSet { highlight?(isHighlighted) } }

        @objc func tap() { action?(false) }
        @objc func slide(_ gesture: PlayerPan) { if gesture.closes(height: height) { action?(true) } }
    }
}
