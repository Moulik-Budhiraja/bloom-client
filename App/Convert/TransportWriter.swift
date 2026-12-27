import Foundation
import Synchronization

/// Takes what the converter writes and puts it at the end of the file.
/// A part that's added later may have its tracks the other way around, so there they get the numbers they have in the file.
final class TransportWriter: @unchecked Sendable {
    /// Where the converter writes to.
    let input: Int32
    /// How far the pictures go, in seconds of the original.
    var time: Double { Double(place.load(ordering: .relaxed)) / 1000 }
    /// Where the first of them belongs, or nothing before there is one.
    var begin: Double? { let first = first.load(ordering: .relaxed); return first == .min ? nil : Double(first) / 1000 }
    /// Whether they don't begin where they should. The picture a film goes on from was in the file before, so it has to come first again.
    func isElsewhere(than start: Double) -> Bool { start > 0 && begin.map { abs($0 - start) > 0.01 } == true }
    /// Whether something couldn't be written, which leaves the rest out.
    var isFull: Bool { full.load(ordering: .relaxed) }

    private let output: Int32
    private let url: URL, file: FileHandle
    /// How long the file was before.
    private let size: UInt64
    /// What the file already has. Without it, this is the first part.
    private let known: TransportFile.Tracks?
    private let place = Atomic(0), first = Atomic(Int.min)
    private let full = Atomic(false)
    private let queue = DispatchQueue(label: "transport writer", qos: .utility)

    init(_ url: URL, adding known: TransportFile.Tracks?) throws {
        if !FileManager.default.fileExists(atPath: url.path) { FileManager.default.createFile(atPath: url.path, contents: nil) }
        file = try FileHandle(forWritingTo: url)
        size = try file.seekToEnd()
        self.url = url
        self.known = known
        var ends: [Int32] = [0, 0]
        guard pipe(&ends) == 0 else { throw CocoaError(.fileWriteUnknown) }
        (output, input) = (ends[0], ends[1])
        // Writing to a closed pipe would otherwise end the app.
        _ = fcntl(input, F_SETNOSIGPIPE, 1)
        queue.async { self.work() }
    }

    /// Returns once everything has reached the file. The converter must be done by then.
    func close() async {
        Darwin.close(input)
        await withCheckedContinuation { continuation in queue.async { continuation.resume() } }
        try? file.close()
        Darwin.close(output)
    }

    /// Makes the file what it was before this part. The writer has to be closed by then.
    func takeBack() {
        guard let file = try? FileHandle(forWritingTo: url) else { return }
        try? file.truncate(atOffset: size)
        try? file.close()
    }

    private func work() {
        var waiting = Data(), buffer = [UInt8](repeating: 0, count: 1 << 16), tracks: TransportFile.Tracks?
        while true {
            let count = read(output, &buffer, buffer.count)
            if count < 0, errno == EINTR { continue }
            guard count > 0 else { break }
            // The converter only ends once everything is taken, even if there's no room left for it.
            guard !isFull else { continue }
            waiting.append(contentsOf: buffer[..<count])
            if tracks == nil {
                // The table is among the first few.
                let found = TransportFile.tracks(in: waiting)
                guard found.video != nil || waiting.count > 64 * TransportFile.size else { continue }
                tracks = found
            }
            let whole = waiting.count / TransportFile.size * TransportFile.size
            pass(Data(waiting.prefix(whole)), tracks ?? .init())
            waiting = Data(waiting.dropFirst(whole))
        }
        // One shorter than the table is still worth keeping.
        if tracks == nil, known == nil, !isFull { pass(waiting, .init()) }
    }

    private func pass(_ data: Data, _ tracks: TransportFile.Tracks) {
        var kept = known == nil ? data : Data(capacity: data.count)
        for place in 0 ..< data.count / TransportFile.size {
            guard let part = TransportFile.Packet(data, place) else { continue }
            if part.track == tracks.video, let time = part.time {
                let time = Int((time - TransportFile.offset) * 1000)
                if first.load(ordering: .relaxed) == .min { first.store(time, ordering: .relaxed) }
                self.place.store(time, ordering: .relaxed)
            }
            guard let known, let track = part.track == tracks.video ? known.video : part.track == tracks.audio ? known.audio : nil else { continue }
            let start = kept.count, from = data.startIndex + place * TransportFile.size
            kept.append(data[from ..< from + TransportFile.size])
            kept[start + 1] = kept[start + 1] & 0xE0 | UInt8(track >> 8)
            kept[start + 2] = UInt8(track & 0xFF)
        }
        do { try file.write(contentsOf: kept) } catch { full.store(true, ordering: .relaxed) }
    }
}
