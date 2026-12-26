import Foundation
import MPVUI

/// Has mpv make the sound of a film, which knows every kind there is. It reads it as a file with nothing else in it, and gives it back in packets.
final class SoundLine: @unchecked Sendable {
    private let converter: MPVConverter
    /// What it reads from, and what it writes to.
    private let source: (read: Int32, write: Int32), target: (read: Int32, write: Int32)
    private let queue = DispatchQueue(label: "sound", qos: .utility)
    private let done = DispatchGroup()
    private let lock = NSLock()
    private var isOpen = true, isWriting = false, end: MPVConverter.End?

    init(head: Data, options: [String: String], deliver: @escaping (_ packets: Data, _ time: Int64) -> Void) throws {
        source = try Self.pipe()
        target = try Self.pipe()
        converter = MPVConverter(url: URL(string: "fd://\(source.read)")!, options: options, output: target.write)
        done.enter()
        Task.detached(priority: .utility) { [self] in
            let end = await converter.run()
            lock.withLock { self.end = end }
            // Nobody reads what's still coming, and whoever writes it has to notice.
            Darwin.close(source.read)
            Darwin.close(target.write)
        }
        queue.async { [self] in read(deliver); done.leave() }
        try add(head)
    }

    func add(_ data: Data) throws {
        lock.withLock { isWriting = isOpen }
        guard lock.withLock({ isWriting }) else { throw FilmError.stopped }
        // Closed meanwhile from somewhere else, it's still open for as long as this writes. Its number could belong to another file otherwise.
        defer { lock.withLock { isWriting = false; if !isOpen { Darwin.close(source.write) } } }
        try data.withUnsafeBytes { bytes in
            var at = 0
            while at < bytes.count {
                let count = write(source.write, bytes.baseAddress! + at, bytes.count - at)
                if count < 0, errno == EINTR { continue }
                guard count > 0 else { throw FilmError.unsupported("Its sound can't be made.") }
                at += count
            }
        }
    }

    /// Returns once all of it has been delivered.
    func finish() throws {
        close()
        done.wait()
        switch lock.withLock({ end }) {
        case let .failed(reason): throw FilmError.unsupported(reason)
        case let .silent(reason): throw FilmError.unsupported(reason ?? "Its sound can't be read.")
        default: break
        }
    }

    func stop() { converter.stop(); close() }

    private func close() { lock.withLock { if isOpen { isOpen = false; if !isWriting { Darwin.close(source.write) } } } }

    private func read(_ deliver: (Data, Int64) -> Void) {
        defer { Darwin.close(target.read) }
        var waiting = Data(), buffer = [UInt8](repeating: 0, count: 1 << 16), track: Int?, piece = Data(), time: Int64?
        while true {
            let count = Darwin.read(target.read, &buffer, buffer.count)
            if count < 0, errno == EINTR { continue }
            guard count > 0 else { break }
            waiting.append(contentsOf: buffer[..<count])
            if track == nil { track = TransportFile.tracks(in: waiting).audio }
            guard let track else { continue }
            let whole = waiting.count / TransportFile.size
            for place in 0 ..< whole {
                guard let packet = TransportFile.Packet(waiting, place), packet.track == track else { continue }
                if packet.starts {
                    if let time { deliver(piece, time) }
                    piece = Data()
                    time = packet.time.map { Int64((($0 - TransportFile.offset) * Double(FilmPart.second)).rounded()) }
                }
                piece.append(waiting.part(place * TransportFile.size, TransportFile.size))
            }
            waiting = Data(waiting.dropFirst(whole * TransportFile.size))
        }
        if let time { deliver(piece, time) }
    }

    private static func pipe() throws -> (Int32, Int32) {
        var ends: [Int32] = [0, 0]
        guard Darwin.pipe(&ends) == 0 else { throw FilmError.unsupported("There's no room for its sound.") }
        // Writing to a closed pipe would otherwise end the app.
        _ = fcntl(ends[1], F_SETNOSIGPIPE, 1)
        return (ends[0], ends[1])
    }
}
