import CoreMedia
import Foundation

/// Puts pictures and sound together at the end of a file, in the order they're played. The sound comes in packets that mpv has made already.
final class TransportMixer: @unchecked Sendable {
    /// How far the pictures go, in seconds of the original.
    var time: Double { lock.withLock { Double(place) / Double(FilmPart.second) } }
    /// Whether something couldn't be written, which leaves the rest out.
    var isFull: Bool { lock.withLock { full } }

    private static let tables = 0x1000
    private let file: FileHandle
    private let tracks: (video: Int, audio: Int?)
    /// A file that's added to has its table at the start.
    private let writesTable: Bool
    private let queue = DispatchQueue(label: "transport mixer", qos: .utility)
    private let lock = NSLock()
    private var place: Int64 = 0, full = false

    private struct Piece { var time: Int64, data: Data }
    private var pictures: [Piece] = [], sounds: [Piece] = []
    private var hasAllPictures = false, hasAllSound: Bool
    private var counters: [Int: UInt8] = [:]
    /// What's waiting to be written in one go.
    private var out = Data()

    init(_ url: URL, adding known: TransportFile.Tracks?, hasSound: Bool) throws {
        if !FileManager.default.fileExists(atPath: url.path) { FileManager.default.createFile(atPath: url.path, contents: nil) }
        file = try FileHandle(forWritingTo: url)
        try file.seekToEnd()
        writesTable = known == nil
        tracks = (known?.video ?? 0x100, known == nil ? hasSound ? 0x101 : nil : known?.audio)
        hasAllSound = tracks.audio == nil
        // Sound can come before the first picture, and whoever reads it has to know the tracks by then.
        if writesTable { out = table() }
    }

    func add(_ sample: CMSampleBuffer) {
        let time = CMTimeConvertScale(CMSampleBufferGetPresentationTimeStamp(sample), timescale: Int32(FilmPart.second), method: .roundHalfAwayFromZero).value
        nonisolated(unsafe) let sample = sample
        queue.async { [self] in
            pictures.append(Piece(time: time, data: packets(sample, time)))
            mix()
        }
    }

    /// - Parameter packets: All the packets of one piece of sound, wherever they came from.
    func add(sound packets: Data, at time: Int64) {
        queue.async { [self] in
            guard let track = tracks.audio else { return }
            var packets = Data(packets)
            for start in stride(from: 0, to: packets.count, by: TransportFile.size) { number(&packets, start, track) }
            sounds.append(Piece(time: time, data: packets))
            mix()
        }
    }

    func endSound() { queue.async { [self] in hasAllSound = true; mix() } }

