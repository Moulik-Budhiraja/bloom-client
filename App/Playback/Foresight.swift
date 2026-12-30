import Foundation

/// Guesses where someone will be in a film in a moment, and says which parts of the file to fetch for that, the most useful first.
///
/// It only thinks. `Reserve` does the fetching, and asks again whenever something has changed.
struct Foresight: Sendable {
    struct Press: Equatable, Sendable { var step: Double, at: TimeInterval }
    /// A place on the timeline that a hand seems to be going for, and how far beside it it may end up.
    struct Glance: Equatable, Sendable { var time: Double, around: Double
        /// How far from it is close enough to go to instead.
        var slack = 0.0
    }
    /// How far before and after a place is close enough to it.
    struct Slack: Equatable, Sendable { var before = 0.0, after = 0.0 }
    /// How much may be fetched on a guess.
    enum Reach: Int, Sendable {
        /// Just the header and first couple of seconds of a secondary film that may be clicked next.
        case peek
        /// Only the start of a film that may never be played.
        case start
        /// The film itself, and one step each way once somebody skips. For connections that are paid for by the byte.
        case sparing
        case all
    }
    enum Reason: Int, Comparable, Sendable {
        case place, glance, landing, ahead, behind
        static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
    }
    struct Wish: Equatable, Sendable { var range: Range<Int64>, reason: Reason
        /// A few bytes somewhere else, which the player reads before anything there.
        var isAside = false
    }

    // What's going on.
    var place = 0.0
    var speed = 1.0
    var isPlaying = true
    /// Whether the picture of this place has yet to appear.
    var isArriving = true
    /// What it takes to show this place has come in since somebody went there.
    private(set) var hasEnough = false
    /// Up to where the film is fetched before anything else, until then.
    private var held: Int64 = 0
    var stepBack = 10.0
    var stepForward = 10.0
    /// How much further the last skip should have gone. It landed on a key frame close by, and the next one makes up for that if it comes soon.
    var owed = 0.0
    /// How soon that is, in seconds.
    static let makesUp = 4.0
    /// Which of the subtitles in the file are on, counted from the first. The player reads a little earlier for them.
    var texts: Set<Int> = []
    var readsText: Bool { !texts.isEmpty }
    /// The newest last.
    var presses: [Press] = []
    /// The likeliest first.
    var glances: [Glance] = []
    var reach = Reach.all

    // What the line can do: bytes in a second, and seconds until the first of them.
    var rate = 4_000_000.0
    var delay = 0.1

    /// How many bytes may be kept.
    var room: Int64 = 512 << 20
    /// How many seconds are fetched ahead when there's room for them.
    var horizon = 120.0

    // MARK: Landing

    /// How far off a skip may land. A fifth of it is hard to notice, and saves decoding everything since the key frame before.
    /// Whoever goes back wants to see something again, so that goes a little too far rather than not far enough.
    static func slack(for step: Double) -> Slack {
        let most = min(4, abs(step) * 0.2)
        return Slack(before: most, after: step < 0 ? most / 2 : most)
    }

    /// The key frame to go to instead of a place. Nothing when there's none close enough.
    static func landing(at time: Double, _ slack: Slack, in film: FilmIndex) -> Double? {
        // Right on a key frame rounding decides whether it's shown or everything since the one before is decoded.
        film.keyFrame(near: time, before: max(0.05, slack.before), after: max(0.05, slack.after))
    }

    // MARK: Skipping

    /// What the next press still makes up for.
    func owes(at now: TimeInterval) -> Double { presses.last.map { now - $0.at < Self.makesUp } == true ? owed : 0 }

    /// How long somebody waits between two presses. Nobody reacts to a picture in less than a quarter of a second, and only a few hold the key down.
    func pace(at now: TimeInterval) -> Double {
        let recent = presses.suffix(5).filter { now - $0.at < 4 }
        let gaps = zip(recent.dropFirst(), recent).map { $0.at - $1.at }.filter { $0 < 1.5 }.sorted()
        return gaps.isEmpty ? 0.45 : min(1.5, max(0.08, gaps[gaps.count / 2]))
    }

