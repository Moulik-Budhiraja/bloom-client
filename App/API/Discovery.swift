import Foundation
import os

struct FoundServer: Codable, Hashable, Identifiable, Sendable {
    var address: String
    var id: String
    var name: String
    /// Where the answer came from. Servers announce their public address, which not every network can look up.
    var sender: String?

    enum CodingKeys: String, CodingKey { case address = "Address", id = "Id", name = "Name" }

    var urls: [URL] {
        var result = Discovery.candidates(for: address)
        if let sender, let direct = URL(string: "http://\(sender):8096"), !result.contains(direct) { result.append(direct) }
        return result
    }
}

/// Finds servers on the local network with Jellyfin's UDP broadcast. iPhone and iPad apps need Apple's permission to
/// broadcast, so there every address nearby is asked one by one as well.
enum Discovery {
    static func search(for duration: Double = 3) -> AsyncStream<FoundServer> {
        AsyncStream { continuation in
            let thread = Thread {
                defer { continuation.finish() }
                let handle = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
                guard handle >= 0 else { return }
                defer { close(handle) }
                var yes: Int32 = 1
                setsockopt(handle, SOL_SOCKET, SO_BROADCAST, &yes, socklen_t(MemoryLayout<Int32>.size))
                var wait = timeval(tv_sec: 0, tv_usec: 300_000)
                setsockopt(handle, SOL_SOCKET, SO_RCVTIMEO, &wait, socklen_t(MemoryLayout<timeval>.size))

                let message = Array("who is JellyfinServer?".utf8)
                let end = Date().addingTimeInterval(duration)
                var nextSend = Date.distantPast
                var seen = Set<String>()
                var buffer = [UInt8](repeating: 0, count: 4096)
                while Date() < end {
                    if Date() >= nextSend {
                        for target in targets() {
                            var address = sockaddr_in()
                            address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
                            address.sin_family = sa_family_t(AF_INET)
                            address.sin_port = in_port_t(7359).bigEndian
                            address.sin_addr = target
                            withUnsafePointer(to: &address) { pointer in
                                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                                    _ = sendto(handle, message, message.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                                }
                            }
                        }
                        nextSend = Date().addingTimeInterval(1)
                    }
                    var from = sockaddr_in(), size = socklen_t(MemoryLayout<sockaddr_in>.size)
                    let count = withUnsafeMutablePointer(to: &from) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { recvfrom(handle, &buffer, buffer.count, 0, $0, &size) } }
                    guard count > 0, var server = try? JSONDecoder().decode(FoundServer.self, from: Data(buffer[..<count])) else { continue }
                    server.sender = String(cString: inet_ntoa(from.sin_addr))
                    if seen.insert(server.id).inserted { continuation.yield(server) }
                }
            }
            thread.start()
        }
    }

    /// The other addresses in the same block of 256, which is as large as home networks usually are.
    static func neighbours(of address: in_addr) -> [in_addr] {
        let own = UInt32(bigEndian: address.s_addr)
        return (1...254).map { own & 0xFFFF_FF00 | $0 }.filter { $0 != own }.map { in_addr(s_addr: $0.bigEndian) }
    }

    private static func targets() -> [in_addr] {
        var result = [in_addr(s_addr: INADDR_BROADCAST), in_addr(s_addr: inet_addr("127.0.0.1"))]
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return result }
        defer { freeifaddrs(list) }
        var current = list
        while let entry = current {
            defer { current = entry.pointee.ifa_next }
            guard entry.pointee.ifa_flags & UInt32(IFF_BROADCAST) != 0, let address = entry.pointee.ifa_dstaddr,
                  address.pointee.sa_family == sa_family_t(AF_INET) else { continue }
            address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { result.append($0.pointee.sin_addr) }
            #if os(iOS)
            // Wi-Fi and wired networks, but not the phone network.
            if String(cString: entry.pointee.ifa_name).hasPrefix("en"), let own = entry.pointee.ifa_addr {
                own.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { result += neighbours(of: $0.pointee.sin_addr) }
            }
            #endif
        }
        return result
    }

    static func reach(_ urls: [URL], patience: Double = 1.5, accepts: @escaping @Sendable (PublicInfo) -> Bool = { _ in true }) async throws -> (info: PublicInfo, url: URL) {
        try await first(of: urls, patience: patience) { url in
            let info = try await JellyfinClient.publicInfo(at: url)
            guard accepts(info) else { throw JellyfinError.notJellyfin }
            return info
        }
    }

    private enum Reply<Answer: Sendable>: Sendable { case answer(Int, Answer), failure(Int, any Error), patienceOver }

    /// Asks every address at once and settles on the earliest in the list that answers. One that answers late or never holds the others up for a moment at most.
    static func first<Answer: Sendable>(of urls: [URL], patience: Double = 1.5, ask: @escaping @Sendable (URL) async throws -> Answer) async throws -> (info: Answer, url: URL) {
        return try await withThrowingTaskGroup(of: Reply<Answer>.self) { group in
            defer { group.cancelAll() }
            for (index, url) in urls.enumerated() {
                group.addTask { do { return .answer(index, try await ask(url)) } catch { return .failure(index, error) } }
            }
            var waiting = Set(urls.indices), best: (index: Int, info: Answer)?, problem: (any Error)?
            while let event = try await group.next() {
                switch event {
                case .answer(let index, let info):
                    waiting.remove(index)
                    if best == nil { group.addTask { try? await Task.sleep(for: .seconds(patience)); return .patienceOver } }
                    if best == nil || index < best!.index { best = (index, info) }
                case .failure(let index, let error):
                    waiting.remove(index)
                    // The most telling reason: something else answered, or the system stood in the way.
                    let rank: (any Error) -> Int = { switch $0 as? JellyfinError { case .blocked: 2; case .notJellyfin: 1; default: $0 as? SeerrError == .notSeerr ? 1 : 0 } }
                    if problem.map({ rank(error) > rank($0) }) ?? true { problem = error }
                case .patienceOver:
                    if let best { return (best.info, urls[best.index]) }
                }
                if let best, !waiting.contains(where: { $0 < best.index }) { return (best.info, urls[best.index]) }
                if best == nil, waiting.isEmpty { break }
            }
            throw problem ?? JellyfinError.notJellyfin
        }
    }

    typealias Measurement = (index: Int, info: PublicInfo, seconds: Double)
    typealias Probe = @Sendable (JellyfinClient) async throws -> (info: PublicInfo, seconds: Double)

    static let timed: Probe = { client in
        let start = ContinuousClock.now
        let info = try await client.publicInfo()
        return (info, start.duration(to: .now) / .seconds(1))
    }

    /// Prefer the earliest address among those close to the fastest, even if the first never answered.
    static func preferred(_ answers: [Measurement]) -> Measurement? {
        guard let best = answers.min(by: { $0.seconds < $1.seconds }) else { return nil }
        return answers.sorted { $0.index < $1.index }.first { $0.seconds < max(best.seconds * 1.5, best.seconds + 0.005) } ?? best
    }

    /// Settles on the address that answers quickest, such as the one at home instead of the way round through the internet. Those that are about as quick go by their order, so it doesn't go back and forth between them. The first one is in use, or was until it said nothing.
    ///
    /// A server that was copied to another computer keeps its ID, but the copies don't share sign-ins. So each address is also asked whether it takes the sign-in, and `strangers` are the ones that don't while another does.
    ///
    /// When the first one says nothing while another takes the sign-in, it's most likely out of reach, and there's nothing to compare. A single packet that got lost looks the same, so it's asked once more before it's given up, and has `shortest` seconds at least. `isCompared` tells whether it was measured beside the others.
    static func quickest(_ urls: [URL], patience: Double = 1.5, shortest: Double = 0.5, accepts: @escaping @Sendable (PublicInfo) -> Bool = { _ in true },
                         knows: @escaping @Sendable (URL) async -> Bool? = { _ in true }, probe: @escaping Probe = timed) async throws -> (info: PublicInfo, url: URL, strangers: [URL], isCompared: Bool) {
        func only() async throws -> (PublicInfo, URL, [URL], Bool) { let found = try await reach(urls, accepts: accepts); return (found.info, found.url, [], found.url == urls[0]) }
        guard urls.count > 1 else { return try await only() }
        enum Event: Sendable { case heard, known(Measurement), done(Measurement?), askAgain, silence, patienceOver }
        let strangers = OSAllocatedUnfairLock(initialState: Set<Int>()), began = ContinuousClock.now
        let (events, tell) = AsyncStream.makeStream(of: Event.self)
        @Sendable func measure(_ index: Int, _ url: URL) async -> Measurement? {
            let client = JellyfinClient(base: url)
            var best: Measurement?
            // The first request also has to connect, which says little about the ones after it.
            for _ in 0 ..< 4 {
                guard let (info, seconds) = try? await probe(client), accepts(info) else { return best }
                if best == nil {
                    if index == 0 { tell.yield(.heard) }
                    let isKnown = await knows(url)
                    if isKnown == false { strangers.withLock { _ = $0.insert(index) } }
                    guard isKnown == true else { return nil }
                }
                if seconds < best?.seconds ?? .infinity {
                    let answer = (index, info, seconds)
                    best = answer
                    tell.yield(.known(answer))
                }
            }
            return best
        }
        let answers = await withTaskGroup(of: Void.self) { group -> [Measurement] in
            defer { group.cancelAll() }
            func tellLater(_ event: Event, after seconds: Double) { group.addTask { try? await Task.sleep(for: .seconds(seconds)); tell.yield(event) } }
            for (index, url) in urls.enumerated() { group.addTask { tell.yield(.done(await measure(index, url))) } }
            var known: [Int: Measurement] = [:], found: [Measurement] = [], waiting = urls.count, isHeard = false
            for await event in events {
                switch event {
                case .heard: isHeard = true
                case .known(let answer):
                    let first = known.isEmpty
                    known[answer.index] = answer
                    guard first, !isHeard else { continue }
                    // Half as long again as this one took is enough for one that's there, on a slow line too.
                    let took = began.duration(to: .now) / .seconds(1)
                    tellLater(.askAgain, after: 0.25 - took)
                    tellLater(.silence, after: max(shortest - took, 0.25, min(1.5, took / 2)))
                case .askAgain:
                    if !isHeard { group.addTask { if let info = try? await JellyfinClient.publicInfo(at: urls[0]), accepts(info) { tell.yield(.heard) } } }
                // A quicker reply can arrive after the connection is made but before all four requests finish.
                case .silence: if !isHeard { return Array(known.values) }
                case .done(let answer):
                    waiting -= 1
                    if let answer {
                        // One that takes much longer than this isn't the quickest.
                        if found.isEmpty { tellLater(.patienceOver, after: patience) }
                        found.append(answer)
                    }
                    if waiting == 0 { return found }
                case .patienceOver: return found
                }
            }
            return found
        }
        guard let chosen = preferred(answers) else { return try await only() }
        let others = strangers.withLock { $0 }.sorted().map { urls[$0] }
        return (chosen.info, urls[chosen.index], others, others.contains(urls[0]) || answers.contains { $0.index == 0 })
    }

    /// Turns whatever was typed into addresses worth trying, most likely first.
    static func candidates(for text: String) -> [URL] {
        var typed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        while typed.hasSuffix("/") { typed.removeLast() }
        for suffix in ["/web/index.html", "/web/#", "/web"] where typed.hasSuffix(suffix) { typed.removeLast(suffix.count) }
        if let range = typed.range(of: "/web/") { typed = String(typed[..<range.lowerBound]) }
        guard !typed.isEmpty, !typed.contains(" ") else { return [] }
        if typed.lowercased().hasPrefix("http://") || typed.lowercased().hasPrefix("https://") {
            guard let url = URL(string: typed), let host = url.host(), !host.isEmpty else { return [] }
            var result = [url]
            if url.port == nil, url.scheme?.lowercased() == "http", url.path().isEmpty, let port = URL(string: typed + ":8096") { result.append(port) }
            return result
        }
        guard let parsed = URL(string: "http://" + typed), let host = parsed.host() else { return [] }
        let isLocal = host == "localhost" || host.hasSuffix(".local") || !host.contains(".")
            || host.range(of: #"^\d+\.\d+\.\d+\.\d+$"#, options: .regularExpression) != nil
        var options: [String]
        if parsed.port != nil {
            options = isLocal ? ["http://" + typed, "https://" + typed] : ["https://" + typed, "http://" + typed]
        } else {
            let path = parsed.path()
            options = isLocal
                ? ["http://\(host):8096\(path)", "http://" + typed, "https://\(host):8920\(path)", "https://" + typed]
                : ["https://" + typed, "http://" + typed, "http://\(host):8096\(path)", "https://\(host):8920\(path)"]
        }
        return options.compactMap { URL(string: $0) }
    }
}
