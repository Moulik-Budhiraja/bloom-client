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
    /// How many seconds past a key frame the player has to be sent for it to end up there, rather than at the one before.
    private(set) var beyond = 0.08
    /// Where reading really starts for each key frame. The sound that goes with it can come before it in the file.
    private var begins: [Int64]
    /// Where the line is that's shown at each key frame, for each of the subtitles in the file, when the player goes there for it and comes straight back.
    /// Less than nothing when there's none.
    private var lines: [[Int64]] = []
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
        begins = self.offsets
        self.size = size
        self.duration = max(duration, known.last?.0 ?? 0, 0.001)
        self.pins = pins
        // When all of them are in one place, the file is damaged.
        isExact = known.count > 1 && known[known.count - 1].1 > known[0].1
    }

    /// For a file without an index: as if every second took up the same room.
    init(size: Int64, duration: Double) {
        times = [0]
        offsets = [0]
        begins = [0]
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
        default: begins[here]
        }
    }

    /// The little parts that are read as well for a place when some of the subtitles in the file are on.
    func asides(of time: Double, for texts: Set<Int>) -> [Range<Int64>] {
        guard isExact, !lines.isEmpty, !texts.isEmpty else { return [] }
        let here = entry(time)
        return lines.indices.filter(texts.contains).map { lines[$0][here] }.filter { $0 >= 0 }.map { $0 ..< min(size, $0 + 64 << 10) }
    }

    /// Anything further away from its picture than that isn't worth everything in between.
    private static let reach: Int64 = 8 << 20

    /// Takes in where the sound that goes with a key frame is, by the place of the key frame, and the same for each of the subtitles.
    mutating func add(sound: [Int64: Int64], lines: [[Int64: Int64]]) {
        guard isExact else { return }
        begins = offsets.map { offset in sound[offset].map { $0 < offset && offset - $0 < Self.reach ? $0 : offset } ?? offset }
        self.lines = lines.contains { !$0.isEmpty } ? lines.map { line in offsets.map { line[$0] ?? -1 } } : []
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
            else if head.count > 12, ["ftyp", "moov", "mdat", "free", "wide", "skip"].contains(name(head, 4)) { try await mp4(head, size: size, duration: duration, fetch) }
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

        func maybe(_ at: Int64?, _ id: UInt32) async throws -> (bytes: [UInt8], one: Element)? {
            guard let at else { return nil }
            return try await part(at, id)
        }
        async let infoPart = maybe(places[Name.info], Name.info)
        async let tracksPart = part(tracksAt, Name.tracks)
        async let cuesPart = part(cuesAt, Name.cues)

        var tick = 1e-3, length = 0.0
        if let (bytes, one) = try await infoPart {
            each(bytes, one.start, one.end) { field in
                if field.id == 0x2AD7B1 { tick = Double(number(bytes, field)) / 1e9 }
                if field.id == 0x4489 { length = fraction(bytes, field) }
                return true
            }
        }
        var video: UInt64?
        guard let (trackBytes, tracks) = try await tracksPart else { return nil }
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
        guard let video, let (bytes, cues) = try await cuesPart else { return nil }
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
                guard let cluster, cluster < UInt64(size - base) else { return true }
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
        /// The numbers in a table that says how many samples in a row have the same one, for each sample.
        func runs(_ table: (count: Int, first: Int)) -> AnyIterator<Int> {
            var run = 0, left = table.count > 0 ? word(table.first) : 0
            return AnyIterator {
                while left <= 0 { run += 1; guard run < table.count else { return nil }; left = word(table.first + run * 8) }
                left -= 1
                return word(table.first + run * 8 + 4)
            }
        }
        /// Whether a track holds subtitles that the player can show. Those of the web in here are nothing that FFmpeg knows, and aren't counted by anybody.
        func isText(_ track: Range<Int>, _ kind: String) -> Bool {
            guard ["sbtl", "subt", "text"].contains(kind) else { return ["subp", "clcp"].contains(kind) }
            guard let entries = find(["mdia", "minf", "stbl", "stsd"], in: track), entries.count >= 16 else { return true }
            return ["text", "tx3g", "c608", "stpp", "dfxp"].contains(String(decoding: bytes[entries.lowerBound + 12 ..< entries.lowerBound + 16], as: UTF8.self))
        }
        /// What a track holds: "vide", "soun" or one of the names for subtitles.
        func kind(of track: Range<Int>) -> String? {
            find(["mdia", "hdlr"], in: track).flatMap { $0.count >= 12 ? String(decoding: bytes[$0.lowerBound + 8 ..< $0.lowerBound + 12], as: UTF8.self) : nil }
        }
        /// The number that other tracks know a track by.
        func number(of track: Range<Int>) -> Int? {
            find(["tkhd"], in: track).flatMap { $0.count >= 24 ? word($0.lowerBound + (bytes[$0.lowerBound] == 1 ? 20 : 12)) : nil }
        }
        /// The tracks that hold a track's chapters.
        func chapters(of track: Range<Int>) -> [Int] {
            find(["tref", "chap"], in: track).map { body in (0 ..< min(64, body.count / 4)).map { word(body.lowerBound + $0 * 4) } } ?? []
        }
        /// How many of a track's units a second has.
        func scale(of track: Range<Int>) -> Double? {
            find(["mdia", "mdhd"], in: track).flatMap { $0.count >= 24 ? Double(max(1, word($0.lowerBound + (bytes[$0.lowerBound] == 1 ? 20 : 12)))) : nil }
        }
        /// What the film's own start is, in the track's clock, and how long nothing is shown before it, in that of the film.
        /// Nothing says where it starts when `early` is nil, and it's cut together from several parts when there's more after the first one.
        func edits(of track: Range<Int>) -> (early: Double?, empty: Double, isCut: Bool) {
            var empty = 0.0, early: Double?
            guard let edits = find(["edts", "elst"], in: track), edits.count >= 8 else { return (nil, 0, false) }
            let isLong = bytes[edits.lowerBound] == 1, entry = isLong ? 20 : 12
            for index in 0 ..< min(8, max(0, word(edits.lowerBound + 4))) {
                let place = edits.lowerBound + 8 + index * entry
                guard place + entry <= edits.upperBound else { break }
                let start = isLong ? long(place + 8) : Int(Int32(truncatingIfNeeded: word(place + 4)))
                if start >= 0 { if early != nil { return (early, empty, true) }; early = Double(start) } else if early == nil { empty += Double(isLong ? long(place) : word(place)) }
            }
            return (early, empty, false)
        }
        /// Where the part of a track is that holds what's played at each of these moments, which only go up. Nil when that can't be told.
        func places(of track: Range<Int>, at moments: [Double], clock: Double) -> [Int64]? {
            guard let scale = scale(of: track), let tables = find(["mdia", "minf", "stbl"], in: track),
                  let spans = table(find(["stts"], in: tables), entry: 8), let groups = table(find(["stsc"], in: tables), entry: 12), spans.count > 0, groups.count > 0 else { return nil }
            let isWide = find(["co64"], in: tables) != nil
            guard let chunks = table(find([isWide ? "co64" : "stco"], in: tables), entry: isWide ? 8 : 4), chunks.count > 0 else { return nil }
            let (start, empty, isCut) = edits(of: track), early = start ?? 0
            guard !isCut else { return nil }
            // Some kinds of sound have key frames of their own, and the player goes back to one of those.
            let marks = table(find(["stss"], in: tables), entry: 4) ?? (0, 0)
            var found: [Int64] = [], span = 0, spanStart = 0, spanTime = 0.0, group = 0, chunk = 0, chunkStart = 0, mark = 0
            for moment in moments {
                let time = max(0, (moment - empty / clock) * scale + early)
                while span + 1 < spans.count, spanTime + Double(word(spans.first + span * 8)) * Double(word(spans.first + span * 8 + 4)) <= time {
                    spanTime += Double(word(spans.first + span * 8)) * Double(word(spans.first + span * 8 + 4))
                    spanStart += word(spans.first + span * 8)
                    span += 1
                }
                let long = Double(max(1, word(spans.first + span * 8 + 4)))
                var sample = spanStart + Int(min(Double(max(0, word(spans.first + span * 8) - 1)), max(0, (time - spanTime) / long)))
                if marks.count > 0 {
                    while mark + 1 < marks.count, word(marks.first + (mark + 1) * 4) - 1 <= sample { mark += 1 }
                    sample = min(sample, max(0, word(marks.first + mark * 4) - 1))
                }
                while chunk + 1 < chunks.count {
                    while group + 1 < groups.count, word(groups.first + (group + 1) * 12) - 1 <= chunk { group += 1 }
                    let inside = word(groups.first + group * 12 + 4)
                    guard inside > 0 else { return nil }
                    if chunkStart + inside > sample { break }
                    chunkStart += inside
                    chunk += 1
                }
                found.append(Int64(isWide ? self.long(chunks.first + chunk * 8) : word(chunks.first + chunk * 4)))
            }
            return found
        }
    }

    private static func mp4(_ firstHead: Data, size: Int64, duration: Double, _ fetch: Fetch) async throws -> FilmIndex? {
        let initial = [UInt8](firstHead)
        var at: Int64 = 0, found: Range<Int64>?
        for _ in 0 ..< 32 where found == nil && at + 16 <= size {
            let slice: [UInt8] = if at + 16 <= Int64(initial.count) {
                Array(initial[Int(at) ..< Int(at) + 16])
            } else {
                [UInt8](try await fetch(at ..< at + 16))
            }
            let head = Boxes(bytes: slice)
            guard head.bytes.count == 16 else { return nil }
            var long = Int64(head.word(0))
            if long == 1 { long = Int64(head.long(8)) } else if long == 0 { long = size - at }
            guard long >= 8, long <= size - at else { return nil }
            if String(decoding: head.bytes[4 ..< 8], as: UTF8.self) == "moov" { found = at ..< at + long }
            at += long
        }
        guard let found else { return nil }
        let bytes: [UInt8]
        if found.upperBound <= Int64(initial.count) {
            bytes = Array(initial[Int(found.lowerBound) ..< Int(found.upperBound)])
        } else {
            guard let loaded = try await whole(found, size, fetch) else { return nil }
            bytes = loaded
        }
        let boxes = Boxes(bytes: bytes), all = 8 ..< bytes.count
        for track in boxes.list(all) where track.name == "trak" {
            guard boxes.kind(of: track.body) == "vide", let scale = boxes.scale(of: track.body), let tables = boxes.find(["mdia", "minf", "stbl"], in: track.body) else { continue }
            func table(_ name: String, _ entry: Int, skip: Int = 4) -> (count: Int, first: Int)? { boxes.table(boxes.find([name], in: tables), entry: entry, skip: skip) }
            // Every frame can be shown by itself when there's no list of those that can.
            guard let marked = table("stss", 4), let spans = table("stts", 8), let groups = table("stsc", 12), groups.count > 0,
                  let sizes = boxes.find(["stsz"], in: tables), sizes.count >= 12 else { return nil }
            let isWide = boxes.find(["co64"], in: tables) != nil
            guard let chunks = isWide ? table("co64", 8) : table("stco", 4), chunks.count > 0 else { return nil }
            let same = boxes.word(sizes.lowerBound + 4), count = boxes.word(sizes.lowerBound + 8), firstSize = sizes.lowerBound + 12
            guard same > 0 ? count < 12 << 20 : count <= (sizes.upperBound - firstSize) / 4 else { return nil }

            // Frames that the player can start from without being key frames in the strict sense are listed elsewhere, one by one or as a group.
            var starts = Set<Int>()
            for list in [marked, table("stps", 4) ?? (0, 0)] { for index in 0 ..< list.count { starts.insert(boxes.word(list.first + index * 4) - 1) } }
            for (name, body) in boxes.list(tables) where name == "sbgp" && body.count >= 12 && String(decoding: bytes[body.lowerBound + 4 ..< body.lowerBound + 8], as: UTF8.self) == "rap " {
                guard let groups = boxes.table(body, entry: 8, skip: bytes[body.lowerBound] == 1 ? 12 : 8) else { continue }
                var sample = 0
                for index in 0 ..< groups.count where sample < count {
                    let end = min(count, sample + boxes.word(groups.first + index * 8))
                    if boxes.word(groups.first + index * 8 + 4) > 0 { starts.formUnion(sample ..< end) }
                    sample = end
                }
            }
            let keys = starts.sorted()
            guard keys.count > 1 else { return nil }

            let (cut, empty, isCut) = boxes.edits(of: track.body), shifts = table("ctts", 8)
            guard !isCut else { return nil }
            var early = cut ?? 0, ahead = 0.0, taken = 0.0
            // When some frames are shown before they're decoded, FFmpeg moves the track's clock by the most that happens. It leaves out the last two.
            if let shifts { for index in 0 ..< max(0, shifts.count - 2) where boxes.word(shifts.first + index * 8) > 0 { ahead = max(ahead, -Double(Int32(truncatingIfNeeded: boxes.word(shifts.first + index * 8 + 4)))) } }
            if cut != nil {
                // The player counts from the first picture that's really shown from there on.
                let lengths = boxes.runs(spans), delays = shifts.map(boxes.runs)
                var decoded = 0.0, first = Double.infinity, sample = 0, origin: Double?
                while sample < count, decoded <= early + scale {
                    let shown = decoded + Double(Int32(truncatingIfNeeded: delays?.next() ?? 0))
                    if shown >= early { first = min(first, shown); origin = origin ?? decoded }
                    decoded += Double(lengths.next() ?? 0)
                    sample += 1
                }
                if let origin { early = max(first, origin); taken = max(0, first - origin) }
            }
            // FFmpeg takes both of these off a place before it looks for the key frame. That can be more than there is between when that one is decoded and shown,
            // as in a film that was cut between two key frames.
            let extra = (taken + ahead) / scale
            guard extra < 1 else { return nil }

            // The tables are run through once, side by side, from one key frame to the next.
            var times: [Double] = [], offsets: [Int64] = [], decodes: [Double] = []
            var span = 0, spanStart = 0, spanTime = 0.0
            var shift = 0, shiftStart = 0
            var group = 0, chunk = 0, chunkStart = 0
            var sample = 0, offset: Int64 = 0
            func perChunk() -> Int { while group + 1 < groups.count, boxes.word(groups.first + (group + 1) * 12) - 1 <= chunk { group += 1 }; return boxes.word(groups.first + group * 12 + 4) }
            for key in keys {
                guard key >= 0, key < count else { return nil }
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
                if same > 0 {
                    let (more, isTooMuch) = Int64(key - sample).multipliedReportingOverflow(by: Int64(same))
                    guard !isTooMuch, more < size else { return nil }
                    offset += more
                    sample = key
                }
                while sample < key { offset += Int64(boxes.word(firstSize + sample * 4)); sample += 1 }
                let start = Int64(isWide ? boxes.long(chunks.first + chunk * 8) : boxes.word(chunks.first + chunk * 4))
                // Nothing in the file says that a table is right.
                guard start >= 0, start < size, offset < size - start else { continue }
                // The player starts from the last one before what's cut off at the start, and there's nothing before that.
                if decoded + late <= early { times = []; offsets = []; decodes = [] }
                times.append(max(0, (decoded + late - early) / scale))
                decodes.append((decoded - early) / scale)
                offsets.append(start + offset)
            }
            var clock = 1.0, length = 0.0
            if let head = boxes.find(["mvhd"], in: all), head.count >= 28 {
                let isLong = bytes[head.lowerBound] == 1
                clock = Double(max(1, boxes.word(head.lowerBound + (isLong ? 20 : 12))))
                length = Double(isLong ? boxes.long(head.lowerBound + 24) : boxes.word(head.lowerBound + 16)) / clock
            }
            // A film that goes on being written in pieces only says here what's in the first of them.
            if boxes.find(["mvex"], in: all) != nil, max(length, times.last ?? 0) < duration * 0.9 { return nil }
            let tracks = boxes.list(all).filter { $0.name == "trak" }.map(\.body)
            // Nothing at all is shown until the first of them begins, and the player counts from there.
            let common = tracks.filter { ["vide", "soun"].contains(boxes.kind(of: $0)) }.map { boxes.edits(of: $0).empty }.min() ?? 0
            if empty > common { times = times.map { $0 + (empty - common) / clock } }
            length = max(0, length - common / clock)
            var film = FilmIndex(times: times, offsets: offsets, size: size, duration: length > 0 ? length : duration, pins: [0 ..< min(size, 65536), found])

            // The player takes each track from where it is at that moment, and reads whatever comes first in the file. Rounding can make that one frame of sound earlier.
            let moments = decodes.map { $0 - ahead / scale + empty / clock - 0.05 }, chapters = Set(tracks.flatMap(boxes.chapters))
            var sound: [Int64: Int64] = [:], lines: [[Int64: Int64]] = []
            for other in tracks.prefix(200) where !chapters.contains(boxes.number(of: other) ?? -1) {
                let kind = boxes.kind(of: other) ?? "", isText = boxes.isText(other, kind)
                guard kind == "soun" || isText else { continue }
                var known: [Int64: Int64] = [:]
                for (offset, place) in zip(offsets, boxes.places(of: other, at: moments, clock: clock) ?? []) where place >= 0 && place < size {
                    // One that has ended, or is kept somewhere else, says nothing about the others.
                    if isText { known[offset] = place } else if place >= offset || offset - place < Self.reach { sound[offset] = min(sound[offset] ?? place, place) }
                }
                if isText { lines.append(known) }
            }
            film.add(sound: sound, lines: lines)
            film.beyond += extra
            return film.isExact ? film : nil
        }
        return nil
    }
}