    /// Whether another press is likely any moment now.
    func isSkipping(at now: TimeInterval) -> Bool { presses.last.map { now - $0.at < 1.6 } ?? false }

    /// The largest step that both ways of skipping are made of. Whoever goes forward and back ends up on a multiple of it.
    static func common(_ a: Double, _ b: Double) -> Double {
        var (a, b) = (Int(abs(a).rounded()), Int(abs(b).rounded()))
        while b != 0 { (a, b) = (b, a % b) }
        return Double(max(1, a))
    }

    /// Likely places in seconds from here. Prefer nearby places over a long run of presses.
    /// Along with the step that probably leads there, which decides how close to it is close enough.
    ///
    /// Whoever has skipped once will probably do it again, and the same way. A change of mind comes a step or two later.
    func landings(at now: TimeInterval) -> [(offset: Double, share: Double, step: Double)] {
        let last = presses.last.flatMap { now - $0.at < 6 ? $0 : nil }
        let run = presses.reversed().prefix { press in last.map { press.step.sign == $0.step.sign && now - press.at < 8 } ?? false }.count
        // Right after a press this is what counts. A few seconds later either way is as likely again.
        let fresh = last.map { min(1, max(0, 1 - (now - $0.at - 1.5) / 4.5)) } ?? 0
        let again = isSkipping(at: now) ? min(0.82, 0.68 + 0.05 * Double(run)) : 0.55, same = 0.8
        // The step in use may be another than the one in the settings, as some keys have their own.
        let forward = last.map { $0.step > 0 ? $0.step : stepForward } ?? stepForward, back = last.map { $0.step < 0 ? -$0.step : stepBack } ?? stepBack

        struct Spot: Hashable { var offset: Int, isForward: Bool }
        var here: [Spot: Double] = [:], shares: [Int: (all: Double, forward: Double)] = [:]
        let first = last.map { 0.5 + (same - 0.5) * fresh * ($0.step > 0 ? 1 : -1) } ?? 0.5
        for (isForward, chance) in [(true, first), (false, 1 - first)] { here[Spot(offset: Int(isForward ? forward : -back), isForward: isForward)] = again * chance }
        for _ in 0 ..< 8 {
            var next: [Spot: Double] = [:]
            for (spot, chance) in here where chance > 0.001 {
                shares[spot.offset, default: (0, 0)].all += chance
                if spot.isForward { shares[spot.offset]!.forward += chance }
                for goesOn in [true, false] {
                    let isForward = goesOn == spot.isForward
                    next[Spot(offset: spot.offset + Int(isForward ? forward : -back), isForward: isForward), default: 0] += chance * again * (goesOn ? same : 1 - same)
                }
            }
            here = next
        }
        // A forward step can take more presses to undo than we look ahead (60 seconds and 5, for example).
        // Keep the nearest multiples of the common step in play, with a steep falloff after the first.
        let common = Self.common(forward, back)
        for count in 1 ... 3 {
            let offset = count * Int(common)
            for place in [-offset, offset] { shares[place, default: (0, 0)].all += 0.06 / Double(count * count) }
        }
        shares[0] = nil
        // Going back from the first seconds ends at the start, however far that would be.
        let from = place + owes(at: now)
        var start = (offset: -from, share: 0.0, step: -back), found: [(offset: Double, share: Double, step: Double)] = []
        for (offset, share) in shares where from + Double(offset) > -back {
            if from + Double(offset) <= 0 { start.share += share.all } else { found.append((Double(offset), share.all, share.forward * 2 > share.all || share.forward == 0 && offset > 0 ? forward : -back)) }
        }
        if start.share > 0, place > 0 { found.append(start) }
        let stride = max(1, forward, back)
        func priority(_ spot: (offset: Double, share: Double, step: Double)) -> Double {
            spot.share / (1 + abs(spot.offset) / stride)
        }
        return found.sorted { (priority($0), -abs($0.offset), $0.offset) > (priority($1), -abs($1.offset), $1.offset) }
    }

