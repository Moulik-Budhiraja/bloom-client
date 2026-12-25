import Foundation

/// Which part of a file holds which second of a film, read from the file's own index.
///
/// Pictures can only be shown from certain places on, the key frames. The index of a Matroska or MP4 file lists them with their bytes.
struct FilmIndex: Codable, Equatable, Sendable {
    /// When each key frame is shown, in seconds, and where in the file reading has to start for it. Both only go up.
    let times: [Double]
    let offsets: [Int64]
    let size: Int64
    let duration: Double
    /// The parts of the file that aren't film: its start and its index. The player reads them each time it opens the file.
    var pins: [Range<Int64>] = []
    /// Whether it was read from the file, rather than guessed.
    let isExact: Bool
    /// Where reading starts for each key frame when subtitles from the file are on, if that's any different.
    private(set) var text = Text.same
    enum Text: Codable, Equatable, Sendable {
        case same
        /// The index doesn't say how long subtitles are shown, so the player begins at a key frame before when it goes to an exact place.
        case before
        /// Where the line that's still being shown began.
        case known([Int64])
    }

    init(times: [Double], offsets: [Int64], size: Int64, duration: Double, pins: [Range<Int64>] = []) {
        var known: [(Double, Int64)] = []
        for (time, offset) in zip(times, offsets).sorted(by: { $0.0 < $1.0 }) where time.isFinite && time >= 0 && offset >= 0 && offset < size {
            if let last = known.last, time - last.0 < 0.001 || offset < last.1 { continue }
            known.append((time, offset))
        }
        self.times = known.map(\.0)
        self.offsets = known.map(\.1)
        self.size = size
        self.duration = max(duration, known.last?.0 ?? 0, 0.001)
        self.pins = pins
        isExact = known.count > 1
    }

    /// For a file without an index: as if every second took up the same room.
    init(size: Int64, duration: Double) {
        times = [0]
        offsets = [0]
        self.size = size
        self.duration = max(duration, 0.001)
        isExact = false
    }

    var bytesPerSecond: Double { Double(size) / duration }

    /// The last key frame at or before a time.
    private func entry(_ time: Double) -> Int {
        var low = 0, high = times.count
        while low < high { let middle = (low + high) / 2; if times[middle] <= time { low = middle + 1 } else { high = middle } }
        return max(0, low - 1)
    }

    /// Where reading has to start to show a time.
    /// - Parameters:
    ///   - text: Whether subtitles from the file are on. The player then looks for the line that began before that time.
    ///   - exactly: Whether it's any place, rather than a key frame.
    func start(of time: Double, text isOn: Bool = false, exactly: Bool = true) -> Int64 {
        guard isExact else { return max(0, byte(at: time) - Int64(bytesPerSecond * 2)) }
        let here = entry(time)
        return switch text {
        case let .known(starts) where isOn: starts[here]
        case .before where isOn && exactly: offsets[entry(times[here] - 1)]
        default: offsets[here]
        }
    }

    /// Takes in how long each subtitle is shown. The player goes back to the first one that's still there, but no further than ten seconds.
    mutating func add(lines: [(time: Double, seconds: Double, offset: Int64)]) {
        guard isExact else { return }
        guard !lines.isEmpty else { text = .before; return }
        var starts = offsets
        for line in lines {
            var index = entry(line.time)
            if times[index] < line.time { index += 1 }
            while index < times.count, times[index] < line.time + line.seconds {
                if line.offset < starts[index], line.offset >= offsets[entry(times[index] - 10)] { starts[index] = line.offset }
                index += 1
            }
        }
        text = .known(starts)
    }

    /// About where a time is. Between two key frames the bytes are taken to be spread evenly.
    func byte(at time: Double) -> Int64 {
        let time = min(max(0, time), duration)
        guard isExact else { return Int64(Double(size) * time / duration) }
        // Several key frames can share one part of the file. What's between them is somewhere in there.
        var here = entry(time), next = here + 1
        while here > 0, offsets[here - 1] == offsets[here] { here -= 1 }
        while next < offsets.count, offsets[next] == offsets[here] { next += 1 }
        let end = next < times.count ? (times[next], offsets[next]) : (max(duration, times[here] + 0.001), size)
        guard end.0 > times[here] else { return offsets[here] }
        return offsets[here] + Int64(Double(end.1 - offsets[here]) * min(1, max(0, (time - times[here]) / (end.0 - times[here]))))
    }

