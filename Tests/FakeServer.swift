import Foundation
import Network

/// A tiny HTTP server that answers like Jellyfin, for tests that need one.
final class FakeServer: @unchecked Sendable {
    struct Request: Sendable { let method: String; let path: String; let query: [String: String]; let body: Data; var range: String?; var authorization: String?; var cookie: String?
        var json: [String: Any] { (try? JSONSerialization.jsonObject(with: body) as? [String: Any]) ?? [:] }
    }
    enum Reply: Sendable { case json(String), data(Data), status(Int)
        /// JSON along with a cookie to keep.
        case signed(String, cookie: String)
        /// A refusal that says why.
        case refusal(Int, String)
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
        /// The same, but nothing more comes after so many bytes and the connection stays.
        case stuck(Data, after: Int)
        /// A file that's sent as fast as it's read or at so many bytes a second, after a wait. A connection nobody reads from for so many seconds is closed.
        case read(Data, wait: Double, rate: Double = .infinity, hangsUp: Double? = nil)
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
        listener = try NWListener(using: .tcp, on: .any)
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
            let reply = answer(request)
            var wait = 0.0
            switch reply {
            case let .late(_, seconds), let .after(seconds, _): wait = seconds
            case let .read(data, seconds, rate, limit):
                let all = response(.file(data, breaksAt: nil), range: header("range"))
                return queue.asyncAfter(deadline: .now() + seconds) { self.feed(connection, all[...], rate, limit) }
            default: break
            }
            queue.asyncAfter(deadline: .now() + wait) { connection.send(content: self.response(reply, range: header("range")), completion: .contentProcessed { _ in if case .stuck = reply { return }; connection.cancel() }) }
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
        switch reply {
        case let .json(text), let .late(text, _): return make(200, "application/json", Data(text.utf8))
        case let .signed(text, cookie): return make(200, "application/json", Data(text.utf8), "Set-Cookie: \(cookie); Path=/; HttpOnly\r\n")
        case let .refusal(code, text): return make(code, "application/json", Data(text.utf8))
        case let .status(code): return make(code, "text/html", Data())
        case .gone: return Data()
        case let .after(_, reply): return response(reply, range: range)
        case let .cut(data, limit):
            let start = range.flatMap { Int($0.dropFirst(6).prefix { $0.isNumber }) } ?? 0
            guard start < limit else { return make(503, "text/html", Data()) }
            return Data("HTTP/1.1 206 X\r\nContent-Type: application/octet-stream\r\nContent-Length: \(data.count - start)\r\nConnection: close\r\nAccept-Ranges: bytes\r\nContent-Range: bytes \(start)-\(data.count - 1)/\(data.count)\r\n\r\n".utf8) + data[start ..< limit]
        case let .stuck(data, limit): return response(.file(data, breaksAt: limit), range: range)
        case let .read(data, _, _, _): return response(.file(data, breaksAt: nil), range: range)
        case let .file(data, limit):
            let start = range.flatMap { Int($0.dropFirst(6).prefix { $0.isNumber }) } ?? 0
            let head = range == nil ? "200 OK" : "206 X", part = range == nil ? "" : "Content-Range: bytes \(start)-\(data.count - 1)/\(data.count)\r\n"
            return Data("HTTP/1.1 \(head)\r\nContent-Type: video/x-matroska\r\nContent-Length: \(data.count - start)\r\nLast-Modified: Tue, 22 Dec 2026 10:00:00 GMT\r\nETag: \"one\"\r\nConnection: close\r\nAccept-Ranges: bytes\r\n\(part)\r\n".utf8) + data[start ..< (limit ?? data.count)]
        case let .data(data):
            guard let range, let start = Int(range.dropFirst(6).prefix { $0.isNumber }), start < data.count else { return make(200, "application/octet-stream", data, "Accept-Ranges: bytes\r\n") }
            return make(206, "application/octet-stream", data.dropFirst(start), "Accept-Ranges: bytes\r\nContent-Range: bytes \(start)-\(data.count - 1)/\(data.count)\r\n")
        }
    }
}

/// Silence as a WAV file, which takes two bytes for each step.
func silence(seconds: Int, rate: Int = 8000) -> Data {
    let size = rate * 2 * seconds
    var data = Data("RIFF".utf8)
    func add<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
    add(UInt32(36 + size)); data.append(Data("WAVEfmt ".utf8)); add(UInt32(16)); add(UInt16(1)); add(UInt16(1))
    add(UInt32(rate)); add(UInt32(rate * 2)); add(UInt16(2)); add(UInt16(16)); data.append(Data("data".utf8)); add(UInt32(size))
    data.append(Data(count: size))
    return data
}

/// Waits for something to become true.
@MainActor
func eventually(within seconds: Double = 10, _ condition: () -> Bool) async -> Bool {
    let end = Date().addingTimeInterval(seconds)
    while Date() < end { if condition() { return true }; try? await Task.sleep(for: .milliseconds(50)) }
    return condition()
}
