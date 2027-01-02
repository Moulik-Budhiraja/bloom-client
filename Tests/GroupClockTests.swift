import XCTest
@testable import Bloom

final class GroupClockTests: XCTestCase {
    func testASlowReplyDoesNotMovePlaybackOrInflateThePing() throws {
        var clock = GroupClock()
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        clock.observe(date.addingTimeInterval(-90), at: 10)
        XCTAssertEqual(clock.now(at: 11), date.addingTimeInterval(-89))
        // 20 ms there and back, with an extra 100 ms spent on the server.
        let ping = clock.measure(sent: 10, back: 10.12, received: date, replied: date.addingTimeInterval(0.1))
        XCTAssertEqual(ping, 10)
        XCTAssertEqual(clock.now(at: 11).timeIntervalSince(date), 0.99, accuracy: 0.00001)
        let late = date.addingTimeInterval(1.24)
        XCTAssertEqual(clock.measure(sent: 11, back: 11.3, received: late, replied: late), 10)
        clock.observe(date, at: 12)
        XCTAssertEqual(clock.now(at: 12).timeIntervalSince(date), 1.99, accuracy: 0.00001)
        XCTAssertNil(clock.measure(sent: 12, back: 15, received: date, replied: date))
        XCTAssertNil(clock.measure(sent: 15, back: 15.03, received: late, replied: date))
        // A suspended clock or changed server time invalidates even a fast sample.
        XCTAssertEqual(clock.measure(sent: 17, back: 17.08, received: date, replied: date), 40)
        XCTAssertEqual(clock.now(at: 17.04).timeIntervalSince(date), 0, accuracy: 0.00001)
    }

    func testCorrectionsSettleWithoutJumpingBackAndForth() {
        func correction(_ error: Double, _ rate: Double = 1, since: Double = 4) -> GroupClock.Correction {
            GroupClock.correction(error: error, rate: rate, sinceJump: since)
        }
        XCTAssertEqual(correction(0.03), .rate(1))
        XCTAssertEqual(correction(-0.04), .rate(0.975))
        XCTAssertEqual(correction(0.03, 1.05), .rate(1.025))
        XCTAssertEqual(correction(0.01, 1.025), .rate(1))
        XCTAssertEqual(correction(0.11), .rate(1.05))
        XCTAssertEqual(correction(-0.11), .rate(0.95))
        XCTAssertEqual(correction(0.3), .seek)
        XCTAssertEqual(correction(-0.3, since: 1), .rate(0.95))
    }

    func testDriftIgnoresRepeatedCallbacksAndWaitsForThePlayerToSettle() {
        var drift = GroupClock.Drift()
        func sample(_ at: Double, _ error: Double, rate: Double = 1) -> GroupClock.Correction? {
            drift.sample(error: error, rate: rate, sinceJump: 5, at: at)
        }
        XCTAssertNil(sample(0, 0.01))
        XCTAssertNil(sample(0.2, -0.2))
        for i in 1...100 { XCTAssertNil(sample(0.2 + Double(i) / 1000, -0.2)) }
        XCTAssertNil(sample(0.4, 0.01))
        XCTAssertEqual(sample(0.6, -0.1), .rate(0.95))
        XCTAssertNil(sample(0.62, 0, rate: 0.95))
        XCTAssertNil(sample(0.8, -0.01, rate: 0.95))
        XCTAssertNil(sample(1, 0.01, rate: 0.95))
        XCTAssertEqual(sample(1.2, 0, rate: 0.95), .rate(1))
        XCTAssertNil(sample(1.4, 0.2))
        XCTAssertNil(sample(1.6, 0.2))
        XCTAssertNil(sample(4, 0))
        XCTAssertNil(sample(4.2, 0.21))
        XCTAssertEqual(sample(4.4, 0.24), .seek)
    }

    func testMacPlaybackWaitsForMovingFramesAndIgnoresSmallOffsets() {
        var drift = GroupClock.MacDrift()
        for i in 0...30 {
            let now = Double(i) / 5
            XCTAssertNil(drift.destination(target: now, position: 0, at: now))
        }
        for i in 31...80 {
            let now = Double(i) / 5
            let delay = i == 40 ? 0.45 : 0.12
            XCTAssertNil(drift.destination(target: now, position: now - delay, at: now))
        }
        for i in 81...83 {
            let now = Double(i) / 5
            let seek = drift.destination(target: now, position: now + 0.4, at: now)
            if i == 81 { XCTAssertNil(seek) }
            if i == 82 { XCTAssertEqual(seek, now); drift.jumped(at: now) }
        }
    }

    func testMacPlaybackMakesUpTheTimeItTakesToRestartDolbyAudio() throws {
        for cost in [0.12, 0.24, 0.4] {
            var drift = GroupClock.MacDrift()
            var delay = 1.0, jumps = 0
            for i in 0...300 {
                let now = Double(i) / 5, target = 6300 + now
                if i == 150 { delay += 1 }
                if let seek = drift.destination(target: target, position: target - delay, at: now) {
                    jumps += 1
                    delay = target - seek + cost
                    drift.jumped(at: now)
                }
                if i == 100 || i == 300 { XCTAssertEqual(delay, 0, accuracy: 0.13) }
            }
            XCTAssertLessThanOrEqual(jumps, 3)
        }
    }

    func testMacPlaybackDoesNotKeepSeekingWhenTheDecoderCannotCatchUp() {
        var drift = GroupClock.MacDrift()
        drift.jumped(at: 0)
        var jumps = 0
        for i in 0...600 {
            let now = Double(i) / 5
            if drift.destination(target: now + 1, position: now + 0.7, at: now) != nil {
                jumps += 1
                drift.jumped(at: now)
            }
        }
        XCTAssertEqual(jumps, 1)
    }
}