    /// About which time is at a place in the file.
    func time(at byte: Int64) -> Double {
        guard isExact else { return duration * Double(min(max(0, byte), size)) / Double(max(1, size)) }
        var low = 0, high = offsets.count
        while low < high { let middle = (low + high) / 2; if offsets[middle] <= byte { low = middle + 1 } else { high = middle } }
        var here = max(0, low - 1)
        let next = here + 1
        while here > 0, offsets[here - 1] == offsets[here] { here -= 1 }
        let end = next < times.count ? (times[next], offsets[next]) : (duration, size)
        guard end.1 > offsets[here], byte > offsets[here] else { return times[here] }
        return times[here] + (end.0 - times[here]) * min(1, Double(byte - offsets[here]) / Double(end.1 - offsets[here]))
    }

    /// The key frame closest to a time, as long as it's no further away than this.
    func keyFrame(near time: Double, before: Double, after: Double) -> Double? {
        guard isExact else { return nil }
        let here = entry(time)
        return [here, here + 1].filter { times.indices.contains($0) && times[$0] >= time - before && times[$0] <= time + after }.map { times[$0] }.min { abs($0 - time) < abs($1 - time) }
    }

    /// The last key frame at or before a time.
    func keyFrame(before time: Double) -> Double? { isExact ? times[entry(time)] : nil }
}

// MARK: - Reading it

extension FilmIndex {
    /// Hands over a part of the file. It may be shorter at the end of the file.
    typealias Fetch = @Sendable (Range<Int64>) async throws -> Data

    /// Reads the index out of a file, or guesses when it has none that can be used.
    static func read(size: Int64, duration: Double, _ fetch: Fetch) async throws -> FilmIndex {
        let head = try await fetch(0 ..< min(size, 65536))
        let known: FilmIndex? = if head.starts(with: [0x1A, 0x45, 0xDF, 0xA3]) { try await matroska(head, size: size, duration: duration, fetch) }
            else if head.count > 12, ["ftyp", "moov", "mdat", "free", "wide", "skip"].contains(name(head, 4)) { try await mp4(size: size, duration: duration, fetch) }
            else { nil }
        return known ?? FilmIndex(size: size, duration: duration)
    }

    /// Nothing this big is an index. The largest real ones are around 20 MB.
    private static let most: Int64 = 48 << 20

    private static func whole(_ range: Range<Int64>, _ size: Int64, _ fetch: Fetch) async throws -> [UInt8]? {
        guard range.lowerBound >= 0, range.upperBound <= size, !range.isEmpty, Int64(range.count) <= most else { return nil }
        let data = try await fetch(range)
        return data.count == range.count ? [UInt8](data) : nil
    }

    // MARK: Matroska

    private struct Element { let id: UInt32, start: Int, size: Int
        var end: Int { start + size }
        /// How long its name and size are.
        let head: Int
    }

    private static func element(_ bytes: [UInt8], _ at: Int) -> Element? {
        guard at < bytes.count, bytes[at] >= 0x10 else { return nil }
        let long = bytes[at].leadingZeroBitCount + 1
        guard at + long < bytes.count else { return nil }
        var id: UInt32 = 0
        for index in 0 ..< long { id = id << 8 | UInt32(bytes[at + index]) }
        let first = bytes[at + long], length = first.leadingZeroBitCount + 1
        guard length <= 8, at + long + length <= bytes.count else { return nil }
        var size = UInt64(first) & (0xFF >> UInt64(length)), isUnknown = size == 0xFF >> UInt64(length)
        for index in 1 ..< max(1, length) { let byte = bytes[at + long + index]; if byte != 0xFF { isUnknown = false }; size = size << 8 | UInt64(byte) }
        guard isUnknown || size < 1 << 53 else { return nil }
        return Element(id: id, start: at + long + length, size: isUnknown ? 1 << 53 : Int(size), head: long + length)
    }

    private static func each(_ bytes: [UInt8], _ from: Int, _ to: Int, _ body: (Element) -> Bool) {
        var at = from
        while at < to, let one = element(bytes, at) { if !body(one) { return }; at = one.end }
    }

    private static func number(_ bytes: [UInt8], _ one: Element) -> UInt64 {
        guard one.size <= 8, one.end <= bytes.count else { return 0 }
        return bytes[one.start ..< one.end].reduce(0) { $0 << 8 | UInt64($1) }
    }

    private static func fraction(_ bytes: [UInt8], _ one: Element) -> Double {
        one.size == 4 ? Double(Float(bitPattern: UInt32(number(bytes, one)))) : one.size == 8 ? Double(bitPattern: number(bytes, one)) : 0
    }

