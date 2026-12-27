import CoreMedia
import Foundation

/// Reads MKV and WebM files.
final class MatroskaFile: FilmFile {
    let format: CMVideoFormatDescription
    /// mpv counts from the time of the first cluster.
    private(set) var origin: Int64 = 0
    private(set) var soundHead: Data?

    private let source: FilmSource
    private var picture = 0, sound: Int?
    /// How many nanoseconds one tick is.
    private var tick: Int64 = 1_000_000
    /// Where the pictures that can be shown by themselves are, as the file lists them.
    private var cues: [(time: Int64, place: Int64)] = []
    /// Where everything else counts from, and where the first cluster is.
    private var base: Int64 = 0, first: Int64 = 0
    /// The time of the group a picture is in.
    private var cluster: Int64 = 0
    /// Where the film ends in the file.
    private var end: Int64

    private enum ID {
        static let segment = 0x1853_8067, seek = 0x114D_9B74, info = 0x1549_A966, tracks = 0x1654_AE6B, cues = 0x1C53_BB6B, cluster = 0x1F43_B675
    }

    init(_ source: FilmSource, sound wanted: Int?) throws {
        self.source = source
        end = source.size
        let head = try Self.element(source)
        source.move(to: source.place + (head.size ?? 0))
        let segment = try Self.element(source)
        guard segment.id == ID.segment else { throw FilmError.unsupported("It isn't a film.") }
        base = source.place
        if let size = segment.size { end = min(end, base + size) }

        var info: Data?, tracks: Data?, list: Data?, places: [Int: Int64] = [:]
        while tracks == nil || info == nil || first == 0 {
            guard source.place < end else { break }
            let start = source.place, one = try Self.element(source)
            if one.id == ID.cluster { first = start; break }
            guard let size = one.size else { throw FilmError.unsupported("A part of it has no length.") }
            switch one.id {
            case ID.info: info = try Self.body(source, size)
            case ID.tracks: tracks = try Self.body(source, size)
            case ID.cues: list = try Self.body(source, size)
            case ID.seek:
                for entry in Self.parts(try Self.body(source, size)) where entry.id == 0x4DBB {
                    let parts = Self.parts(entry.data)
                    if let id = parts.first(where: { $0.id == 0x53AB })?.data, let place = parts.first(where: { $0.id == 0x53AC })?.data { places[Int(id.number(0, id.count))] = place.number(0, place.count) }
                }
            // Pictures and fonts can be big.
            default: source.move(to: source.place + size)
            }
        }
        guard let tracks, first > 0 else { throw FilmError.unsupported("There are no pictures in it.") }
        if let scale = info.flatMap({ Self.parts($0).first { $0.id == 0x2AD7B1 } })?.data { tick = scale.number(0, scale.count) }
        guard (1 ... 1_000_000_000).contains(tick) else { throw FilmError.unsupported("Its times make no sense.") }

        let all = Self.parts(tracks).filter { $0.id == 0xAE }.map { (raw: $0.data, parts: Self.parts($0.data)) }
        func number(_ parts: [Part], _ id: Int) -> Int? { parts.first { $0.id == id }.map { Int($0.data.number(0, $0.data.count)) } }
        func text(_ parts: [Part], _ id: Int) -> String { parts.first { $0.id == id }.map { String(decoding: $0.data.prefix { $0 != 0 }, as: UTF8.self) } ?? "" }
        guard let video = all.first(where: { number($0.parts, 0x83) == 1 }), let track = number(video.parts, 0xD7) else { throw FilmError.unsupported("There are no pictures in it.") }
        let codec = text(video.parts, 0x86), details = video.parts.first { $0.id == 0xE0 }.map { Self.parts($0.data) } ?? []
        guard ["V_MPEGH/ISO/HEVC", "V_MPEG4/ISO/AVC"].contains(codec), !video.parts.contains(where: { $0.id == 0x6D80 }) else { throw FilmError.unsupported("The video hardware isn't given \(codec).") }
        guard let setup = video.parts.first(where: { $0.id == 0x63A2 })?.data, let width = number(details, 0xB0), let height = number(details, 0xBA) else { throw FilmError.unsupported("The picture's setup is missing.") }
        // Pictures that are cut off or stretched when they're shown.
        let isCut = [0x54AA, 0x54BB, 0x54CC, 0x54DD].contains { number(details, $0) ?? 0 > 0 }
        let shown = (number(details, 0x54B0) ?? width, number(details, 0x54BA) ?? height)
        guard !isCut, abs(Double(shown.0) / Double(max(1, shown.1)) * Double(height) / Double(width) - 1) < 0.01 else { throw FilmError.unsupported("Its pictures aren't shown as they are.") }
        let turns = details.first { $0.id == 0x7670 }.map { Self.parts($0.data) } ?? []
        guard !turns.contains(where: { [0x7673, 0x7674, 0x7675].contains($0.id) && abs(Self.real($0.data)) > 0.01 }) else { throw FilmError.unsupported("It's shown turned.") }
        format = try Film.format(isHEVC: codec == "V_MPEGH/ISO/HEVC", setup: Data(setup), width: width, height: height, colors: details.first { $0.id == 0x55B0 }.map { Self.colors(Self.parts($0.data)) } ?? .init())
        picture = track

        if let wanted {
            let sounds = all.filter { number($0.parts, 0x83) == 2 }
            guard sounds.indices.contains(wanted - 1), let track = number(sounds[wanted - 1].parts, 0xD7) else { throw FilmError.unsupported("Its sound can't be found.") }
            sound = track
            soundHead = Self.head(tick: tick, track: sounds[wanted - 1].raw)
        }

        if list == nil, let place = places[ID.cues], place > 0, place < end - base {
            source.move(to: base + place)
            // Without a list it can still be read from the start. A connection that breaks here is another matter.
            do { let one = try Self.element(source); if one.id == ID.cues, let size = one.size { list = try Self.body(source, size) } } catch FilmError.unsupported {}
        }
        cues = list.map { Self.parts($0) }?.compactMap { point in
            let parts = Self.parts(point.data)
            guard point.id == 0xBB, let time = number(parts, 0xB3), isSane(Int64(time)) else { return nil }
            for place in parts where place.id == 0xB7 {
                let parts = Self.parts(place.data)
                if number(parts, 0xF7) == track, let place = number(parts, 0xF1), place > 0, Int64(place) < end - base { return (Int64(time), base + Int64(place)) }
            }
            return nil
        }.sorted { $0.time < $1.time } ?? []
        source.move(to: first)
        origin = stamp(try start())
        source.move(to: first)
    }

