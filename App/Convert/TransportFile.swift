import Foundation

/// A converted video while it's being written. It can break off at any moment, so it's kept as a transport stream: what's already
/// there stays good, and the rest is added at the last picture that doesn't need the ones before it.
enum TransportFile {
    /// Every time in the file is this much later than in the original, because the sound starts just before the first picture.
    static let offset = 1.0
    static let size = 188
    /// One block of sound. The encoder starts one early.
    private static let block = 1024.0 / 48000

    struct Tracks: Equatable { var video: Int?, audio: Int? }
    private struct Start { let place: Int, isKey: Bool, isVideo: Bool, time: Double }

    /// Cuts off the end that can't be used, and gives the place in the original to go on from. Without one, it has to start over.
    /// - Parameter limit: Up to where all the pictures are there, in seconds of the original.
    static func cut(_ url: URL, before limit: Double = .infinity) throws -> Double? {
        let data = try Data(contentsOf: url, options: .alwaysMapped)
        // Cut again although nothing was added, it would lose a few seconds each time.
        if let last = mark(of: url), last.size == data.count { return last.time }
        let tracks = tracks(in: data), count = data.count / size
        guard tracks.video != nil else { return nil }
        var starts: [Start] = [], heard: Double?, seen: Double?, key: Start?
        for place in stride(from: count - 1, through: 0, by: -1) {
            guard let part = Packet(data, place) else { return nil }
            guard part.track == tracks.video || part.track == tracks.audio, let time = part.time else { continue }
            let start = Start(place: place, isKey: part.isKey, isVideo: part.track == tracks.video, time: time)
            starts.append(start)
            // Sound is complete up to where its last block starts. Some pictures before the last can be missing where a film broke off.
            if start.isVideo { seen = seen ?? time } else { heard = heard ?? time }
            // The sound can end before the pictures. Going on with none of it left, mpv would write nothing at all.
            if key == nil, start.isVideo, start.isKey, let seen, let sound = tracks.audio == nil ? seen : heard, time <= min(sound - 1, seen - 1, limit + offset) { key = start }
            if let key, tracks.audio == nil || (!start.isVideo && place < key.place && time <= key.time - 1.5 * block) { break }
        }
        // Too little was added since to go on from any of it. Where it was cut last is still good.
        if let last = mark(of: url), last.size < data.count, key.map({ $0.time - offset < last.time }) ?? true {
            let file = try FileHandle(forUpdating: url)
            defer { try? file.close() }
            try file.truncate(atOffset: UInt64(last.size))
            return last.time
        }
        guard let key, key.time - offset > 1 else { return nil }
        let end = key.time - 1.5 * block
        let from = starts.filter { !$0.isVideo && $0.time > end }.map(\.place).min().map { min($0, key.place) } ?? key.place
        var kept = Data(), keepsSound = true
        for place in from ..< count {
            guard let part = Packet(data, place) else { return nil }
            if part.track == tracks.audio {
                if let time = part.time { keepsSound = time <= end }
                if !keepsSound { continue }
            } else if place >= key.place { continue }
            kept.append(data[place * size ..< (place + 1) * size])
        }
        let file = try FileHandle(forUpdating: url)
        defer { try? file.close() }
        // In this order, what's there is good even if it's broken off again right here.
        try file.truncate(atOffset: UInt64(from * size))
        try file.seekToEnd()
        try file.write(contentsOf: kept)
        let text = "\(from * size + kept.count) \(key.time - offset)"
        setxattr(url.path, name, text, text.utf8.count, 0, 0)
        return key.time - offset
    }

    private static let name = "dev.moulik.Bloom.cut"
    /// How long the file was after it was cut last, and where it goes on from there.
    private static func mark(of url: URL) -> (size: Int, time: Double)? {
        var bytes = [UInt8](repeating: 0, count: 64)
        let count = getxattr(url.path, name, &bytes, bytes.count, 0, 0)
        guard count > 0 else { return nil }
        let parts = String(decoding: bytes[..<count], as: UTF8.self).split(separator: " ")
        guard parts.count == 2, let size = Int(parts[0]), let time = Double(parts[1]) else { return nil }
        return (size, time)
    }

