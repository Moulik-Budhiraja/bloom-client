import Foundation

/// Jellyfin schedules playback in its own UTC. Device clock changes mustn't move the picture.
struct GroupClock {
    static var uptime: Double { ProcessInfo.processInfo.systemUptime }
    private var origin = Date().addingTimeInterval(-Self.uptime)
    private var samples: [(delay: Double, origin: Date, at: Double)] = []

    func now(at time: Double = Self.uptime) -> Date { origin.addingTimeInterval(time) }

    /// A command may arrive before the first clock reply.
    mutating func observe(_ sent: Date, at time: Double = Self.uptime) {
        if samples.isEmpty { origin = sent.addingTimeInterval(-time) }
    }

    /// Match the midpoints of the two intervals, excluding time spent on the server from the ping.
    mutating func measure(sent: Double, back: Double, received: Date, replied: Date) -> Int? {
        guard replied >= received, back >= sent, back - sent <= 2 else { return nil }
        let processing = replied.timeIntervalSince(received)
        let delay = max(0, back - sent - processing)
        let estimate = received.addingTimeInterval((processing - sent - back) / 2)
        samples.removeAll { back - $0.at >= 60 || abs($0.origin.timeIntervalSince(estimate)) > 0.25 + delay / 2 }
        if samples.count >= 8 { samples.removeFirst() }
        samples.append((delay, estimate, back))
        guard let best = samples.reversed().min(by: { $0.delay < $1.delay }) else { return nil }
        origin = best.origin
        return Int((best.delay * 500).rounded())
    }

    enum Correction: Equatable { case rate(Double), seek }

    /// One frame can be early or late. Player callbacks can also report the
    /// same frame several times while a speed change takes effect.
    struct Drift {
        private var lastSample = -Double.infinity
        private var errors: [Double] = []

        mutating func sample(error: Double, rate: Double, sinceJump: Double, at now: Double) -> Correction? {
            let elapsed = now - lastSample
            guard elapsed >= 0.15 else { return nil }
            if elapsed > 1 { errors.removeAll() }
            lastSample = now
            errors.append(error)
            guard errors.count == 3 else { return nil }
            let median = errors.sorted()[1]
            let change = GroupClock.correction(error: median, rate: rate, sinceJump: sinceJump)
            if change == .rate(rate) {
                errors.removeFirst()
                return nil
            }
            errors.removeAll()
            return change
        }
    }

    /// On Mac, changing speed or seeking can restart Dolby audio. A seek to
    /// the group's current frame then leaves us behind by the startup time.
    struct MacDrift {
        private var last: (position: Double, time: Double)?
        private var errors: [Double] = []
        private var jumped = -Double.infinity
        private var lead = 0.0
        private var residual: Double?
        private var compensated = false

        mutating func jumped(at now: Double) {
            jumped = now
            last = nil
            errors.removeAll()
            residual = nil
        }

        /// Only measure the cost of a jump once playback is moving again.
        /// Return the position to seek to, including the measured startup time.
        mutating func destination(target: Double, position: Double, at now: Double) -> Double? {
            let previous = last
            if let previous, now - previous.time < 0.15 { return nil }
            last = (position, now)
            guard let previous, now - previous.time <= 1, position > previous.position else {
                errors.removeAll()
                return nil
            }
            errors.append(target - position)
            guard errors.count == 3 else { return nil }
            let error = errors.sorted()[1]
            errors.removeFirst()
            if jumped.isFinite && residual == nil {
                residual = error
                lead = min(0.5, max(0, lead + error))
            }
            // A stable error left by the decoder mustn't cause another
            // restart every few seconds. Correct again if we drift further.
            if abs(error) < 0.08 { residual = 0 }
            guard abs(error) > 0.15, now - jumped > 3 else { return nil }
            if let residual, abs(error - residual) < 0.15 {
                guard !compensated, residual > 0.15, lead > 0 else { return nil }
                compensated = true
            }
            return target + lead
        }
    }

    /// Gradually take up small differences. Give the decoder time to settle after a jump.
    static func correction(error: Double, rate: Double, sinceJump: Double) -> Correction {
        let distance = abs(error)
        if distance > 0.18, sinceJump > 3 { return .seek }
        if distance < (rate == 1 ? 0.035 : 0.015) { return .rate(1) }
        return .rate(1 + (error > 0 ? 1 : -1) * (distance > 0.08 ? 0.05 : 0.025))
    }
}
