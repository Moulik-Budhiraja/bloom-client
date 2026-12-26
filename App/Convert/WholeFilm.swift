import Foundation
import MPVUI
import Network

/// Gives mpv a film from a server that can't send parts of a file. It comes from its start to its end, and only once.
/// URLSession takes in whatever a fast server sends, which can be all of the film. Here the rest waits at the server until it's read.
final class WholeFilm: MPVSeekableStream, @unchecked Sendable {
    let isSeekable = false
    /// Set once it's open. Some servers don't say how long it is.
    private(set) var byteCount = Int64.max
    /// Whether a connection that breaks can be told from the end.
    var showsItsEnd: Bool { byteCount != .max || isChunked }

    private let url: URL, header: String?
    private let version: FilmVersion
    /// How many seconds to wait until something comes.
    private let patience: Double
    private let queue = DispatchQueue(label: "whole film", qos: .utility)

    private let lock = NSCondition()
    private var connection: NWConnection?
    private var isStopped = false, problem: FilmError?
    /// What just came in, and whether that was the last of it.
    private var fresh: Data?, isClosed = false

    // Only the reader uses these.
    /// What came in and wasn't read yet.
    private var waiting = Data()
    /// How much was read, and how much is left of the film or of a chunk when it comes in those.
    private var place: Int64 = 0, left = Int64.max
    private var isChunked = false, isAtEnd = false

    /// - Parameter header: Sent along, one "Name: value".
    init(_ url: URL, header: String? = nil, patience: Double = 30, version: FilmVersion = FilmVersion()) {
        (self.url, self.header, self.patience, self.version) = (url, header, patience, version)
    }

    deinit { connection?.cancel() }

    /// Waits until the film comes.
    func open() throws {
        var place = url
        for _ in 0 ..< 10 {
            guard let next = try ask(for: place) else { return }
            place = next
        }
        throw FilmError.connection("The server only says that it's elsewhere.")
    }

    func read(at offset: Int64, into buffer: UnsafeMutableRawBufferPointer) throws -> Int {
        guard offset == place else { throw FilmError.unsupported("The server can't send parts of a file.") }
        if lock.withLock({ isStopped }) { throw FilmError.stopped }
        if isChunked, left == 0, !isAtEnd { try chunk() }
        if isAtEnd || left == 0 { return 0 }
        if waiting.isEmpty {
            guard let more = try pull() else {
                guard byteCount == .max, !isChunked else { throw FilmError.connection("The connection broke.") }
                // Where the server doesn't say how much there is, nothing else shows the end.
                isAtEnd = true
                return 0
            }
            waiting = more
        }
        let part = waiting.prefix(Int(min(left, Int64(buffer.count))))
        part.copyBytes(to: buffer)
        waiting = waiting.dropFirst(part.count)
        place += Int64(part.count)
        left -= Int64(part.count)
        return part.count
    }

    func cancel() {
        lock.withLock {
            isStopped = true
            connection?.cancel()
            lock.broadcast()
        }
    }

    // MARK: Asking for it

