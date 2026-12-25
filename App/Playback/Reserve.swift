import Foundation

/// Parts of a file, kept in order and without gaps between neighbours.
struct Spans: Equatable, Sendable {
    private(set) var all: [Range<Int64>] = []
    private(set) var count: Int64 = 0

    /// The first part that ends after a place.
    private func first(after place: Int64) -> Int {
        var low = 0, high = all.count
        while low < high { let middle = (low + high) / 2; if all[middle].upperBound <= place { low = middle + 1 } else { high = middle } }
        return low
    }

    mutating func insert(_ new: Range<Int64>) {
        guard !new.isEmpty else { return }
        var from = first(after: new.lowerBound), low = new.lowerBound, high = new.upperBound
        if from > 0, all[from - 1].upperBound == low { from -= 1 }
        var to = from
        while to < all.count, all[to].lowerBound <= high {
            low = min(low, all[to].lowerBound)
            high = max(high, all[to].upperBound)
            count -= Int64(all[to].count)
            to += 1
        }
        all.replaceSubrange(from ..< to, with: [low ..< high])
        count += high - low
    }

    mutating func remove(_ old: Range<Int64>) {
        guard !old.isEmpty else { return }
        let from = first(after: old.lowerBound)
        var to = from, kept: [Range<Int64>] = []
        while to < all.count, all[to].lowerBound < old.upperBound {
            let one = all[to]
            count -= Int64(one.count)
            if one.lowerBound < old.lowerBound { kept.append(one.lowerBound ..< old.lowerBound) }
            if one.upperBound > old.upperBound { kept.append(old.upperBound ..< one.upperBound) }
            to += 1
        }
        all.replaceSubrange(from ..< to, with: kept)
        count += kept.reduce(0) { $0 + Int64($1.count) }
    }

    /// Where the part that a place is in ends. The place itself when it isn't in any.
    func end(from place: Int64) -> Int64 {
        let index = first(after: place)
        return index < all.count && all[index].lowerBound <= place ? all[index].upperBound : place
    }

    func contains(_ range: Range<Int64>) -> Bool { range.isEmpty || end(from: range.lowerBound) >= range.upperBound }

    /// Where the next part begins after a place that isn't in any, or the limit if there's none before it.
    func start(after place: Int64, before limit: Int64) -> Int64 {
        let index = first(after: place)
        return index < all.count ? min(limit, max(place, all[index].lowerBound)) : limit
    }

    /// What's missing of a range.
    func gaps(in range: Range<Int64>) -> [Range<Int64>] {
        var found: [Range<Int64>] = [], at = range.lowerBound, index = first(after: at)
        while at < range.upperBound {
            guard index < all.count, all[index].lowerBound < range.upperBound else { found.append(at ..< range.upperBound); break }
            if all[index].lowerBound > at { found.append(at ..< all[index].lowerBound) }
            at = all[index].upperBound
            index += 1
        }
        return found
    }
}

/// Holds the parts of a film that are likely to be needed soon, and fetches them from the server in the best order.
///
/// The player reads the film from here, and so does whatever takes pictures out of it. What isn't here yet is fetched first, and whoever asked
/// waits for it. The rest of the time it gets what `Foresight` thinks comes next. It all goes into one file with holes in it that has no name,
/// so the system decides how much of it stays in memory, and it's gone with the app.
final class Reserve: @unchecked Sendable {
    enum Trouble: LocalizedError, Equatable {
        /// The server went away, and stayed away.
        case gone
        /// Nobody needs it any more, because the player went somewhere else.
        case abandoned
        case refused(Int), changed, closed, noSpace
        var errorDescription: String? {
            switch self {
            case .gone: "The server stopped sending the film."
            case let .refused(code): "The server answered with error \(code)."
            case .changed: "The file on the server has changed."
            case .closed, .abandoned: "The film was closed."
            case .noSpace: "There's no space left on this device."
            }
        }
    }

    /// Who reads, which decides who goes first.
    enum Purpose: Sendable { case film, index, picture }

