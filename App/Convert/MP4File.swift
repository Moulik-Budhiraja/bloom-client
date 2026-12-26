import CoreMedia
import Foundation

/// Reads MP4 and MOV files.
final class MP4File: FilmFile {
    let format: CMVideoFormatDescription
    private(set) var origin: Int64 = 0
    private(set) var soundHead: Data?

    private struct Sample { var number: Int, place: Int64, size: Int, time: Int64, isKey: Bool, isPicture: Bool }
    private let source: FilmSource
    /// Everything that's wanted, in the order it's in the file.
    private var samples: [Sample] = []
    private var at = 0
    /// Ten microseconds, fine enough for every kind of sound.
    private static let tick: Int64 = 10000

    init(_ source: FilmSource, sound wanted: Int?) throws {
        self.source = source
        var film: Data?
        while source.place + 8 <= source.size, film == nil {
            let start = source.place, head = try source.read(8), name = String(decoding: head.suffix(4), as: UTF8.self)
            var size = head.number(0, 4)
            if size == 1 { size = try source.read(8).number(0, 8) } else if size == 0 { size = source.size - start }
            guard size >= 8, size <= source.size - start else { throw FilmError.unsupported("It ends too early.") }
            if name == "moov" { guard size <= 512 << 20 else { throw FilmError.unsupported("A part of it is too big.") }; film = try source.read(Int(start + size - source.place)) } else { source.move(to: start + size) }
        }
        guard let film else { throw FilmError.unsupported("It doesn't say what's in it.") }
        let boxes = Self.boxes(film)
        // Its pictures are listed all over the file.
        guard !boxes.contains(where: { $0.name == "mvex" }) else { throw FilmError.unsupported("It comes in fragments.") }
        let scale = boxes.first { $0.name == "mvhd" }.map { $0.data.number($0.data.first == 1 ? 20 : 12, 4) } ?? 1000
        let tracks = boxes.filter { $0.name == "trak" }.map { Track($0.data, scale: scale) }

        guard let video = tracks.first(where: { $0.kind == "vide" }), let entry = video.entry else { throw FilmError.unsupported("There are no pictures in it.") }
        let isHEVC = ["hvc1", "hev1", "dvh1", "dvhe"].contains(entry.name)
        guard isHEVC || ["avc1", "avc3"].contains(entry.name) else { throw FilmError.unsupported("The video hardware isn't given \(entry.name).") }
        let details = Self.boxes(entry.data.part(78, entry.data.count))
        guard let setup = details.first(where: { $0.name == (isHEVC ? "hvcC" : "avcC") })?.data else { throw FilmError.unsupported("The picture's setup is missing.") }
        if let shape = details.first(where: { $0.name == "pasp" })?.data, shape.number(4, 4) > 0, abs(Double(shape.number(0, 4)) / Double(shape.number(4, 4)) - 1) >= 0.01 { throw FilmError.unsupported("Its pictures aren't shown as they are.") }
        guard video.isUpright else { throw FilmError.unsupported("It's shown turned.") }
        var colors = FilmColors(screen: details.first { $0.name == "mdcv" && $0.data.count == 24 }.map { Data($0.data) }, light: details.first { $0.name == "clli" && $0.data.count == 4 }.map { Data($0.data) })
        if let stored = details.first(where: { $0.name == "colr" })?.data, ["nclx", "nclc"].contains(String(decoding: stored.prefix(4), as: UTF8.self)) {
            (colors.primaries, colors.transfer, colors.matrix) = (Int(stored.number(4, 2)), Int(stored.number(6, 2)), Int(stored.number(8, 2)))
            colors.isFull = stored.count > 10 && stored.number(10, 1) & 0x80 != 0
        }
        format = try Film.format(isHEVC: isHEVC, setup: Data(setup), width: Int(entry.data.number(24, 2)), height: Int(entry.data.number(26, 2)), colors: colors)
        samples = try video.samples(isPicture: true)

        if let wanted {
            let sounds = tracks.filter { $0.kind == "soun" }
            guard sounds.indices.contains(wanted - 1), let entry = sounds[wanted - 1].entry, let track = Self.sound(entry) else { throw FilmError.unsupported("Its sound isn't known here.") }
            soundHead = MatroskaFile.head(tick: Self.tick, track: track)
            samples = (samples + (try sounds[wanted - 1].samples(isPicture: false))).sorted { $0.place < $1.place }
        }
        guard isInOrder else { throw FilmError.unsupported("Its pictures and its sound are far apart.") }
        // Sound can begin a moment early, for the decoder to get going. That isn't heard.
        origin = max(0, samples.map(\.time).min() ?? 0)
    }