    // MARK: What to fetch

    /// How much of the line the film takes by itself. Close to 1 there's hardly anything left for guesses.
    func load(of film: FilmIndex) -> Double { film.bytesPerSecond * speed / max(1, rate) }

    /// How much more than that is fetched, as what's enough changes a little with every answer of the server.
    static let spare: Int64 = 64 << 10

    /// How many seconds of a place have to be there to show it and carry on for a moment. With less than that it's worth nothing.
    func enough(of film: FilmIndex) -> Double { speed * (0.7 + delay + min(3, load(of: film))) }

    /// What comes before any guess, as long as there isn't enough to show the picture. Nothing once there is.
    ///
    /// The speed of the line changes with every answer of the server, and what's enough and worth asking for along with it. Nothing that has set out is called back for that, or it would be asked for again and again.
    /// - Parameters:
    ///   - most: Up to where one request may go.
    ///   - end: Up to where the film has come in.
    ///   - soon: Up to where it's here or on its way. When that's enough nothing else sets out next to it.
    mutating func hold(_ here: Range<Int64>, upTo most: Int64, until end: Int64, soon: Int64, in film: FilmIndex) -> Range<Int64>? {
        guard !hasEnough else { return nil }
        let needed = min(here.upperBound, film.byte(at: place + enough(of: film)))
        hasEnough = end >= needed
        guard !hasEnough else { return nil }
        if held == 0 { held = max(soon >= needed ? soon : most, needed) }
        // A line that has become slower takes more. That comes after the rest, because two at once would each get half of it.
        else if end >= held { held = needed }
        return here.lowerBound ..< held
    }

    /// Somebody went somewhere, and nothing is known to be there.
    mutating func go(to place: Double, owed: Double = 0) {
        self.place = place
        self.owed = owed
        isArriving = true
        hasEnough = false
        held = 0
    }

    /// How many seconds from this place come before anything else. While somebody skips on, that's only what it takes not to stop.
    func first(of film: FilmIndex, at now: TimeInterval) -> Double {
        let load = load(of: film), enough = enough(of: film)
        let skipping = isSkipping(at: now)
        if isArriving {
            // The decoder can read a second ahead before the player fills its one-second buffer.
            // Leave half a second for uneven spacing between frames. During a run of skips,
            // only take the extra bytes that can arrive before the next likely press.
            let refill = max(1, speed) + 1.5
            if skipping { return max(enough, min(refill, rate * pace(at: now) / film.bytesPerSecond)) }
            return max(enough, refill, min(6 * speed, rate * min(delay, 0.25) / 2 / film.bytesPerSecond))
        }
        return skipping ? enough - 0.3 * speed : enough + speed * (1 + min(8, 8 * load))
    }

    /// The stretch of the film kept close to the playhead, in seconds of video.
    var nextStretch: Double { 15 * speed }

    /// During uninterrupted playback, one request can cover two round trips to the server.
    /// Keep the smaller requests while finding a picture or jumping around.
    func forwardBytes(at now: TimeInterval, limit: Int64) -> Int64 {
        guard isPlaying, !isArriving, reach != .start, reach != .peek, !isSkipping(at: now) else { return 0 }
        return min(limit, Int64(rate * min(1, 2 * delay)))
    }

