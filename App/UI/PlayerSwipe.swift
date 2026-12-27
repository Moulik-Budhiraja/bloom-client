import Foundation

/// A downward swipe from the middle closes the player on release. The sides
/// still adjust brightness and volume, even on a narrow phone.
struct PlayerSwipe {
    static func inMiddle(_ start: CGPoint, of size: CGSize) -> Bool {
        abs(start.x - size.width / 2) <= size.width / 4 && abs(start.y - size.height / 2) <= size.height * 0.3
    }

    private var furthest: CGFloat = 0
    private var cancelled = false

    mutating func move(_ distance: CGPoint) {
        if distance.y < furthest - 10 || (hypot(distance.x, distance.y) >= 10 && distance.y < abs(distance.x)) { cancelled = true }
        furthest = max(furthest, distance.y)
    }

    mutating func closes(_ distance: CGPoint, velocity: CGFloat, height: CGFloat) -> Bool {
        move(distance)
        let far = distance.y >= min(96, max(52, height * 0.12))
        let flick = distance.y >= 36 && velocity >= 600
        return !cancelled && distance.y > 1.4 * abs(distance.x) && (far || flick)
    }
}
