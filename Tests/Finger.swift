#if os(iOS)
import UIKit
import XCTest
@testable import Bloom

/// Moves a pull the way a finger would, which UIKit only does for real touches. The pull is made to say what this says about where the finger is.
@MainActor final class Finger {
    private(set) var state = UIGestureRecognizer.State.possible
    private var moved = CGPoint.zero
    /// How fast it is, in points a second.
    var speed = CGPoint.zero
    private let pull: PullRecognizer
    /// Who follows the pull, and what it calls when there's something new.
    private let follower: NSObject, action: String

    init(on pull: PullRecognizer, _ follower: NSObject, _ action: String) {
        (self.pull, self.follower, self.action) = (pull, follower, action)
        let kind: AnyClass = objc_allocateClassPair(type(of: pull), "Finger" + UUID().uuidString, 0)!
        func answer(_ name: String, _ block: Any) {
            let name = NSSelectorFromString(name)
            class_addMethod(kind, name, imp_implementationWithBlock(block), method_getTypeEncoding(class_getInstanceMethod(PullRecognizer.self, name)!))
        }
        let isAt: @convention(block) (AnyObject) -> Int = { _ in self.state.rawValue }
        let becomes: @convention(block) (AnyObject, Int) -> Void = { _, new in self.state = .init(rawValue: new)! }
        let way: @convention(block) (AnyObject, UIView?) -> CGPoint = { _, _ in self.moved }
        let speed: @convention(block) (AnyObject, UIView?) -> CGPoint = { _, _ in self.speed }
        answer("state", isAt)
        answer("setState:", becomes)
        answer("translationInView:", way)
        answer("velocityInView:", speed)
        objc_registerClassPair(kind)
        object_setClass(pull, kind)
    }

    /// Goes all this way and lets go there.
    func pull(_ x: CGFloat, _ y: CGFloat, letsGo: Bool = true, file: StaticString = #filePath, line: UInt = #line) {
        moved = CGPoint(x: x, y: y)
        state = .possible
        XCTAssertTrue(pull.gestureRecognizerShouldBegin(pull), "It isn't followed", file: file, line: line)
        for next in [UIGestureRecognizer.State.began, .changed] {
            state = next
            follower.perform(NSSelectorFromString(action), with: pull)
        }
        if letsGo { letGo() }
    }

    func letGo() {
        state = .ended
        follower.perform(NSSelectorFromString(action), with: pull)
        state = .possible
    }

    /// Goes on to this place, and says what's next for whoever follows.
    func goes(_ x: CGFloat, _ y: CGFloat) -> UIGestureRecognizer.State? {
        moved = CGPoint(x: x, y: y)
        if state == .possible { _ = pull.gestureRecognizerShouldBegin(pull) }
        state = state == .possible ? .began : .changed
        return pull.step()
    }
}
#endif
