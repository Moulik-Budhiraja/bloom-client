import ImageIO
import os
import SwiftUI

/// Loads, downsamples and caches artwork off the main thread, what's on the screen before what might be next.
actor ImageLoader {
    static let shared = ImageLoader()

    /// How soon a picture is needed.
    enum Urgency: Int, Comparable, Sendable {
        /// Nice to have, and big.
        case last
        /// Further along than what's on the screen.
        case later
        /// Belongs to the page behind something that's on the screen.
        case soon
        /// Belongs to the page behind what's being pointed at.
        case next
        /// On the screen.
        case now
        /// The big one a page opens with.
        case page
        static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
    }

    /// Decoded images, readable without suspending so that cached artwork appears on the first frame.
    nonisolated(unsafe) private static let memory = cache(megabytes: Platform.isMac ? 120 : 60)
    /// The ones that fill a window. A single one takes as much as twenty posters, and would push those out.
    nonisolated(unsafe) private static let large = cache(megabytes: Platform.isMac ? 70 : 40)
    private static let largeCost = 8 << 20
    /// The longest side of the biggest screen. A picture with more in it only takes more memory.
    nonisolated(unsafe) static var screen = 3840
    /// How long everything further along leaves the connection to the picture a page opens with. That one may never come.
    nonisolated(unsafe) static var pagePatience = Duration.seconds(4)

    private static func cache(megabytes: Int) -> NSCache<NSURL, CGImage> {
        let cache = NSCache<NSURL, CGImage>()
        cache.totalCostLimit = megabytes << 20
        return cache
    }

    private struct Job {
        var urgency: Urgency
        let order: Int
        /// The URL it's asked for at, which is another one once the server is reached at another address.
        private(set) var place: URL
        /// Where that comes from.
        private(set) var source: String
        var headers: [String: String] = [:]
        /// A sheet of small pictures, which has to keep its size.
        var isSheet = false
        var waiting: [UUID: Waiter] = [:]
        /// Fetched ahead of time. Only the disk keeps it until someone asks for the picture itself.
        var isAhead = false
        var isRunning = false
        /// Gone once it was cut short, to go on at another address.
        var load: Task<Void, Never>?
        /// The connection failed, so it takes no place until it's asked for again.
        var isHeld = false
        /// How often the connection failed for it, and how often it was asked for again while others came.
        var misses = 0, chances = 0
        /// When a page asked for it to open with.
        var asked: ContinuousClock.Instant?
        var isOverdue: Bool { asked.map { $0.duration(to: .now) >= ImageLoader.pagePatience } ?? false }

        init(_ url: URL, _ urgency: Urgency, order: Int) {
            self.urgency = urgency
            self.order = order
            place = url
            source = Source.name(url)
        }

        /// How it went at the old address says nothing about the new one, so it starts over there.
        mutating func go(to place: URL) {
            guard place != self.place else { return }
            self.place = place
            source = Source.name(place)
            misses = 0
            chances = 0
        }

        /// What's needed soonest goes first, and of that what never failed. An old page's covers would hold up a new page otherwise.
        func goesBefore(_ other: Job) -> Bool { (other.urgency, min(misses, 1), order) < (urgency, min(other.misses, 1), other.order) }
    }

    private struct Waiter {
        let answer: CheckedContinuation<CGImage?, Never>
        /// Told each time the connection fails. Whoever doesn't ask to be told gets nothing then, and doesn't wait.
        let unreached: (@MainActor @Sendable () -> Void)?
    }

    /// What asking for a picture came to.
    private enum Answer: Sendable {
        case data(Data), none
        /// Nothing is known about the picture, because the server couldn't be reached.
        case unreached
    }

    /// Where pictures come from: the server, and the internet for titles it doesn't have. That one can be reached says nothing about the other.
    private struct Source {
        /// How long pictures that couldn't be reached wait before the next try, in seconds. It doubles for as long as nothing comes through.
        var pause = 1.0
        var pauseTask: Task<Void, Never>?
        /// From when on an answer may have a few others asked for again, and from when on all of them.
        var nextFew = ContinuousClock.now, nextAll = ContinuousClock.now

        /// What the server has no picture of takes both, the server to look for one and the internet to get it.
        static func name(_ url: URL) -> String { MissingArtwork.isMissing(url) ? "missing" : "\(url.host() ?? ""):\(url.port ?? 0)" }
    }

    /// Notices whether the answer came over the connection. A picture kept on the disk says nothing about it.
    private final class Origin: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        private(set) var isSource = false
        func urlSession(_: URLSession, task _: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
            isSource = isSource || metrics.transactionMetrics.contains { $0.resourceFetchType == .networkLoad }
        }
    }

    private let session: URLSession
    private var jobs: [URL: Job] = [:]
    private var orders = 0
    private var running = 0
    private var fetched = Set<URL>()
    /// Set while a video plays, which needs the connection for itself.
    private var isResting = false
    /// Whether someone can see the app. That's known right away, because going and coming back in quick succession could get here the other way round.
    private enum Sight { case seen, hidden, returning }
    private nonisolated let sight = OSAllocatedUnfairLock(initialState: Sight.seen)
    private var isAway: Bool { sight.withLock { $0 != .seen } }
    private var sources: [String: Source] = [:]

    init(configuration: URLSessionConfiguration? = nil) {
        if let configuration { session = URLSession(configuration: configuration); return }
        let configuration = URLSessionConfiguration.default
        let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appending(path: (Bundle.main.bundleIdentifier ?? "Bloom") + "/Artwork")
        // Every artwork URL carries the image's tag, so a cached copy never goes stale.
        configuration.urlCache = URLCache(memoryCapacity: 4 << 20, diskCapacity: 2 << 30, directory: folder)
        configuration.requestCachePolicy = .returnCacheDataElseLoad
        configuration.httpMaximumConnectionsPerHost = 10
        session = URLSession(configuration: configuration)
    }

    // MARK: One server with a few addresses

    /// The addresses of the account in use, the one it's reached at first. Only these count as one server, because a copy of it
    /// on another computer has the same IDs and may have other pictures.
    private static let known = OSAllocatedUnfairLock(initialState: [String]())
    nonisolated static var addresses: [String] { known.withLock { $0 } }

    nonisolated static func use(_ addresses: [URL]) {
        let before = known.withLock { known in
            defer { known = addresses.map { $0.absoluteString }.map { $0.hasSuffix("/") ? String($0.dropLast()) : $0 } }
            return known.count
        }
        // One that's left alone may not be where everything went. With only one all along there's nothing to move.
        if max(before, addresses.count) > 1 { Task { await shared.follow() } }
    }

    /// A picture's URL at each of the server's addresses, the one in use first. Every copy is kept under the URL it came from and
    /// looked for under all of these. There are none for a picture without a tag, which can change without its URL changing.
    nonisolated static func places(_ url: URL) -> [URL] {
        let addresses = addresses
        guard addresses.count > 1, let query = url.query(percentEncoded: true) else { return [] }
        // An empty tag can outlive the picture. Split before decoding so a value cannot introduce another field.
        guard query.split(separator: "&").contains(where: { field in
            if field.hasPrefix("tag=") { return field != "tag=" }
            return field.hasPrefix("missing=") && field != "missing="
        }) else { return [] }
        let text = url.absoluteString
        // One address can be the beginning of another.
        guard let own = addresses.filter({ text.hasPrefix($0 + "/") }).max(by: { $0.count < $1.count }) else { return [] }
        return addresses.compactMap { URL(string: $0 + text.dropFirst(own.count)) }
    }

    nonisolated static func isSame(_ a: URL, _ b: URL) -> Bool { a == b || places(b).contains(a) }

    /// Where a picture is asked for now. With only one address left there are no places. One that has moved has its URL there all the same, as the one it began with or the one it went to.
    private func place(_ url: URL, _ job: Job) -> URL {
        if let place = Self.places(url).first { return place }
        guard job.place != url else { return url }
        let addresses = Self.addresses
        // Both can begin with the address that's left. The longer one is from another below it.
        return [url, job.place].filter { url in addresses.contains { url.absoluteString.hasPrefix($0 + "/") } }.min { $0.absoluteString.count < $1.absoluteString.count } ?? job.place
    }

    /// The server is reached at another address now. What's under way may never come through the old one, so it's asked for at the new one.
    /// What couldn't be reached at the old one is too, without waiting any longer.
    func follow() {
        let isHidden = sight.withLock { $0 == .hidden }
        var left = Set<String>()
        for (url, job) in jobs {
            let place = place(url, job)
            guard place != job.place else { continue }
            if job.isRunning {
                // It goes on as soon as this has ended.
                job.load?.cancel()
                jobs[url]?.load = nil
                renewPatience(url)
                continue
            }
            left.insert(job.source)
            go(url, to: place)
            // Nothing is asked for again while nobody can see it. Its miss gets it asked for once someone can.
            if job.isHeld, isHidden { jobs[url]?.misses = 1 } else { jobs[url]?.isHeld = false }
        }
        for name in left { wait(name) }
        start()
    }

    /// Whether a picture that didn't come goes on at another address. It wasn't the picture and it wasn't the connection, so nobody is told and it doesn't count.
    private func goesOn(_ url: URL) -> Bool {
        guard let job = jobs[url], job.isAhead || !job.waiting.isEmpty else { return false }
        let place = place(url, job)
        guard job.load == nil || place != job.place else { return false }
        running -= 1
        jobs[url]?.isRunning = false
        go(url, to: place)
        wait(job.source)
        start()
        return true
    }

    private func go(_ url: URL, to place: URL) {
        guard let job = jobs[url], job.place != place else { return }
        jobs[url]?.go(to: place)
        renewPatience(url)
    }

    /// The old address may have used up the time that a page's big picture has to itself.
    private func renewPatience(_ url: URL) {
        guard jobs[url]?.asked != nil else { return }
        jobs[url]?.asked = ContinuousClock.now
        startAfterPatience()
    }

    /// What a picture is in line as, which can be its URL from before the address changed.
    private func name(_ url: URL) -> URL { jobs[url] != nil ? url : Self.places(url).first { jobs[$0] != nil } ?? url }

    /// The file, if it's on this device already.
    private nonisolated static func saved(_ urls: [URL], _ session: URLSession) -> Data? {
        guard !urls.isEmpty, let cache = session.configuration.urlCache else { return nil }
        for url in urls { if let found = cache.cachedResponse(for: URLRequest(url: url)), (found.response as? HTTPURLResponse)?.statusCode == 200 { return found.data } }
        return nil
    }

    // MARK: Pictures

    /// Each place is looked at only once, because memory can let go of a picture between two looks.
    nonisolated static func cached(_ url: URL) -> CGImage? {
        if let image = inMemory(url) { return image }
        for place in places(url) { if let image = inMemory(place) { return image } }
        return nil
    }

    private nonisolated static func inMemory(_ url: URL) -> CGImage? { memory.object(forKey: url as NSURL) ?? large.object(forKey: url as NSURL) }

    nonisolated static func keep(_ image: CGImage, _ url: URL) {
        let cost = image.bytesPerRow * image.height
        (cost > largeCost ? large : memory).setObject(image, forKey: url as NSURL, cost: cost)
    }

    /// The picture, decoded. Giving up on it before its turn takes it out of the line.
    /// - Parameter unreached: Waits for the connection to come back when it fails, and is told that it did. Without it there's no picture then.
    func image(_ url: URL, _ urgency: Urgency = .now, headers: [String: String] = [:], isSheet: Bool = false, unreached: (@MainActor @Sendable () -> Void)? = nil) async -> CGImage? {
        if let image = Self.cached(url) { return image }
        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled else { return continuation.resume(returning: nil) }
                let url = name(url)
                var job = jobs[url] ?? newJob(url, urgency)
                job.waiting[id] = Waiter(answer: continuation, unreached: unreached)
                job.isHeld = false
                job.urgency = max(job.urgency, urgency)
                if !job.isRunning { job.headers = headers }
                if isSheet { job.isSheet = true }
                if urgency == .page, job.asked == nil { job.asked = ContinuousClock.now; startAfterPatience() }
                jobs[url] = job
                start()
            }
        } onCancel: { Task { await self.giveUp(id) } }
    }

    /// Decodes a picture that's on this device already, on the thread that asks.
    nonisolated static func warm(_ url: URL) {
        guard cached(url) == nil else { return }
        let places = places(url)
        guard let data = saved(places.isEmpty ? [url] : places, shared.session), let image = decode(data, maxPixels: screen) else { return }
        keep(image, url)
    }

    /// Brings pictures onto this device without decoding them, in the order given.
    func fetch(_ urls: [URL], _ urgency: Urgency) {
        for url in urls where !has(url) {
            let url = name(url)
            var job = jobs[url] ?? newJob(url, urgency)
            job.isAhead = true
            job.isHeld = false
            job.urgency = max(job.urgency, urgency)
            jobs[url] = job
        }
        start()
    }

    /// Nothing is fetched ahead of time any more, because the connection costs money now. What's under way may still come, but doesn't go on at another address.
    func dropAhead() {
        for (url, job) in jobs where job.isAhead { if job.isRunning || !job.waiting.isEmpty { jobs[url]?.isAhead = false } else { jobs[url] = nil } }
    }

    /// Moves pictures up that came onto the screen while they waited, or down again when they left it. One that's waited for somewhere else too stays up.
    func move(_ urls: [URL], _ urgency: Urgency) {
        for url in urls.map({ name($0) }) { if let job = jobs[url], job.urgency < urgency || job.waiting.count == 1 { jobs[url]?.urgency = urgency } }
        start()
    }

    func rest(_ on: Bool) {
        isResting = on
        start()
    }

    private func newJob(_ url: URL, _ urgency: Urgency) -> Job {
        orders += 1
        return Job(url, urgency, order: orders)
    }

    /// The job is found by who's waiting. What it's in line as depends on the addresses, which can be another account's by now.
    private func giveUp(_ id: UUID) {
        guard let url = jobs.first(where: { $0.value.waiting[id] != nil })?.key, var job = jobs[url], let waiter = job.waiting.removeValue(forKey: id) else { return }
        waiter.answer.resume(returning: nil)
        if job.waiting.isEmpty, !job.isRunning, !job.isAhead { jobs[url] = nil } else {
            if job.waiting.isEmpty { job.urgency = min(job.urgency, .soon) }
            jobs[url] = job
        }
        if job.misses > 0 { wait(job.source) }
    }

    private func startAfterPatience() { Task { try? await Task.sleep(for: Self.pagePatience); start() } }

    private var isPageOpening: Bool { jobs.values.contains { $0.urgency == .page && !$0.isHeld && !$0.isOverdue } }
    /// A page's picture that still isn't here after that takes no place from the few that go at a time.
    private var overdue: Int { jobs.values.count { $0.isRunning && $0.isOverdue } }

    /// What's on the screen may use every connection. Everything else goes a few at a time, and only once nothing on the screen is waiting.
    /// While a video plays, what nobody waits for doesn't go at all.
    private func start() {
        let isResting = isResting
        while let (url, job) = jobs.lazy.filter({ !$0.value.isRunning && !$0.value.isHeld && !(isResting && $0.value.urgency < .next && $0.value.waiting.isEmpty) }).min(by: { $0.value.goesBefore($1.value) }) {
            guard running < (job.urgency >= .now ? 12 : job.urgency == .next ? 6 : 3 + overdue), job.urgency >= .next || !isPageOpening else { return }
            jobs[url]?.isRunning = true
            running += 1
            let headers = job.headers, session = session, place = place(url, job)
            go(url, to: place)
            jobs[url]?.load = Task.detached(priority: job.urgency >= .next ? .userInitiated : .utility) {
                let origin = Origin()
                let answer = await Self.ask(place, headers: headers, session: session, origin)
                await self.arrived(url, answer, isFromSource: origin.isSource && !place.isFileURL)
            }
        }
    }

    private func arrived(_ url: URL, _ answer: Answer, isFromSource: Bool) async {
        if case .data = answer {} else if goesOn(url) { return }
        if case .unreached = answer { return hold(url) }
        let couldntBefore = (jobs[url]?.misses ?? 0) > 0
        jobs[url]?.misses = 0
        if isFromSource || couldntBefore, let source = jobs[url]?.source { answered(source, isBack: couldntBefore) }
        guard case let .data(data) = answer else { return finish(url, nil) }
        fetched.insert(jobs[url]?.place ?? url)
        guard let job = jobs[url], !job.waiting.isEmpty else { return finish(url, nil) }
        finish(url, await Task.detached(priority: .userInitiated) { Self.decode(data, maxPixels: job.isSheet ? nil : Self.screen) }.value)
    }

    private func finish(_ url: URL, _ image: CGImage?) {
        running -= 1
        guard let job = jobs.removeValue(forKey: url) else { return start() }
        if let image { Self.keep(image, job.place) }
        for waiter in job.waiting.values { waiter.answer.resume(returning: image) }
        start()
    }

    // MARK: When the connection fails

    /// The others from there may be reached now too. A few are tried, and all of them when this one couldn't be reached before either.
    private func answered(_ name: String, isBack: Bool) {
        endPause(name)
        // As long as some come that didn't before, the rest may only lack room. Some servers take so many requests at a time.
        if isBack { for (url, job) in jobs where job.source == name && job.chances > 0 { jobs[url]?.chances = 0 } }
        // Answers close together count as one, and the next try is a second away then. Such a server would only turn the others down again.
        let source = sources[name] ?? Source()
        if !isAway, .now >= (isBack ? source.nextAll : source.nextFew), jobs.values.contains(where: { $0.isHeld && $0.source == name }) { release(name, all: isBack, isThere: true) }
        wait(name)
    }

    /// Asks again for a few from each place. The first that comes brings the others from there.
    /// - Parameter gone: An address that isn't used any more, and may not answer for a minute.
    func again(except gone: URL? = nil) {
        sight.withLock { if $0 == .returning { $0 = .seen } }
        guard !isAway else { return }
        for name in Set(jobs.values.lazy.filter { $0.misses > 0 }.map(\.source)) where name != gone.map(Source.name) {
            endPause(name)
            release(name)
        }
    }

    /// Nothing is asked for again while nobody can see it.
    nonisolated func away(_ on: Bool) {
        sight.withLock { $0 = on ? .hidden : .seen }
        Task { await awayChanged() }
    }

    /// Someone can see the app again, but the server may have another address by now. `again` is called once that's known.
    nonisolated func returning() { sight.withLock { $0 = .returning } }

    private func awayChanged() { if isAway { for name in sources.keys { endPause(name) } } else { again() } }

    private func endPause(_ name: String) {
        sources[name]?.pauseTask?.cancel()
        sources[name]?.pauseTask = nil
        sources[name]?.pause = 1
    }

    /// - Parameter isThere: Something from there just came, so it's down to the picture if it fails now.
    private func release(_ name: String, all: Bool = false, isThere: Bool = false) {
        // The ones that were tried least go first, so that one that never comes doesn't stand in for all of them.
        let held = jobs.filter { $0.value.isHeld && $0.value.source == name }.sorted { ($0.value.misses, $0.value.order) < ($1.value.misses, $1.value.order) }
        // Where nothing answers, each try takes up its place for a minute.
        let underWay = jobs.values.count { $0.isRunning && $0.misses > 0 && $0.source == name }
        for (url, _) in all ? held : Array(held.prefix(max(0, min(3, 6 - underWay)))) {
            jobs[url]?.isHeld = false
            if isThere { jobs[url]?.chances += 1 }
        }
        let next = ContinuousClock.now + .seconds(1)
        sources[name, default: Source()].nextFew = next
        if all { sources[name]?.nextAll = next }
        start()
    }

    /// Keeps a picture in the line that couldn't be reached, for those who wait for the connection.
    private func hold(_ url: URL) {
        running -= 1
        guard var job = jobs[url] else { return start() }
        defer { wait(job.source); start() }
        // When it fails time after time while others come, it's the picture.
        let isHopeless = job.chances >= 5
        for (id, waiter) in job.waiting where isHopeless || waiter.unreached == nil {
            job.waiting[id] = nil
            waiter.answer.resume(returning: nil)
        }
        guard !job.waiting.isEmpty else { return jobs[url] = nil }
        let told = job.waiting.values.compactMap(\.unreached)
        Task { @MainActor in for tell in told { tell() } }
        job.isRunning = false
        job.isAhead = false
        job.isHeld = true
        job.misses += 1
        jobs[url] = job
    }

    /// There's one pause for all from the same place, and none once nobody waits for them any more.
    private func wait(_ name: String) {
        guard jobs.values.contains(where: { $0.misses > 0 && $0.source == name }) else { return endPause(name) }
        var source = sources[name] ?? Source()
        guard source.pauseTask == nil, !isAway, jobs.values.contains(where: { $0.isHeld && $0.source == name }) else { return }
        let seconds = source.pause
        source.pause = min(300, seconds * 2)
        source.pauseTask = Task {
            try? await Task.sleep(for: .seconds(seconds), tolerance: .seconds(seconds / 10))
            guard !Task.isCancelled else { return }
            sources[name]?.pauseTask = nil
            release(name)
        }
        sources[name] = source
    }

    // MARK: The files

    /// The file itself, straight away and without a place in the line.
    func data(_ url: URL, headers: [String: String] = [:]) async -> Data? {
        guard case let .data(data) = await Self.ask(url, headers: headers, session: session) else { return nil }
        return data
    }

    /// The server may take long to make a picture. The internet has it ready, and a network that lets nothing through to there would take up all places for a minute.
    private static let patience = 15.0

    /// A server that's starting says 503, and a proxy in front of one that's down says 502 or 504. With a 500 it's the picture that the server can't make.
    nonisolated static func isUnreached(_ status: Int) -> Bool { status > 500 || status == 429 }

    nonisolated private static func ask(_ url: URL, headers: [String: String], session: URLSession, _ origin: Origin? = nil) async -> Answer {
        if !MissingArtwork.isMissing(url) {
            if let saved = saved(places(url), session) { return .data(saved) }
            var request = URLRequest(url: url, timeoutInterval: url.host() == "image.tmdb.org" ? patience : 60)
            for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
            guard let (data, response) = try? await session.data(for: request, delegate: origin) else { return url.isFileURL ? .none : .unreached }
            guard let status = (response as? HTTPURLResponse)?.statusCode, status != 200 else { return .data(data) }
            if isUnreached(status) { return .unreached }
        }
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
        let width = query?.first { ["maxWidth", "fillWidth"].contains($0.name) }?.value.flatMap(Int.init)
        var answer = Answer.none
        for wanted in MissingArtwork.wanted(url) {
            // Another lookup would be cancelled at once too, and leave everyone else who needs it with nothing.
            if Task.isCancelled { return .unreached }
            do {
                guard let found = try await MissingArtwork.shared.url(wanted, width: width) else { continue }
                let (data, response) = try await session.data(for: URLRequest(url: found, timeoutInterval: patience), delegate: origin)
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                if status == 200 { return .data(data) }
                if isUnreached(status) { answer = .unreached }
            } catch { answer = .unreached }
        }
        return answer
    }

    nonisolated static func decode(_ data: Data, maxPixels: Int?) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        var options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
        ]
        if let maxPixels {
            options[kCGImageSourceThumbnailMaxPixelSize] = maxPixels
        } else {
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
            let width = properties?[kCGImagePropertyPixelWidth] as? Int ?? 4096
            let height = properties?[kCGImagePropertyPixelHeight] as? Int ?? 4096
            options[kCGImageSourceThumbnailMaxPixelSize] = max(width, height)
        }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    nonisolated static func clear() {
        forget()
        Task { await shared.clearDisk() }
    }

    /// Lets go of the decoded copies when memory runs short.
    nonisolated static func forget() {
        memory.removeAllObjects()
        large.removeAllObjects()
    }

    /// Whether a picture is on this device, as far as that's known without looking for it on the disk. What takes longest comes last, because all the covers of a library are asked about at once.
    func has(_ url: URL) -> Bool { fetched.contains(url) || Self.places(url).contains(where: fetched.contains) || Self.cached(url) != nil }

    private func clearDisk() {
        fetched = []
        session.configuration.urlCache?.removeAllCachedResponses()
    }
}