    /// Everything worth having, in the order in which it should come. Parts of it are there already, and some come up twice.
    func wishes(in film: FilmIndex, at now: TimeInterval) -> [Wish] {
        var list: [Wish] = [], total: Int64 = 0
        let limit = room / 5 * 4
        func add(_ range: Range<Int64>, _ reason: Reason, isAside: Bool = false) {
            let end = min(range.upperBound, film.size, range.lowerBound + limit - total)
            guard end > range.lowerBound else { return }
            let range = range.lowerBound ..< end
            total += Int64(range.count)
            list.append(Wish(range: range, reason: reason, isAside: isAside))
        }
        /// From the key frame that shows a time to some seconds after it. Once it's shown, the player never reads anything before that again.
        func part(_ time: Double, _ seconds: Double, _ slack: Slack = Slack(), isShown: Bool = false) -> Range<Int64> {
            let wanted = min(max(0, time), film.duration), key = Self.landing(at: wanted, slack, in: film), time = key ?? wanted, start = film.start(of: time, text: readsText && !isShown, exactly: key == nil)
            return start ..< max(start, film.byte(at: time + seconds) + Self.spare)
        }
        /// The line that's still there at a place, when it's kept somewhere else.
        func line(at time: Double, _ reason: Reason, _ slack: Slack = Slack()) {
            guard readsText else { return }
            let wanted = min(max(0, time), film.duration)
            for aside in film.asides(of: Self.landing(at: wanted, slack, in: film) ?? wanted, for: texts) { add(aside, reason, isAside: true) }
        }
        let here = min(max(0, place), film.duration)
        let enough = enough(of: film), skips = isSkipping(at: now), first = first(of: film, at: now)
        var held: Int64 = 0
        /// What plays when somebody stays here. It grows in between the guesses.
        func stay(_ seconds: Double) {
            let range = part(here, seconds, isShown: !isArriving)
            guard range.upperBound > held else { return }
            add(max(range.lowerBound, held) ..< range.upperBound, .place)
            held = range.upperBound
        }

        stay(first)
        if isArriving { line(at: here, .place) }
        // Just enough for an instant first frame on secondary cards without saturating the line.
        if reach == .peek { stay(min(3, max(1.5, 4_000_000 / film.bytesPerSecond))); return list }
        // Enough to begin with, but no more than that of a film with a very sharp picture.
        if reach == .start { stay(min(12, max(3, 25_000_000 / film.bytesPerSecond))); return list }

        for (index, glance) in glances.prefix(reach == .all ? 4 : 1).enumerated() {
            let slack = Slack(before: glance.slack, after: glance.slack)
            // A group has one exact target. Until it answers, the film keeps playing here.
            if index == 0, reach == .all, glance.around == 0 {
                add(part(glance.time, enough + 3 * speed, slack), .glance)
                line(at: glance.time, .glance, slack)
                stay(first + 3 * speed)
                continue
            }
            add(part(glance.time, enough, slack), .glance)
            line(at: glance.time, .glance, slack)
            guard index == 0, reach == .all else { continue }
            // A hand often ends up a little beside it, and stays there once it has let go.
            for share in [0.5, -0.5, 1, -1] { add(part(glance.time + glance.around * share, enough, slack), .glance) }
            add(part(glance.time, enough + 3 * speed, slack), .glance)
        }

        // If the next stretch takes longer to fetch than to play, fill it before guessing where someone might skip.
        if isPlaying, !isArriving, !skips, film.isExact {
            let until = min(film.duration, here + nextStretch)
            if Double(film.byte(at: until) - film.byte(at: here)) * speed > rate * (until - here) {
                stay(until - here)
            }
        }

        // The film goes on until the next press, and the place that's landed on with it.
        let lead = isPlaying ? speed * (skips ? pace(at: now) : 1) : 0
        let likely = reach == .all || skips ? landings(at: now) : []
        // Every byte may cost something, so that's only the next one each way.
        let owed = owes(at: now)
        let last = presses.last?.step ?? 0
        let forward = last > 0 ? last : stepForward
        let backward = max(-here - owed, last < 0 ? last : -stepBack)
        let places = reach == .all ? Array(likely.prefix(skips ? 9 : 6)) : likely.filter { $0.offset == forward || $0.offset == backward }
        for (index, landing) in places.enumerated() {
            let time = here + owed + landing.offset
            guard time < film.duration - 1 else { continue }
            // What's landed on moves along with the film.
            let slack = Self.slack(for: landing.step)
            add(part(time, enough, slack), .landing)
            line(at: time, .landing, slack)
            if lead > 0 { add(part(time + lead, enough, slack), .landing) }
            if index % 2 == 1 { stay(first + 3 * speed * Double(index + 1) / 2) }
        }

        let most = Double(room) * 0.6 / film.bytesPerSecond, ahead = min(reach == .all ? horizon : 60, most) * max(1, min(2, speed))
        stay(min(ahead, nextStretch))
        if held < film.byte(at: here + ahead) { add(max(held, film.start(of: here)) ..< film.byte(at: here + ahead), .ahead) }
        // Usually it's there because it was just played. After a jump it isn't.
        let back = film.start(of: max(0, here - max(30, 3 * stepBack))), begin = film.start(of: here)
        if reach == .all, back < begin { add(back ..< begin, .behind) }
        return list
    }
}

