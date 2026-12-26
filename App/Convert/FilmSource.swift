import Foundation

/// Why a film can't be read any further.
enum FilmError: Error, Equatable {
    /// It's nothing the video hardware is given here. mpv converts those.
    case unsupported(String)
    /// The same, but it only shows in the middle: the video hardware can't read one of its pictures.
    case damaged
    case connection(String)
    /// The system gave the video hardware to someone else, which happens to an app that leaves the screen.
    case takenAway
    case stopped
}

/// The readers for one conversion must agree on which file they're reading, even after a retry or a change of decoder.
final class FilmVersion: @unchecked Sendable {
    private struct Mark: Codable, Equatable {
        var size: Int64?
        var tag: String?
        var date: String?
    }

    private static let name = "dev.moulik.Bloom.source"
    private let lock = NSLock()
    private let copy: URL?
    private var mark = Mark()
    private var failure: Problem?
    private(set) var isUnmarked = false
    enum Problem { case changed, storage }
    var problem: Problem? { lock.withLock { failure } }

    /// Keep the version with the partial copy so it survives quitting the app and goes away with the file.
    init(copy: URL? = nil) {
        self.copy = copy
        guard let copy else { return }
        let count = getxattr(copy.path, Self.name, nil, 0, 0, 0)
        if count < 0 {
            switch errno {
            case ENOENT: break
            case ENOATTR: isUnmarked = true
            default: failure = .storage
            }
            return
        }
        var data = Data(count: count)
        // A read error can pass. Leave the partial copy alone until its mark can be read.
        guard data.withUnsafeMutableBytes({ getxattr(copy.path, Self.name, $0.baseAddress, $0.count, 0, 0) }) == count else { failure = .storage; return }
        guard let saved = try? JSONDecoder().decode(Mark.self, from: data) else { isUnmarked = true; return }
        mark = saved
    }

    /// Some replies have only one of the two headers. Keep the other one for the next reply.
    func accepts(size: Int64?, tag: String?, date: String?, opening: Bool) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard failure == nil else { return false }
        if let size, let old = mark.size, size != old { failure = .changed; return false }
        if let tag, let old = mark.tag, !tag.utf8.elementsEqual(old.utf8) { failure = .changed; return false }
        if let date, let old = mark.date, date != old { failure = .changed; return false }
        let next = Mark(size: size ?? mark.size, tag: tag ?? mark.tag, date: date ?? mark.date)
        // Starting over can recreate the copy. Mark it before letting either writer append anything.
        if let copy, opening || next != mark {
            if !FileManager.default.fileExists(atPath: copy.path) { FileManager.default.createFile(atPath: copy.path, contents: nil) }
            guard let data = try? JSONEncoder().encode(next),
                  data.withUnsafeBytes({ setxattr(copy.path, Self.name, $0.baseAddress, $0.count, 0, 0) }) == 0 else { failure = .storage; return false }
        }
        mark = next
        return true
    }
}

/// The bytes of a film, from the server or from this device. Several pieces are on their way at once, so a server that's far away
/// doesn't hold it up, and one that breaks off is asked for again. It's read from one thread, which waits for what isn't there yet.
final class FilmSource: NSObject, @unchecked Sendable {
    private static let piece = 4 << 20, ahead = 6

    private(set) var size: Int64 = 0
    /// Where the next byte is read.
    private(set) var place: Int64 = 0

    private final class Piece {
        let start: Int64, count: Int
        var data = Data(), isWhole = false, tries = 0
        /// How much of this piece the current reply can fill.
        var limit = 0
        var task: URLSessionDataTask?
        init(start: Int64, count: Int) { (self.start, self.count) = (start, count) }
    }