    /// It's read from the start to the end, so what belongs together has to be close together. Some files have all the sound after the pictures.
    private var isInOrder: Bool {
        let limit = 3 * FilmPart.second
        // How late anything of the other kind is that's still to come.
        var picture = Int64.max, sound = Int64.max, number = Int.max
        for one in samples.reversed() {
            if one.isPicture {
                // Decoders need them in the order they're listed in.
                guard one.number < number else { return false }
                (number, picture) = (one.number, min(picture, one.time))
            } else { sound = min(sound, one.time) }
            let other = one.isPicture ? sound : picture
            if other != .max, one.time - other > limit { return false }
        }
        return true
    }

    func move(to time: Int64) throws {
        at = 0
        guard time > 0 else { return }
        guard let key = samples.indices.filter({ samples[$0].isPicture && samples[$0].isKey && samples[$0].time <= time }).max(by: { samples[$0].time < samples[$1].time }) else { return }
        // The sound for this place can be stored a little before the pictures.
        let early = samples[key].time
        at = samples.indices.first { $0 >= key || !samples[$0].isPicture && samples[$0].time >= early } ?? key
        skipsUntil = key
    }

    /// Pictures before this one aren't wanted.
    private var skipsUntil = 0

    func next() throws -> FilmPart? {
        while at < samples.count {
            let one = samples[at]
            defer { at += 1 }
            if one.isPicture, at < skipsUntil { continue }
            // Nothing is this big. The table is damaged there, and the film goes on after it.
            guard one.size <= 64 << 20, one.place + Int64(one.size) <= source.size else {
                // mpv finds out what there is of a picture.
                if one.isPicture { throw FilmError.unsupported("It ends too early.") }
                continue
            }
            source.move(to: one.place)
            let data = try source.read(one.size)
            if one.isPicture { return FilmPart(isPicture: true, time: one.time, isKey: one.isKey, data: data) }
            let ticks = one.time * (1_000_000_000 / Self.tick) / FilmPart.second
            return FilmPart(isPicture: false, time: one.time, data: ticks < 0 ? MatroskaFile.cluster(at: 0, offset: Int16(max(-32768, ticks)), data) : MatroskaFile.cluster(at: ticks, data))
        }
        return nil
    }

    // MARK: Boxes

    struct Box { var name: String, data: Data }

    static func boxes(_ data: Data) -> [Box] {
        var all: [Box] = [], at = 0
        while at + 8 <= data.count {
            var size = Int(data.number(at, 4)), head = 8
            if size == 1 { size = Int(data.number(at + 8, 8)); head = 16 } else if size == 0 { size = data.count - at }
            guard size >= head, size <= data.count - at else { break }
            all.append(Box(name: String(decoding: data.part(at + 4, 4), as: UTF8.self), data: data.part(at + head, size - head)))
            at += size
        }
        return all
    }

    private struct Track {
        var kind = "", scale: Int64 = 1, shift: Int64 = 0, isUpright = true
        /// Parts of it are left out when it's played.
        private var isCut = false
        var entry: Box?
        private var tables: [String: Data] = [:]

