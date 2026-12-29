import Foundation
import Network

/// Something that's set from one place and read from another.
final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isSet: Bool { get { lock.withLock { value } } set { lock.withLock { value = newValue } } }

    /// The same for a number.
    final class Value: @unchecked Sendable {
        private let lock = NSLock()
        private var number: Int
        init(_ number: Int) { self.number = number }
        var value: Int { get { lock.withLock { number } } set { lock.withLock { number = newValue } } }
    }
}

/// A tiny HTTP server that answers like Jellyfin, for tests that need one.
final class FakeServer: @unchecked Sendable {
    struct Request: Sendable { let method: String; let path: String; let query: [String: String]; let body: Data; var range: String?; var authorization: String?; var cookie: String?
        var json: [String: Any] { (try? JSONSerialization.jsonObject(with: body) as? [String: Any]) ?? [:] }
        /// The part that was asked for, when both its ends were given.
        var span: Range<Int>? {
            let ends = range?.dropFirst(6).split(separator: "-").compactMap { Int($0) } ?? []
            return ends.count == 2 && ends[0] <= ends[1] ? ends[0] ..< ends[1] + 1 : nil
        }
    }
    enum Reply: Sendable { case json(String), data(Data), status(Int)
        /// JSON along with a cookie to keep.
        case signed(String, cookie: String)
        /// A refusal that says why.
        case refusal(Int, String)
        /// An error with a page about it, as a proxy sends it.
        case page(Int, String)
        /// A file that nothing keeps on the disk.
        case unsaved(Data)
        /// JSON from a server that takes its time.
        case late(String, seconds: Double)
        /// Any other answer, after a while.
        indirect case after(Double, Reply)
        /// Hangs up without a word, as if it weren't there.
        case gone
        /// Promises everything and goes away after so many bytes.
        case cut(Data, after: Int)
        /// A file as Jellyfin sends it for downloading, which breaks off at some point if it's told to.
        case file(Data, breaksAt: Int?)
        /// The same, but it only breaks off once it's told to. After so many bytes just a little more comes at a time.
        case heldFile(Data, after: Int, until: Flag)
        /// A complete response for only the given bytes, even when the whole file was requested.
        case slice(Data, Range<Int>)
        /// The connection closing is the only sign that the file has ended.
        case unmeasured(Data)
        /// All of it, whatever part was asked for.
        case whole(Data)
        /// The same, but it goes away after so many bytes.
        case cutWhole(Data, after: Int)
        /// The same in chunks, without saying how much it is.
        case chunked(Data, after: Int?)
        /// Exactly this.
        case raw(String)
        /// It's somewhere else.
        case moved(String)
        /// The same, but nothing more comes after so many bytes and the connection stays.
        case stuck(Data, after: Int)
        /// A file that's sent as fast as it's read or at so many bytes a second, after a wait. A connection nobody reads from for so many seconds is closed.
        case read(Data, wait: Double, rate: Double = .infinity, hangsUp: Double? = nil)
        /// Just the part that was asked for, as Jellyfin sends a film. It can take a while, end before it should, or come in at so many bytes a second.
        case part(Data, after: Double = 0, stamp: String? = "Tue, 22 Dec 2026 10:00:00 GMT", tag: String? = nil, only: Int? = nil, pace: Int? = nil)
        /// A partial reply whose description can disagree with its contents.
        case partial(Data, contentRange: String)
        /// A file in small pieces, one after the other. The server can leave out how long it is, or stop after some of them with the connection still there.
        case pieces(Data, of: Int, every: Double, saysLength: Bool = true, stopsAfter: Int? = nil)
        /// Any of these, once the test lets go of it.
        indirect case held(Reply, by: Hold)
    }
    /// Keeps answers back until the test releases them, so that nothing depends on how fast the machine is.
    final class Hold: @unchecked Sendable {
        private let lock = NSLock()
        private var waiting: [@Sendable () -> Void]? = []
        func release() { lock.withLock { let all = waiting; waiting = nil; return all }?.forEach { $0() } }
        fileprivate func add(_ work: @escaping @Sendable () -> Void) { if lock.withLock({ waiting?.append(work) }) == nil { work() } }
    }

    private let listener: NWListener
    private let queue = DispatchQueue(label: "fake server")
    private let lock = NSLock()
    private var seen: [Request] = []
    private var taken = 0, closed = 0, gone = false
    private let answer: @Sendable (Request) -> Reply

    var requests: [Request] { lock.withLock { seen } }
    func requests(to path: String) -> [Request] { requests.filter { $0.path == path } }
    /// How much of the files that are sent as they're read has gone out, and how many connections were closed because nobody read.
    var bytesRead: Int { lock.withLock { taken } }
    var hungUp: Int { lock.withLock { closed } }
    /// Whether every new connection is closed without an answer.
    var isAway: Bool { get { lock.withLock { gone } } set { lock.withLock { gone = newValue } } }

