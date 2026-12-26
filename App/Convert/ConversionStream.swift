import Foundation
import MPVUI
import Synchronization

/// Gives mpv the parts of a film that Bloom reads. To mpv a connection that breaks is the end of the film, and this way it's clear which of the two it was.
final class ConversionStream: MPVSeekableStream, @unchecked Sendable {
    /// Set once it's open.
    private(set) var byteCount: Int64 = 0

    private let url: URL, header: String?
    private let version: FilmVersion
    /// How long to wait before each new try.
    private let waits: [Double]
    /// How much of a film is asked for at once.
    private static let piece: Int64 = 4 << 20
    private let lock = NSLock()
    /// Up to two places it's read at, and the last one was used last. Some films have their sound far from their pictures, and mpv goes back and forth between them.
    private var films: [FilmSource] = []
    private var isStopped = false
    /// From here on nothing comes. mpv could skip a part that's missing, and nobody would notice that in the copy.
    private var limit = Int64.max

    /// - Parameter header: Sent along with every request, one "Name: value".
    init(_ url: URL, header: String? = nil, waits: [Double] = [2, 10, 30], version: FilmVersion = FilmVersion()) {
        (self.url, self.header, self.waits, self.version) = (url, header, waits, version)
    }

    func open() throws { byteCount = try begin(waits).size }

    func read(at offset: Int64, into buffer: UnsafeMutableRawBufferPointer) throws -> Int {
        // What comes right before a break is lost with the rest of the same read, so they're small. Past the end of a piece the reader lets go of it, and mpv often goes back a little.
        let most: Int64 = 16 << 10, inPiece = Self.piece - offset % Self.piece, rest = max(0, byteCount - offset)
        let count = Int(min(Int64(buffer.count), most, inPiece, rest))
        for isLast in [false, true] where offset < limit {
            guard let film = try isLast ? again([1]) : reader(for: offset) ?? again(waits) else {
                limit = 0
                break
            }
            film.move(to: offset)
            do { return try film.read(count).copyBytes(to: buffer) } catch FilmError.connection {}
            // One that has failed stays that way. It reads ahead, so what didn't come can be much further on. It's only missing here if it doesn't come a second time.
            film.stop()
            lock.withLock { films.removeAll { $0 === film } }
            if isLast { limit = offset }
        }
        // mpv often looks at the end of a film first, and everything before that can still be there.
        throw MPVStreamGap()
    }

    func cancel() {
        lock.withLock {
            isStopped = true
            for film in films { film.stop() }
        }
    }

    /// The one that gets there without asking for anything a second time. When both are somewhere else, the one that wasn't used for longer goes there.
    private func reader(for offset: Int64) -> FilmSource? {
        if let last = films.last, last.place == offset { return last }
        // It keeps the piece it's in and the next few. Right at the end of one it's still in there.
        let piece = Self.piece, near = films.filter { offset >= ($0.place - 1) / piece * piece && offset < $0.place + 4 * piece }
        guard let film = near.min(by: { abs($0.place - offset) < abs($1.place - offset) }) ?? (films.count > 1 ? films.first : nil) else { return nil }
        lock.withLock { films = films.filter { $0 !== film } + [film] }
        return film
    }

    private func begin(_ waits: [Double]) throws -> FilmSource {
        let film = FilmSource(url, header: header, waits: waits, version: version)
        lock.withLock {
            films.append(film)
            if isStopped { film.stop() }
        }
        try film.open()
        return film
    }

    /// Another one, or nothing when the film isn't there anymore.
    private func again(_ waits: [Double]) throws -> FilmSource? {
        guard version.problem == nil else { return nil }
        do {
            let film = try begin(waits)
            return film.size == byteCount ? film : nil
        } catch FilmError.stopped { throw FilmError.stopped } catch { return nil }
    }
}

/// Lets mpv open a film once, because there's only one place to read it at.
final class FilmHandover: Sendable {
    private let film: any MPVSeekableStream
    private let isTaken = Atomic(false)

    init(_ film: any MPVSeekableStream) { self.film = film }

    func take() throws -> any MPVSeekableStream {
        guard !isTaken.exchange(true, ordering: .relaxed) else { throw FilmError.unsupported("Something reads it already.") }
        return film
    }
}