    /// The time of the first cluster, which comes before everything that counts from it.
    private func start() throws -> Int64 {
        _ = try Self.element(source)
        for _ in 0 ..< 8 {
            let one = try Self.element(source)
            guard let size = one.size else { break }
            if one.id == 0xE7 { return try time(size) }
            source.move(to: source.place + size)
        }
        return 0
    }

    private func time(_ size: Int64) throws -> Int64 {
        let data = try Self.body(source, size), time = data.number(0, data.count)
        guard data.count <= 8, isSane(time) else { throw FilmError.unsupported("Its times make no sense.") }
        return time
    }

    private func isSane(_ ticks: Int64) -> Bool { ticks >= 0 && Double(ticks) * Double(tick) < Double(FilmPart.latest / FilmPart.second) * 1e9 }

    /// A number with a fraction, in four or eight bytes.
    private static func real(_ data: Data) -> Double { data.count == 4 ? Double(Float(bitPattern: UInt32(data.number(0, 4)))) : Double(bitPattern: UInt64(bitPattern: data.number(0, 8))) }

    private static func colors(_ parts: [Part]) -> FilmColors {
        func number(_ id: Int) -> Int? { parts.first { $0.id == id }.map { Int($0.data.number(0, $0.data.count)) } }
        var colors = FilmColors(primaries: number(0x55BB) ?? 2, transfer: number(0x55BA) ?? 2, matrix: number(0x55B1) ?? 2, isFull: number(0x55B9) == 2)
        if let most = number(0x55BC), let average = number(0x55BD) { colors.light = [most, average].reduce(Data()) { $0 + withUnsafeBytes(of: UInt16(clamping: $1).bigEndian) { Data($0) } } }
        let screen = parts.first { $0.id == 0x55D0 }.map { Self.parts($0.data) } ?? []
        func real(_ id: Int) -> Double? {
            guard let data = screen.first(where: { $0.id == id })?.data else { return nil }
            let value = Self.real(data)
            return value.isFinite ? min(max(value, 0), 100_000) : nil
        }
        // Green, blue, red and white, and then the brightest and the darkest. A video has whole numbers for them.
        let places = [0x55D3, 0x55D4, 0x55D5, 0x55D6, 0x55D1, 0x55D2, 0x55D7, 0x55D8].compactMap(real), ends = [0x55D9, 0x55DA].compactMap(real)
        if places.count == 8, ends.count == 2 {
            colors.screen = places.reduce(Data()) { $0 + withUnsafeBytes(of: UInt16(clamping: Int(($1 * 50000).rounded())).bigEndian) { Data($0) } }
            for end in ends { colors.screen! += withUnsafeBytes(of: UInt32(clamping: Int((end * 10000).rounded())).bigEndian) { Data($0) } }
        }
        return colors
    }