    init(_ answer: @escaping @Sendable (Request) -> Reply) throws {
        self.answer = answer
        // Listening everywhere would let another program take the same port on this address, and answer in its place.
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { [weak self] connection in
            guard let self, !isAway else { return connection.cancel() }
            connection.start(queue: queue)
            read(connection, Data())
        }
        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { if case .ready = $0 { ready.signal() } }
        listener.start(queue: queue)
        _ = ready.wait(timeout: .now() + 5)
    }

    deinit { listener.cancel() }

    var url: URL { URL(string: "http://127.0.0.1:\(listener.port!.rawValue)")! }

    private func read(_ connection: NWConnection, _ received: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [weak self] data, _, isDone, error in
            guard let self, error == nil else { return connection.cancel() }
            var all = received
            if let data { all.append(data) }
            guard let end = all.range(of: Data("\r\n\r\n".utf8)) else { return isDone ? connection.cancel() : read(connection, all) }
            let lines = String(decoding: all[..<end.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
            func header(_ name: String) -> String? { lines.dropFirst().first { $0.lowercased().hasPrefix(name + ":") }.map { $0.dropFirst(name.count + 1).trimmingCharacters(in: .whitespaces) } }
            let body = all[end.upperBound...]
            guard body.count >= Int(header("content-length") ?? "") ?? 0 else { return isDone ? connection.cancel() : read(connection, all) }
            let words = lines[0].split(separator: " "), parts = URLComponents(string: String(words[1]))
            let query = Dictionary((parts?.queryItems ?? []).map { ($0.name, $0.value ?? "") }) { $1 }
            let request = Request(method: String(words[0]), path: parts?.path ?? "", query: query, body: Data(body), range: header("range"), authorization: header("authorization"), cookie: header("cookie"))
            lock.withLock { self.seen.append(request) }
            send(answer(request), to: connection, range: header("range"))
        }
    }

    private func send(_ reply: Reply, to connection: NWConnection, range: String?) {
        if case let .pieces(data, size, wait, saysLength, stop) = reply {
            let length = saysLength ? "Content-Length: \(data.count)\r\n" : ""
            connection.send(content: Data("HTTP/1.1 200 OK\r\nContent-Type: video/x-matroska\r\n\(length)Connection: close\r\n\r\n".utf8), completion: .idempotent)
            return self.send(data, from: 0, size, every: wait, stopsAfter: stop, on: connection)
        }
        var wait = 0.0
        switch reply {
        // However long it takes by itself counts from then on.
        case let .held(reply, hold): return hold.add { self.send(reply, to: connection, range: range) }
        case let .after(seconds, reply): return queue.asyncAfter(deadline: .now() + seconds) { self.send(reply, to: connection, range: range) }
        case let .read(data, seconds, rate, limit):
            let all = response(.file(data, breaksAt: nil), range: range)
            return queue.asyncAfter(deadline: .now() + seconds) { self.feed(connection, all[...], rate, limit) }
        case let .late(_, seconds), let .part(_, seconds, _, _, _, _): wait = seconds
        default: break
        }
        queue.asyncAfter(deadline: .now() + wait) {
            let all = self.response(reply, range: range)
            if case let .part(_, _, _, _, _, pace?) = reply { return self.trickle(all, pace, connection) }
            if case let .heldFile(file, limit, isOver) = reply {
                return connection.send(content: all, completion: .contentProcessed { _ in self.drip(connection, file.dropFirst(limit), until: isOver) })
            }
            guard case .stuck = reply else { return connection.send(content: all, completion: .contentProcessed { _ in connection.cancel() }) }
            // How far a download is only gets told when more comes in, so the last of it comes a moment later.
            connection.send(content: all.dropLast(100), completion: .contentProcessed { _ in self.queue.asyncAfter(deadline: .now() + 0.3) { connection.send(content: all.suffix(100), completion: .contentProcessed { _ in }) } })
        }
    }

    private func send(_ data: Data, from start: Int, _ size: Int, every wait: Double, stopsAfter stop: Int?, on connection: NWConnection) {
        guard start < data.count else { return connection.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in connection.cancel() }) }
        guard start / size < stop ?? .max else { return }
        connection.send(content: data[start ..< min(start + size, data.count)], completion: .contentProcessed { [weak self] error in
            guard let self, error == nil else { return connection.cancel() }
            queue.asyncAfter(deadline: .now() + wait) { self.send(data, from: start + size, size, every: wait, stopsAfter: stop, on: connection) }
        })
    }

    /// Sends something bit by bit, as much as is due by now.
    private func trickle(_ data: Data, _ pace: Int, _ connection: NWConnection, sent: Int = 0, since: DispatchTime = .now()) {
        guard sent < data.count else { return connection.cancel() }
        let due = min(data.count, max(sent + 1024, Int(Double(DispatchTime.now().uptimeNanoseconds - since.uptimeNanoseconds) / 1e9 * Double(pace))))
        connection.send(content: data[data.startIndex + sent ..< data.startIndex + due], completion: .contentProcessed { error in
            guard error == nil else { return connection.cancel() }
            self.queue.asyncAfter(deadline: .now() + 0.01) { self.trickle(data, pace, connection, sent: due, since: since) }
        })
    }

    /// How far a download is only gets told while more comes in, however slowly that is.
    private func drip(_ connection: NWConnection, _ rest: Data, until isOver: Flag) {
        queue.asyncAfter(deadline: .now() + 0.1) {
            if isOver.isSet { return connection.cancel() }
            connection.send(content: rest.prefix(100), completion: .contentProcessed { error in
                if error != nil { return connection.cancel() }
                self.drip(connection, rest.dropFirst(100), until: isOver)
            })
        }
    }

    private func feed(_ connection: NWConnection, _ rest: Data, _ rate: Double, _ limit: Double?) {
        guard !rest.isEmpty else { return connection.cancel() }
        let part = rest.prefix(1 << 16)
        let late = DispatchWorkItem { [weak self] in self?.lock.withLock { self?.closed += 1 }; connection.forceCancel() }
        if let limit { queue.asyncAfter(deadline: .now() + limit, execute: late) }
        connection.send(content: part, completion: .contentProcessed { [weak self] error in
            late.cancel()
            guard let self, error == nil else { return connection.cancel() }
            lock.withLock { self.taken += part.count }
            guard rate.isFinite else { return feed(connection, rest.dropFirst(part.count), rate, limit) }
            queue.asyncAfter(deadline: .now() + Double(part.count) / rate) { self.feed(connection, rest.dropFirst(part.count), rate, limit) }
        })
    }

    private func response(_ reply: Reply, range: String?) -> Data {
        func make(_ status: Int, _ type: String, _ body: Data, _ extra: String = "") -> Data {
            Data("HTTP/1.1 \(status) X\r\nContent-Type: \(type)\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\(extra)\r\n".utf8) + body
        }
        /// Where a part ends, when that was asked for.
        func end(_ data: Data) -> Int { min(data.count, (range?.split(separator: "-", omittingEmptySubsequences: false).last.flatMap { Int($0) }).map { $0 + 1 } ?? data.count) }
        switch reply {
        case let .whole(data): return make(200, "application/octet-stream", data)
        case let .cutWhole(data, limit): return make(200, "application/octet-stream", data).dropLast(data.count - limit)
        case let .json(text), let .late(text, _): return make(200, "application/json", Data(text.utf8))
        case let .signed(text, cookie): return make(200, "application/json", Data(text.utf8), "Set-Cookie: \(cookie); Path=/; HttpOnly\r\n")
        case let .refusal(code, text): return make(code, "application/json", Data(text.utf8))
        case let .partial(data, contentRange): return make(206, "video/mp4", data, "Content-Range: \(contentRange)\r\n")
        case let .status(code): return make(code, "text/html", Data())
        case .read: return Data()
        case .gone, .held, .after: return Data()
        case let .page(code, text): return make(code, "text/html", Data(text.utf8))
        case let .unsaved(data): return make(200, "application/octet-stream", data, "Cache-Control: no-store\r\n")
        case let .cut(data, limit):
            let start = range.flatMap { Int($0.dropFirst(6).prefix { $0.isNumber }) } ?? 0
            guard start < limit else { return make(503, "text/html", Data()) }
            return Data("HTTP/1.1 206 X\r\nContent-Type: application/octet-stream\r\nContent-Length: \(end(data) - start)\r\nConnection: close\r\nAccept-Ranges: bytes\r\nContent-Range: bytes \(start)-\(end(data) - 1)/\(data.count)\r\n\r\n".utf8) + data[start ..< min(limit, end(data))]
        case let .chunked(data, limit):
            let size = 100_000, head = Data("HTTP/1.1 200 X\r\nContent-Type: application/octet-stream\r\nConnection: close\r\nTransfer-Encoding: chunked\r\n\r\n".utf8)
            let all = stride(from: 0, to: limit ?? data.count, by: size).reduce(into: head) { all, start in
                let chunk = data[start ..< min(start + size, data.count)]
                all += Data("\(String(chunk.count, radix: 16))\r\n".utf8) + chunk + Data("\r\n".utf8)
            }
            return limit == nil ? all + Data("0\r\n\r\n".utf8) : all
        case let .raw(text): return Data(text.utf8)
        case let .moved(place): return make(302, "text/html", Data(), "Location: \(place)\r\n")
        case let .unmeasured(data): return Data("HTTP/1.1 200 OK\r\nContent-Type: application/octet-stream\r\nConnection: close\r\n\r\n".utf8) + data
        case let .slice(data, bytes):
            // Byte offsets can have leading zeros.
            return make(206, "application/octet-stream", data[bytes], "Content-Range: bytes 0\(bytes.lowerBound)-\(bytes.upperBound - 1)/\(data.count)\r\n")
        case let .pieces(data, _, _, _, _): return response(.file(data, breaksAt: nil), range: range)
        case let .stuck(data, limit), let .heldFile(data, limit, _): return response(.file(data, breaksAt: limit), range: range)
        case let .file(data, limit):
            let start = range.flatMap { Int($0.dropFirst(6).prefix { $0.isNumber }) } ?? 0, last = range.flatMap { Int($0.split(separator: "-").dropFirst().first ?? "") }
            let end = min(data.count, (last ?? data.count - 1) + 1)
            guard range == nil || start < end else { return make(416, "text/html", Data()) }
            let head = range == nil ? "200 OK" : "206 X", part = range == nil ? "" : "Content-Range: bytes \(start)-\(end - 1)/\(data.count)\r\n"
            return Data("HTTP/1.1 \(head)\r\nContent-Type: video/x-matroska\r\nContent-Length: \(end - start)\r\nLast-Modified: Tue, 22 Dec 2026 10:00:00 GMT\r\nETag: \"one\"\r\nConnection: close\r\nAccept-Ranges: bytes\r\n\(part)\r\n".utf8) + data[start ..< min(end, limit ?? end)]
        case let .part(data, _, stamp, tag, only, _):
            let ends = (range ?? "").dropFirst(6).split(separator: "-", omittingEmptySubsequences: false).map { Int($0) }
            guard let start = ends.first ?? nil, start < data.count else { return make(range == nil ? 200 : 416, "video/mp4", range == nil ? data : Data()) }
            let end = min(data.count, ((ends.count > 1 ? ends[1] : nil) ?? data.count - 1) + 1)
            let modified = stamp.map { "Last-Modified: \($0)\r\n" } ?? ""
            let etag = tag.map { "ETag: \($0)\r\n" } ?? ""
            return Data("HTTP/1.1 206 X\r\nContent-Type: video/mp4\r\nContent-Length: \(end - start)\r\n\(modified)\(etag)Connection: close\r\nAccept-Ranges: bytes\r\nContent-Range: bytes \(start)-\(end - 1)/\(data.count)\r\n\r\n".utf8)
                + data[data.startIndex + start ..< data.startIndex + min(end, start + (only ?? end))]
        case let .data(data):
            guard let range, let start = Int(range.dropFirst(6).prefix { $0.isNumber }), start < data.count else { return make(200, "application/octet-stream", data, "Accept-Ranges: bytes\r\n") }
            return make(206, "application/octet-stream", data[start ..< end(data)], "Accept-Ranges: bytes\r\nContent-Range: bytes \(start)-\(end(data) - 1)/\(data.count)\r\n")
        }
    }
}

