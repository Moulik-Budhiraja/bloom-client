import Foundation
import MPVUI

/// Lets the player read a film from its reserve.
final class FilmStream: MPVSeekableStream {
    private let reader: Reserve.Reader

    init(_ reader: Reserve.Reader) { self.reader = reader }

    var byteCount: Int64 { reader.byteCount }

    func read(at offset: Int64, into buffer: UnsafeMutableRawBufferPointer) throws -> Int {
        do { return try reader.read(at: offset, into: buffer) }
        // Neither means that the film is broken. What's there still plays, and the rest is asked for again after that.
        catch Reserve.Trouble.gone, Reserve.Trouble.abandoned { throw MPVStreamPause() }
    }

    func cancel() { reader.cancel() }
    func abandonRead(before uptime: TimeInterval) { reader.abandon(before: uptime) }
}

extension Reserve {
    /// The film as something the player can open.
    func source(for purpose: Purpose, name: String = "film") -> MPVMediaSource { MPVMediaSource(filename: name) { FilmStream(self.reader(for: purpose)) } }
}