    private enum Name { static let segment: UInt32 = 0x18538067, seekHead: UInt32 = 0x114D9B74, info: UInt32 = 0x1549A966, tracks: UInt32 = 0x1654AE6B, cues: UInt32 = 0x1C53BB6B, cluster: UInt32 = 0x1F43B675 }

    private static func matroska(_ data: Data, size: Int64, duration: Double, _ fetch: Fetch) async throws -> FilmIndex? {
        let head = [UInt8](data)
        var segment: Element?
        each(head, 0, head.count) { one in if one.id == Name.segment { segment = one; return false }; return true }
        guard let segment else { return nil }
        let base = Int64(segment.start)
        /// Where the big parts start, with their names.
        var places: [UInt32: Int64] = [:], more: [Int64] = [], firstCluster: Int64?

        func readSeekHead(_ bytes: [UInt8], _ one: Element) {
            each(bytes, one.start, min(one.end, bytes.count)) { seek in
                var id: UInt32 = 0, position: Int64?
                each(bytes, seek.start, min(seek.end, bytes.count)) { part in
                    if part.id == 0x53AB { id = UInt32(truncatingIfNeeded: number(bytes, part)) }
                    if part.id == 0x53AC { position = Int64(clamping: number(bytes, part)) }
                    return true
                }
                guard let position, position < size - base else { return true }
                if id == Name.seekHead { more.append(base + position) } else if places[id] == nil { places[id] = base + position }
                return true
            }
        }

        each(head, segment.start, head.count) { one in
            if one.id == Name.cluster { firstCluster = Int64(one.start - one.head); return false }
            if one.id == Name.seekHead, one.end <= head.count { readSeekHead(head, one) } else if places[one.id] == nil { places[one.id] = Int64(one.start - one.head) }
            return true
        }

        /// One of the big parts, from its name to its end.
        func part(_ at: Int64, _ id: UInt32) async throws -> (bytes: [UInt8], one: Element)? {
            var bytes = at + 16 <= Int64(head.count) ? Array(head[Int(at)...]) : [UInt8](try await fetch(at ..< min(size, at + 65536)))
            guard let one = element(bytes, 0), one.id == id, Int64(one.end) <= most else { return nil }
            if one.end > bytes.count {
                guard let all = try await whole(at ..< at + Int64(one.end), size, fetch) else { return nil }
                bytes = all
            }
            return (bytes, one)
        }

        // A list at the start may only point to a longer one at the end.
        if places[Name.cues] == nil, let at = more.first, let (bytes, one) = try await part(at, Name.seekHead) { readSeekHead(bytes, one) }
        guard let cuesAt = places[Name.cues], let tracksAt = places[Name.tracks] else { return nil }

        var tick = 1e-3, length = 0.0
        if let at = places[Name.info], let (bytes, one) = try await part(at, Name.info) {
            each(bytes, one.start, one.end) { field in
                if field.id == 0x2AD7B1 { tick = Double(number(bytes, field)) / 1e9 }
                if field.id == 0x4489 { length = fraction(bytes, field) }
                return true
            }
        }
        var video: UInt64?
        guard let (trackBytes, tracks) = try await part(tracksAt, Name.tracks) else { return nil }
        each(trackBytes, tracks.start, tracks.end) { track in
            guard track.id == 0xAE else { return true }
            var number: UInt64 = 0, kind: UInt64 = 0
            each(trackBytes, track.start, track.end) { field in
                if field.id == 0xD7 { number = Self.number(trackBytes, field) }
                if field.id == 0x83 { kind = Self.number(trackBytes, field) }
                return true
            }
            if kind == 1, video == nil { video = number }
            return true
        }
        guard let video, let (bytes, cues) = try await part(cuesAt, Name.cues) else { return nil }
        var times: [Double] = [], offsets: [Int64] = [], lines: [(time: Double, seconds: Double, offset: Int64)] = []
        each(bytes, cues.start, cues.end) { cue in
            guard cue.id == 0xBB else { return true }
            var time = 0.0
            each(bytes, cue.start, cue.end) { field in
                if field.id == 0xB3 { time = Double(number(bytes, field)) * tick }
                guard field.id == 0xB7 else { return true }
                var track: UInt64 = 0, cluster: UInt64?, seconds = 0.0
                each(bytes, field.start, field.end) { place in
                    if place.id == 0xF7 { track = number(bytes, place) }
                    if place.id == 0xF1 { cluster = number(bytes, place) }
                    if place.id == 0xB2 { seconds = Double(number(bytes, place)) * tick }
                    return true
                }
                guard let cluster, cluster < UInt64(size) else { return true }
                let offset = base + Int64(cluster)
                if track == video { times.append(time); offsets.append(offset) } else if seconds > 0 { lines.append((time, seconds, offset)) }
                return true
            }
            return true
        }
        // The player counts from the first part of the film, whatever time that says it is.
        var begin = 0.0
        if let at = firstCluster ?? offsets.min() {
            let first = at + 64 <= Int64(head.count) ? Array(head[Int(at) ..< Int(at) + 64]) : [UInt8](try await fetch(at ..< min(size, at + 64)))
            if let cluster = element(first, 0), cluster.id == Name.cluster { each(first, cluster.start, first.count) { one in if one.id == 0xE7 { begin = Double(number(first, one)) * tick; return false }; return true } }
        }
        if begin > 0 { times = times.map { max(0, $0 - begin) }; lines = lines.map { ($0.time - begin, $0.seconds, $0.offset) } }
        var film = FilmIndex(times: times, offsets: offsets, size: size, duration: length > 0 ? length * tick : duration, pins: [0 ..< min(size, firstCluster ?? Int64(head.count)), cuesAt ..< cuesAt + Int64(cues.end)])
        film.add(lines: lines)
        return film.isExact ? film : nil
    }

