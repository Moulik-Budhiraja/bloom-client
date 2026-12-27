import SwiftUI
import UIKit

/// The ways something can be pulled off the screen, and what tells such a pull from everything else a finger does.
enum Pull {
    /// Back to the page before.
    case right
    /// Away from what it covers.
    case down

    enum Answer { case undecided, yes, no }

    /// How close to the left edge a finger lands when it can only mean to go back.
    static let edge: CGFloat = 28
    /// How far a finger goes before a list starts to scroll with it. Everything is decided by then.
    static let reach: CGFloat = 10

    /// How far something has moved this way.
    func along(_ moved: CGPoint) -> CGFloat { self == .right ? moved.x : moved.y }
    private func across(_ moved: CGPoint) -> CGFloat { abs(self == .right ? moved.y : moved.x) }

    /// What a finger that has moved this far is up to. A thumb that scrolls draws a curve, so a pull has to be a good deal straighter than halfway between the two.
    /// Whatever is clearly something else is let go of long before a list would start to scroll, so that no list ever waits for this.
    func answer(_ moved: CGPoint, isFromEdge: Bool = false) -> Answer {
        let along = along(moved), across = across(moved), reach = hypot(along, across)
        if reach >= 4, along < across { return .no }
        guard reach >= Self.reach else { return .undecided }
        return isMeant(moved, isFromEdge: isFromEdge) ? .yes : .no
    }

    func isMeant(_ moved: CGPoint, isFromEdge: Bool = false) -> Bool { along(moved) > across(moved) * (self == .right && isFromEdge ? 1 : 1.4) }

    /// Whether what was pulled goes, or comes back. A finger that starts further in has less way to go, and what counts is where the pull was heading.
    func leaves(moved: CGFloat, velocity: CGFloat, start: CGFloat, length: CGFloat) -> Bool {
        let heading = moved + velocity * 0.2
        switch self {
        case .right: return heading > min(length * 0.45, max(110, (length - start) * 0.7))
        case .down: return heading > min(260, length * 0.3)
        }
    }
}

/// Follows a finger that pulls something away. It gives up as soon as the finger does anything else.
final class PullRecognizer: UIPanGestureRecognizer, UIGestureRecognizerDelegate {
    /// The ways that lead anywhere at the moment.
    var ways: [Pull] = [.right]
    /// Asked when a finger lands and again when it starts to pull.
    var mayPull: () -> Bool = { true }
    /// Whether it comes before everything else on the same view. SwiftUI has a single gesture for a whole view, and nothing says which of the two notices a finger first.
    var goesFirst = false
    /// Whether it follows two fingers on a trackpad, which move things without touching them.
    private let isTrackpad: Bool
    /// Whether those have gone far enough to show that they pull.
    private var isClear = false
    private(set) var way = Pull.right
    /// Where the finger landed.
    private(set) var start = CGPoint.zero
    /// The ways that nothing under the finger wants for itself.
    private var free: [Pull] = []
    private var isFromEdge = false
    private var finger: UITouch?
    private var travelled = CGPoint.zero
    private var lastMoved: TimeInterval = 0
    /// Whether the finger was still when it let go.
    private var hasRested = false

    init(isTrackpad: Bool = false) {
        self.isTrackpad = isTrackpad
        super.init(target: nil, action: nil)
        maximumNumberOfTouches = 1
        delegate = self
        if isTrackpad { allowedScrollTypesMask = .continuous }
    }

    // MARK: What it may have

    func gestureRecognizer(_: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if isTrackpad { return false }
        // A second finger is let in only so that this can give up. A page can't be zoomed, so once that's being pulled another finger changes nothing.
        if [.began, .changed].contains(state) { return goesFirst }
        if finger != nil { return state == .possible }
        guard state == .possible, mayPull() else { return false }
        let place = touch.location(in: view)
        // A web page's views aren't the app's own, and the touch doesn't always say which one it's on.
        land(place, on: touch.view ?? view?.hitTest(place, with: nil))
        return !free.isEmpty
    }

    private func land(_ place: CGPoint, on touched: UIView?) {
        start = place
        isFromEdge = place.x < Pull.edge
        free = ways.filter { $0 == .right && isFromEdge || Self.isFree(touched, $0, in: view) }
    }