    /// Returns once everything has reached the file.
    func close() async {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                (hasAllPictures, hasAllSound) = (true, true)
                mix()
                write()
                try? file.close()
                continuation.resume()
            }
        }
    }

    // MARK: On the queue

    private func mix() {
        while true {
            let picture = pictures.first, sound = sounds.first
            // The one that isn't there may still come. A film that's silent for a while doesn't wait for it forever.
            if picture == nil, !hasAllPictures, sounds.count < 1000 { break }
            if sound == nil, !hasAllSound, pictures.count < 480 { break }
            if let picture, sound.map({ picture.time <= $0.time }) ?? true {
                out.append(picture.data)
                pictures.removeFirst()
                lock.withLock { place = picture.time }
            } else if let sound {
                out.append(sound.data)
                sounds.removeFirst()
            } else { break }
            if out.count > 1 << 20 { write() }
        }
    }

    private func write() {
        // The converter only ends once everything is taken, even if there's no room left for it.
        if !isFull, !out.isEmpty { do { try file.write(contentsOf: out) } catch { lock.withLock { full = true } } }
        out.removeAll(keepingCapacity: true)
    }

    // MARK: Packets

    /// Gives a packet its track and its place in the count.
    private func number(_ data: inout Data, _ start: Int, _ track: Int) {
        let next = counters[track, default: 0]
        let at = data.startIndex + start
        data[at + 1] = data[at + 1] & 0xE0 | UInt8(track >> 8)
        data[at + 2] = UInt8(track & 0xFF)
        data[at + 3] = data[at + 3] & 0xF0 | next
        // Only packets that hold something count.
        if data[at + 3] & 0x10 != 0 { counters[track] = (next + 1) & 0x0F }
    }

    private func packets(_ sample: CMSampleBuffer, _ time: Int64) -> Data {
        let isKey = !((CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[CFString: Any]])?.first?[kCMSampleAttachmentKey_NotSync] as? Bool ?? false)
        let stamp = time + Int64(TransportFile.offset) * FilmPart.second
        var body = Data([0, 0, 1, 0xE0, 0, 0, 0x80, 0x80, 5])
        body += [0x21 | UInt8(truncatingIfNeeded: stamp >> 29) & 0x0E, UInt8(truncatingIfNeeded: stamp >> 22), UInt8(truncatingIfNeeded: stamp >> 14) | 1, UInt8(truncatingIfNeeded: stamp >> 7), UInt8(truncatingIfNeeded: stamp << 1) | 1]
        body += Self.units(sample, isKey: isKey)

        var made = Data(capacity: body.count / 184 * 188 + 1024), at = 0
        if isKey, writesTable { made += table() }
        body.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            while at < bytes.count {
                // The first one says what time it is, and whether a player can start here.
                var extra: [UInt8] = []
                if at == 0 {
                    let clock = max(0, stamp - 9000)
                    extra = [isKey ? 0x50 : 0x10, UInt8(truncatingIfNeeded: clock >> 25), UInt8(truncatingIfNeeded: clock >> 17), UInt8(truncatingIfNeeded: clock >> 9), UInt8(truncatingIfNeeded: clock >> 1), UInt8(truncatingIfNeeded: clock << 7) | 0x7E, 0]
                }
                var room = 184 - (extra.isEmpty ? 0 : extra.count + 1)
                let left = bytes.count - at
                if left < room {
                    // The last one is filled up.
                    let gap = room - left
                    if extra.isEmpty { extra = gap == 1 ? [] : [0] + [UInt8](repeating: 0xFF, count: gap - 2) } else { extra += [UInt8](repeating: 0xFF, count: gap) }
                    room = left
                }
                let start = made.count, hasExtra = room < 184
                made += [0x47, at == 0 ? 0x40 : 0, 0, hasExtra ? 0x30 : 0x10]
                if hasExtra { made.append(UInt8(extra.count)); made += extra }
                made.append(contentsOf: bytes[at ..< at + room])
                number(&made, start, tracks.video)
                at += room
            }
        }
        return made
    }

    /// The picture as a stream has it: each part after a mark, and what the decoder has to know in front of every one that can be shown by itself.
    private static func units(_ sample: CMSampleBuffer, isKey: Bool) -> Data {
        let mark: [UInt8] = [0, 0, 0, 1]
        var made = Data([0, 0, 0, 1, 0x46, 0x01, 0x50])
        if isKey, let format = CMSampleBufferGetFormatDescription(sample) {
            var count = 0
            CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(format, parameterSetIndex: 0, parameterSetPointerOut: nil, parameterSetSizeOut: nil, parameterSetCountOut: &count, nalUnitHeaderLengthOut: nil)
            for index in 0 ..< count {
                var set: UnsafePointer<UInt8>?, size = 0
                CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(format, parameterSetIndex: index, parameterSetPointerOut: &set, parameterSetSizeOut: &size, parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil)
                if let set { made += mark; made.append(set, count: size) }
            }
        }
        guard let block = CMSampleBufferGetDataBuffer(sample) else { return made }
        var bytes = [UInt8](repeating: 0, count: CMBlockBufferGetDataLength(block)), at = 0
        CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: bytes.count, destination: &bytes)
        while at + 4 <= bytes.count {
            let size = Int(bytes[at]) << 24 | Int(bytes[at + 1]) << 16 | Int(bytes[at + 2]) << 8 | Int(bytes[at + 3])
            guard size > 0, at + 4 + size <= bytes.count else { break }
            made += mark
            made.append(contentsOf: bytes[(at + 4) ..< (at + 4 + size)])
            at += 4 + size
        }
        return made
    }

    /// Lists the tracks, for whoever starts reading here.
    private func table() -> Data {
        var tracks: [UInt8] = [0x24, 0xE0 | UInt8(self.tracks.video >> 8), UInt8(self.tracks.video & 0xFF), 0xF0, 6, 5, 4] + Array("HEVC".utf8)
        if let audio = self.tracks.audio { tracks += [0x0F, 0xE0 | UInt8(audio >> 8), UInt8(audio & 0xFF), 0xF0, 0] }
        let clock = [0xE0 | UInt8(self.tracks.video >> 8), UInt8(self.tracks.video & 0xFF)] as [UInt8]
        return section(0, 0, [0, 1, 0xC1, 0, 0, 0, 1, 0xE0 | UInt8(Self.tables >> 8), UInt8(Self.tables & 0xFF)]) + section(Self.tables, 2, [0, 1, 0xC1, 0, 0] + clock + [0xF0, 0] + tracks)
    }

    private func section(_ track: Int, _ kind: UInt8, _ body: [UInt8]) -> Data {
        var section = [kind, 0xB0, UInt8(body.count + 4)] + body, sum: UInt32 = 0xFFFF_FFFF
        for byte in section { sum ^= UInt32(byte) << 24; for _ in 0 ..< 8 { sum = sum & 0x8000_0000 != 0 ? sum << 1 ^ 0x04C1_1DB7 : sum << 1 } }
        section += withUnsafeBytes(of: sum.bigEndian) { Array($0) }
        var made = Data([0x47, 0x40, 0, 0x10, 0] + section)
        made += [UInt8](repeating: 0xFF, count: TransportFile.size - made.count)
        number(&made, 0, track)
        return made
    }
}