    private let url: URL
    private let version: FilmVersion
    private let headers: [String: String]
    /// How long to wait before each new try.
    private let waits: [Double]
    private let lock = NSCondition()
    private var pieces: [Int64: Piece] = [:]
    private var problem: FilmError?
    private var isHeld = false
    private var file: FileHandle?
    private lazy var session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpMaximumConnectionsPerHost = Self.ahead
        configuration.timeoutIntervalForRequest = 30
        configuration.urlCache = nil
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .utility
        return URLSession(configuration: configuration, delegate: self, delegateQueue: queue)
    }()

    /// What's read at the moment, so that small reads don't go through the lock.
    private var current = Data(), from: Int64 = 0

    /// - Parameter header: Sent along with every request, one "Name: value".
    init(_ url: URL, header: String? = nil, waits: [Double] = [2, 10, 30], version: FilmVersion = FilmVersion()) {
        self.url = url
        self.version = version
        self.waits = waits
        let parts = header?.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) } ?? []
        headers = parts.count == 2 ? [parts[0]: parts[1]] : [:]
    }

    /// Finds out how long it is, and starts to read.
    func open() throws {
        if url.isFileURL {
            file = try FileHandle(forReadingFrom: url)
            size = Int64(try file!.seekToEnd())
            return
        }
        lock.lock()
        defer { lock.unlock() }
        // It can have been stopped before it began, and then nothing may be asked for anymore.
        if let problem { throw problem }
        size = .max
        ask(0)
        while size == .max, problem == nil { lock.wait() }
        if let problem { throw problem }
    }

    func stop() {
        lock.lock()
        problem = .stopped
        pieces.removeAll()
        let session = session
        lock.broadcast()
        lock.unlock()
        // Without this it would keep itself alive.
        session.invalidateAndCancel()
    }

    /// Leaves the connection to something else for a while. What's on its way stays where it is.
    func hold(_ isOn: Bool) {
        lock.lock()
        defer { lock.unlock() }
        guard isOn != isHeld else { return }
        isHeld = isOn
        for piece in pieces.values { if isOn { piece.task?.suspend() } else { piece.task?.resume() } }
    }

    // MARK: Reading

    var isAtEnd: Bool { place >= size }
    func move(to place: Int64) { self.place = place }

    func read(_ count: Int) throws -> Data {
        guard count >= 0, place >= 0, place <= size, Int64(count) <= size - place else { throw FilmError.unsupported("It ends too early.") }
        // Nearly always within the piece that's being read.
        if place >= from, place + Int64(count) <= from + Int64(current.count) {
            let start = current.startIndex + Int(place - from)
            place += Int64(count)
            return current[start ..< start + count]
        }
        var all = Data(capacity: count)
        while all.count < count {
            if place < from || place >= from + Int64(current.count) { try turn() }
            let start = Int(place - from), part = min(count - all.count, current.count - start)
            all.append(current[(current.startIndex + start) ..< (current.startIndex + start + part)])
            place += Int64(part)
        }
        return all
    }

    /// Gets the piece that the next byte is in.
    private func turn() throws {
        let start = place / Int64(Self.piece) * Int64(Self.piece)
        if let file {
            try file.seek(toOffset: UInt64(start))
            current = try file.read(upToCount: Self.piece) ?? Data()
            from = start
            guard !current.isEmpty else { throw FilmError.unsupported("It ends too early.") }
            return
        }
        lock.lock()
        defer { lock.unlock() }
        if let problem { throw problem }
        // What's behind, or far ahead after a jump, isn't needed anymore.
        let wanted = (0 ..< Self.ahead).map { start + Int64($0 * Self.piece) }.filter { $0 < size }
        for (key, piece) in pieces where !wanted.contains(key) { piece.task?.cancel(); pieces[key] = nil }
        for next in wanted where pieces[next] == nil { ask(next) }
        // What has come in of it is enough to go on with. Over a slow connection it would otherwise stand still and then hurry.
        while true {
            if let problem { throw problem }
            if let piece = pieces[start], piece.isWhole || place < start + Int64(piece.data.count) {
                from = piece.isWhole ? start : place
                // A copy, because more is added to the other.
                current = piece.isWhole ? piece.data : Data(piece.data.dropFirst(Int(place - start)))
                return
            }
            lock.wait()
        }
    }

    // MARK: Asking for it

    private func ask(_ start: Int64) {
        let piece = Piece(start: start, count: Int(min(Int64(Self.piece), size - start)))
        pieces[start] = piece
        send(piece)
    }

    private func send(_ piece: Piece) {
        var request = URLRequest(url: url)
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        request.setValue("bytes=\(piece.start + Int64(piece.data.count))-\(piece.start + Int64(piece.count) - 1)", forHTTPHeaderField: "Range")
        let task = session.dataTask(with: request)
        // A retry can return an error page. Accept no bytes until this reply's range has been checked.
        piece.limit = 0
        piece.task = task
        if !isHeld { task.resume() }
    }

    private func piece(of task: URLSessionTask) -> Piece? { pieces.values.first { $0.task === task } }

    private func fail(_ error: FilmError) {
        if problem == nil { problem = error }
        lock.broadcast()
    }
}

