import XCTest
@testable import Bloom

final class PlayerGestureTests: XCTestCase {
    func testOnlyTheMiddleCanCloseThePlayer() {
        for size in [CGSize(width: 390, height: 844), CGSize(width: 844, height: 390), CGSize(width: 1024, height: 1366)] {
            func middle(_ x: CGFloat, _ y: CGFloat) -> Bool {
                PlayerSwipe.inMiddle(CGPoint(x: size.width * x, y: size.height * y), of: size)
            }
            XCTAssertTrue(middle(0.5, 0.5))
            XCTAssertTrue(middle(0.25, 0.21))
            XCTAssertTrue(middle(0.75, 0.79))
            XCTAssertFalse(middle(0.24, 0.5))
            XCTAssertFalse(middle(0.76, 0.5))
            XCTAssertFalse(middle(0.5, 0.19))
            XCTAssertFalse(middle(0.5, 0.81))
        }
    }

    func testASlowSwipeNeedsRoomButAFlickCanBeShorter() {
        func closes(_ drop: CGFloat, height: CGFloat = 844, speed: CGFloat = 0) -> Bool {
            var swipe = PlayerSwipe()
            return swipe.closes(CGPoint(x: 0, y: drop), velocity: speed, height: height)
        }
        XCTAssertFalse(closes(51, height: 390))
        XCTAssertTrue(closes(52, height: 390))
        XCTAssertFalse(closes(71, height: 600))
        XCTAssertTrue(closes(72, height: 600))
        XCTAssertFalse(closes(95, height: 1366))
        XCTAssertTrue(closes(96, height: 1366))
        XCTAssertFalse(closes(0))
        XCTAssertFalse(closes(35, speed: 1200))
        XCTAssertFalse(closes(36, speed: 599))
        XCTAssertTrue(closes(36, speed: 600))
    }

    func testScrubbingGoingUpAndChangingYourMindNeverCloseThePlayer() {
        func closes(_ start: CGPoint, _ end: CGPoint = CGPoint(x: 0, y: 120)) -> Bool {
            var swipe = PlayerSwipe()
            swipe.move(start)
            return swipe.closes(end, velocity: 0, height: 844)
        }
        XCTAssertFalse(closes(CGPoint(x: 20, y: 12)))
        XCTAssertFalse(closes(CGPoint(x: 0, y: -20)))
        XCTAssertFalse(closes(.zero, CGPoint(x: 90, y: 120)))
        XCTAssertTrue(closes(.zero, CGPoint(x: -50, y: 120)))
        XCTAssertFalse(closes(CGPoint(x: 0, y: 131)))
        XCTAssertTrue(closes(CGPoint(x: 0, y: 130)))

        var swipe = PlayerSwipe()
        swipe.move(CGPoint(x: 0, y: 100))
        swipe.move(CGPoint(x: 0, y: 80))
        XCTAssertFalse(swipe.closes(CGPoint(x: 0, y: 150), velocity: 850, height: 844))
    }
}