        init(_ data: Data, scale whole: Int64) {
            let boxes = MP4File.boxes(data), media = boxes.first { $0.name == "mdia" }.map { MP4File.boxes($0.data) } ?? []
            kind = media.first { $0.name == "hdlr" }.map { String(decoding: $0.data.part(8, 4), as: UTF8.self) } ?? ""
            if let head = media.first(where: { $0.name == "mdhd" })?.data { scale = max(1, head.number(head.first == 1 ? 20 : 12, 4)) }
            if let head = boxes.first(where: { $0.name == "tkhd" })?.data {
                let at = head.first == 1 ? 52 : 40
                isUpright = head.number(at, 4) == 0x10000 && head.number(at + 4, 4) == 0 && head.number(at + 12, 4) == 0 && head.number(at + 16, 4) == 0x10000
            }
            let table = media.first { $0.name == "minf" }.map { MP4File.boxes($0.data) }?.first { $0.name == "stbl" }.map { MP4File.boxes($0.data) } ?? []
            for one in table { tables[one.name] = one.data }
            entry = tables["stsd"].flatMap { MP4File.boxes($0.part(8, $0.count)).first }
            // Where the track begins, and what's left out before that.
            guard let edits = boxes.first(where: { $0.name == "edts" }).flatMap({ MP4File.boxes($0.data).first { $0.name == "elst" } })?.data else { return }
            let isLong = edits.first == 1, width = isLong ? 20 : 12, count = Int(edits.number(4, 4)), all = media.first { $0.name == "mdhd" }.map { $0.data.number($0.data.first == 1 ? 24 : 16, $0.data.first == 1 ? 8 : 4) } ?? 0
            guard 8 + count * width <= edits.count else { isCut = true; return }
            for number in 0 ..< count {
                let at = 8 + number * width, length = Double(edits.number(at, isLong ? 8 : 4)) / Double(max(1, whole)) * Double(scale)
                let from = isLong ? edits.number(at + 8, 8) : Int64(Int32(truncatingIfNeeded: edits.number(at + 4, 4)))
                guard (0 ... 1e15).contains(length), (-1 ... 1 << 50).contains(from) else { isCut = true; return }
                if from == -1 { shift += Int64(length); continue }
                shift -= from
                // Only the start can be left out here, and a moment at the end.
                isCut = number + 1 < count || length > 0 && Double(all) - Double(from) - length > Double(scale)
                break
            }
        }

        func samples(isPicture: Bool) throws -> [Sample] {
            guard let sizes = tables["stsz"], let runs = tables["stsc"], let durations = tables["stts"], let places = tables["co64"] ?? tables["stco"] else { throw FilmError.unsupported("It doesn't say where its pictures are.") }
            let count = Int(sizes.number(8, 4)), same = Int(sizes.number(4, 4)), wide = tables["co64"] != nil ? 8 : 4
            /// How many entries a table has, as long as they're all there.
            func entries(_ table: Data?, _ size: Int) throws -> Int {
                guard let table else { return 0 }
                let count = Int(table.number(4, 4))
                guard 8 + count * size <= table.count else { throw FilmError.unsupported("It doesn't say where its pictures are.") }
                return count
            }
            guard !isCut else { throw FilmError.unsupported("Parts of it are left out.") }
            guard count > 0, same > 0 ? count < 100_000_000 : sizes.count >= 12 + count * 4 else { throw FilmError.unsupported("It doesn't say where its pictures are.") }
            var all: [Sample] = []
            all.reserveCapacity(count)
            // Which are where: so many in each chunk, from one chunk on.
            let steps = try entries(runs, 12), chunks = try entries(places, wide)
            for step in 0 ..< steps {
                let from = Int(runs.number(8 + step * 12, 4)), each = Int(runs.number(12 + step * 12, 4)), to = step + 1 < steps ? Int(runs.number(20 + step * 12, 4)) : chunks + 1
                guard from > 0, from <= to, to <= chunks + 1 else { throw FilmError.unsupported("It doesn't say where its pictures are.") }
                // Files that were joined can change what the decoder has to know in the middle.
                guard runs.number(16 + step * 12, 4) == 1 else { throw FilmError.unsupported("It changes in the middle.") }
                for chunk in from ..< to {
                    var place = places.number(8 + (chunk - 1) * wide, wide)
                    guard (0 ... 1 << 50).contains(place) else { throw FilmError.unsupported("It doesn't say where its pictures are.") }
                    for _ in 0 ..< min(each, count - all.count) {
                        let size = same > 0 ? same : Int(sizes.number(12 + all.count * 4, 4))
                        all.append(Sample(number: all.count, place: place, size: size, time: 0, isKey: tables["stss"] == nil, isPicture: isPicture))
                        place += Int64(size)
                    }
                }
            }
            // When they're shown: when they're decoded, and so much later.
            var number = 0, time: Int64 = 0
            for step in 0 ..< (try entries(durations, 8)) {
                let length = durations.number(12 + step * 8, 4)
                // Some have steps back in here to put a mistake right.
                guard length < 1 << 31 else { throw FilmError.unsupported("Its times go back.") }
                for _ in 0 ..< min(Int(durations.number(8 + step * 8, 4)), all.count - number) { all[number].time = time; time += length; number += 1 }
            }
            if let later = tables["ctts"] {
                number = 0
                for step in 0 ..< (try entries(later, 8)) {
                    let offset = Int64(Int32(truncatingIfNeeded: later.number(12 + step * 8, 4)))
                    for _ in 0 ..< min(Int(later.number(8 + step * 8, 4)), all.count - number) { all[number].time += offset; number += 1 }
                }
            }
            if let keys = tables["stss"] { for step in 0 ..< (try entries(keys, 4)) { let key = Int(keys.number(8 + step * 4, 4)) - 1; if all.indices.contains(key) { all[key].isKey = true } } }
            for index in all.indices {
                let time = Double(all[index].time + shift) * Double(FilmPart.second) / Double(scale)
                guard abs(time) < Double(FilmPart.latest) else { throw FilmError.unsupported("Its times make no sense.") }
                all[index].time = Int64(time.rounded())
            }
            return all
        }
    }