    // MARK: MP4

    private static func name(_ data: Data, _ at: Int) -> String { String(decoding: data[data.startIndex + at ..< data.startIndex + at + 4], as: UTF8.self) }

    /// The parts inside a part, by name.
    private struct Boxes {
        let bytes: [UInt8]
        func word(_ at: Int) -> Int { at + 4 <= bytes.count ? Int(bytes[at]) << 24 | Int(bytes[at + 1]) << 16 | Int(bytes[at + 2]) << 8 | Int(bytes[at + 3]) : 0 }
        func long(_ at: Int) -> Int { word(at) << 32 | word(at + 4) }
        func list(_ range: Range<Int>) -> [(name: String, body: Range<Int>)] {
            var found: [(String, Range<Int>)] = [], at = range.lowerBound
            while at + 8 <= range.upperBound {
                var size = word(at), head = 8
                if size == 1 { size = long(at + 8); head = 16 } else if size == 0 { size = range.upperBound - at }
                guard size >= head, size <= range.upperBound - at else { break }
                found.append((String(decoding: bytes[at + 4 ..< at + 8], as: UTF8.self), at + head ..< at + size))
                at += size
            }
            return found
        }
        func find(_ path: [String], in range: Range<Int>) -> Range<Int>? {
            var here = range
            for name in path { guard let next = list(here).first(where: { $0.name == name }) else { return nil }; here = next.body }
            return here
        }
        /// How many entries of a size a table has, and where the first one is.
        func table(_ body: Range<Int>?, entry: Int, skip: Int = 4) -> (count: Int, first: Int)? {
            guard let body, body.count >= skip + 4 else { return nil }
            let count = word(body.lowerBound + skip), first = body.lowerBound + skip + 4
            return count >= 0 && count <= (body.upperBound - first) / max(1, entry) ? (count, first) : nil
        }
    }