/// Keeps parsed container indices in memory and on disk so re-opening or resuming a film knows keyframe offsets on the first round trip.
final class FilmIndexCache: @unchecked Sendable {
    static let shared = FilmIndexCache()
    private let lock = NSLock()
    private var entries: [String: (index: FilmIndex, used: Int)] = [:]
    private var uses = 0
    private let limit = 64

    static func key(server: String, source: String, size: Int64, tag: String?) -> String {
        "film-index/\(server)/\(source)/\(size)/\(tag ?? "")"
    }

    func get(_ key: String) -> FilmIndex? {
        if let hit = lock.withLock({ () -> FilmIndex? in
            guard var entry = entries[key] else { return nil }
            uses += 1
            entry.used = uses
            entries[key] = entry
            return entry.index
        }) { return hit }
        guard let saved: FilmIndex = DiskCache.shared.readNow(key) else { return nil }
        set(saved, for: key, persist: false)
        return saved
    }

    func set(_ index: FilmIndex, for key: String, persist: Bool = true) {
        guard index.isExact else { return }
        lock.withLock {
            uses += 1
            entries[key] = (index, uses)
            if entries.count > limit {
                for (old, _) in entries.sorted(by: { $0.value.used < $1.value.used }).prefix(limit / 4) { entries[old] = nil }
            }
        }
        if persist { Task { await DiskCache.shared.write(index, key) } }
    }
}