    // Everything below is only touched while holding this.
    private let gate = NSCondition()
    private var url: URL
    private var headers: [String: String]
    let size: Int64
    private let duration: Double
    private let file: Int32
    private var have = Spans()
    private var film: FilmIndex?
    private var mind = Foresight()
    private var trouble: Trouble?
    private var isClosed = false

    private struct Need { var offset: Int64, purpose: Purpose, since: TimeInterval }
    private var needs: [ObjectIdentifier: Need] = [:]
    private var jobs: [Job] = []
    /// What the server says about the file's age and content.
    private var stamps: [String: String] = [:]

    /// When somebody last went somewhere.
    private var wentAt = 0.0
    /// A hand is on the timeline, whether or not it's clear where that's going.
    private var isLooking = false
    /// The player was told that there's nothing more, as the server was away for too long.
    private var gaveUp = false

    // The line.
    private var windowTime = 0.0, windowBytes = 0
    /// More would have been asked for if the line weren't busy.
    private var isWaitingForLine = false
    private var failures = 0, failedAt = 0.0, notBefore = 0.0
    private var lastByte = 0.0
    /// Fetching ahead stops when there's enough, and starts again when some of it has been watched. A radio that rests in between lasts longer.
    private var isFilling = true
    private var isStrained = false
    private var roomChecked = 0.0
    private let mostRoom: Int64
    private var pressure: DispatchSourceMemoryPressure?
    private var retry: DispatchWorkItem?