    /// The same sound as a Matroska file would describe it. Nothing for kinds that are rarely in here.
    private static func sound(_ entry: Box) -> Data? {
        // An older QuickTime version has more before its boxes.
        let version = entry.data.number(8, 2), extra = version == 1 ? 16 : version == 2 ? 36 : 0, inner = boxes(entry.data.part(28 + extra, entry.data.count))
        let channels = Int(entry.data.number(16, 2)), rate = Double(entry.data.number(24, 4)) / 65536
        guard version < 2 else { return nil }
        switch entry.name {
        case "ac-3": return MatroskaFile.track(codec: "A_AC3", setup: nil, rate: rate, channels: channels)
        case "ec-3": return MatroskaFile.track(codec: "A_EAC3", setup: nil, rate: rate, channels: channels)
        case "dtsc", "dtsh", "dtsl", "dtse": return MatroskaFile.track(codec: "A_DTS", setup: nil, rate: rate, channels: channels)
        case "mp4a":
            guard let details = inner.first(where: { $0.name == "esds" })?.data, let (kind, setup) = decoder(details) else { return nil }
            switch kind {
            case 0x40, 0x66, 0x67, 0x68: return setup.isEmpty ? nil : MatroskaFile.track(codec: "A_AAC", setup: setup, rate: rate, channels: channels)
            case 0x69, 0x6B: return MatroskaFile.track(codec: "A_MPEG/L3", setup: nil, rate: rate, channels: channels)
            default: return nil
            }
        default: return nil
        }
    }

    /// Goes down to what the sound's decoder has to know.
    private static func decoder(_ data: Data) -> (kind: Int, setup: Data)? {
        var at = 4, kind: Int?
        while at < data.count {
            let tag = data.number(at, 1)
            at += 1
            var size = 0
            for _ in 0 ..< 4 { let byte = data.number(at, 1); at += 1; size = size << 7 | Int(byte & 0x7F); if byte & 0x80 == 0 { break } }
            switch tag {
            case 3: at += data.number(at + 2, 1) & 0x80 != 0 ? 5 : 3
            case 4: kind = Int(data.number(at, 1)); at += 13
            case 5: return kind.map { ($0, Data(data.part(at, size))) }
            default: at += size
            }
        }
        return kind.map { ($0, Data()) }
    }
}