    func move(to time: Int64) throws {
        cluster = 0
        // The first pictures need no list.
        guard time > origin else { return source.move(to: first) }
        guard let cue = cues.last(where: { stamp($0.time) <= time }) else { throw FilmError.unsupported("It doesn't say where its pictures are.") }
        source.move(to: cue.place)
    }

    func next() throws -> FilmPart? {
        while source.place + 2 < end {
            // A file can end in the middle, when it was cut off while it was copied.
            let one: (id: Int, size: Int64?)
            do { one = try Self.element(source) } catch FilmError.unsupported(_) where source.place + 16 > end { return nil }
            if one.id == ID.cluster { continue }
            guard let size = one.size else { throw FilmError.unsupported("A part of it has no length.") }
            // mpv finds what comes behind the damage.
            guard source.place + size <= source.size else { throw FilmError.unsupported("It ends too early.") }
            switch one.id {
            case 0xE7: cluster = try time(size)
            case 0xA3, 0xA0:
                let data = try Self.body(source, size)
                if let part = try part(data, isGroup: one.id == 0xA0) { return part }
            default: source.move(to: source.place + size)
            }
        }
        return nil
    }

    private func part(_ data: Data, isGroup: Bool) throws -> FilmPart? {
        var block = data, isKey = false
        if isGroup {
            let parts = Self.parts(data)
            guard let inner = parts.first(where: { $0.id == 0xA1 })?.data else { return nil }
            block = inner
            isKey = !parts.contains { $0.id == 0xFB }
        }
        guard let (track, length) = Self.length(block, keepsMark: false), block.count >= length + 3 else { return nil }
        let offset = Int64(Int16(truncatingIfNeeded: block.number(length, 2))), flags = block.number(length + 2, 1), time = stamp(cluster + offset)
        if track == picture {
            guard flags & 0x06 == 0 else { throw FilmError.unsupported("Several pictures are stored as one.") }
            return FilmPart(isPicture: true, time: time, isKey: isGroup ? isKey : flags & 0x80 != 0, data: block.part(length + 3, block.count))
        }
        guard track == sound else { return nil }
        // A cluster of its own, with the block just as it was.
        let own = Self.written(0xE7, Self.bytes(cluster)) + Self.written(isGroup ? 0xA0 : 0xA3, data)
        return FilmPart(isPicture: false, time: time, data: Self.written(ID.cluster, own))
    }

    private func stamp(_ ticks: Int64) -> Int64 { Int64((Double(ticks) * Double(tick) * 0.00009).rounded()) }

    // MARK: Elements

    struct Part { var id: Int, data: Data }