    private static func mp4(size: Int64, duration: Double, _ fetch: Fetch) async throws -> FilmIndex? {
        var at: Int64 = 0, found: Range<Int64>?
        for _ in 0 ..< 32 where found == nil && at + 16 <= size {
            let head = Boxes(bytes: [UInt8](try await fetch(at ..< at + 16)))
            guard head.bytes.count == 16 else { return nil }
            var long = Int64(head.word(0))
            if long == 1 { long = Int64(head.long(8)) } else if long == 0 { long = size - at }
            guard long >= 8, long <= size - at else { return nil }
            if String(decoding: head.bytes[4 ..< 8], as: UTF8.self) == "moov" { found = at ..< at + long }
            at += long
        }
        guard let found, let bytes = try await whole(found, size, fetch) else { return nil }
        let boxes = Boxes(bytes: bytes), all = 8 ..< bytes.count
        for track in boxes.list(all) where track.name == "trak" {
            guard let handler = boxes.find(["mdia", "hdlr"], in: track.body), handler.count >= 12, String(decoding: bytes[handler.lowerBound + 8 ..< handler.lowerBound + 12], as: UTF8.self) == "vide",
                  let clock = boxes.find(["mdia", "mdhd"], in: track.body), clock.count >= 24, let tables = boxes.find(["mdia", "minf", "stbl"], in: track.body) else { continue }
            let scale = Double(max(1, boxes.word(clock.lowerBound + (bytes[clock.lowerBound] == 1 ? 20 : 12))))
            func table(_ name: String, _ entry: Int, skip: Int = 4) -> (count: Int, first: Int)? { boxes.table(boxes.find([name], in: tables), entry: entry, skip: skip) }
            // Every frame can be shown by itself when there's no list of those that can.
            guard let keys = table("stss", 4), keys.count > 1, let spans = table("stts", 8), let groups = table("stsc", 12), groups.count > 0,
                  let sizes = boxes.find(["stsz"], in: tables), sizes.count >= 12 else { return nil }
            let isWide = boxes.find(["co64"], in: tables) != nil
            guard let chunks = isWide ? table("co64", 8) : table("stco", 4), chunks.count > 0 else { return nil }
            let same = boxes.word(sizes.lowerBound + 4), count = boxes.word(sizes.lowerBound + 8), firstSize = sizes.lowerBound + 12
            guard same > 0 || count <= (sizes.upperBound - firstSize) / 4 else { return nil }

            // What the film's own start is, in the track's clock, and how long nothing is shown before it.
            var early = 0.0, empty = 0.0, length = 0.0
            if let edits = boxes.find(["edts", "elst"], in: track.body), edits.count >= 8 {
                let isLong = bytes[edits.lowerBound] == 1, entry = isLong ? 20 : 12
                for index in 0 ..< min(8, max(0, boxes.word(edits.lowerBound + 4))) {
                    let place = edits.lowerBound + 8 + index * entry
                    guard place + entry <= edits.upperBound else { break }
                    let start = isLong ? boxes.long(place + 8) : Int(Int32(truncatingIfNeeded: boxes.word(place + 4)))
                    if start >= 0 { early = Double(start); break }
                    empty += Double(isLong ? boxes.long(place) : boxes.word(place))
                }
            }
            let shifts = table("ctts", 8)

            // The tables are run through once, side by side, from one key frame to the next.
            var times: [Double] = [], offsets: [Int64] = []
            var span = 0, spanStart = 0, spanTime = 0.0
            var shift = 0, shiftStart = 0
            var group = 0, chunk = 0, chunkStart = 0
            var sample = 0, offset: Int64 = 0
            func perChunk() -> Int { while group + 1 < groups.count, boxes.word(groups.first + (group + 1) * 12) - 1 <= chunk { group += 1 }; return boxes.word(groups.first + group * 12 + 4) }
            for index in 0 ..< keys.count {
                let key = boxes.word(keys.first + index * 4) - 1
                guard key >= sample || index == 0, key >= 0, key < count else { return nil }
                while span < spans.count, spanStart + boxes.word(spans.first + span * 8) <= key {
                    spanTime += Double(boxes.word(spans.first + span * 8)) * Double(boxes.word(spans.first + span * 8 + 4))
                    spanStart += boxes.word(spans.first + span * 8)
                    span += 1
                }
                let decoded = spanTime + (span < spans.count ? Double(key - spanStart) * Double(boxes.word(spans.first + span * 8 + 4)) : 0)
                var late = 0.0
                if let shifts {
                    while shift < shifts.count, shiftStart + boxes.word(shifts.first + shift * 8) <= key { shiftStart += boxes.word(shifts.first + shift * 8); shift += 1 }
                    if shift < shifts.count { late = Double(Int32(truncatingIfNeeded: boxes.word(shifts.first + shift * 8 + 4))) }
                }
                var inside = perChunk()
                while inside > 0, chunk < chunks.count, chunkStart + inside <= key { chunkStart += inside; chunk += 1; sample = chunkStart; offset = 0; inside = perChunk() }
                guard inside > 0, chunk < chunks.count else { break }
                if sample < chunkStart { sample = chunkStart; offset = 0 }
                while sample < key { offset += Int64(same > 0 ? same : boxes.word(firstSize + sample * 4)); sample += 1 }
                times.append(max(0, (decoded + late - early) / scale))
                offsets.append(Int64(isWide ? boxes.long(chunks.first + chunk * 8) : boxes.word(chunks.first + chunk * 4)) + offset)
            }
            if let head = boxes.find(["mvhd"], in: all), head.count >= 28 {
                let isLong = bytes[head.lowerBound] == 1, clock = Double(max(1, boxes.word(head.lowerBound + (isLong ? 20 : 12))))
                length = Double(isLong ? boxes.long(head.lowerBound + 24) : boxes.word(head.lowerBound + 16)) / clock
                if empty > 0 { times = times.map { $0 + empty / clock } }
            }
            let film = FilmIndex(times: times, offsets: offsets, size: size, duration: length > 0 ? length : duration, pins: [0 ..< min(size, 65536), found])
            return film.isExact ? film : nil
        }
        return nil
    }
}