    /// Asks for all of it. When the server says that it's elsewhere, that's returned.
    private func ask(for place: URL) throws -> URL? {
        let scheme = place.scheme?.lowercased(), isSecure = scheme == "https"
        guard isSecure || scheme == "http", let parts = URLComponents(url: place, resolvingAgainstBaseURL: true),
              let host = place.host(percentEncoded: false)?.trimmingCharacters(in: CharacterSet(charactersIn: "[]")), !host.isEmpty,
              let port = UInt16(exactly: place.port ?? (isSecure ? 443 : 80)).flatMap(NWEndpoint.Port.init(rawValue:)) else { throw FilmError.unsupported("There's no server at its address.") }
        let connection = NWConnection(host: NWEndpoint.Host(host), port: port, using: isSecure ? .tls : .tcp)
        connection.stateUpdateHandler = { [weak self, weak connection] state in
            switch state {
            // It would wait for as long as there's no network.
            case let .failed(error), let .waiting(error): self?.fail(error, of: connection)
            default: break
            }
        }
        try lock.withLock {
            if isStopped { throw FilmError.stopped }
            self.connection?.cancel()
            self.connection = connection
            (fresh, isClosed, problem) = (nil, false, nil)
            connection.start(queue: queue)
        }
        waiting = Data()

        let path = (parts.percentEncodedPath.isEmpty ? "/" : parts.percentEncodedPath) + (parts.percentEncodedQuery.map { "?" + $0 } ?? "")
        let name = (host.contains(":") ? "[\(host)]" : host) + (place.port.map { ":\($0)" } ?? "")
        var lines = ["GET \(path) HTTP/1.1", "Host: \(name)", "User-Agent: Bloom", "Accept: */*", "Accept-Encoding: identity", "Connection: close"]
        // The sign-in is only for the server it belongs to.
        if let header, Self.origin(of: place) == Self.origin(of: url) { lines.append(header) }
        connection.send(content: Data((lines.joined(separator: "\r\n") + "\r\n\r\n").utf8), completion: .contentProcessed { [weak self, weak connection] error in
            if let error { self?.fail(error, of: connection) }
        })

        let answer = try line().split(separator: " ")
        guard answer.count > 1, answer[0].hasPrefix("HTTP/1"), let status = Int(answer[1]) else { throw Self.nonsense }
        var fields: [String: String] = [:]
        while true {
            let text = try line()
            if text.isEmpty { break }
            let parts = text.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2 else { throw Self.nonsense }
            // With two lengths there's no telling which one is right, and together they're no number.
            let name = parts[0].lowercased(), value = parts[1].trimmingCharacters(in: .whitespaces)
            fields[name] = fields[name].map { "\($0), \(value)" } ?? value
        }
        if [301, 302, 303, 307, 308].contains(status), let next = fields["location"].flatMap({ URL(string: $0, relativeTo: place) }) { return next.absoluteURL }
        guard status == 200 else { throw FilmError.connection("The server returned error \(status).") }
        let packing = fields["content-encoding"]?.lowercased() ?? "identity", transfer = fields["transfer-encoding"]?.lowercased()
        guard packing == "identity", transfer == nil || transfer == "chunked" else { throw FilmError.unsupported("The server packs it.") }
        isChunked = transfer != nil
        if isChunked { left = 0 } else if let length = fields["content-length"] {
            byteCount = try Self.number(length, radix: 10)
            left = byteCount
        }
        guard version.accepts(size: byteCount == .max ? nil : byteCount, tag: fields["etag"], date: fields["last-modified"], opening: true) else {
            throw FilmError.connection("The file has changed.")
        }
        return nil
    }

    /// Finds out how much is in the next chunk. The last one is empty.
    private func chunk() throws {
        // The one before ends with an empty line.
        if place > 0, try !line().isEmpty { throw Self.nonsense }
        // Something else can come after the number.
        left = try Self.number(line().prefix { $0 != ";" }.trimmingCharacters(in: .whitespaces), radix: 16)
        guard left == 0 else { return }
        // More can be said about the film now, and only an empty line is the end.
        while try !line().isEmpty {}
        isAtEnd = true
    }

    private static let nonsense = FilmError.connection("The server's answer makes no sense.")

    private static func number(_ text: String, radix: Int) throws -> Int64 {
        guard text.allSatisfy({ $0.isASCII && $0.isHexDigit }), let number = Int64(text, radix: radix) else { throw nonsense }
        return number
    }

    private static func origin(of url: URL) -> [String] {
        let scheme = url.scheme?.lowercased() ?? ""
        return [scheme, url.host()?.lowercased() ?? "", String(url.port ?? (scheme == "https" ? 443 : 80))]
    }

    /// One line of what the server says before the film and between its chunks.
    private func line() throws -> String {
        while true {
            if let end = waiting.range(of: Data("\r\n".utf8)) {
                let line = String(decoding: waiting[..<end.lowerBound], as: UTF8.self)
                waiting = waiting[end.upperBound...]
                return line
            }
            guard waiting.count < 64 << 10, let more = try pull() else { throw FilmError.connection("The connection broke.") }
            waiting += more
        }
    }

    /// The next bit, or nothing once the server has closed the connection. Nothing comes in until it's asked for here.
    private func pull() throws -> Data? {
        lock.lock()
        defer { lock.unlock() }
        if isStopped { throw FilmError.stopped }
        if let problem { throw problem }
        if isClosed { return nil }
        fresh = nil
        let connection = connection
        connection?.receive(minimumIncompleteLength: 1, maximumLength: 256 << 10) { [weak self, weak connection] data, _, isDone, error in
            guard let self else { return }
            lock.withLock {
                guard connection === self.connection else { return }
                (self.fresh, self.isClosed) = (data, isDone)
                if let error, self.problem == nil { self.problem = .connection(error.localizedDescription) }
                self.lock.broadcast()
            }
        }
        let limit = Date(timeIntervalSinceNow: patience)
        while fresh == nil, !isClosed, problem == nil, !isStopped {
            if !lock.wait(until: limit) { problem = .connection("The server doesn't answer anymore.") }
        }
        if isStopped { throw FilmError.stopped }
        // What came before a break is still good.
        if let fresh { return fresh }
        if let problem { throw problem }
        return nil
    }

    private func fail(_ error: NWError, of connection: NWConnection?) {
        lock.withLock {
            // One that only said where to go can still have something to say.
            guard connection === self.connection else { return }
            if problem == nil { problem = .connection(error.localizedDescription) }
            lock.broadcast()
        }
    }
}