    /// The ID and the length of what comes next in the file. Some have no length, and go on until something else begins.
    private static func element(_ source: FilmSource) throws -> (id: Int, size: Int64?) {
        let start = source.place, bytes = try source.read(Int(min(12, source.size - start)))
        guard let (id, first) = length(bytes, keepsMark: true), first <= 4, let (size, second) = length(bytes.part(first, 8), keepsMark: false) else { throw FilmError.unsupported("Something in it makes no sense.") }
        source.move(to: start + Int64(first + second))
        return (id, size == (1 << (7 * second)) - 1 ? nil : Int64(size))
    }

    /// What an element holds. Nothing that's needed is anywhere near this big, so its length is damaged if it says so.
    private static func body(_ source: FilmSource, _ size: Int64) throws -> Data {
        guard size <= 64 << 20 else { throw FilmError.unsupported("A part of it is too big.") }
        return try source.read(Int(size))
    }

    /// A number that says itself how long it is.
    private static func length(_ data: Data, keepsMark: Bool) -> (value: Int, count: Int)? {
        guard let first = data.first, first != 0 else { return nil }
        let count = first.leadingZeroBitCount + 1
        guard data.count >= count else { return nil }
        let value = data.number(0, count)
        return (Int(keepsMark ? value : value & ((1 << (7 * Int64(count))) - 1)), count)
    }

    static func parts(_ data: Data) -> [Part] {
        var all: [Part] = [], at = 0
        while at < data.count {
            guard let (id, first) = length(data.part(at, 4), keepsMark: true), let (size, second) = length(data.part(at + first, 8), keepsMark: false) else { break }
            at += first + second
            guard at + size <= data.count else { break }
            all.append(Part(id: id, data: data.part(at, size)))
            at += size
        }
        return all
    }

    // MARK: A file with only the sound

    /// - Parameter track: What the file says about the sound, or `track(…)` for one that isn't from such a file.
    static func head(tick: Int64, track: Data) -> Data {
        var kind = Data()
        for (id, value) in [(0x4286, 1), (0x42F7, 1), (0x42F2, 4), (0x42F3, 8), (0x4287, 4), (0x4285, 2)] { kind += written(id, Data([UInt8(value)])) }
        kind += written(0x4282, Data("matroska".utf8))
        var info = written(0x2AD7B1, bytes(tick))
        for id in [0x4D80, 0x5741] { info += written(id, Data("Bloom".utf8)) }
        var made = written(0x1A45_DFA3, kind)
        // It has no length, because nobody knows it yet.
        made += bytes(Int64(ID.segment))
        made += Data([0x01, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF])
        made += written(ID.info, info)
        made += written(ID.tracks, written(0xAE, track))
        return made
    }

    static func track(codec: String, setup: Data?, rate: Double, channels: Int) -> Data {
        var sound = written(0xB5, withUnsafeBytes(of: rate.bitPattern.bigEndian) { Data($0) })
        sound += written(0x9F, bytes(Int64(channels)))
        var made = Data()
        for (id, value) in [(0xD7, 1), (0x73C5, 1), (0x83, 2)] { made += written(id, Data([UInt8(value)])) }
        made += written(0x86, Data(codec.utf8))
        if let setup { made += written(0x63A2, setup) }
        made += written(0xE1, sound)
        return made
    }

    static func cluster(at ticks: Int64, offset: Int16 = 0, _ sound: Data) -> Data {
        let start = Data([0x81, UInt8(truncatingIfNeeded: offset >> 8), UInt8(truncatingIfNeeded: offset), 0x80])
        return written(ID.cluster, written(0xE7, bytes(ticks)) + written(0xA3, start + sound))
    }

    private static func written(_ id: Int, _ data: Data) -> Data {
        var size = (UInt64(data.count) | 1 << 56).bigEndian
        return bytes(Int64(id)) + withUnsafeBytes(of: &size) { Data($0) } + data
    }

    private static func bytes(_ value: Int64) -> Data {
        let count = max(1, (64 - value.leadingZeroBitCount + 7) / 8)
        return Data((0 ..< count).reversed().map { UInt8(truncatingIfNeeded: value >> (8 * Int64($0))) })
    }
}