    /// How far the pictures and the sound go.
    static func ends(_ url: URL) -> (video: Double?, audio: Double?) {
        guard let data = try? Data(contentsOf: url, options: .alwaysMapped) else { return (nil, nil) }
        let tracks = tracks(in: data)
        var video: Double?, audio: Double?
        for place in stride(from: data.count / size - 1, through: 0, by: -1) {
            guard video == nil || audio == nil && tracks.audio != nil else { break }
            guard let part = Packet(data, place), let time = part.time else { continue }
            if part.track == tracks.video, video == nil { video = time - offset }
            if part.track == tracks.audio, audio == nil { audio = time - offset }
        }
        return (video, audio)
    }

    /// Whether two copies of a film end in the same place. All of the pictures can be there before the last of the sound.
    static func endAlike(_ one: (video: Double?, audio: Double?), _ other: (video: Double?, audio: Double?)) -> Bool {
        func isSame(_ first: Double?, _ second: Double?) -> Bool {
            if let first, let second { return abs(first - second) < block / 2 }
            return first == nil && second == nil
        }
        return isSame(one.video, other.video) && isSame(one.audio, other.audio)
    }

    static func tracks(of url: URL) -> Tracks { (try? Data(contentsOf: url, options: .alwaysMapped)).map(tracks) ?? Tracks() }

    /// The tracks, as the table at the start of the file lists them.
    static func tracks(in data: Data) -> Tracks {
        var found = Tracks(), table: Int?
        for place in 0 ..< min(64, data.count / size) {
            guard let part = Packet(data, place) else { break }
            var at = part.body
            guard part.starts, at < size else { continue }
            if part.track == 0 {
                at += 1 + part[at]
                if at + 12 <= size { table = (part[at + 10] & 0x1F) << 8 | part[at + 11] }
            } else if part.track == table {
                at += 1 + part[at]
                guard at + 12 <= size else { break }
                let end = min(size, at + 3 + ((part[at + 1] & 0x0F) << 8 | part[at + 2]) - 4)
                at += 12 + ((part[at + 10] & 0x0F) << 8 | part[at + 11])
                while at + 5 <= end {
                    let track = (part[at + 1] & 0x1F) << 8 | part[at + 2]
                    switch part[at] {
                    case 0x1B, 0x24: found.video = found.video ?? track
                    case 0x0F, 0x11: found.audio = found.audio ?? track
                    default: break
                    }
                    at += 5 + ((part[at + 3] & 0x0F) << 8 | part[at + 4])
                }
                break
            }
        }
        return found
    }

    struct Packet {
        private let data: Data, base: Int
        let track: Int, starts: Bool, isKey: Bool, body: Int
        subscript(_ at: Int) -> Int { Int(data[base + at]) }

        init?(_ data: Data, _ place: Int) {
            self.data = data
            base = data.startIndex + place * TransportFile.size
            func byte(_ at: Int) -> Int { Int(data[data.startIndex + place * TransportFile.size + at]) }
            guard byte(0) == 0x47 else { return nil }
            track = (byte(1) & 0x1F) << 8 | byte(2)
            starts = byte(1) & 0x40 != 0
            let hasExtra = byte(3) & 0x20 != 0
            isKey = hasExtra && byte(4) > 0 && byte(5) & 0x40 != 0
            body = hasExtra ? 5 + byte(4) : 4
        }

        /// When what starts here is shown or heard.
        var time: Double? {
            guard starts, body + 14 <= TransportFile.size, self[body] == 0, self[body + 1] == 0, self[body + 2] == 1, self[body + 7] & 0x80 != 0 else { return nil }
            let t = body + 9
            return Double((self[t] >> 1 & 7) << 30 | self[t + 1] << 22 | (self[t + 2] >> 1) << 15 | self[t + 3] << 7 | self[t + 4] >> 1) / 90000
        }
    }
}