/// Watches a hand move along the timeline and guesses where it will stop.
///
/// A hand that aims for something speeds up and then slows down until it's there, so how fast it slows down says how far it still goes.
struct Glide: Sendable {
    private var samples: [(time: Double, at: TimeInterval)] = []
    /// How many seconds of film one point of the line stands for.
    var grain = 1.0

    mutating func move(to time: Double, at now: TimeInterval) {
        if let last = samples.last, now - last.at > 0.5 { samples = [last] }
        samples.append((time, now))
        while samples.count > 2, now - samples[0].at > 0.3 { samples.removeFirst() }
        if samples.count > 40 { samples.removeFirst(samples.count - 40) }
    }

    mutating func reset() { samples = [] }

    /// Seconds of film in a second, over a stretch of what was seen.
    private func velocity(from: TimeInterval, to: TimeInterval) -> Double? {
        let part = samples.filter { $0.at >= from && $0.at <= to }
        guard let first = part.first, let last = part.last, last.at - first.at > 0.008 else { return nil }
        return (last.time - first.time) / (last.at - first.at)
    }

    func velocity(at now: TimeInterval) -> Double {
        guard let last = samples.last, now - last.at < 0.07 else { return 0 }
        return velocity(from: now - 0.09, to: now) ?? 0
    }

    /// How far beside a place is close enough on a line where a point stands for this many seconds.
    static func slack(_ grain: Double) -> Double { min(4, grain * 1.5) }

    /// Where it will probably stop, the likeliest first. Nothing when it's too fast to tell.
    func aims(at now: TimeInterval, duration: Double) -> [Foresight.Glance] {
        guard let last = samples.last else { return [] }
        func glance(_ time: Double, _ around: Double) -> Foresight.Glance { .init(time: min(max(0, time), duration), around: around, slack: Self.slack(grain)) }
        let speed = velocity(at: now)
        // A finger still slips a little when it's lifted, and a pointer is put right by a point or two.
        if abs(speed) < grain * 25 { return [glance(last.time, grain * 2)] }
        let before = velocity(from: now - 0.2, to: now - 0.09) ?? speed
        let slows = (abs(before) - abs(speed)) / 0.1, isSlowing = before * speed > 0 && slows > abs(speed) * 1.2
        // At full speed it could be going anywhere, and whatever is fetched for that is out of date when it arrives.
        guard isSlowing || abs(speed) < grain * 300 else { return [] }
        // Slowing down evenly, it goes on for half its speed times the time that's left. Otherwise it will only start to slow down soon.
        let stop = last.time + speed * (isSlowing ? min(0.5, abs(speed) / slows) / 2 : 0.3)
        return [glance(stop, max(grain * 2, abs(stop - last.time) * 0.35)), glance(last.time, grain * 2)]
    }
}