/// Silence as a WAV file.
func silence(seconds: Int) -> Data { silence(seconds: seconds, rate: 8000) }

func silence(seconds: Int, rate: Int) -> Data {
    let size = rate * 2 * seconds
    var data = Data("RIFF".utf8)
    func add<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
    add(UInt32(36 + size)); data.append(Data("WAVEfmt ".utf8)); add(UInt32(16)); add(UInt16(1)); add(UInt16(1))
    add(UInt32(rate)); add(UInt32(rate * 2)); add(UInt16(2)); add(UInt16(16)); data.append(Data("data".utf8)); add(UInt32(size))
    data.append(Data(count: size))
    return data
}

/// Waits for something to become true. While a busy Mac doesn't let the tests run, that takes nothing off the time.
@MainActor
func eventually(within seconds: Double = 30, _ condition: () -> Bool) async -> Bool {
    for _ in 0 ..< Int(seconds * 20) { if condition() { return true }; try? await Task.sleep(for: .milliseconds(50)) }
    return condition()
}

/// A count once it has stayed the same for half a second. Something that was asked for before may still be on its way, and would pass for new.
@MainActor
func settled(_ count: () -> Int) async -> Int {
    var last = count(), same = 0
    for _ in 0 ..< 200 where same < 10 {
        try? await Task.sleep(for: .milliseconds(50))
        let now = count()
        same = now == last ? same + 1 : 0
        last = now
    }
    return last
}