extension FilmSource: URLSessionDataDelegate {
    func urlSession(_: URLSession, dataTask task: URLSessionDataTask, didReceive response: URLResponse, completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        lock.lock()
        defer { lock.unlock() }
        guard let piece = piece(of: task), let answer = response as? HTTPURLResponse else { return completionHandler(.cancel) }
        switch answer.statusCode {
        case 206:
            guard let range = answer.value(forHTTPHeaderField: "Content-Range")?.lowercased(), range.hasPrefix("bytes "),
                  let slash = range.firstIndex(of: "/"), let total = Int64(range[range.index(after: slash)...]), total > 0, total < .max else {
                fail(.unsupported("Its length isn't known."))
                return completionHandler(.cancel)
            }
            // A server can send less than we asked for. The next reply must start where that one ended.
            let bounds = range[..<slash].dropFirst(6).split(separator: "-", omittingEmptySubsequences: false)
            guard bounds.count == 2, let first = Int64(bounds[0]), let last = Int64(bounds[1]),
                  first == piece.start + Int64(piece.data.count), first <= last, last < total,
                  answer.expectedContentLength < 0 || answer.expectedContentLength == last - first + 1 else {
                fail(.connection("The server sent the wrong part of the film."))
                return completionHandler(.cancel)
            }
            guard version.accepts(size: total, tag: answer.value(forHTTPHeaderField: "ETag"), date: answer.value(forHTTPHeaderField: "Last-Modified"), opening: size == .max) else {
                fail(.connection("The file has changed."))
                return completionHandler(.cancel)
            }
            piece.limit = min(piece.count, Int(last - piece.start + 1))
            if size == .max { size = total; lock.broadcast() }
            completionHandler(.allow)
        // All of it at once, which could be anything up to a hundred gigabytes.
        case 200: fail(.unsupported("The server can't send parts of a file.")); completionHandler(.cancel)
        case 500..., 408, 429: completionHandler(.cancel)
        default: fail(.connection("The server returned error \(answer.statusCode).")); completionHandler(.cancel)
        }
    }

    func urlSession(_: URLSession, dataTask task: URLSessionDataTask, didReceive data: Data) {
        lock.lock()
        defer { lock.unlock() }
        guard let piece = piece(of: task), !piece.isWhole, piece.data.count < piece.limit else { return }
        let count = Int(min(Int64(piece.count), size - piece.start))
        piece.data.append(data.prefix(piece.limit - piece.data.count))
        piece.tries = 0
        lock.broadcast()
        guard piece.data.count == count else { return }
        piece.isWhole = true
        // Some servers go on to the end of the file.
        if task.countOfBytesExpectedToReceive > Int64(count) { task.cancel() }
    }

    func urlSession(_: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        defer { lock.unlock() }
        guard problem == nil, let piece = piece(of: task), !piece.isWhole else { return }
        guard piece.tries < waits.count else { return fail(.connection(error?.localizedDescription ?? "The connection broke.")) }
        let wait = waits[piece.tries]
        piece.tries += 1
        // It goes on after what has come in already.
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + wait) { [weak self, weak piece] in
            guard let self, let piece else { return }
            lock.lock()
            defer { lock.unlock() }
            if problem == nil, pieces[piece.start] === piece { send(piece) }
        }
    }
}