    /// Whether a pull that starts on a view is left over: a row that isn't at its start scrolls, and a list that isn't at its top does.
    static func isFree(_ touched: UIView?, _ way: Pull, in page: UIView?) -> Bool {
        var next = touched
        while let view = next, view !== page {
            if let scroll = view as? UIScrollView, scroll.isScrollEnabled {
                let before = way == .right ? scroll.contentOffset.x + scroll.adjustedContentInset.left : scroll.contentOffset.y + scroll.adjustedContentInset.top
                if before > 1 { return false }
            }
            // The cursor is moved in a field that's being typed in.
            if view is UITextField || view is UITextView, view.isFirstResponder { return false }
            // A row that shows its buttons is put back, and where it was there's nothing but the list under the finger.
            if let list = view as? UICollectionView, list.visibleCells.contains(where: { $0.configurationState.isSwiped }) { return false }
            next = view.superview
        }
        return true
    }

    // MARK: Deciding

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        // Two fingers pinch. And a list must never wait for a thumb that only rests on the screen while another finger scrolls.
        // What's being pulled already comes back, because the second finger is there to zoom.
        guard state == .possible, finger == nil, touches.count == 1 else { return state = state == .possible ? .failed : .cancelled }
        finger = touches.first
        super.touchesBegan(touches, with: event)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        follow()
        lastMoved = event.timestamp
        if state == .possible {
            if free.allSatisfy({ $0.answer(travelled, isFromEdge: isFromEdge) == .no }) { return state = .failed }
        }
        super.touchesMoved(touches, with: event)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        follow()
        hasRested = event.timestamp - lastMoved > 0.1
        super.touchesEnded(touches, with: event)
    }

    private func follow() {
        guard let finger else { return }
        let place = finger.location(in: view)
        travelled = CGPoint(x: place.x - start.x, y: place.y - start.y)
    }

    override func reset() {
        super.reset()
        finger = nil
        travelled = .zero
        isClear = false
        hasRested = false
    }

    func gestureRecognizerShouldBegin(_: UIGestureRecognizer) -> Bool {
        guard mayPull() else { return false }
        // Two fingers on a trackpad haven't landed on anything.
        if finger == nil { let place = location(in: view); land(place, on: view?.hitTest(place, with: nil)); travelled = translation(in: view) }
        if isTrackpad { return !free.isEmpty }
        guard let way = free.first(where: { $0.isMeant(travelled, isFromEdge: isFromEdge) }) else { return false }
        self.way = way
        return true
    }

    /// What's next for whoever follows this. A trackpad's scroll begins before anything says where it's going, so until that's clear the lists have it and nothing is pulled.
    func step() -> UIGestureRecognizer.State? {
        guard isTrackpad, !isClear else { return state }
        guard [.began, .changed].contains(state) else { return nil }
        travelled = translation(in: view)
        guard mayPull(), let way = free.first(where: { $0.answer(travelled, isFromEdge: isFromEdge) == .yes }) else {
            // A scroll that turns to the right later on is still a scroll.
            free.removeAll { $0.answer(travelled, isFromEdge: isFromEdge) == .no }
            return nil
        }
        self.way = way
        isClear = true
        stopLists()
        return .began
    }

    /// A row at its start has begun to bounce by then.
    private func stopLists() {
        var next = view?.hitTest(start, with: nil)
        while let one = next, one !== view {
            if let pan = (one as? UIScrollView)?.panGestureRecognizer, [.began, .changed].contains(pan.state) {
                pan.isEnabled = false
                pan.isEnabled = true
            }
            next = one.superview
        }
    }

    /// Lists wait for this to give up, which it does before they'd start to scroll. Otherwise the two would race for a finger that goes sideways.
    func gestureRecognizer(_: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool { !isTrackpad && other is UIPanGestureRecognizer }

    func gestureRecognizer(_: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith _: UIGestureRecognizer) -> Bool { isTrackpad }

    override func canBePrevented(by other: UIGestureRecognizer) -> Bool { !(goesFirst && other.view === view) && super.canBePrevented(by: other) }

    /// Takes the finger away from everything else that already follows it on the same view, so that a button isn't pressed when it's let go of.
    func takeOver() {
        for other in view?.gestureRecognizers ?? [] where other !== self && [.began, .changed].contains(other.state) {
            other.isEnabled = false
            other.isEnabled = true
        }
    }

    // MARK: How far it has got

    var moved: CGFloat { max(0, way.along(translation(in: view))) }
    /// UIKit goes on saying how fast a finger was, however long it has been still.
    var speed: CGFloat { hasRested ? 0 : way.along(velocity(in: view)) }
    /// Goes by the whole way of the finger. When the app was busy, a quick swipe can arrive in one piece, before the page has moved at all.
    func leaves(of length: CGFloat) -> Bool { way.leaves(moved: finger == nil ? moved : way.along(travelled), velocity: speed, start: way.along(start), length: length) }
}
