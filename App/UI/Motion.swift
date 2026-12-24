import SwiftUI

/// How things come and go. What arrives late fades in instead of cutting in, and every fade starts at once so that nothing has to be waited for.
enum Motion {
    static let seconds = 0.24
    static let arrive = Animation.easeOut(duration: seconds)
    /// From one page to another.
    static let turning = 0.2
    static let turn = Animation.easeOut(duration: turning)
}

#if os(iOS)
extension CALayer {
    /// Fades from what the layer shows now to whatever it's given next.
    func fadeOver(_ seconds: Double = Motion.seconds) {
        let fade = CATransition()
        fade.type = .fade
        fade.duration = seconds
        fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
        add(fade, forKey: "arriving")
    }
}
#endif

extension AnyTransition {
    /// For what lies under its replacement. It stays whole until the other has faded in: two halves of a fade would let the dark page shine through.
    static func held(_ seconds: Double) -> AnyTransition { .asymmetric(insertion: .opacity, removal: .opacity.animation(.linear(duration: 0.01).delay(seconds))) }
}