/// Decodes the small blurred previews that Jellyfin stores with each image.
enum BlurHash {
    private static let digits: [Character: Int] = Dictionary(uniqueKeysWithValues:
        "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz#$%*+,-.:;=?@[]^_{|}~".enumerated().map { ($1, $0) })
    nonisolated(unsafe) private static let cache = NSCache<NSString, CGImage>()

    private static func value(_ text: Substring) -> Int? {
        text.reduce(0 as Int?) { total, character in
            guard let total, let digit = digits[character] else { return nil }
            return total * 83 + digit
        }
    }

    static func image(_ hash: String, width: Int = 24, height: Int = 24) -> CGImage? {
        if let image = cache.object(forKey: hash as NSString) { return image }
        guard hash.count >= 6, let size = value(hash.prefix(1)) else { return nil }
        let columns = size % 9 + 1, rows = size / 9 + 1
        guard hash.count == 4 + 2 * columns * rows, let maximum = value(hash.dropFirst().prefix(1)), let average = value(hash.dropFirst(2).prefix(4)) else { return nil }
        let scale = Float(maximum + 1) / 166

        func linear(_ value: Int) -> Float {
            let v = Float(value) / 255
            return v <= 0.04045 ? v / 12.92 : powf((v + 0.055) / 1.055, 2.4)
        }
        func signed(_ value: Int) -> Float {
            let v = (Float(value) - 9) / 9
            return copysignf(v * v, v) * scale
        }

        var colors: [SIMD3<Float>] = [SIMD3(linear(average >> 16), linear(average >> 8 & 255), linear(average & 255))]
        for index in 1 ..< max(1, columns * rows) {
            guard let v = value(hash.dropFirst(4 + index * 2).prefix(2)) else { return nil }
            colors.append(SIMD3(signed(v / 361), signed(v / 19 % 19), signed(v % 19)))
        }

        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0 ..< height {
            for x in 0 ..< width {
                var color = SIMD3<Float>()
                for row in 0 ..< rows {
                    for column in 0 ..< columns {
                        let basis = cosf(.pi * Float(x) * Float(column) / Float(width)) * cosf(.pi * Float(y) * Float(row) / Float(height))
                        color += colors[row * columns + column] * basis
                    }
                }
                for channel in 0 ..< 3 {
                    let v = min(1, max(0, color[channel]))
                    let encoded = v <= 0.0031308 ? v * 12.92 : 1.055 * powf(v, 1 / 2.4) - 0.055
                    pixels[(y * width + x) * 4 + channel] = UInt8(encoded * 255 + 0.5)
                }
            }
        }
        guard let provider = CGDataProvider(data: Data(pixels) as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else { return nil }
        cache.setObject(image, forKey: hash as NSString)
        return image
    }
}