    /// How long somebody waits for a server that doesn't answer before giving up.
    private let patience: Double
    private let lanes: Int

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpMaximumConnectionsPerHost = 6
        // A connection can be dead without anybody saying so. Then another one is tried well before whoever waits gives up.
        configuration.timeoutIntervalForRequest = 6
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .userInitiated
        return URLSession(configuration: configuration, delegate: nil, delegateQueue: queue)
    }()

    static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    /// Nil when there's nowhere to keep anything.
    /// - Parameters:
    ///   - room: The most that's kept, in bytes. It's less when the device is short of space.
    init?(url: URL, headers: [String: String], size: Int64, duration: Double, start: Double, reach: Foresight.Reach, room: Int64 = Reserve.usualRoom, lanes: Int = 3, patience: Double = 40) {
        let allowed = Self.quickRoom(most: room)
        guard size > 0, allowed > 0 else { return nil }
        // Without a name it can't be left behind, whatever happens to the app.
        let path = FileManager.default.temporaryDirectory.appending(path: "film-\(UUID().uuidString)").path
        file = Darwin.open(path, O_RDWR | O_CREAT | O_EXCL | O_CLOEXEC, S_IRUSR | S_IWUSR)
        guard file >= 0 else { return nil }
        Darwin.unlink(path)
        self.url = url
        self.headers = headers
        self.size = size
        self.duration = duration
        self.lanes = lanes
        self.patience = patience
        mostRoom = room
        mind.place = start
        mind.reach = reach
        mind.room = allowed
        let pressure = DispatchSource.makeMemoryPressureSource(eventMask: .all, queue: .global(qos: .utility))
        pressure.setEventHandler { [weak self, weak pressure] in
            guard let self, let event = pressure?.data else { return }
            gate.withLock { self.isStrained = !event.contains(.normal); self.arrange() }
        }
        pressure.activate()
        self.pressure = pressure
        Task.detached(priority: .userInitiated) { [weak self] in
            // Without it nothing can be told for certain, so a server that's away for a moment is asked again.
            while await self?.readIndex() == false { try? await Task.sleep(for: .seconds(3)) }
        }
    }

    /// Whether that's done. Until then it goes by a guess.
    private func readIndex() async -> Bool {
        let reader = reader(for: .index)
        do { learn(try await FilmIndex.read(size: size, duration: duration) { try await reader.all(of: $0) }); return true } catch {
            if index == nil { learn(FilmIndex(size: size, duration: duration)) }
            return gate.withLock { isClosed }
        }
    }

    deinit {
        pressure?.cancel()
        retry?.cancel()
        for job in jobs { job.task.cancel() }
        Darwin.close(file)
    }

    /// The same file at another address, because the device is on another network now.
    func move(to url: URL, headers: [String: String]) {
        gate.withLock {
            guard !isClosed, url != self.url || headers != self.headers else { return }
            self.url = url
            self.headers = headers
            for job in jobs { job.task.cancel() }
            jobs = []
            retry?.cancel()
            failures = 0
            notBefore = 0
            trouble = nil
            arrange()
        }
    }

    /// Lets go of the line. Whoever still waits is told so.
    func close() {
        gate.withLock {
            isClosed = true
            retry?.cancel()
            for job in jobs { job.task.cancel() }
            jobs = []
            have = Spans()
            ftruncate(file, 0)
            gate.broadcast()
        }
    }

    // MARK: Room

    #if os(macOS)
    static let usualRoom: Int64 = 3 << 30
    #else
    static let usualRoom: Int64 = 1 << 30
    #endif

    /// Below this it's no use.
    private static let leastRoom: Int64 = 64 << 20

    /// The same without asking what the system could clear away, which takes it a moment.
    private static func quickRoom(most: Int64) -> Int64 {
        let free = Int64((try? FileManager.default.temporaryDirectory.resourceValues(forKeys: [.volumeAvailableCapacityKey]))?.volumeAvailableCapacity ?? 0)
        let quick = room(most: most, free: free)
        return quick > 0 ? quick : room(most: most)
    }

    /// A small share of the space that's free, because it isn't ours. The system counts what it could clear away as free. Nothing when there's hardly any.
    static func room(most: Int64) -> Int64 {
        let values = try? FileManager.default.temporaryDirectory.resourceValues(forKeys: [.volumeAvailableCapacityForOpportunisticUsageKey, .volumeAvailableCapacityKey])
        let free = max(values?.volumeAvailableCapacityForOpportunisticUsage ?? 0, Int64(values?.volumeAvailableCapacity ?? 0))
        return room(most: most, free: free)
    }

    static func room(most: Int64, free: Int64) -> Int64 { free < leastRoom * 4 ? 0 : min(most, max(leastRoom, (free - (1 << 30)) / 12)) }

    // MARK: What's going on

    private func learn(_ index: FilmIndex) {
        gate.withLock { film = index; arrange() }
    }

    var index: FilmIndex? { gate.withLock { film } }

    /// Something is wrong with it that waiting won't put right, so the film has to come some other way.
    var isBroken: Bool { gate.withLock { trouble != nil || isClosed } }
    /// The film ended for the player, but only because the server was away.
    var isCutOff: Bool { gate.withLock { gaveUp } }
    /// What it goes by right now.
    var outlook: Foresight { gate.withLock { mind } }

    /// Where the film is. Called a few times a second, and once the picture is there.
    func note(place: Double, speed: Double, isPlaying: Bool, isArriving: Bool) {
        let isDue = gate.withLock {
            guard !isClosed else { return false }
            if isPlaying, !mind.isPlaying { notBefore = 0 }
            mind.place = place
            mind.speed = max(0.25, speed)
            mind.isPlaying = isPlaying
            mind.isArriving = isArriving
            arrange()
            let now = Self.now
            guard now - roomChecked > 20 else { return false }
            roomChecked = now
            return true
        }
        // The system can take a while to answer, and nobody should wait for that.
        if isDue { DispatchQueue.global(qos: .utility).async { [weak self] in self?.checkRoom() } }
    }

    private func checkRoom() {
        let room = max(min(mostRoom, Self.leastRoom), Self.room(most: mostRoom))
        gate.withLock {
            guard !isClosed else { return }
            mind.room = room
            if have.count > room { tidy() }
        }
    }

    /// Somebody went somewhere, by skipping or otherwise.
    func go(to place: Double, step: Double? = nil, owed: Double = 0) {
        gate.withLock {
            guard !isClosed else { return }
            let now = Self.now
            wentAt = now
            notBefore = 0
            mind.place = place
            mind.isArriving = true
            mind.owed = owed
            if let step { mind.presses.append(.init(step: step, at: now)); if mind.presses.count > 12 { mind.presses.removeFirst() } } else { mind.presses = [] }
            isFilling = true
            arrange()
        }
    }

    /// Where a hand on the timeline is heading, which can be anywhere while it's fast. Nothing when there's none.
    func look(at glances: [Foresight.Glance]?) {
        gate.withLock {
            guard !isClosed, glances ?? [] != mind.glances || (glances != nil) != isLooking else { return }
            isLooking = glances != nil
            mind.glances = glances ?? []
            arrange()
        }
    }

    func set(stepBack: Double, stepForward: Double) { gate.withLock { mind.stepBack = stepBack; mind.stepForward = stepForward } }
    /// Whether subtitles from the file are on.
    var readsText: Bool {
        get { gate.withLock { mind.readsText } }
        set { gate.withLock { guard mind.readsText != newValue else { return }; mind.readsText = newValue; arrange() } }
    }
    var reach: Foresight.Reach {
        get { gate.withLock { mind.reach } }
        set { gate.withLock { guard mind.reach != newValue else { return }; mind.reach = newValue; isFilling = true; arrange() } }
    }

    /// Up to where the film can be watched from a place without the server.
    func end(from time: Double) -> Double {
        gate.withLock {
            guard let film else { return time }
            let byte = film.byte(at: time), end = have.end(from: byte)
            return end >= size ? film.duration : end > byte ? max(time, film.time(at: end)) : time
        }
    }

    /// Whether a place can be shown at once.
    func has(_ time: Double, seconds: Double = 0.5) -> Bool {
        gate.withLock { film.map { have.contains($0.start(of: time, text: mind.readsText) ..< min(size, $0.byte(at: time + seconds))) } ?? false }
    }

    /// How much is kept right now, in bytes.
    var amount: Int64 { gate.withLock { have.count } }
    /// The line as it was measured: bytes in a second, and seconds until the first.
    var line: (rate: Double, delay: Double) { gate.withLock { (mind.rate, mind.delay) } }

    // MARK: Reading

    /// One place that the film is read from. The player opens one, and so does whatever takes pictures.
    final class Reader: @unchecked Sendable {
        private let reserve: Reserve
        private let purpose: Purpose
        /// Only touched while holding the reserve's gate.
        private var isCancelled = false
        /// Where the last read ended, and when the first of those that followed each other without a gap began.
        private var run = (end: Int64(-1), since: 0.0)
        /// Nobody waits for this place any more, or it has waited for too long. It stays that way until the player reads somewhere else, or for a moment at most.
        private var abandoned: (offset: Int64, until: TimeInterval, why: Trouble)?
        var byteCount: Int64 { reserve.size }

        fileprivate init(_ reserve: Reserve, _ purpose: Purpose) { self.reserve = reserve; self.purpose = purpose }

        /// Reads what there is at a place, and waits when there's nothing.
        func read(at offset: Int64, into buffer: UnsafeMutableRawBufferPointer) throws -> Int {
            let me = ObjectIdentifier(self), gate = reserve.gate
            gate.lock()
            defer { gate.unlock() }
            // Little pieces would only make everybody come back all the time.
            let wanted = min(reserve.size, offset + Int64(min(buffer.count, 32768)))
            if offset != run.end { run = (offset, Reserve.now) }
            // Nobody sees a picture that comes later than that.
            let patience = purpose == .picture ? min(12, reserve.patience) : reserve.patience
            while true {
                if isCancelled { throw Trouble.closed }
                if let one = abandoned {
                    if one.offset == offset, Reserve.now < one.until {
                        if reserve.needs.removeValue(forKey: me) != nil { reserve.arrange() }
                        throw one.why
                    }
                    abandoned = nil
                }
                let end = reserve.have.end(from: offset)
                if end >= wanted {
                    if reserve.needs.removeValue(forKey: me) != nil { reserve.arrange() }
                    let count = pread(reserve.file, buffer.baseAddress, min(buffer.count, Int(end - offset)), off_t(offset))
                    guard count > 0 else { throw Trouble.noSpace }
                    run.end = offset + Int64(count)
                    if purpose == .film { reserve.gaveUp = false }
                    return count
                }
                if reserve.isClosed { throw Trouble.closed }
                if let trouble = reserve.trouble { reserve.needs[me] = nil; throw trouble }
                let now = Reserve.now
                if reserve.needs[me]?.offset != offset { reserve.needs[me] = Need(offset: offset, purpose: purpose, since: now); reserve.notBefore = 0; reserve.arrange() }
                let since = max(reserve.needs[me]?.since ?? now, reserve.lastByte)
                if now - since > patience || now - (reserve.needs[me]?.since ?? now) > patience * 1.5 {
                    reserve.needs[me] = nil
                    abandoned = (offset, now + 1.5, .gone)
                    if purpose == .film { reserve.gaveUp = true }
                    // Nothing of it ever came, so there's no use in anyone else waiting as long.
                    if reserve.have.count == 0 { reserve.trouble = .gone; gate.broadcast() }
                    throw Trouble.gone
                }
                gate.wait(until: Date(timeIntervalSinceNow: 0.5))
            }
        }

        /// Ends a wait that began before a moment, because the player is on its way to another place and would only hold itself up.
        ///
        /// Only for when it's certain that it will move. Otherwise it would think that the film ends here.
        func abandon(before moment: TimeInterval) {
            reserve.gate.withLock {
                // Close by, it reads on instead of moving. And half an index would be worse than waiting for it.
                guard let need = reserve.needs[ObjectIdentifier(self)], run.since < moment, let film = reserve.film, !film.pins.contains(where: { $0.contains(need.offset) }),
                      abs(film.start(of: reserve.mind.place, text: reserve.mind.readsText) - need.offset) > 1 << 20 else { return }
                abandoned = (need.offset, Reserve.now + 1.5, .abandoned)
                reserve.gate.broadcast()
            }
        }

        func cancel() {
            reserve.gate.withLock {
                isCancelled = true
                reserve.needs[ObjectIdentifier(self)] = nil
                reserve.gate.broadcast()
            }
        }

        /// A whole part, without holding up the thread that asks.
        fileprivate func all(of range: Range<Int64>) async throws -> Data {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async { [self] in
                    var data = Data(count: range.count), at = 0
                    do {
                        while at < data.count { at += try data.withUnsafeMutableBytes { try read(at: range.lowerBound + Int64(at), into: UnsafeMutableRawBufferPointer(rebasing: $0[at...])) } }
                        continuation.resume(returning: data)
                    } catch { continuation.resume(throwing: error) }
                }
            }
        }
    }

    func reader(for purpose: Purpose) -> Reader { Reader(self, purpose) }

    // MARK: Fetching

    /// One request for a part of the file.
    private final class Job: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        weak var reserve: Reserve?
        let range: Range<Int64>
        var reason: Int
        /// Up to where it has come.
        var at: Int64
        let began = Reserve.now
        var hasAnswered = false
        var task: URLSessionDataTask!

        init(_ reserve: Reserve, _ range: Range<Int64>, _ reason: Int) {
            self.reserve = reserve
            self.range = range
            self.reason = reason
            at = range.lowerBound
        }

        var rest: Range<Int64> { at ..< range.upperBound }

        func urlSession(_: URLSession, dataTask _: URLSessionDataTask, didReceive response: URLResponse, completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
            completionHandler(reserve?.answered(self, response) == true ? .allow : .cancel)
        }

        func urlSession(_: URLSession, dataTask _: URLSessionDataTask, didReceive data: Data) { reserve?.received(self, data) }
        func urlSession(_: URLSession, task _: URLSessionTask, didCompleteWithError error: Error?) { reserve?.ended(self, error) }
    }

    /// The places that somebody waits for come first, and then what's likely. Always called while holding the gate.
    private func arrange() {
        let now = Self.now
        guard !isClosed, trouble == nil, now >= notBefore else { return }
        let rate = mind.rate
        // A request is about a fifth of a second long, so that whatever turns out to be more important never waits for long.
        let piece = min(8 << 20, max(256 << 10, Int64(rate * 0.2)))
        var wanted: [(range: Range<Int64>, reason: Int)] = []
        func some(of need: Need) -> Range<Int64> { need.offset ..< min(size, need.offset + (need.purpose == .film ? piece : min(piece, 512 << 10))) }
        func ahead(_ offset: Int64) -> Double { film.map { $0.time(at: offset) - mind.place } ?? 0 }
        // The player reads some seconds ahead of what it shows. It only waits for real when it has run through those.
        let near = film.map { mind.first(of: $0, at: now) } ?? 0
        /// It began before somebody went somewhere else, so the player will throw it away, but it may still have to end first.
        func isLeft(_ need: Need) -> Bool { need.purpose == .film && need.since < wentAt && film.map { abs($0.start(of: mind.place, text: mind.readsText) - need.offset) > 1 << 20 } == true }
        let urgent = needs.values.filter { need in
            switch need.purpose {
            case .index: true
            case .film: !isLeft(need) && !(film != nil && (near ... near + 40 * mind.speed).contains(ahead(need.offset)))
            case .picture: isLooking
            }
        }
        for need in urgent.sorted(by: { ($0.purpose == .picture ? 1 : 0) < ($1.purpose == .picture ? 1 : 0) }) {
            // Whoever reads one part goes on with the next one.
            let most = need.offset + (need.purpose == .film ? piece * 4 : max(256 << 10, piece / 4))
            let some = film.map { max(need.offset + (128 << 10), $0.byte(at: $0.time(at: need.offset) + near)) } ?? most
            wanted.append((need.offset ..< min(size, most, some), 0))
        }
        if let film {
            var list = mind.wishes(in: film, at: now)
            // Ahead of the film there's either enough, or a good deal is fetched in one go.
            if let far = list.last(where: { $0.reason == .ahead })?.range {
                let there = have.end(from: film.byte(at: mind.place))
                if there >= far.upperBound { isFilling = false } else if there < film.byte(at: mind.place + (film.time(at: far.upperBound) - mind.place) * 0.7) { isFilling = true }
            }
            if !isFilling { list.removeAll { $0.reason == .ahead } }
            // While the device is short of memory only the film itself is fetched.
            if isStrained { list.removeAll { $0.reason != .place && $0.reason != .glance } }
            // A picture is wanted now, and what's ahead of the film takes minutes. Only somebody who skips on goes before it.
            let isSkipping = mind.isSkipping(at: now), first = list.first?.reason == .place ? 1 : 0
            let pictures = max(first, list.firstIndex { $0.reason > (isSkipping ? .landing : .glance) && $0.reason != .place } ?? list.count)
            wanted += list[..<first].map { ($0.range, $0.reason.rawValue + 1) }
            for need in needs.values where isLeft(need) { wanted.append((some(of: need), 3)) }
            wanted += list[first ..< pictures].map { ($0.range, $0.reason.rawValue + 1) }
            for need in needs.values where need.purpose == .picture { wanted.append((some(of: need), 3)) }
            wanted += list[pictures...].map { ($0.range, $0.reason.rawValue + 1) }
        }
        for need in needs.values { wanted.append((some(of: need), 3)) }

        // Whatever nobody wants any more makes room on the line. The rest may be for something else by now than when it set out.
        let real = Spans(wanted.map(\.range))
        for job in jobs where !job.rest.isEmpty {
            if real.gaps(in: job.rest) == [job.rest] { drop(job) } else if let now = wanted.first(where: { $0.range.overlaps(job.rest) })?.reason { job.reason = now }
        }

        var coming = have
        for job in jobs { coming.insert(job.range) }
        var underway = jobs.reduce(0) { $0 + Int64($1.rest.count) }
        // Two requests at once share the line, and the first one matters most. The next one only sets out early enough to arrive when that's done.
        let most = underwayLimit
        isWaitingForLine = false
        for (range, reason) in wanted {
            for gap in coming.gaps(in: range) {
                var at = gap.lowerBound
                while at < gap.upperBound {
                    // Somebody waits, or will in a moment: something less important has to go. What it has brought stays.
                    if jobs.count >= lanes || underway >= most {
                        isWaitingForLine = true
                        guard reason <= 2, let last = jobs.filter({ $0.reason > max(1, reason) && !$0.rest.isEmpty }).max(by: { ($0.reason, $0.rest.count) < ($1.reason, $1.rest.count) }) else { return }
                        // A connection that's cut off has to be made again, so one that's nearly through may finish. And the film isn't in a hurry as long as it gets here in time.
                        let left = Double(last.rest.count) / rate
                        guard left > 0.1, reason != 1 || ahead(at) / mind.speed < left + mind.delay + 0.3 else { return }
                        underway -= Int64(last.rest.count)
                        coming.remove(last.rest)
                        drop(last)
                    }
                    // What's wanted grows bit by bit while the film goes on, but a round trip for a few of them is a waste.
                    let next = at ..< (gap.upperBound - at >= piece / 2 ? min(gap.upperBound, at + piece) : coming.start(after: at, before: min(size, at + piece / 2)))
                    start(next, reason)
                    coming.insert(next)
                    underway += Int64(next.count)
                    at = next.upperBound
                }
            }
        }
    }

    private var underwayLimit: Int64 { max(64 << 10, Int64(mind.rate * mind.delay * 1.2)) }

    private func drop(_ job: Job) {
        jobs.removeAll { $0 === job }
        job.task.cancel()
    }

    private func start(_ range: Range<Int64>, _ reason: Int) {
        var request = URLRequest(url: url)
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        request.setValue("bytes=\(range.lowerBound)-\(range.upperBound - 1)", forHTTPHeaderField: "Range")
        // Otherwise the bytes that are counted aren't those of the file.
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        let job = Job(self, range, reason)
        job.task = Self.session.dataTask(with: request)
        job.task.priority = reason <= 1 ? URLSessionTask.highPriority : reason <= 3 ? URLSessionTask.defaultPriority : URLSessionTask.lowPriority
        job.task.delegate = job
        jobs.append(job)
        job.task.resume()
    }

    private func answered(_ job: Job, _ response: URLResponse) -> Bool {
        gate.withLock {
            guard jobs.contains(where: { $0 === job }), let http = response as? HTTPURLResponse else { return false }
            let total = http.value(forHTTPHeaderField: "Content-Range")?.split(separator: "/").last.flatMap { Int64($0) }
            // A server that doesn't know about parts sends everything, which is no use for anything but the start.
            guard http.statusCode == 206, total == nil || total == size, http.value(forHTTPHeaderField: "Content-Range")?.hasPrefix("bytes \(job.range.lowerBound)-") != false else {
                if http.statusCode == 429 || http.statusCode >= 500 {
                    // That can pass, unless it has never been any different.
                    if have.count == 0, failures > 3 { trouble = .refused(http.statusCode); gate.broadcast() }
                    return false
                }
                trouble = http.statusCode == 200 || http.statusCode == 206 || http.statusCode == 416 ? .changed : .refused(http.statusCode)
                gate.broadcast()
                return false
            }
            // Bytes of two different files don't belong in one.
            // Another address can leave one of the two out, or mark it as weak.
            var new: [String: String] = [:]
            for name in ["Last-Modified", "ETag"] { new[name] = http.value(forHTTPHeaderField: name).map { $0.hasPrefix("W/") ? String($0.dropFirst(2)) : $0 } }
            if let name = ["Last-Modified", "ETag"].first(where: { stamps[$0] != nil && new[$0] != nil }), stamps[name] != new[name] { trouble = .changed; gate.broadcast(); return false }
            stamps.merge(new) { known, _ in known }
            let now = Self.now
            // Nothing came in while this was on its way, which says nothing about the speed.
            if !jobs.contains(where: { $0.hasAnswered && !$0.rest.isEmpty }) { lastByte = now }
            job.hasAnswered = true
            mind.delay += (min(2, now - job.began) - mind.delay) * 0.25
            return true
        }
    }

    private func received(_ job: Job, _ data: Data) {
        // Only this queue moves a request on. Writing can take a moment, and nobody has to wait for that.
        let at = job.at, count = min(data.count, job.rest.count)
        guard count > 0, !isBroken else { return }
        var written = 0
        data.withUnsafeBytes { bytes in
            while written < count {
                let step = pwrite(file, bytes.baseAddress! + written, count - written, off_t(at) + off_t(written))
                if step <= 0 { break }
                written += step
            }
        }
        gate.withLock {
            guard !isClosed, trouble == nil else { return }
            guard written == count else { trouble = .noSpace; gate.broadcast(); return }
            have.insert(at ..< at + Int64(count))
            job.at += Int64(count)
            failures = 0
            measure(count)
            if have.count > mind.room { tidy() }
            if isWaitingForLine, jobs.count < lanes, jobs.reduce(0, { $0 + Int64($1.rest.count) }) < underwayLimit { arrange() }
            if !needs.isEmpty { gate.broadcast() }
        }
    }

    /// How fast the line is, going by what comes in while something is asked for.
    private func measure(_ count: Int) {
        let now = Self.now
        windowTime += now - lastByte
        windowBytes += count
        lastByte = now
        // A little of it always comes at once, from what the system had put aside. It takes some more to tell.
        guard windowTime > 0.2 || windowBytes >= 512 << 10 else { return }
        let seen = min(125_000_000, Double(windowBytes) / max(0.004, windowTime))
        // A pause on the way says less than what came through.
        mind.rate += (seen - mind.rate) * (seen > mind.rate ? 0.4 : 0.25)
        windowTime = 0
        windowBytes = 0
    }

    private func ended(_ job: Job, _ error: Error?) {
        gate.withLock {
            // Those that were dropped are nobody's business any more.
            guard jobs.contains(where: { $0 === job }) else { return }
            jobs.removeAll { $0 === job }
            guard !isClosed, trouble == nil else { return }
            if job.at < job.range.upperBound {
                // It broke off. The first time it's tried again at once, and then less and less often. Several at the same time are one failure.
                if job.began >= failedAt { failures += 1; failedAt = Self.now }
                if notBefore > Self.now { return }
                if failures > 1 {
                    // Nobody is waiting while it's paused, so it's not in a hurry then.
                    let wait = min(needs.isEmpty && !mind.isPlaying ? 30 : 2, 0.15 * pow(2, Double(min(failures, 12) - 1)))
                    notBefore = Self.now + wait
                    retry?.cancel()
                    let next = DispatchWorkItem { [weak self] in guard let self else { return }; gate.withLock { self.notBefore = 0; self.arrange() } }
                    retry = next
                    DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + wait, execute: next)
                    return
                }
            }
            arrange()
        }
    }

    // MARK: Clearing up

    /// Lets go of what's furthest away. What was just watched goes a little earlier than what's still to come.
    private func tidy() {
        guard let film else { return }
        let here = film.start(of: mind.place, text: mind.readsText), goal = mind.room / 10 * 9
        var kept = Spans(film.pins + mind.wishes(in: film, at: Self.now).map(\.range))
        for job in jobs { kept.insert(job.range) }
        // In pieces, so that no more goes than has to.
        let piece = max(1 << 20, mind.room / 64)
        var loose: [(range: Range<Int64>, distance: Int64)] = []
        for one in have.all {
            for gap in kept.gaps(in: one) {
                var at = gap.lowerBound
                while at < gap.upperBound {
                    let next = min(gap.upperBound, (at / piece + 1) * piece), part = at ..< next
                    loose.append((part, part.upperBound <= here ? (here - part.lowerBound) / 2 * 3 : part.lowerBound - here))
                    at = next
                }
            }
        }
        for (range, _) in loose.sorted(by: { $0.distance > $1.distance }) {
            guard have.count > goal else { break }
            have.remove(range)
            // Only whole blocks can be given back. The rest is overwritten when it's fetched again.
            let from = (range.lowerBound + 4095) / 4096 * 4096, to = range.upperBound / 4096 * 4096
            if to > from { var hole = fpunchhole_t(fp_flags: 0, reserved: 0, fp_offset: off_t(from), fp_length: off_t(to - from)); _ = fcntl(file, F_PUNCHHOLE, &hole) }
        }
    }
}

extension Spans {
    init(_ ranges: [Range<Int64>]) { for range in ranges { insert(range) } }
}
