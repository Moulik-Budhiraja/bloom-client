import AVFoundation
import XCTest
@testable import Bloom

/// What's kept of a file.
final class SpansTests: XCTestCase {
    /// Checked against a plain list of every byte.
    func testItAlwaysKnowsWhatItHas() {
        var random = SystemRandomNumberGenerator(), spans = Spans(), bytes = [Bool](repeating: false, count: 300)
        for step in 0 ..< 4000 {
            let from = Int.random(in: 0 ..< 300, using: &random), to = min(300, from + Int.random(in: 0 ..< 60, using: &random)), adds = Int.random(in: 0 ..< 5, using: &random) < 3
            if adds { spans.insert(Int64(from) ..< Int64(to)) } else { spans.remove(Int64(from) ..< Int64(to)) }
            for index in from ..< to { bytes[index] = adds }
            XCTAssertEqual(Int(spans.count), bytes.filter { $0 }.count, "after \(step)")
            let place = Int.random(in: 0 ..< 300, using: &random)
            XCTAssertEqual(Int(spans.end(from: Int64(place))), bytes[place...].firstIndex(of: false) ?? 300)
            let missing = spans.gaps(in: Int64(from) ..< Int64(to)).flatMap { Int($0.lowerBound) ..< Int($0.upperBound) }
            XCTAssertEqual(missing, (from ..< to).filter { !bytes[$0] })
            // Neighbours are joined, so there are never more parts than there have to be.
            XCTAssertEqual(spans.all.count, bytes.indices.filter { bytes[$0] && ($0 == 0 || !bytes[$0 - 1]) }.count)
            if spans.end(from: Int64(place)) == Int64(place) { XCTAssertEqual(Int(spans.start(after: Int64(place), before: 299)), min(299, bytes[place...].firstIndex(of: true) ?? 299)) }
        }
    }
}

/// Where the key frames are.
final class FilmIndexTests: XCTestCase {
    fileprivate static func number(_ value: Int, _ long: Int = 4) -> [UInt8] { (0 ..< long).reversed().map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) } }
    /// A part with a size of four bytes: 1 bit marks the length.
    private static func part(_ id: [UInt8], _ body: [UInt8]) -> [UInt8] { id + [UInt8(0x10 | body.count >> 24), UInt8(truncatingIfNeeded: body.count >> 16), UInt8(truncatingIfNeeded: body.count >> 8), UInt8(truncatingIfNeeded: body.count)] + body }

    /// Bytes that look like nothing else.
    private static func noise(_ count: Int, _ seed: UInt64) -> [UInt8] {
        var state = seed &* 0x9E37_79B9_7F4A_7C15 &+ 1
        let words = (0 ..< count / 8).map { _ in state ^= state << 13; state ^= state >> 7; state ^= state << 17; return state }
        return words.withUnsafeBytes { Array($0) }
    }

    /// A Matroska file with a cluster every four seconds and nothing in them, and an index at the end that also lists the subtitles.
    /// - Parameter line: How long the subtitle in each of them is shown, in thousandths of a second, when the index says so.
    /// - Parameter room: How much there is of nothing before the first of them.
    static func matroska(begin: Int = 0, clusters: Int = 10, weight: Int = 20_000, line: Int? = nil, room empty: Int = 0) -> Data {
        let info = part([0x15, 0x49, 0xA9, 0x66], part([0x2A, 0xD7, 0xB1], number(1_000_000)) + part([0x44, 0x89], [UInt8](withUnsafeBytes(of: Double(clusters * 4000).bitPattern.bigEndian) { Array($0) })))
        func track(_ index: Int, _ kind: Int) -> [UInt8] { part([0xAE], part([0xD7], [UInt8(index)]) + part([0x83], [UInt8(kind)])) }
        let tracks = part([0x16, 0x54, 0xAE, 0x6B], track(1, 17) + track(2, 1)) + (empty > 0 ? part([0xEC], [UInt8](repeating: 0, count: empty)) : [])
        let list = { (places: [([UInt8], Int)]) in part([0x11, 0x4D, 0x9B, 0x74], places.flatMap { part([0x4D, 0xBB], part([0x53, 0xAB], $0.0) + part([0x53, 0xAC], number($0.1))) }) }
        let room = list([([0x15, 0x49, 0xA9, 0x66], 0), ([0x16, 0x54, 0xAE, 0x6B], 0), ([0x1C, 0x53, 0xBB, 0x6B], 0)]).count
        var body: [UInt8] = [], cues: [UInt8] = []
        let first = room + info.count + tracks.count
        for index in 0 ..< clusters {
            let place = first + body.count, time = begin + index * 4000
            for track in [2, 1] { cues += part([0xBB], part([0xB3], number(time + (track == 1 ? 500 : 0))) + part([0xB7], part([0xF7], [UInt8(track)]) + part([0xF1], number(place)) + (track == 1 ? line.map { part([0xB2], number($0)) } ?? [] : []))) }
            body += part([0x1F, 0x43, 0xB6, 0x75], part([0xE7], number(time)) + part([0xEC], noise(weight, UInt64(index))))
        }
        let head = list([([0x15, 0x49, 0xA9, 0x66], room), ([0x16, 0x54, 0xAE, 0x6B], room + info.count), ([0x1C, 0x53, 0xBB, 0x6B], first + body.count)])
        return Data(part([0x1A, 0x45, 0xDF, 0xA3], part([0x42, 0x82], Array("matroska".utf8))) + part([0x18, 0x53, 0x80, 0x67], head + info + tracks + body + part([0x1C, 0x53, 0xBB, 0x6B], cues)))
    }

    private func read(_ data: Data, duration: Double = 99) async throws -> FilmIndex {
        try await FilmIndex.read(size: Int64(data.count), duration: duration) { data.subdata(in: Int($0.lowerBound) ..< min(data.count, Int($0.upperBound))) }
    }

    func testMatroska() async throws {
        let data = Self.matroska(), film = try await read(data)
        XCTAssertTrue(film.isExact)
        XCTAssertEqual(film.times, (0 ..< 10).map { Double($0) * 4 })
        XCTAssertEqual(film.duration, 40)
        for offset in film.offsets { XCTAssertEqual([UInt8](data[Int(offset) ..< Int(offset) + 4]), [0x1F, 0x43, 0xB6, 0x75]) }
        XCTAssertEqual(film.start(of: 11), film.offsets[2])
        XCTAssertEqual(film.time(at: film.byte(at: 14.5)), 14.5, accuracy: 0.01)
        XCTAssertEqual(film.keyFrame(near: 11, before: 2, after: 2), 12)
        XCTAssertNil(film.keyFrame(near: 10, before: 1, after: 1))
        XCTAssertEqual(film.keyFrame(before: 10), 8)
        // The player reads both again when it opens the file.
        XCTAssertTrue(film.pins.contains { $0.contains(0) })
        XCTAssertTrue(film.pins.contains { $0.upperBound == Int64(data.count) })
    }

    /// The player counts from the first part, so a recording that starts at an hour starts at zero.
    func testMatroskaThatStartsLater() async throws {
        let film = try await read(Self.matroska(begin: 3_600_000))
        XCTAssertEqual(film.times, (0 ..< 10).map { Double($0) * 4 })
    }

    /// With subtitles on, the player begins with the one that's still being shown.
    func testMatroskaWithSubtitles() async throws {
        let long = try await read(Self.matroska(begin: 1000, line: 4000))
        XCTAssertEqual(long.start(of: 13), long.offsets[3])
        XCTAssertEqual(long.start(of: 13, text: true), long.offsets[2])
        XCTAssertEqual(long.start(of: 13, text: true, exactly: false), long.offsets[2])
        XCTAssertEqual(long.start(of: 1, text: true), long.offsets[0])
        let short = try await read(Self.matroska(line: 3000))
        XCTAssertEqual(short.start(of: 13, text: true), short.offsets[3])
        // It goes back ten seconds at most, to the key frame before that.
        let endless = try await read(Self.matroska(line: 60_000))
        XCTAssertEqual(endless.start(of: 33, text: true), endless.offsets[5])
        // Without that it only goes back when it's told to be exact.
        let unknown = try await read(Self.matroska())
        XCTAssertEqual(unknown.start(of: 13, text: true), unknown.offsets[2])
        XCTAssertEqual(unknown.start(of: 13, text: true, exactly: false), unknown.offsets[3])
        XCTAssertEqual(unknown.start(of: 13), unknown.offsets[3])
    }

    /// Several key frames can be in one part of the file. What's between them is somewhere in there.
    func testKeyFramesThatShareAPart() {
        let film = FilmIndex(times: [0, 2, 4, 6, 8], offsets: [0, 100, 100, 100, 200], size: 300, duration: 10)
        XCTAssertEqual(film.byte(at: 5), 150)
        XCTAssertEqual(film.time(at: 150), 5)
        XCTAssertEqual(film.start(of: 7), 100)
        for tenth in 0 ... 100 { XCTAssertEqual(film.time(at: film.byte(at: Double(tenth) / 10)), Double(tenth) / 10, accuracy: 0.07) }
    }

    func testDamagedFilesAreGuessed() async throws {
        let whole = Self.matroska()
        for length in [0, 3, 40, 200, 5000, whole.count - 30] {
            let film = try await read(whole.prefix(length).isEmpty ? Data([0]) : Data(whole.prefix(length)))
            XCTAssertFalse(film.isExact, "\(length)")
            XCTAssertNil(film.keyFrame(near: 10, before: 5, after: 5))
            XCTAssertEqual(film.duration, 99)
        }
        // Whatever is wrong in it, it's read or guessed, and never more than that.
        var random = SystemRandomNumberGenerator()
        for _ in 0 ..< 300 {
            var broken = whole
            for _ in 0 ..< 6 { broken[Int.random(in: 0 ..< 400, using: &random)] = UInt8.random(in: 0 ... 255, using: &random); broken[whole.count - 1 - Int.random(in: 0 ..< 500, using: &random)] = UInt8.random(in: 0 ... 255, using: &random) }
            let film = try await read(broken)
            XCTAssertEqual(film.times, film.times.sorted())
            XCTAssertEqual(film.offsets, film.offsets.sorted())
            XCTAssertTrue(film.offsets.allSatisfy { $0 >= 0 && $0 < Int64(broken.count) })
        }
        // The first part is too far into the file to be read along with its start, and the index says it's right at the end, or after that.
        let long = Self.matroska(room: 70_000), cues = try XCTUnwrap(long.range(of: Data([0x1C, 0x53, 0xBB, 0x6B]), options: .backwards)).lowerBound
        for place in [long.count - 1, long.count - 40, long.count, long.count + 9] {
            var broken = long, at = cues
            while let found = broken.range(of: Data([0xF1, 0x10, 0, 0, 4]), in: at ..< broken.count) { broken.replaceSubrange(found.upperBound ..< found.upperBound + 4, with: Self.number(place)); at = found.upperBound }
            let film = try await read(broken)
            XCTAssertFalse(film.isExact)
        }
        let isFine = try await read(long).isExact
        XCTAssertTrue(isFine)
    }

    /// The same key frames that the system finds in it.
    @MainActor func testMP4() async throws {
        let data = try await TestFilm.data(), film = try await read(data), url = try await TestFilm.file()
        defer { try? FileManager.default.removeItem(at: url) }
        let asset = AVURLAsset(url: url), track = try await asset.loadTracks(withMediaType: .video)[0], reader = try AVAssetReader(asset: asset), output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        reader.add(output)
        reader.startReading()
        var keys: [(time: Double, offset: Int64)] = [], first = 0.0
        while let sample = output.copyNextSampleBuffer() {
            guard sample.numSamples > 0, sample.sampleAttachments.first?[.notSync] as? Bool != true, let block = sample.dataBuffer else { continue }
            let bytes = try block.dataBytes()
            let place = try XCTUnwrap(data.range(of: bytes, in: Int((keys.last?.offset ?? -1) + 1) ..< data.count)).lowerBound
            // This counts from the first frame that's stored, the player from the first that's shown.
            keys.append((sample.presentationTimeStamp.seconds - (keys.isEmpty ? 0 : first), Int64(place)))
            if keys.count == 1 { first = keys[0].time; keys[0].time = 0 }
        }
        XCTAssertGreaterThan(keys.count, 30)
        XCTAssertTrue(film.isExact)
        XCTAssertEqual(film.times.count, keys.count)
        for (index, key) in keys.enumerated() where index < film.times.count {
            XCTAssertEqual(film.times[index], key.time, accuracy: 0.001)
            XCTAssertEqual(film.offsets[index], key.offset)
        }
        XCTAssertEqual(film.duration, 40, accuracy: 0.05)

        // The sound that's heard with a key frame can come before it in the file, and the player reads that first.
        let heard = try await asset.loadTracks(withMediaType: .audio)[0], listener = try AVAssetReader(asset: asset), sounds = AVAssetReaderTrackOutput(track: heard, outputSettings: nil)
        listener.add(sounds)
        listener.startReading()
        var packets: [(time: Double, offset: Int64)] = [], from = 0
        while let sample = sounds.copyNextSampleBuffer() {
            guard sample.numSamples > 0, let block = sample.dataBuffer else { continue }
            let bytes = try block.dataBytes(), sizes = try sample.sampleSizes(), times = try sample.sampleTimingInfos()
            var at = bytes.startIndex
            for (index, size) in sizes.enumerated() {
                let place = try XCTUnwrap(data.range(of: bytes[at ..< at + size], in: from ..< data.count)).lowerBound
                packets.append((times.count == sizes.count ? times[index].presentationTimeStamp.seconds : sample.presentationTimeStamp.seconds + Double(index) * 1024 / 44100, Int64(place)))
                at += size
                from = place + size
            }
        }
        XCTAssertGreaterThan(packets.count, 1500)
        var before = 0
        for (index, key) in keys.enumerated() {
            let packet = try XCTUnwrap(packets.last { $0.time <= key.time } ?? packets.first), start = film.start(of: film.times[index])
            XCTAssertLessThanOrEqual(start, min(packet.offset, key.offset), "at \(key.time)")
            XCTAssertLessThan(key.offset - start, 200_000)
            if packet.offset < key.offset { before += 1 }
        }
        XCTAssertGreaterThan(before, 5, "Otherwise this shows nothing")
        var random = SystemRandomNumberGenerator()
        let index = try XCTUnwrap(film.pins.last)
        for _ in 0 ..< 300 {
            var broken = data
            for _ in 0 ..< 6 { broken[Int.random(in: Int(index.lowerBound) ..< Int(index.upperBound), using: &random)] = UInt8.random(in: 0 ... 255, using: &random) }
            let film = try await read(broken)
            XCTAssertEqual(film.offsets, film.offsets.sorted())
            XCTAssertTrue(film.offsets.allSatisfy { $0 >= 0 && $0 < Int64(broken.count) })
            var mind = Foresight()
            mind.texts = [0, 1]
            for time in film.times {
                XCTAssertTrue((0 ... film.offsets.last!).contains(film.start(of: time, text: true)))
                mind.place = time
                XCTAssertTrue(mind.wishes(in: film, at: 0).allSatisfy { $0.range.lowerBound >= 0 && $0.range.upperBound <= film.size })
            }
        }
    }

    /// Sound far away from its picture isn't fetched along with it, so where reading starts can also go back from one key frame to the next.
    func testSoundInAnotherPlace() {
        var film = FilmIndex(times: [0, 30, 60], offsets: [0, 20_000_000, 20_100_000], size: 30_000_000, duration: 90)
        film.add(sound: [20_000_000: 10_000_000, 20_100_000: 13_000_000], lines: [])
        XCTAssertEqual(film.start(of: 30), 20_000_000)
        XCTAssertEqual(film.start(of: 60), 13_000_000)
        var mind = Foresight()
        mind.place = 60
        XCTAssertFalse(mind.wishes(in: film, at: 0).contains { $0.range.isEmpty })
    }

    /// An MP4 made by hand, ten seconds with 24 frames each and a key frame at the start of every one. A picture comes in the file along with the sound
    /// of four frames before, as it does when some are shown before they're decoded. Lines and chapters are at the start.
    struct HandMade {
        /// How many bytes a picture has, and the sound of one.
        var size = 1000
        /// How long nothing is shown before the picture or heard before the sound, in parts of a second that has 2400.
        var emptyPicture = 0, emptySound = 0
        /// How many frames a second sound goes on for.
        var comment: Int?
        /// Whether there may be more of it further on.
        var goesOn = false
        /// How far apart the lines are, and what comes before the first of them.
        var apart = 100, lead = 0
        /// How much later than it's decoded every picture is shown, instead of some of them earlier.
        var late: Int?
        /// Whether each fourth picture is decoded before the three that are shown before it, as most films have it. All are shown two frames later then.
        var isMixed = false
        /// How far apart the frames of sound are that it can be picked up at, when that's not all of them.
        var soundKeys: Int?
        /// Where in the pictures the film starts, and where it goes on after its first part.
        var start: Int?, cut: Int?
        /// How the key frames after the second one are listed when it's not along with those.
        enum Listing { case along, apart, group(version: Int) }
        var listing = Listing.along
        /// Whether there are subtitles as they are on the web, before all others.
        var hasWebText = false
        static let frames = 240

        var first: Int { 24 + lead + 100 * apart }
        func sound(_ frame: Int) -> Int { first + (4 + frame * 2) * size }
        func picture(_ frame: Int) -> Int { frame < 4 ? first + frame * size : sound(frame - 4) + size }
        /// Where a line of the first or second subtitles is.
        func line(_ second: Int, of text: Int = 0) -> Int { 24 + lead + (text * 50 + second) * apart }

        var data: Data {
            func words(_ all: [Int]) -> [UInt8] { all.flatMap { FilmIndexTests.number($0) } }
            func box(_ name: String, _ body: [UInt8]) -> [UInt8] { FilmIndexTests.number(body.count + 8) + Array(name.utf8) + body }
            func full(_ name: String, _ all: [Int]) -> [UInt8] { box(name, words([0] + all)) }
            func track(_ number: Int, _ kind: String, _ span: Int, _ size: Int, _ chunks: [Int], empty: Int = 0, starts: [Int] = [], _ more: [UInt8] = [], _ link: [UInt8] = []) -> [UInt8] {
                let tables = full("stts", [1, chunks.count, span]) + full("stsc", [1, 1, 1, 1]) + full("stsz", [size, chunks.count]) + full("stco", [chunks.count] + chunks) + more
                let media = full("mdhd", [0, 0, 2400, 0, 0]) + box("hdlr", words([0, 0]) + Array(kind.utf8)) + box("minf", box("stbl", tables))
                var parts: [[Int]] = empty > 0 ? [[empty, -1, 1 << 16]] : []
                for start in starts.isEmpty && empty > 0 ? [0] : starts { parts.append([chunks.count * span, start, 1 << 16]) }
                let edits = parts.isEmpty ? [] : box("edts", full("elst", [parts.count] + parts.flatMap { $0 }))
                return box("trak", full("tkhd", [0, 0, number, 0, 0]) + edits + link + box("mdia", media))
            }
            let frames = Self.frames, seconds = 0 ..< 10
            var delays: [Int] = [4, 1, 0, 1, -400, 1, 100, frames - 3, 0]
            if let late { delays = [1, frames, late] }
            if isMixed {
                let order: [Int] = [0, 4, 2, 1, 3, 8, 6, 5, 7, 12, 10, 9, 11, 16, 14, 13, 15, 20, 18, 17, 19, 21, 22, 23]
                delays = [frames]
                for frame in 0 ..< frames {
                    let place = frame % 24, shown: Int = order[place] + 2
                    delays += [1, (shown - place) * 100]
                }
            }
            let shifts = full("ctts", delays), numbers = seconds.map { $0 * 24 + 1 }
            let keys = switch listing {
            case .along: full("stss", [10] + numbers)
            case .apart: full("stss", [2] + numbers[..<2]) + full("stps", [8] + numbers[2...])
            // The first one of every second is in it, and the 23 after that aren't.
            case let .group(version): full("stss", [2] + numbers[..<2]) + box("sbgp", words([version << 24]) + Array("rap ".utf8) + words(version == 1 ? [0, 20] : [20]) + words(seconds.flatMap { _ in [1, 1, 23, 0] }))
            }
            var tracks = track(1, "vide", 100, size, (0 ..< frames).map(picture), empty: emptyPicture, starts: [start, cut].compactMap { $0 }, shifts + keys, box("tref", box("chap", words([4]))))
            if hasWebText { tracks += track(7, "text", 2400, 50, seconds.map { line($0) + 60 }, box("stsd", words([0, 1, 16]) + Array("wvtt".utf8) + words([0, 0]))) }
            var marks: [UInt8] = []
            if let soundKeys {
                let all: [Int] = Array(stride(from: 1, through: frames, by: soundKeys))
                marks = full("stss", [all.count] + all)
            }
            tracks += track(2, "soun", 100, size, (0 ..< frames).map(sound), empty: emptySound, marks)
            tracks += track(3, "sbtl", 2400, 50, seconds.map { line($0) }) + track(4, "text", 2400, 50, seconds.map { line(20 + $0) }) + track(5, "subp", 2400, 50, seconds.map { line($0, of: 1) })
            if let comment { tracks += track(6, "soun", 100, size, (0 ..< comment).map(sound), empty: emptySound) }
            let body = [UInt8](repeating: 7, count: first - 24 + (frames + 4) * 2 * size)
            return Data(box("ftyp", Array("isom".utf8) + words([0])) + box("mdat", body) + box("moov", full("mvhd", [0, 0, 2400, frames * 100 + max(emptyPicture, emptySound), 0, 0]) + tracks + (goesOn ? box("mvex", []) : [])))
        }
    }

    func testMP4WithPicturesOutOfOrder() async throws {
        let made = HandMade(), film = try await read(made.data)
        XCTAssertEqual(film.times, (0 ..< 10).map(Double.init))
        XCTAssertEqual(film.offsets, (0 ..< 10).map { Int64(made.picture($0 * 24)) })
        for second in 1 ..< 10 {
            // The player goes to the sound of four frames before, or the one before that.
            let start = film.start(of: Double(second)), before = Int64(made.sound(second * 24 - 4))
            XCTAssertLessThanOrEqual(start, before)
            XCTAssertGreaterThan(start, before - Int64(6 * made.size))
            // It reads the line that's shown by itself, and never what's in between.
            XCTAssertEqual(film.start(of: Double(second), text: true), start)
            // Only those that are on, whatever they're made of. Chapters are no subtitles.
            XCTAssertEqual(film.asides(of: Double(second), for: [0]).map(\.lowerBound), [Int64(made.line(second - 1))])
            XCTAssertEqual(film.asides(of: Double(second), for: [1]).map(\.lowerBound), [Int64(made.line(second - 1, of: 1))])
            XCTAssertEqual(film.asides(of: Double(second), for: [0, 1]).count, 2)
            XCTAssertEqual(film.asides(of: Double(second), for: [2]), [])
            XCTAssertEqual(film.asides(of: Double(second), for: []), [])
        }
        var mind = Foresight()
        mind.place = 2
        XCTAssertFalse(mind.wishes(in: film, at: 0).contains(where: \.isAside))
        mind.texts = [1]
        XCTAssertEqual(mind.wishes(in: film, at: 0).filter { $0.isAside && $0.reason == .place }.map(\.range), film.asides(of: 2, for: [1]))
    }

    /// One that has ended lies further and further back, and says nothing about the one that goes on.
    func testMP4WithTwoSounds() async throws {
        let plain = try await read(HandMade(size: 40_000).data), film = try await read(HandMade(size: 40_000, comment: 10).data)
        for second in 6 ..< 10 {
            XCTAssertLessThan(plain.start(of: Double(second)), plain.offsets[second])
            XCTAssertEqual(film.start(of: Double(second)), plain.start(of: Double(second)))
        }
    }

    /// The player counts from the first thing that's shown or heard. Only what comes later than that comes later.
    func testMP4ThatStartsLater() async throws {
        let plain = try await read(HandMade().data), later = try await read(HandMade(emptyPicture: 3360, emptySound: 3360).data)
        XCTAssertEqual(later.times, plain.times)
        XCTAssertEqual(later.duration, 10, accuracy: 0.001)
        for second in 0 ..< 10 { XCTAssertEqual(later.start(of: Double(second)), plain.start(of: Double(second))) }
        let picture = try await read(HandMade(emptyPicture: 3360).data)
        for (one, other) in zip(picture.times, plain.times) { XCTAssertEqual(one, other + 1.4, accuracy: 0.001) }
        XCTAssertEqual(picture.duration, 11.4, accuracy: 0.001)
    }

    /// The sound is looked up by the first picture that's shown, also when the file says that the film starts before that.
    func testMP4WithPicturesThatAreAllLater() async throws {
        for start in [0, 400] {
            let made = HandMade(late: 400, start: start), film = try await read(made.data)
            XCTAssertEqual(film.times, (0 ..< 10).map(Double.init))
            for second in 1 ..< 10 { XCTAssertLessThanOrEqual(film.start(of: Double(second)), Int64(made.sound(second * 24 - 4))) }
        }
    }

    /// Some files only call those key frames that nothing before them has to be known for, and list the others by themselves.
    func testMP4WithOtherKeyFrames() async throws {
        for listing in [HandMade.Listing.apart, .group(version: 0), .group(version: 1)] {
            let made = HandMade(listing: listing), film = try await read(made.data)
            XCTAssertEqual(film.times, (0 ..< 10).map(Double.init), "\(listing)")
            XCTAssertEqual(film.offsets, (0 ..< 10).map { Int64(made.picture($0 * 24)) }, "\(listing)")
        }
    }

    /// A film can begin somewhere in the middle of its file. One that's put together from several parts of it is guessed.
    func testMP4ThatWasCut() async throws {
        let made = HandMade(start: 7300), film = try await read(made.data)
        XCTAssertEqual(film.offsets, (3 ..< 10).map { Int64(made.picture($0 * 24)) })
        for (time, other) in zip(film.times, [0] + (4 ..< 10).map { Double($0) - 7300.0 / 2400 }) { XCTAssertEqual(time, other, accuracy: 0.001) }
        let parts = try await read(HandMade(start: 0, cut: 12000).data)
        XCTAssertFalse(parts.isExact)
    }

    /// The player looks for a key frame by when it's decoded, and takes off how much later the first picture is shown than that. It has to be sent further
    /// when that's more than for the key frames, as in a film that begins in the middle of a few pictures that belong together.
    func testMP4ThatWasCutBetweenPicturesOutOfOrder() async throws {
        let whole = try await read(HandMade(isMixed: true).data), begins = try await read(HandMade(isMixed: true, start: 200).data)
        XCTAssertEqual(whole.beyond, 0.08, accuracy: 0.001)
        for film in [whole, begins] { XCTAssertGreaterThan(film.beyond, 0.079); XCTAssertLessThan(film.beyond, 0.08 + 2.1 / 24) }
        // The twelfth picture is decoded before those three. When the film begins with the ninth, that's two frames before the first one is shown, as it is for the key frames.
        for (picture, frames) in [(9, 2.0), (10, 3), (11, 4), (12, 5)] {
            let film = try await read(HandMade(isMixed: true, start: (picture + 2) * 100 - 30).data)
            XCTAssertTrue(film.isExact)
            XCTAssertEqual(film.times[1], Double(24 - picture) / 24, accuracy: 0.001)
            XCTAssertEqual(film.beyond, 0.08 + frames / 24, accuracy: 0.001, "\(picture)")
        }
        // Pictures that are shown before they're decoded are taken off as well.
        let early = try await read(HandMade().data)
        XCTAssertEqual(early.beyond, 0.08 + 4.0 / 24, accuracy: 0.001)
        // Nobody can say what happens in a file like that.
        let odd = try await read(HandMade(late: 2500, start: 2500).data)
        XCTAssertFalse(odd.isExact)
    }

    /// Some sound can only be picked up at places of its own.
    func testMP4WithSoundThatHasKeyFrames() async throws {
        let made = HandMade(soundKeys: 5), film = try await read(made.data)
        for second in 1 ..< 10 {
            let start = film.start(of: Double(second)), before = (second * 24 - 4) / 5 * 5
            XCTAssertLessThanOrEqual(start, Int64(made.sound(before)))
            XCTAssertGreaterThanOrEqual(start, Int64(made.sound(before - 5)))
        }
    }

    /// Nobody counts subtitles that the player can't show.
    func testMP4WithWebSubtitles() async throws {
        let plain = try await read(HandMade().data), film = try await read(HandMade(hasWebText: true).data)
        for text in 0 ..< 3 { XCTAssertEqual(film.asides(of: 5, for: [text]).map(\.lowerBound), plain.asides(of: 5, for: [text]).map(\.lowerBound)) }
        XCTAssertFalse(film.asides(of: 5, for: [0]).isEmpty)
    }

    /// When a film was written in pieces, the index at its start can be that of the first one only. It's no use, unless it's about all of it.
    func testMP4InPieces() async throws {
        let film = try await read(HandMade(goesOn: true).data, duration: 7200)
        XCTAssertFalse(film.isExact)
        XCTAssertEqual(film.duration, 7200)
        let whole = try await read(HandMade(goesOn: true).data, duration: 10)
        XCTAssertTrue(whole.isExact)
    }
}

/// Where someone will probably be in a moment.
final class ForesightTests: XCTestCase {
    /// Two hours at 8 Mb/s with a key frame every two seconds.
    private let film = FilmIndex(times: (0 ..< 3600).map { Double($0) * 2 }, offsets: (0 ..< 3600).map { Int64($0) * 2_000_000 }, size: 7_200_000_000, duration: 7200)

    private func mind(at place: Double = 1000, back: Double = 10, forward: Double = 30, _ steps: [Double] = []) -> Foresight {
        var mind = Foresight()
        mind.place = place
        mind.stepBack = back
        mind.stepForward = forward
        mind.isArriving = false
        mind.rate = 12_500_000
        mind.presses = steps.enumerated().map { .init(step: $1, at: 100 - Double(steps.count - 1 - $0) * 0.4) }
        return mind
    }

    func testTheCommonStep() {
        XCTAssertEqual(Foresight.common(10, 30), 10)
        XCTAssertEqual(Foresight.common(-10, 15), 5)
        XCTAssertEqual(Foresight.common(30, 30), 30)
        XCTAssertEqual(Foresight.common(0, 0), 1)
    }

    /// Whoever has skipped will probably do it again. Then the same way comes first, and of two that are as likely the nearer one.
    func testNearerAndLikelierPlacesComeFirst() {
        XCTAssertEqual(mind([30]).landings(at: 100.1).first?.offset, 30)
        XCTAssertEqual(mind([-10]).landings(at: 100.1).first?.offset, -10)
        let forward = mind(back: 10, forward: 10, [10, 10]).landings(at: 100.1).map(\.offset)
        XCTAssertEqual(forward.first, 10)
        XCTAssertLessThan(forward.firstIndex(of: 10)!, forward.firstIndex(of: 20)!)
        XCTAssertLessThan(forward.firstIndex(of: 20)!, forward.firstIndex(of: 30)!)
        XCTAssertLessThan(forward.firstIndex(of: 20)!, forward.firstIndex(of: -20)!)
        // Nobody has pressed anything, so either way is as likely.
        let calm = mind(back: 10, forward: 10).landings(at: 100)
        XCTAssertEqual(calm[0].share, calm[1].share, accuracy: 0.0001)
        XCTAssertEqual(Set(calm.prefix(2).map(\.offset)), [10, -10])
    }

    /// A server that turns slow makes more of a place count as enough. A guess that has set out by then would be called back, and asked for again a moment later.
    func testGuessesAreNotCalledBack() {
        var mind = self.mind()
        func hold(_ from: Double, _ end: Double, upTo most: Double = 6) -> Double? {
            mind.hold(film.byte(at: from) ..< film.byte(at: from + 6), upTo: film.byte(at: from + most), until: film.byte(at: from + end), soon: film.byte(at: from + end), in: film).map { film.time(at: $0.upperBound) - from }
        }
        mind.go(to: 2000)
        XCTAssertNotNil(hold(2000, 0))
        XCTAssertNotNil(hold(2000, 0.5))
        XCTAssertNil(hold(2000, 1))
        mind.delay = 1.5
        XCTAssertGreaterThan(mind.enough(of: film), 2)
        XCTAssertNil(hold(2000, 1))
        // Somewhere else it's a new question.
        mind.go(to: 3000)
        XCTAssertNotNil(hold(3000, 1))
        XCTAssertNil(hold(3000, 3))
    }

    /// The same goes for how much is worth asking for at once, which would drop the end of it and take it back.
    func testWhatIsAskedForFirstStaysTheSame() throws {
        var mind = self.mind()
        func hold(_ from: Double, _ end: Double = 0, upTo most: Double, soon: Double = 0) throws -> Double {
            try film.time(at: XCTUnwrap(mind.hold(film.byte(at: from) ..< film.byte(at: from + 6), upTo: film.byte(at: from + most), until: film.byte(at: from + end), soon: film.byte(at: from + soon), in: film)).upperBound) - from
        }
        mind.go(to: 2000)
        for most in [8.0, 12, 6, 9] { XCTAssertEqual(try hold(2000, upTo: most), 8, accuracy: 0.01) }
        mind.go(to: 3000)
        XCTAssertEqual(try hold(3000, upTo: 7), 7, accuracy: 0.01)
        // It has to be enough all the same, but the rest only sets out once that's here.
        mind.go(to: 4000)
        XCTAssertEqual(try hold(4000, upTo: 1), 1, accuracy: 0.01)
        mind.delay = 1.5
        for end in [0, 0.9] { XCTAssertEqual(try hold(4000, end, upTo: 1), 1, accuracy: 0.01) }
        for end in [1, 1.5] { XCTAssertEqual(try hold(4000, end, upTo: 1), mind.enough(of: film), accuracy: 0.01) }
        // What's on its way there already will do, unless it isn't enough.
        mind.delay = 0.1
        for (soon, whole) in [(1.5, 1.5), (0.3, 6)] {
            mind.go(to: 5000)
            XCTAssertEqual(try hold(5000, upTo: 6, soon: soon), whole, accuracy: 0.01)
            XCTAssertEqual(try hold(5000, upTo: 6, soon: 3), whole, accuracy: 0.01)
        }
    }

    /// Forward and back again ends up on a multiple of what both steps have in common.
    func testCombinationsAreExpected() {
        let places = Set(mind([30]).landings(at: 100.1).map(\.offset))
        XCTAssertTrue(places.isSuperset(of: [30, 60, 90, -10, 20, 10, 50]), "\(places)")
        XCTAssertTrue(places.allSatisfy { $0.truncatingRemainder(dividingBy: 10) == 0 && $0 != 0 })
    }

    func testNearMixedSkipsFitBeforeLongRuns() {
        let backSteps: [Double] = [5, 10, 15, 30]
        let presets = (backSteps + [60]).flatMap { forward in backSteps.map { (forward, $0) } }
        for (forward, back) in presets {
            for step in [forward, -back] {
                var plan = mind(back: back, forward: forward, [step, step, step])
                let common = Foresight.common(forward, back)
                let offsets = plan.landings(at: 100.1).prefix(9).map(\.offset)
                XCTAssertEqual(offsets.first, step)
                for near in [common, -common, forward - back] where near != 0 {
                    XCTAssertTrue(offsets.contains(near), "\(near) missing from \(offsets)")
                }
                plan.reach = .sparing
                plan.isPlaying = false
                let parts = plan.wishes(in: film, at: 100.1).filter { $0.reason == .landing }
                XCTAssertEqual(parts.count, 2)
                for press in [forward, -back] {
                    let time = Foresight.landing(at: plan.place + press, Foresight.slack(for: press), in: film) ?? plan.place + press
                    XCTAssertTrue(parts.contains { $0.range.lowerBound == film.start(of: time) })
                }
            }
        }
    }

    func testNothingBeforeTheStart() {
        let places = mind(at: 4, [-10]).landings(at: 100.1)
        XCTAssertTrue(places.allSatisfy { 4 + $0.offset >= 0 })
        // One more step back ends at the very start.
        XCTAssertEqual(places.first?.offset, -4)
        XCTAssertTrue(mind(at: 4, [-10]).wishes(in: film, at: 100.1).contains { $0.reason == .landing && $0.range.lowerBound == 0 })
        XCTAssertTrue(mind(at: 0, [-10]).landings(at: 100.1).allSatisfy { $0.offset > 0 })
        // Also when the last step left something out.
        var owing = mind(at: 6, [-10])
        owing.owed = 1
        let uneven = FilmIndex(times: [0, 1.5, 6, 12, 18], offsets: [0, 1_000_000, 4_000_000, 8_000_000, 12_000_000], size: 20_000_000, duration: 60)
        XCTAssertTrue(owing.wishes(in: uneven, at: 100.1).contains { $0.reason == .landing && $0.range.lowerBound == 0 })
    }

    /// How close to a place is close enough depends on the last step there, so that's what is fetched.
    func testTheStepThatLeadsThere() {
        let steps = Dictionary(uniqueKeysWithValues: mind([30]).landings(at: 100.1).map { ($0.offset, $0.step) })
        XCTAssertEqual(steps[30], 30)
        XCTAssertEqual(steps[60], 30)
        XCTAssertEqual(steps[-10], -10)
        XCTAssertEqual(steps[20], -10)
    }

    /// The next press makes up for what the last one left out, but nobody expects that a while later.
    func testWhatIsOwed() {
        var mind = mind([30])
        mind.owed = 4
        func lands(_ now: Double) -> Bool { mind.wishes(in: film, at: now).contains { $0.reason == .landing && $0.range.lowerBound == film.start(of: 1034) } }
        XCTAssertTrue(lands(100.1))
        XCTAssertFalse(lands(100.1 + Foresight.makesUp))
    }

    /// With subtitles on the player begins a little earlier, but only when it goes somewhere.
    func testSubtitlesOnlyMatterOnTheWay() {
        var mind = mind(at: 1001)
        mind.texts = [0]
        var film = FilmIndex(times: film.times, offsets: film.offsets, size: film.size, duration: film.duration)
        film.add(lines: [])
        XCTAssertEqual(mind.wishes(in: film, at: 100)[0].range.lowerBound, film.start(of: 1000))
        mind.isArriving = true
        XCTAssertEqual(mind.wishes(in: film, at: 100)[0].range.lowerBound, film.start(of: 1001, text: true))
        XCTAssertLessThan(film.start(of: 1001, text: true), film.start(of: 1000))
    }

    func testThePaceIsTheirs() {
        XCTAssertEqual(mind([10, 10, 10]).pace(at: 100), 0.4, accuracy: 0.001)
        XCTAssertEqual(mind([10]).pace(at: 100), 0.45)
        XCTAssertTrue(mind([10]).isSkipping(at: 101))
        XCTAssertFalse(mind([10]).isSkipping(at: 105))
    }

    /// The film where it is comes first, then a place that will probably be landed on, and far ahead comes last.
    func testTheOrder() {
        let list = mind([30]).wishes(in: film, at: 100.1), reasons = list.map(\.reason)
        XCTAssertEqual(reasons.first, .place)
        XCTAssertEqual(list.first?.range.lowerBound, film.start(of: 1000))
        XCTAssertEqual(reasons[1], .landing)
        XCTAssertEqual(list[1].range.lowerBound, film.start(of: 1030))
        XCTAssertLessThan(reasons.lastIndex(of: .landing)!, reasons.firstIndex(of: .ahead)!)
        XCTAssertEqual(reasons.last, .behind)
        // In between the guesses the film itself goes on.
        XCTAssertGreaterThan(reasons.filter { $0 == .place }.count, 2)
    }

    /// At double speed the same seconds of waiting are twice as much of the film.
    func testSpeedNeedsMore() {
        var fast = mind([30])
        fast.speed = 2
        func first(_ mind: Foresight) -> Int { mind.wishes(in: film, at: 100.1)[0].range.count }
        XCTAssertGreaterThan(first(fast), first(mind([30])) * 3 / 2)
    }

    func testAColdSeekLeavesRoomForTheDecoderBeforePredictingAnotherSkip() throws {
        var plan = mind()
        plan.go(to: 1001.5)
        plan.rate = 5_000_000
        plan.delay = 0.06
        for speed in [0.5, 1, 2] {
            plan.speed = speed
            let first = try XCTUnwrap(plan.wishes(in: film, at: 100).first)
            XCTAssertEqual(first.range.lowerBound, film.start(of: plan.place))
            XCTAssertGreaterThan(first.range.upperBound, film.byte(at: plan.place + max(1, speed) + 1))
        }
        // On the same line two quick presses should leave time to fetch the next landing.
        plan.speed = 1
        plan.presses = [.init(step: 30, at: 99.8), .init(step: 30, at: 100)]
        let first = plan.first(of: film, at: 100)
        XCTAssertGreaterThanOrEqual(first, plan.enough(of: film))
        XCTAssertLessThanOrEqual(first, 1.01)
        XCTAssertEqual(plan.wishes(in: film, at: 100)[1].reason, .landing)
    }

    func testASpikeComesBeforePredictedSkips() {
        // Five seconds at 17.2 Mbps, then ten at 54 Mbps, over a 25 Mbps connection.
        let scene = FilmIndex(times: [0, 100, 105, 115, 120], offsets: [0, 215_000_000, 225_750_000, 293_250_000, 304_000_000], size: 2_196_000_000, duration: 1000)
        var plan = mind(at: 100)
        plan.rate = 3_125_000
        func beforeGuesses() -> Int64 {
            plan.wishes(in: scene, at: 100).prefix { $0.reason == .place }.last?.range.upperBound ?? 0
        }
        XCTAssertGreaterThanOrEqual(beforeGuesses(), scene.byte(at: 115))
        plan.rate = 10_000_000
        XCTAssertLessThan(beforeGuesses(), scene.byte(at: 115))
        plan.rate = 3_125_000
        plan.presses = [.init(step: 30, at: 100)]
        XCTAssertLessThan(beforeGuesses(), scene.byte(at: 115))
        plan.presses = []
        plan.isArriving = true
        XCTAssertLessThan(beforeGuesses(), scene.byte(at: 115))
    }

    func testLongerRequestsOnlyWhileWatching() {
        var plan = mind()
        plan.rate = 3_125_000
        plan.delay = 0.4
        func bytes() -> Int64 { plan.forwardBytes(at: 100, limit: 8 << 20) }
        XCTAssertEqual(bytes(), 2_500_000)
        XCTAssertEqual(plan.forwardBytes(at: 100, limit: 1 << 20), 1 << 20)
        plan.delay = 2
        XCTAssertEqual(bytes(), 3_125_000)
        plan.isPlaying = false
        XCTAssertEqual(bytes(), 0)
        plan.isPlaying = true
        plan.isArriving = true
        XCTAssertEqual(bytes(), 0)
        plan.isArriving = false
        plan.reach = .start
        XCTAssertEqual(bytes(), 0)
        plan.reach = .sparing
        plan.presses = [.init(step: 10, at: 100)]
        XCTAssertEqual(bytes(), 0)
    }

    func testAHandOnTheLineGoesBeforeSkips() {
        var mind = mind([30])
        mind.glances = [.init(time: 5000, around: 4, slack: 3)]
        let list = mind.wishes(in: film, at: 100.1)
        XCTAssertEqual(list[1].reason, .glance)
        XCTAssertEqual(list[1].range.lowerBound, film.start(of: 5000))
    }

    func testAnExactGroupTargetLeavesRoomForTheFilm() {
        var mind = mind()
        mind.room = 12 << 20
        mind.glances = [.init(time: 5000, around: 0)]
        let wishes = mind.wishes(in: film, at: 100.1)
        let guesses = wishes.filter { $0.reason == .glance }.map(\.range)
        XCTAssertEqual(guesses.count, 1)
        XCTAssertEqual(guesses.first?.lowerBound, film.start(of: 5000))
        XCTAssertTrue(guesses.first?.contains(film.byte(at: 5003)) == true)
        XCTAssertTrue(wishes.dropFirst().contains { $0.reason == .place })
    }

    func testHowFarItGoes() {
        var start = mind()
        start.reach = .start
        XCTAssertTrue(start.wishes(in: film, at: 100).allSatisfy { $0.reason == .place })
        XCTAssertLessThan(start.wishes(in: film, at: 100).reduce(0) { $0 + $1.range.count }, 26_000_000)
        var sparing = mind()
        sparing.reach = .sparing
        XCTAssertFalse(sparing.wishes(in: film, at: 100).contains { [.landing, .behind].contains($0.reason) }, "Nothing on a guess before anyone has skipped")
        sparing.presses = [.init(step: 30, at: 100)]
        sparing.isPlaying = false
        XCTAssertEqual(Set(sparing.wishes(in: film, at: 100.1).filter { $0.reason == .landing }.map(\.range.lowerBound)), [film.start(of: 1030), film.start(of: 990)])
        // Never more than there's room for.
        var small = mind([30])
        small.room = 40 << 20
        XCTAssertLessThanOrEqual(small.wishes(in: film, at: 100.1).reduce(0) { $0 + $1.range.count }, 32 << 20)
    }

    func testNothingPastTheEnd() {
        for place in [7199.5, 7200, 7500, 0, -3] {
            for wish in mind(at: place, [30, -10]).wishes(in: film, at: 100.1) { XCTAssertTrue(wish.range.lowerBound >= 0 && wish.range.lowerBound < wish.range.upperBound && wish.range.upperBound <= film.size, "\(wish)") }
        }
    }

    /// A skip lands on a key frame that's close by, never further off than anyone would notice, and always the way it was meant to go.
    func testLandings() {
        XCTAssertEqual(Foresight.landing(at: 1031.2, Foresight.slack(for: 30), in: film), 1032)
        let sparse = FilmIndex(times: [0, 10, 20, 30], offsets: [0, 10, 20, 30], size: 40, duration: 40)
        XCTAssertNil(Foresight.landing(at: 15, Foresight.slack(for: 10), in: sparse))
        XCTAssertEqual(Foresight.landing(at: 11.5, Foresight.slack(for: 10), in: sparse), 10)
        // Going back it rather goes too far.
        XCTAssertNil(Foresight.landing(at: 18.5, Foresight.slack(for: -10), in: sparse))
        XCTAssertEqual(Foresight.landing(at: 18.5, Foresight.slack(for: 10), in: sparse), 20)
        XCTAssertNil(Foresight.landing(at: 15, .init(), in: FilmIndex(size: 100, duration: 40)), "A guess says nothing about key frames")
        for step in [5.0, 10, 15, 30, 60, -5, -10, -60] { let slack = Foresight.slack(for: step); XCTAssertLessThanOrEqual(max(slack.before, slack.after), abs(step) / 5) }
    }
}

/// Where a hand on the timeline will stop.
final class GlideTests: XCTestCase {
    /// A movement as it's sampled 120 times a second.
    private func glide(grain: Double = 5, seconds: Double, _ place: (Double) -> Double) -> Glide {
        var glide = Glide()
        glide.grain = grain
        for step in 0 ... Int(seconds * 120) { glide.move(to: place(Double(step) / 120), at: 50 + Double(step) / 120) }
        return glide
    }

    func testAHandThatRests() {
        let still = glide(seconds: 0.5) { _ in 300 }.aims(at: 50.5, duration: 7200)
        XCTAssertEqual(still.first?.time, 300)
        XCTAssertEqual(still.count, 1)
        // The last movement is a while ago, whatever it was.
        XCTAssertEqual(glide(seconds: 0.3) { $0 * 9000 }.aims(at: 50.6, duration: 7200).first?.time, 2700)
    }

    /// Slowing down evenly it's clear where that ends, well before it gets there.
    func testAHandThatSlowsDown() {
        // From 6000 s of film a second to nothing within half a second, which takes it 1500 s far.
        let moving = glide(seconds: 0.35) { 6000 * $0 - 6000 * $0 * $0 }
        let aims = moving.aims(at: 50.35, duration: 7200)
        XCTAssertEqual(aims.first!.time, 1500, accuracy: 90)
        XCTAssertGreaterThan(aims.first!.time, 6000 * 0.35 - 6000 * 0.35 * 0.35)
    }

    func testAHandAtFullSpeed() {
        XCTAssertEqual(glide(seconds: 0.3) { $0 * 9000 }.aims(at: 50.3, duration: 7200), [])
    }

    func testAHandThatTurnsBackAndStops() throws {
        var hand = glide(seconds: 0.3) { 1000 + $0 * 600 }
        XCTAssertGreaterThan(try XCTUnwrap(hand.aims(at: 50.3, duration: 7200).first).time, 1180)
        for step in 1 ... 18 { hand.move(to: 1180 - Double(step) * 5, at: 50.3 + Double(step) / 120) }
        let across = hand.aims(at: 50.45, duration: 7200)
        XCTAssertLessThan(try XCTUnwrap(across.first).time, 1090)
        XCTAssertEqual(across.last?.time, 1090)
        XCTAssertEqual(hand.aims(at: 50.55, duration: 7200).map(\.time), [1090])
    }

    func testItStaysOnTheLine() {
        let end = glide(seconds: 0.3) { 7000 + $0 * 600 }.aims(at: 50.3, duration: 7200)
        XCTAssertTrue(end.allSatisfy { $0.time >= 0 && $0.time <= 7200 })
        var none = Glide()
        XCTAssertEqual(none.aims(at: 1, duration: 10), [])
        none.move(to: 5, at: 1)
        none.reset()
        XCTAssertEqual(none.aims(at: 1, duration: 10), [])
    }
}

/// What's fetched, and when.
final class ReserveTests: XCTestCase {
    /// How the server behaves, which a test can change on the way.
    private final class Mood: @unchecked Sendable {
        private let lock = NSLock()
        private var reply: @Sendable (Int) -> FakeServer.Reply
        private var count = 0
        init(_ reply: @escaping @Sendable (Int) -> FakeServer.Reply) { self.reply = reply }
        func set(_ new: @escaping @Sendable (Int) -> FakeServer.Reply) { lock.withLock { reply = new; count = 0 } }
        func next() -> FakeServer.Reply { lock.withLock { count += 1; return reply(count) } }
    }

    /// Forty minutes in 600 parts of four seconds each.
    private static let film = FilmIndexTests.matroska(clusters: 600, weight: 40_000)
    /// Not as long, but with a megabyte in each part, so that the line makes a difference.
    private static let heavy = FilmIndexTests.matroska(clusters: 40, weight: 1_000_000)

    /// Something that a test changes while the server or a reader looks at it.
    private final class Box<Value: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var held: Value
        init(_ value: Value) { held = value }
        var value: Value { get { lock.withLock { held } } set { lock.withLock { held = newValue } } }
    }

    private func start(_ mood: Mood, at start: Double = 0, reach: Foresight.Reach = .all, room: Int64 = 1 << 30, lanes: Int = 3, patience: Double = 12, rest: Double = 1.5, size: Int? = nil, duration: Double = 2400) throws -> (Reserve, FakeServer) {
        let server = try FakeServer { _ in mood.next() }
        let reserve = try XCTUnwrap(Reserve(url: server.url.appending(path: "film.mkv"), headers: ["Authorization": "x"], size: Int64(size ?? Self.film.count), duration: duration, start: start, reach: reach, room: room, lanes: lanes, patience: patience, rest: rest))
        // The server is gone as soon as nobody holds on to it.
        addTeardownBlock { reserve.close(); withExtendedLifetime(server) {} }
        return (reserve, server)
    }

    /// Reads a stretch as the player does, on a thread of its own.
    /// - Parameter began: Called there right before it does. On a busy computer that can take a while.
    private func read(_ reader: Reserve.Reader, _ range: Range<Int>, began: @escaping @Sendable () -> Void = {}) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global().async {
                began()
                var data = Data(count: range.count), at = 0
                do {
                    while at < data.count { at += try data.withUnsafeMutableBytes { try reader.read(at: Int64(range.lowerBound + at), into: UnsafeMutableRawBufferPointer(rebasing: $0[at...])) } }
                    continuation.resume(returning: data)
                } catch { continuation.resume(throwing: error) }
            }
        }
    }

    private func trouble(_ work: () async throws -> Void) async -> Reserve.Trouble? {
        do { try await work(); return nil } catch { return error as? Reserve.Trouble }
    }

    @MainActor private func ranges(_ server: FakeServer) -> [Range<Int>] {
        server.requests.compactMap(\.span)
    }

    @MainActor func testItGivesBackTheSameBytes() async throws {
        let film = Self.film
        // Every third answer breaks off half way, and every fifth isn't one.
        let (reserve, server) = try start(Mood { $0 % 5 == 4 ? .refusal(503, "Busy") : .part(film, only: $0 % 3 == 0 ? 30_000 : nil) }, at: 1000)
        try await withThrowingTaskGroup(of: Void.self) { group in
            for index in 0 ..< 4 {
                group.addTask { [self] in
                    let reader = reserve.reader(for: index == 0 ? .film : .picture)
                    for turn in 0 ..< 6 {
                        let from = (index * 7919 + turn * 104_729 * 41) % (film.count - 300_000), range = from ..< from + 200_000 + turn * 9973
                        let data = try await read(reader, range)
                        XCTAssertTrue(data == film.subdata(in: range), "\(range)")
                    }
                }
            }
            try await group.waitForAll()
        }
        XCTAssertFalse(reserve.isBroken)
        XCTAssertTrue(server.requests.allSatisfy { $0.authorization == "x" && $0.range != nil })
    }

    /// The film goes on without the server when someone skips again, forward or back.
    @MainActor func testTheNextSkipIsThereBeforeItsPressed() async throws {
        let film = Self.film, mood = Mood { _ in .part(film) }, (reserve, _) = try start(mood, at: 1000)
        reserve.set(stepBack: 40, stepForward: 200)
        let opens = await eventually { reserve.has(1000, seconds: 4) }
        XCTAssertTrue(opens)
        // The first presses are expected even before anyone has skipped, but not that many of them.
        XCTAssertFalse(reserve.has(2000))
        reserve.go(to: 1200, step: 200)
        let places = [1200.0, 1400, 1600, 1800, 1160, 1360]
        let isThere = await eventually { places.allSatisfy { reserve.has($0, seconds: 4) } }
        XCTAssertTrue(isThere)
        mood.set { _ in .status(503) }
        let index = try XCTUnwrap(reserve.index), reader = reserve.reader(for: .film)
        for place in places {
            let from = Int(index.start(of: place)), data = try await read(reader, from ..< from + 40_000)
            XCTAssertTrue(data == film.subdata(in: from ..< from + 40_000))
        }
    }

    /// Whatever is on its way to the next place is still wanted when that's where it goes.
    @MainActor func testAPressKeepsWhatIsOnItsWay() async throws {
        let film = Self.film, (reserve, server) = try start(Mood { _ in .part(film, after: 0.3) }, at: 100)
        reserve.set(stepBack: 40, stepForward: 200)
        let opens = await eventually { reserve.index?.isExact == true && reserve.has(100) }
        XCTAssertTrue(opens)
        let index = try XCTUnwrap(reserve.index)
        for place in [300.0, 500, 700, 900] {
            reserve.go(to: place, step: 200)
            let next = Int(index.start(of: place + 200)), isAsked = await eventually { self.ranges(server).contains { $0.contains(next) } }
            XCTAssertTrue(isAsked, "after \(place)")
        }
        let isThere = await eventually { reserve.has(900) }
        XCTAssertTrue(isThere)
        for place in [500.0, 700, 900] { XCTAssertEqual(ranges(server).filter { $0.contains(Int(index.start(of: place))) }.count, 1, "at \(place)") }
    }

    /// Every request takes a while, so somewhere new there's a single one until the picture can be shown. The guesses wait for it, however much would fit on the line meanwhile.
    @MainActor func testAJumpTakesOneRequest() async throws {
        let film = Self.heavy, mood = Mood { _ in .part(film, after: 0.6, pace: 4_500_000) }, (reserve, server) = try start(mood, at: 20, reach: .start, size: film.count, duration: 160)
        let opens = await eventually { reserve.index?.isExact == true && reserve.has(20, seconds: 10) }
        XCTAssertTrue(opens)
        mood.set { _ in .part(film, after: 1) }
        let before = ranges(server).count, index = try XCTUnwrap(reserve.index), rate = reserve.line.rate
        // Three and a half seconds after a key frame.
        reserve.go(to: 103.5)
        reserve.reach = .all
        let jump = Int(index.start(of: 103.5)), isAsked = await eventually { self.ranges(server).contains { $0.contains(jump) } }
        XCTAssertTrue(isAsked)
        try await Task.sleep(for: .milliseconds(300))
        // The last bit of the place before may only have set out by now.
        let asked = ranges(server).dropFirst(before).filter { $0.lowerBound >= Int(index.start(of: 60)) }, first = try XCTUnwrap(asked.first)
        // On a computer that's very busy the answer can have come by now.
        if reserve.end(from: 100) == 100 { XCTAssertEqual(asked.count, 1, "\(asked)") }
        XCTAssertEqual(first.lowerBound, Int(index.start(of: 103.5)))
        // A fifth of a second of this line wouldn't be enough. It may be slower than it was meant to be, and then neither is half a second.
        if rate > 2_500_000 { XCTAssertGreaterThan(first.upperBound, Int(index.byte(at: 104.3)), "\(rate)") }
        mood.set { _ in .part(film) }
        let goesOn = await eventually { reserve.has(113.5) && reserve.has(93.5) }
        XCTAssertTrue(goesOn)
    }

    /// The player asks for the first bytes too. The extra bytes it might read next must not start a second request.
    @MainActor func testReadingDuringAJumpWaitsForTheFirstPart() async throws {
        let film = Self.film, mood = Mood { _ in .part(film, after: 0.25) }
        let (reserve, server) = try start(mood, reach: .start)
        let opens = await eventually { reserve.index?.isExact == true && reserve.has(0, seconds: 10) }
        XCTAssertTrue(opens)
        let index = try XCTUnwrap(reserve.index), from = Int(index.start(of: 2000))
        mood.set { _ in .part(film, after: 1) }
        reserve.go(to: 2000)
        let started = await eventually { self.ranges(server).contains { $0.contains(from) } }
        XCTAssertTrue(started)
        let first = try XCTUnwrap(ranges(server).first { $0.contains(from) })
        let range = first.lowerBound + 32_768 ..< first.lowerBound + 65_536
        XCTAssertTrue(first.contains(range.lowerBound) && range.upperBound <= first.upperBound)
        let task = Task { try await read(reserve.reader(for: .film), range) }
        try await Task.sleep(for: .milliseconds(250))
        if !reserve.has(2000) {
            XCTAssertFalse(ranges(server).contains { $0.lowerBound == first.upperBound })
        }
        let bytes = try await task.value
        XCTAssertTrue(bytes == film[range])
    }

    /// A server that reads in several places at once sends each of them more slowly, so the guesses aren't asked for before the picture is there.
    @MainActor func testGuessesWaitForThePicture() async throws {
        // The line was fast until now, so that there's room on it for all of them. Otherwise that alone would hold them back.
        let film = Self.heavy, mood = Mood { _ in .part(film, after: 0.2, pace: 40_000_000) }, (reserve, server) = try start(mood, at: 20, reach: .start, size: film.count, duration: 160)
        let opens = await eventually { reserve.index?.isExact == true && reserve.has(20, seconds: 10) }
        XCTAssertTrue(opens)
        mood.set { _ in .part(film, after: 0.1, pace: 700_000) }
        let before = ranges(server).count, index = try XCTUnwrap(reserve.index)
        reserve.go(to: 103.5)
        reserve.reach = .all
        var began = 0
        for _ in 0 ..< 2000 {
            // Its first bytes are there, but not yet all it takes.
            let asked = ranges(server).dropFirst(before).filter { $0.lowerBound >= Int(index.start(of: 60)) }, isComing = reserve.has(103.5, seconds: -3.4)
            if reserve.has(103.5, seconds: 0.7) { break }
            if isComing { began += 1; XCTAssertEqual(asked.count, 1, "\(asked)") }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertGreaterThan(began, 0, "Otherwise this shows nothing")
        mood.set { _ in .part(film) }
        let goesOn = await eventually { reserve.has(113.5) && reserve.has(93.5) }
        XCTAssertTrue(goesOn)
    }

    /// A hand that lets go is mostly at a place that has been asked for because of it. Nothing sets out next to that, and least of all what it might have gone to instead.
    @MainActor func testLettingGoAsksForNothingMore() async throws {
        let film = Self.heavy, mood = Mood { _ in .part(film, after: 0.2, pace: 40_000_000) }, (reserve, server) = try start(mood, at: 20, reach: .sparing, size: film.count, duration: 160)
        let opens = await eventually { reserve.index?.isExact == true && reserve.has(20, seconds: 59.9) }
        XCTAssertTrue(opens)
        // Until nothing else is on its way.
        var quiet = 0, before = 0
        for _ in 0 ..< 600 where quiet < 10 {
            let now = server.requests.count
            quiet = now == before ? quiet + 1 : 0
            before = now
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertEqual(quiet, 10)
        mood.set { _ in .part(film, after: 0.3, pace: 700_000) }
        let index = try XCTUnwrap(reserve.index), place = Int(index.start(of: 143.5))
        // The index at the very end has been read by then.
        func asked() -> [Range<Int>] { ranges(server).filter { (Int(index.start(of: 100)) ... Int(index.start(of: 159))).contains($0.lowerBound) } }
        reserve.look(at: [.init(time: 143.5, around: 5)])
        let isAsked = await eventually { !asked().isEmpty }
        XCTAssertTrue(isAsked)
        XCTAssertEqual(asked().first?.lowerBound, place)
        // What's enough grows a little meanwhile, as it does with most answers of the server.
        reserve.note(place: 20, speed: 1.02, isPlaying: true, isArriving: false)
        XCTAssertEqual(asked().count, 1)
        reserve.go(to: 143.5)
        reserve.look(at: nil)
        var looked = 0
        for _ in 0 ..< 2000 {
            let asked = asked()
            if reserve.has(143.5, seconds: 0.7) { break }
            looked += 1
            XCTAssertEqual(asked.count, 1, "\(asked)")
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertGreaterThan(looked, 0, "Otherwise this shows nothing")
        mood.set { _ in .part(film) }
        let goesOn = await eventually { reserve.has(143.5, seconds: 10) }
        XCTAssertTrue(goesOn)
    }

    /// The player reads the line that's shown before the picture, and that's a few bytes somewhere else.
    @MainActor func testALineDoesNotWaitForThePicture() async throws {
        // Slowly, so that only little can be on its way at once, and with the lines too far from the start to come along with that.
        let made = FilmIndexTests.HandMade(size: 40_000, apart: 20_000, lead: 500_000), film = made.data
        let mood = Mood { _ in .part(film, pace: 500_000) }, (reserve, server) = try start(mood, reach: .start, size: film.count, duration: 10)
        reserve.texts = [1]
        let opens = await eventually(within: 30) { reserve.index?.isExact == true && reserve.has(0) }
        XCTAssertTrue(opens)
        // Nothing of it comes any more.
        mood.set { _ in .part(film, after: 60) }
        let before = ranges(server).count, place = Int(try XCTUnwrap(reserve.index).start(of: 9)), line = made.line(8, of: 1)
        reserve.go(to: 9)
        let isAsked = await eventually { let asked = self.ranges(server).dropFirst(before); return asked.contains { $0.contains(place) } && asked.contains { $0.lowerBound == line } }
        XCTAssertTrue(isAsked, "\(ranges(server).dropFirst(before)), and not \(line)")
    }

    /// What somebody waits for sets out at once, however much of something else is still on its way.
    @MainActor func testWhoWaitsIsServedNextToTheRest() async throws {
        let film = Self.heavy, mood = Mood { _ in .part(film) }, (reserve, server) = try start(mood, reach: .start, size: film.count, duration: 160)
        let opens = await eventually { reserve.index?.isExact == true && reserve.has(0, seconds: 10) }
        XCTAssertTrue(opens)
        mood.set { _ in .part(film, pace: 20_000) }
        let index = try XCTUnwrap(reserve.index), place = Int(index.start(of: 103.5)), other = Int(index.start(of: 60))
        reserve.go(to: 103.5)
        let isAsked = await eventually { self.ranges(server).contains { $0.contains(place) } }
        XCTAssertTrue(isAsked)
        // A hand is on the timeline again before the picture is there, and wants to see what's under it.
        reserve.look(at: [])
        let reader = reserve.reader(for: .picture), picture = Task { [self] in try? await read(reader, other ..< other + 1000) }
        let isNext = await eventually { self.ranges(server).contains { $0.contains(other) } }
        XCTAssertTrue(isNext, "\(ranges(server))")
        XCTAssertFalse(reserve.has(103.5))
        reader.cancel()
        _ = await picture.value
    }

    /// Away from home the player begins at the key frame before the place, and doesn't say where that is until it's there. With subtitles on it would read from
    /// one key frame earlier for the place itself.
    @MainActor func testTheKeyFrameBeforeAPlace() async throws {
        let film = Self.heavy, hold = FakeServer.Hold(), (reserve, server) = try start(Mood { _ in .held(.part(film), by: hold) }, at: 63, reach: .start, size: film.count, duration: 160)
        reserve.texts = [0]
        reserve.go(to: 63, isEarly: true)
        hold.release()
        let isThere = await eventually { reserve.note(place: 63, speed: 1, isPlaying: true, isArriving: true); return reserve.end(from: 60) > 64 }
        XCTAssertTrue(isThere)
        XCTAssertEqual(reserve.outlook.place, 60, accuracy: 0.01)
        let before = Int(try XCTUnwrap(reserve.index).start(of: 56))
        XCTAssertFalse(ranges(server).contains { $0.contains(before) }, "\(ranges(server))")
        reserve.note(place: 60.2, speed: 1, isPlaying: true, isArriving: false)
        XCTAssertEqual(reserve.outlook.place, 60.2)
        // Whoever goes somewhere else wants to be right there.
        reserve.go(to: 103)
        reserve.note(place: 103, speed: 1, isPlaying: true, isArriving: true)
        XCTAssertEqual(reserve.outlook.place, 103)
    }

    /// The end of what's on its way to one place can be the start of another. Whoever goes on to that doesn't wait for everything before it.
    @MainActor func testAPlaceRightAfterTheLastOne() async throws {
        let film = Self.heavy, mood = Mood { _ in .part(film, pace: 1_500_000) }, (reserve, server) = try start(mood, reach: .start, size: film.count, duration: 160)
        let opens = await eventually { reserve.index?.isExact == true && reserve.has(0, seconds: 10) }
        XCTAssertTrue(opens)
        let index = try XCTUnwrap(reserve.index)
        for (step, from) in [(nil, 60.0), (4.0, 100)] as [(Double?, Double)] {
            mood.set { _ in .part(film, pace: 20_000) }
            // Just before a key frame, and then just after it.
            reserve.go(to: from + 3.9)
            let first = Int(index.start(of: from)), next = Int(index.start(of: from + 5)), isAsked = await eventually { self.ranges(server).contains { $0.contains(first) && $0.contains(next) } }
            XCTAssertTrue(isAsked, "\(ranges(server))")
            reserve.go(to: from + 5, step: step)
            // The player says where it is all the time, and by then it's known how slow the line is.
            let isDirect = await eventually { reserve.note(place: from + 5, speed: 1, isPlaying: true, isArriving: true); return self.ranges(server).contains { $0.lowerBound == next } }
            XCTAssertTrue(isDirect, "\(ranges(server))")
        }
    }

    /// What follows a place is worth less than another place that somebody goes to, also when it's already on its way.
    @MainActor func testGoingBackABitRightAfterAJump() async throws {
        let film = Self.heavy, mood = Mood { _ in .part(film, pace: 1_500_000) }, (reserve, server) = try start(mood, reach: .start, size: film.count, duration: 160)
        let opens = await eventually { reserve.index?.isExact == true && reserve.has(0, seconds: 10) }
        XCTAssertTrue(opens)
        mood.set { _ in .part(film, pace: 20_000) }
        let index = try XCTUnwrap(reserve.index), first = Int(index.start(of: 63.9)), back = Int(index.start(of: 57))
        reserve.go(to: 63.9)
        let isAsked = await eventually { self.ranges(server).contains { $0.contains(first) } }
        XCTAssertTrue(isAsked)
        XCTAssertFalse(ranges(server).contains { $0.contains(back) })
        reserve.go(to: 57, step: -7)
        let isNext = await eventually { reserve.note(place: 57, speed: 1, isPlaying: true, isArriving: true); return self.ranges(server).contains { $0.lowerBound == back } }
        XCTAssertTrue(isNext, "\(ranges(server))")
    }

    /// A server that takes seconds for every answer isn't asked for the same guess twice because nobody has pressed anything since.
    @MainActor func testGuessesStayOnASlowServer() async throws {
        let film = Self.film, mood = Mood { _ in .part(film, after: 0.3) }, (reserve, server) = try start(mood, reach: .start)
        reserve.set(stepBack: 200, stepForward: 200)
        let opens = await eventually { reserve.index?.isExact == true && reserve.has(0, seconds: 10) }
        XCTAssertTrue(opens)
        mood.set { _ in .part(film, after: 2.5) }
        let index = try XCTUnwrap(reserve.index), next = Int(index.start(of: 1200))
        reserve.go(to: 1000, step: 200)
        reserve.reach = .all
        let isThere = await eventually(within: 20) { reserve.note(place: 1000, speed: 1, isPlaying: true, isArriving: !reserve.has(1000)); return reserve.has(1000) && reserve.has(1200) }
        XCTAssertTrue(isThere)
        XCTAssertEqual(ranges(server).filter { $0.contains(next) }.count, 1)
    }

    /// For somebody who skips, the next place is asked for along with the one they're at, however long that takes.
    @MainActor func testTheNextPlaceDoesNotWaitForThisOne() async throws {
        let film = Self.film, held = Box<Range<Int>?>(nil), server = try FakeServer { request in
            // Once that's set, the place itself never comes.
            held.value.map { request.span?.overlaps($0) == true } == true ? .late("", seconds: 60) : .part(film, after: 0.3)
        }
        let reserve = try XCTUnwrap(Reserve(url: server.url.appending(path: "film.mkv"), headers: [:], size: Int64(film.count), duration: 2400, start: 0, reach: .start, room: 1 << 30))
        addTeardownBlock { reserve.close(); withExtendedLifetime(server) {} }
        reserve.set(stepBack: 200, stepForward: 200)
        let opens = await eventually { reserve.index?.isExact == true && reserve.has(0, seconds: 10) }
        XCTAssertTrue(opens)
        let index = try XCTUnwrap(reserve.index), place = Int(index.start(of: 1000)), next = Int(index.start(of: 1200))
        held.value = place ..< place + 1000
        reserve.go(to: 1000, step: 200)
        reserve.reach = .all
        let isAsked = await eventually { self.ranges(server).contains { $0.contains(next) } }
        XCTAssertTrue(isAsked)
        XCTAssertFalse(reserve.has(1000))
    }

    /// Whoever reads one part goes on with the next one, so what's on its way isn't asked for all over again.
    @MainActor func testReadingOnTakesNoMoreRequests() async throws {
        let film = Self.film, mood = Mood { _ in .part(film) }, (reserve, server) = try start(mood, reach: .start, lanes: 1)
        let opens = await eventually { reserve.index?.isExact == true && reserve.has(0, seconds: 10) }
        XCTAssertTrue(opens)
        mood.set { _ in .part(film, after: 0.1, pace: 1_000_000) }
        let before = ranges(server).count, from = Int(try XCTUnwrap(reserve.index).start(of: 2000))
        let data = try await read(reserve.reader(for: .picture), from ..< from + 200_000)
        XCTAssertTrue(data == film.subdata(in: from ..< from + 200_000))
        XCTAssertLessThanOrEqual(ranges(server).dropFirst(before).filter { $0.overlaps(from ..< from + 200_000) }.count, 2)
    }

    /// What the player still reads from before doesn't hold up the place that somebody went to.
    @MainActor func testWhatIsLeftBehindWaits() async throws {
        let film = Self.film, goal = Box<Int?>(nil), server = try FakeServer { request in
            // Once that's set, nothing else is ever answered.
            goal.value.map { request.span?.contains($0) == true } == false ? .late("", seconds: 60) : .part(film)
        }
        let reserve = try XCTUnwrap(Reserve(url: server.url.appending(path: "film.mkv"), headers: [:], size: Int64(film.count), duration: 2400, start: 2000, reach: .start, room: 1 << 30, lanes: 1))
        addTeardownBlock { reserve.close(); withExtendedLifetime(server) {} }
        let opens = await eventually { reserve.index?.isExact == true && reserve.has(2000, seconds: 8) }
        XCTAssertTrue(opens)
        let index = try XCTUnwrap(reserve.index), reader = reserve.reader(for: .film), left = Int(index.start(of: 600)), next = Int(index.start(of: 300)), before = ranges(server).count
        goal.value = next
        reserve.go(to: 1500)
        let isBusy = await eventually { self.ranges(server).count > before }
        XCTAssertTrue(isBusy)
        // This has to wait for the line, and is still waiting when it's no use any more.
        let old = Task { [self] in await trouble { _ = try await read(reader, left ..< left + 1000) } }
        try await Task.sleep(for: .milliseconds(200))
        reserve.go(to: 300, step: -10)
        let isThere = await eventually(within: 5) { reserve.has(300) }
        XCTAssertTrue(isThere)
        let asked = ranges(server).dropFirst(before), turn = try XCTUnwrap(asked.firstIndex { $0.contains(next) })
        XCTAssertFalse(asked[..<turn].contains { $0.contains(left) }, "\(asked)")
        reader.cancel()
        _ = await old.value
    }

    /// Without small pictures for the timeline the film itself follows the hand. The player is always a little behind it, and what it reads is what's shown next.
    @MainActor func testThePictureFollowsTheHand() async throws {
        let film = Self.heavy
        for direction in [1.0, -1] {
            let (reserve, _) = try start(Mood { _ in .part(film, after: 0.15, pace: 2_000_000) }, reach: .start, lanes: 1, size: film.count, duration: 160)
            let knows = await eventually { reserve.index?.isExact == true }
            XCTAssertTrue(knows)
            let index = try XCTUnwrap(reserve.index), reader = reserve.reader(for: .film), place = 83.5, from = Int(index.start(of: place)), isShown = Box(false)
            reserve.go(to: place, passing: true)
            let shown = Task { [self] in
                _ = try await read(reader, from ..< from + 30_000)
                isShown.value = true
            }
            // It never stays anywhere for as long as fetching that takes, and never comes back.
            let end = Date().addingTimeInterval(8)
            var step = 0
            while !isShown.value, Date() < end {
                step += 1
                reserve.look(at: [])
                reserve.go(to: place + direction * Double(12 + step * 7 % 50), passing: true)
                try await Task.sleep(for: .milliseconds(15))
            }
            XCTAssertTrue(isShown.value, "It never came while the hand moved")
            reader.cancel()
            _ = try? await shown.value
        }
    }

    /// The player takes what it reads bit by bit, and between two of them what it's just getting isn't given up for the place where the hand is by then.
    @MainActor func testAMovingHandLeavesWhatIsBeingRead() async throws {
        let film = Self.heavy, (reserve, server) = try start(Mood { _ in .part(film, after: 0.1, pace: 400_000) }, reach: .start, lanes: 1, size: film.count, duration: 160)
        let knows = await eventually { reserve.index?.isExact == true }
        XCTAssertTrue(knows)
        let index = try XCTUnwrap(reserve.index), reader = reserve.reader(for: .film), from = Int(index.start(of: 83.5)), isShown = Box(false)
        // It has to know how slow the line is, or it takes everything for as good as there.
        _ = try await read(reserve.reader(for: .film), 0 ..< 700_000)
        reserve.go(to: 83.5, passing: true)
        reserve.reach = .all
        let shown = Task { [self] in
            _ = try await read(reader, from ..< from + 300_000)
            isShown.value = true
        }
        let end = Date().addingTimeInterval(12)
        var step = 0
        while !isShown.value, Date() < end {
            step += 1
            reserve.look(at: [])
            reserve.go(to: 85 + Double(step % 20), passing: true)
            try await Task.sleep(for: .milliseconds(15))
        }
        XCTAssertTrue(isShown.value)
        XCTAssertLessThanOrEqual(ranges(server).filter { $0.overlaps(from ..< from + 300_000) }.count, 5, "\(ranges(server))")
        reader.cancel()
        _ = try? await shown.value
    }

    /// Pictures for the timeline don't wait until the places around are here, and for somebody who skips they do unless a hand is on the line.
    @MainActor func testPicturesGoBeforeWhatIsFarAhead() async throws {
        let film = Self.film
        for isLooking in [false, true] {
            // Until it goes somewhere there are no guesses at all.
            let mood = Mood { _ in .part(film) }, (reserve, server) = try start(mood, at: 100, reach: .start, lanes: 1)
            reserve.set(stepBack: 200, stepForward: 200)
            let knows = await eventually { reserve.index?.isExact == true && reserve.has(100, seconds: 10) }
            XCTAssertTrue(knows)
            mood.set { _ in .part(film, after: 0.6) }
            let index = try XCTUnwrap(reserve.index), from = Int(index.start(of: 2200)), before = ranges(server).count
            if isLooking { reserve.look(at: []) }
            reserve.go(to: 1000, step: isLooking ? -200 : nil)
            let begins = Box(false), picture = Task { [self] in try await read(reserve.reader(for: .picture), from ..< from + 30_000) { begins.value = true } }
            let isReading = await eventually { begins.value }
            XCTAssertTrue(isReading)
            reserve.reach = .all
            _ = try await picture.value
            let next = Int(index.start(of: 800)), isThere = await eventually { reserve.has(800) }
            XCTAssertTrue(isThere)
            let asked = ranges(server).dropFirst(before), turn = try XCTUnwrap(asked.firstIndex { $0.contains(from) }), step = try XCTUnwrap(asked.firstIndex { $0.contains(next) })
            XCTAssertLessThan(turn, step, "\(asked)")
        }
    }

    /// What's most likely comes first on a slow line.
    @MainActor func testTheOrderOnTheLine() async throws {
        let film = Self.film, (reserve, server) = try start(Mood { _ in .part(film, after: 0.05) }, at: 1000, lanes: 1)
        let knows = await eventually { reserve.index != nil }
        XCTAssertTrue(knows)
        let index = try XCTUnwrap(reserve.index), before = server.requests.count
        reserve.go(to: 300, step: 600)
        reserve.look(at: [.init(time: 2000, around: 0)])
        let isThere = await eventually { [300, 2000, 900].allSatisfy { reserve.has($0) } }
        XCTAssertTrue(isThere)
        let asked = ranges(server).dropFirst(before)
        func turn(_ time: Double) throws -> Int { try XCTUnwrap(asked.firstIndex { $0.contains(Int(index.start(of: time)) + 5000) }, "\(time)") }
        XCTAssertLessThan(try turn(300), try turn(2000))
        XCTAssertLessThan(try turn(2000), try turn(900))
    }

    /// A film that's only kept ready takes a few seconds of it and no more.
    @MainActor func testAFilmThatMayNeverBePlayedTakesLittle() async throws {
        let film = Self.film, (reserve, server) = try start(Mood { _ in .part(film) }, at: 1000, reach: .start)
        let isThere = await eventually { reserve.has(1000, seconds: 8) }
        XCTAssertTrue(isThere)
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertLessThan(ranges(server).reduce(0) { $0 + $1.count }, 1_300_000)
        // Once it plays, the rest follows.
        reserve.reach = .all
        let goesOn = await eventually { reserve.has(1000, seconds: 60) }
        XCTAssertTrue(goesOn)
    }

    /// A server answers with an error when it's asked for something after the end.
    @MainActor func testTheEndOfTheFilm() async throws {
        let film = Self.film, (reserve, server) = try start(Mood { _ in .part(film) }, at: 2370)
        for place in [2370.0, 2390, 2398, 2399.9, 2400] {
            reserve.go(to: place, step: 10)
            let isThere = await eventually { reserve.end(from: place) >= 2399.9 }
            XCTAssertTrue(isThere, "at \(place)")
        }
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertFalse(reserve.isBroken)
        XCTAssertTrue(ranges(server).allSatisfy { $0.upperBound <= film.count })
    }

    /// Whatever is furthest away goes when there's no room for more, and comes back when it's needed.
    @MainActor func testItKeepsWithinItsRoom() async throws {
        let film = Self.film, room: Int64 = 6 << 20, (reserve, _) = try start(Mood { _ in .part(film) }, room: room)
        let reader = reserve.reader(for: .film)
        var most: Int64 = 0
        for at in stride(from: 0, to: film.count - 200_000, by: 200_000) {
            if let index = reserve.index { reserve.note(place: index.time(at: Int64(at)), speed: 1, isPlaying: true, isArriving: false) }
            let data = try await read(reader, at ..< at + 200_000)
            XCTAssertTrue(data == film.subdata(in: at ..< at + 200_000), "at \(at)")
            most = max(most, reserve.amount)
        }
        XCTAssertLessThanOrEqual(most, room + 1 << 20)
        XCTAssertGreaterThan(most, room / 2)
        let again = try await read(reader, 0 ..< 300_000)
        XCTAssertTrue(again == film.subdata(in: 0 ..< 300_000))
    }

    /// The downloads would stand still for the whole film if they waited for more than it can ever keep.
    @MainActor func testDownloadsDoNotWaitForMoreThanItKeeps() async throws {
        let film = Self.heavy, (reserve, _) = try start(Mood { _ in .part(film) }, room: 6 << 20, size: film.count, duration: 160)
        let knows = await eventually { reserve.index != nil }
        XCTAssertTrue(knows)
        for place in stride(from: 0.0, to: 120, by: 10) {
            reserve.note(place: place, speed: 1, isPlaying: true, isArriving: false)
            func needs(_ room: Double) -> Bool { PlaybackManager.needsConnection(true, ahead: reserve.end(from: place) - place, left: 160 - place, room: room) }
            let isGivenBack = await eventually { !needs(reserve.span) }
            XCTAssertTrue(isGivenBack, "\(reserve.end(from: place) - place) of \(reserve.span) at \(place)")
            XCTAssertGreaterThan(reserve.span, 5)
            XCTAssertTrue(needs(200), "It has room for that much, so this shows nothing")
        }
    }

    @MainActor func testTwoVersionsAreNeverMixed() async throws {
        let film = Self.film, mood = Mood { _ in .part(film) }, (reserve, _) = try start(mood, reach: .start)
        let reader = reserve.reader(for: .film)
        _ = try await read(reader, 0 ..< 50_000)
        mood.set { _ in .part(film, stamp: "Fri, 25 Dec 2026 10:00:00 GMT") }
        let other = await trouble { _ = try await read(reader, 12_000_000 ..< 12_100_000) }
        XCTAssertEqual(other, .changed)
        XCTAssertTrue(reserve.isBroken)
        // Another length means another file as well.
        let (longer, _) = try start(Mood { _ in .part(film) }, size: film.count + 1)
        let length = await trouble { _ = try await read(longer.reader(for: .film), 0 ..< 100) }
        XCTAssertEqual(length, .changed)
        // A server that knows nothing of parts sends all of it from the start.
        let (whole, _) = try start(Mood { _ in .whole(film) }), all = await trouble { _ = try await read(whole.reader(for: .film), 12_000_000 ..< 12_000_100) }
        XCTAssertEqual(all, .changed)
        let (refused, _) = try start(Mood { _ in .status(404) })
        let answer = await trouble { _ = try await read(refused.reader(for: .film), 0 ..< 100) }
        XCTAssertEqual(answer, .refused(404))
    }

    @MainActor func testEitherTheTagOrTheDateCanRevealAReplacement() async throws {
        let film = Self.film
        for changed in [FakeServer.Reply.part(film, tag: "\"two\""),
                        .part(film, stamp: "Fri, 25 Dec 2026 10:00:00 GMT", tag: "\"one\"")] {
            let mood = Mood { _ in .part(film, tag: "\"one\"") }
            let (reserve, _) = try start(mood, reach: .start, lanes: 1)
            let reader = reserve.reader(for: .film)
            _ = try await read(reader, 0 ..< 50_000)
            mood.set { _ in changed }
            let error = await trouble { _ = try await read(reader, 12_000_000 ..< 12_100_000) }
            XCTAssertEqual(error, .changed)
            XCTAssertTrue(reserve.isBroken)
        }
    }

    @MainActor func testAnOmittedTagIsStillCheckedWhenItReturns() async throws {
        let film = Self.film, mood = Mood { _ in .part(film, tag: "\"one\"") }
        let (reserve, _) = try start(mood, reach: .start, lanes: 1)
        let reader = reserve.reader(for: .film)
        _ = try await read(reader, 0 ..< 50_000)
        mood.set { _ in .part(film, stamp: nil, tag: "W/\"one\"") }
        _ = try await read(reader, 20_000_000 ..< 20_050_000)
        mood.set { _ in .part(film) }
        _ = try await read(reader, 16_000_000 ..< 16_050_000)
        mood.set { _ in .part(film, tag: "\"two\"") }
        let error = await trouble { _ = try await read(reader, 12_000_000 ..< 12_100_000) }
        XCTAssertEqual(error, .changed)
    }

    @MainActor func testOnlyThePartNamedByTheServerIsKept() async throws {
        let film = Self.film
        for reply in [FakeServer.Reply.refusal(206, "Unknown part"),
                      .partial(film.prefix(500), contentRange: "bytes 0-999/\(film.count)"),
                      .partial(film.prefix(500), contentRange: "bytes 500-999/\(film.count)")] {
            let (reserve, _) = try start(Mood { _ in reply }, lanes: 1)
            let error = await trouble { _ = try await read(reserve.reader(for: .film), 0 ..< 100) }
            XCTAssertEqual(error, .changed)
            XCTAssertEqual(reserve.amount, 0)
        }

        // Some servers limit each reply. The next request must pick up at the first missing byte.
        let server = try FakeServer { request in
            guard let range = request.span else { return .status(400) }
            let first = range.lowerBound, end = min(range.upperBound, first + 65_536)
            return .partial(film[first ..< end], contentRange: "Bytes 0\(first)-\(end - 1)/\(film.count)")
        }
        let reserve = try XCTUnwrap(Reserve(url: server.url, headers: [:], size: Int64(film.count), duration: 2400, start: 0, reach: .start, lanes: 1))
        defer { reserve.close() }
        let bytes = try await read(reserve.reader(for: .film), 0 ..< 200_000)
        XCTAssertTrue(bytes == film.prefix(200_000))
        XCTAssertTrue(ranges(server).contains { $0.lowerBound == 65_536 })
    }

    @MainActor func testAServerThatIsAway() async throws {
        let film = Self.film, brief = 3_000_000, prolonged = 16_000_000
        let retry = Mood { $0 <= 2 ? .status(503) : .cut(film, after: prolonged) }
        let outage = Mood { _ in .status(503) }
        let server = try FakeServer { request in
            guard let span = request.span else { return .status(400) }
            if span.lowerBound == brief { return retry.next() }
            if span.lowerBound == prolonged { return outage.next() }
            // Keep earlier requests from buffering the bytes used to test each outage.
            if let boundary = [brief, prolonged].first(where: { span.lowerBound < $0 && span.contains($0) }) {
                return .slice(film, span.lowerBound ..< boundary)
            }
            return .part(film)
        }
        let reserve = try XCTUnwrap(Reserve(url: server.url.appending(path: "film.mkv"), headers: [:], size: Int64(film.count), duration: 2400, start: 0, reach: .start, patience: 5, rest: 4))
        addTeardownBlock { reserve.close(); withExtendedLifetime(server) {} }
        let reader = reserve.reader(for: .film)
        _ = try await read(reader, 0 ..< 50_000)
        _ = try await read(reader, brief ..< brief + 50_000)
        XCTAssertGreaterThanOrEqual(ranges(server).filter { $0.lowerBound == brief }.count, 3)
        XCTAssertFalse(reserve.isCutOff)
        let missing = prolonged ..< prolonged + 50_000
        let began = Date(), gone = await trouble { _ = try await read(reader, missing) }
        XCTAssertEqual(gone, .gone)
        XCTAssertTrue(ranges(server).contains { $0.lowerBound == prolonged })
        XCTAssertGreaterThan(Date().timeIntervalSince(began), 4.5)
        XCTAssertTrue(reserve.isCutOff)
        XCTAssertFalse(reserve.isBroken)
        // The player asks once more to make sure that it's the end, and shouldn't wait for that all over again.
        let asked = Date(), again = await trouble { _ = try await read(reader, missing) }
        XCTAssertEqual(again, .gone)
        XCTAssertLessThan(Date().timeIntervalSince(asked), 4.5)
        // Back too late, but it's still the same film.
        outage.set { _ in .part(film) }
        try await Task.sleep(for: .seconds(4.1))
        let data = try await read(reader, missing)
        XCTAssertTrue(data == film.subdata(in: missing))
        XCTAssertFalse(reserve.isCutOff)
    }

    /// A picture isn't worth waiting for as long as the film is, and says nothing about whether the film will come.
    @MainActor func testAPictureThatNeverComes() async throws {
        let film = Self.film, mood = Mood { _ in .late("", seconds: 60) }
        let server = try FakeServer { _ in mood.next() }
        let reserve = try XCTUnwrap(Reserve(url: server.url.appending(path: "film.mkv"), headers: [:], size: Int64(film.count), duration: 2400, start: 0, reach: .start, room: 1 << 30, patience: 30, picturePatience: 0.5))
        addTeardownBlock { reserve.close(); withExtendedLifetime(server) {} }
        let waiting = Task { [self] in try await read(reserve.reader(for: .film), 0 ..< 1000) }
        let picture = await trouble { _ = try await read(reserve.reader(for: .picture), 5_000_000 ..< 5_000_100) }
        XCTAssertEqual(picture, .gone)
        XCTAssertFalse(reserve.isBroken)
        // The disk is awake. What was asked for in vain is asked for again after a while.
        mood.set { _ in .part(film) }
        let data = try await waiting.value
        XCTAssertTrue(data == film.subdata(in: 0 ..< 1000))
    }

    /// Without an index the bytes say little about the time, so whatever the player reads is needed now.
    @MainActor func testWithoutAnIndexThePlayerKnowsBest() async throws {
        var film = Self.film
        // Another name for the index, so that nobody finds it.
        while let cues = film.range(of: Data([0x1C, 0x53, 0xBB, 0x6B])) { film.replaceSubrange(cues, with: [0x1C, 0x53, 0xBB, 0x60]) }
        // In two minutes instead of forty, which makes a second too big for a whole stretch to come along with something else.
        let plain = film, mood = Mood { _ in .part(plain) }, (reserve, server) = try start(mood, reach: .start, lanes: 1, duration: 120)
        let guesses = await eventually { reserve.index?.isExact == false && reserve.has(0, seconds: 10) }
        XCTAssertTrue(guesses)
        mood.set { _ in .part(plain, after: 0.5) }
        let index = try XCTUnwrap(reserve.index), from = Int(index.byte(at: 95)), before = ranges(server).count
        reserve.go(to: 60)
        let begins = Box(false), waiting = Task { [self] in try await read(reserve.reader(for: .film), from ..< from + 1000) { begins.value = true } }
        let isReading = await eventually { begins.value }
        XCTAssertTrue(isReading)
        reserve.reach = .all
        _ = try await waiting.value
        let back = Int(index.byte(at: 49)), isThere = await eventually { reserve.has(50) }
        XCTAssertTrue(isThere)
        let asked = ranges(server).dropFirst(before), needed = try XCTUnwrap(asked.firstIndex { $0.contains(from) }), guess = try XCTUnwrap(asked.firstIndex { $0.contains(back) })
        XCTAssertLessThan(needed, guess, "\(asked)")
    }

    /// The place that's guessed without an index comes in short pieces like any other guess, so that the player gets what it reads instead.
    @MainActor func testAGuessedPlaceMakesRoom() async throws {
        var film = Self.heavy
        while let cues = film.range(of: Data([0x1C, 0x53, 0xBB, 0x6B])) { film.replaceSubrange(cues, with: [0x1C, 0x53, 0xBB, 0x60]) }
        let plain = film, (reserve, server) = try start(Mood { _ in .part(plain, after: 0.05, pace: 1_000_000) }, reach: .start, lanes: 1, size: film.count, duration: 160)
        let opens = await eventually(within: 20) { reserve.index?.isExact == false && reserve.has(0, seconds: 10) }
        XCTAssertTrue(opens)
        let index = try XCTUnwrap(reserve.index), rate = reserve.line.rate, from = Int(index.byte(at: 85)), place = Int(index.start(of: 60)), before = ranges(server).count
        reserve.go(to: 60)
        let isAsked = await eventually { self.ranges(server).contains { $0.contains(place) } }
        XCTAssertTrue(isAsked)
        let guess = try XCTUnwrap(ranges(server).first { $0.contains(place) })
        XCTAssertLessThan(Double(guess.count), max(300_000, rate * 0.35), "\(guess) at \(rate)")
        let data = try await read(reserve.reader(for: .film), from ..< from + 500_000)
        XCTAssertTrue(data == plain.subdata(in: from ..< from + 500_000))
        XCTAssertLessThanOrEqual(ranges(server).dropFirst(before).filter { $0.contains(from) }.count, 2, "\(ranges(server).dropFirst(before))")
    }

    /// When nothing ever comes, whoever opens the film should hear of it soon and try another way.
    @MainActor func testAServerThatWasNeverThere() async throws {
        let (refused, _) = try start(Mood { _ in .status(500) }, patience: 30), began = Date()
        let answer = await trouble { _ = try await read(refused.reader(for: .film), 0 ..< 100) }
        XCTAssertEqual(answer, .refused(500))
        XCTAssertLessThan(Date().timeIntervalSince(began), 8)
        XCTAssertTrue(refused.isBroken)
        let (silent, _) = try start(Mood { _ in .late("", seconds: 60) }, patience: 1)
        let nothing = await trouble { _ = try await read(silent.reader(for: .film), 0 ..< 100) }
        XCTAssertEqual(nothing, .gone)
        XCTAssertTrue(silent.isBroken)
    }

    /// Without the film's index it goes by a guess, but only until the server can be asked again.
    @MainActor func testTheIndexIsAskedForAgain() async throws {
        let film = Self.film, isAway = Mood { _ in .status(503) }
        let server = try FakeServer { request in
            // The start is there, and what says where everything is comes last in the file.
            (request.span?.lowerBound ?? 0) > film.count - 100_000 ? isAway.next() : .part(film)
        }
        let reserve = try XCTUnwrap(Reserve(url: server.url.appending(path: "film.mkv"), headers: [:], size: Int64(film.count), duration: 2400, start: 0, reach: .start, room: 1 << 30, patience: 5))
        addTeardownBlock { reserve.close(); withExtendedLifetime(server) {} }
        let guesses = await eventually(within: 30) { reserve.index != nil }
        XCTAssertTrue(guesses)
        XCTAssertEqual(reserve.index?.isExact, false)
        isAway.set { _ in .part(film) }
        let knows = await eventually(within: 30) { reserve.index?.isExact == true }
        XCTAssertTrue(knows)
    }

    @MainActor func testWaitsEndAtOnce() async throws {
        let film = Self.film, mood = Mood { _ in .part(film) }
        func asked(_ server: FakeServer) -> Int { ranges(server).filter { $0.contains(12_000_000) }.count }
        func wait(_ server: FakeServer, _ reader: Reserve.Reader, _ end: @MainActor () async -> Void) async -> (Reserve.Trouble?, Double) {
            let before = asked(server), waiting = Task { [self] in await trouble { _ = try await read(reader, 12_000_000 ..< 12_000_100) } }
            let waits = await eventually { asked(server) > before }
            XCTAssertTrue(waits)
            let began = Date()
            await end()
            return (await waiting.value, Date().timeIntervalSince(began))
        }
        // It isn't that long in the app, but a busy computer can be late by more than a second.
        let (reserve, server) = try start(mood, reach: .start, rest: 60)
        let knows = await eventually { reserve.index != nil }
        XCTAssertTrue(knows)
        mood.set { _ in .status(503) }
        let reader = reserve.reader(for: .film)
        // On its way somewhere else, so nobody needs this any more. It isn't tried again until it reads another place.
        let left = await wait(server, reader) { reserve.go(to: 300); reader.abandon(before: Reserve.now) }
        XCTAssertEqual(left.0, .abandoned)
        XCTAssertLessThan(left.1, 8)
        let again = await trouble { _ = try await read(reader, 12_000_000 ..< 12_000_100) }
        XCTAssertEqual(again, .abandoned)
        let index = try await read(reader, 0 ..< 100)
        XCTAssertTrue(index == film.subdata(in: 0 ..< 100))
        // One read after another belongs together, so whoever goes on with what began before that is meant too.
        // Slowly enough that it always has something to wait for.
        mood.set { _ in .part(film, pace: 1_000_000) }
        let other = reserve.reader(for: .film)
        _ = try await read(other, 16_000_000 ..< 16_000_100)
        let moment = Reserve.now
        mood.set { _ in .status(503) }
        let goingOn = Task { [self] in await trouble { _ = try await read(other, 16_000_100 ..< 24_000_000) } }
        let waits = await eventually { self.ranges(server).contains { (16_000_100 ..< 24_000_000).contains($0.lowerBound) } }
        XCTAssertTrue(waits)
        other.abandon(before: moment)
        let passed = await goingOn.value
        XCTAssertEqual(passed, .abandoned)
        // It needn't be waiting already when that's said, as it may still have a little to read.
        mood.set { _ in .part(film, pace: 1_000_000) }
        let third = reserve.reader(for: .film)
        _ = try await read(third, 20_000_000 ..< 20_000_100)
        mood.set { _ in .status(503) }
        third.abandon(before: Reserve.now)
        let onlyThen = await trouble { _ = try await read(third, 20_000_100 ..< 24_000_000) }
        XCTAssertEqual(onlyThen, .abandoned)
        // Whoever began to wait after that isn't.
        let earlier = Reserve.now, later = await wait(server, reader) {
            reader.abandon(before: earlier)
            // It looks again twice a second.
            try? await Task.sleep(for: .milliseconds(700))
            reader.cancel()
        }
        XCTAssertEqual(later.0, .closed)
        XCTAssertLessThan(later.1, 8)
        let closed = await wait(server, reserve.reader(for: .film)) { reserve.close() }
        XCTAssertEqual(closed.0, .closed)
        XCTAssertLessThan(closed.1, 8)
    }

    /// From home to somewhere else, the film goes on from the other address.
    @MainActor func testItMovesToAnotherAddress() async throws {
        let film = Self.film, server = try FakeServer { request in
            request.span?.contains(12_000_000) == true ? .late("", seconds: 60) : .part(film)
        }
        let reserve = try XCTUnwrap(Reserve(url: server.url.appending(path: "film.mkv"), headers: ["Authorization": "x"], size: Int64(film.count), duration: 2400, start: 0, reach: .start, room: 1 << 30))
        addTeardownBlock { reserve.close(); withExtendedLifetime(server) {} }
        let other = try FakeServer { $0.authorization == "y" ? .part(film) : .status(401) }, reader = reserve.reader(for: .film)
        let waiting = Task { [self] in try await read(reader, 12_000_000 ..< 12_050_000) }
        let isAsked = await eventually { self.ranges(server).contains { $0.contains(12_000_000) } }
        XCTAssertTrue(isAsked)
        reserve.move(to: other.url.appending(path: "film.mkv"), headers: ["Authorization": "y"])
        let data = try await waiting.value
        XCTAssertTrue(data == film.subdata(in: 12_000_000 ..< 12_050_000))
        XCTAssertTrue(ranges(other).contains { $0.contains(12_000_000) })
    }

    @MainActor func testDiscardingAPrefetchedFilmDoesntWaitForADiskRead() async throws {
        let gate = NSCondition(), busy = Flag(), release = DispatchSemaphore(value: 0)
        let server = try FakeServer { _ in .late("", seconds: 10) }
        let reserve = try XCTUnwrap(Reserve(url: server.url, headers: [:], size: 1 << 28, duration: 2400, start: 0, reach: .start, gate: gate))
        // Hold the same lock as a reader until the main thread can handle the next action.
        DispatchQueue.global().async {
            gate.withLock {
                busy.isSet = true
                _ = release.wait(timeout: .now() + 2)
            }
        }
        let reading = await eventually { busy.isSet }
        XCTAssertTrue(reading)
        let start = ContinuousClock.now
        reserve.discard()
        release.signal()
        XCTAssertLessThan(start.duration(to: .now), .milliseconds(250))
        let closed = await eventually { reserve.isBroken }
        XCTAssertTrue(closed)
        withExtendedLifetime(server) {}
    }

    @MainActor func testNothingIsLeftOfIt() async throws {
        let film = Self.film, server = try FakeServer { _ in .part(film, after: 0.02) }
        var reserve = Reserve(url: server.url, headers: [:], size: Int64(film.count), duration: 2400, start: 0, reach: .all)
        weak let left = reserve
        let knows = await eventually { left?.index != nil }
        XCTAssertTrue(knows)
        reserve?.close()
        XCTAssertEqual(reserve?.amount, 0)
        reserve = nil
        let isGone = await eventually { left == nil }
        XCTAssertTrue(isGone)
    }

    @MainActor func testTheBufferShrinksUnderMemoryPressureAndRecovers() async throws {
        let film = Self.film, (reserve, _) = try start(Mood { _ in .part(film) }, at: 100)
        let ready = await eventually { reserve.has(100) }
        XCTAssertTrue(ready)
        let room = reserve.outlook.room
        reserve.memoryPressure(.warning)
        XCTAssertEqual(reserve.outlook.room, min(room, 256 << 20))
        reserve.memoryPressure(.critical)
        XCTAssertEqual(reserve.outlook.room, min(room, 64 << 20))
        XCTAssertTrue(reserve.has(100))
        reserve.memoryPressure(.normal)
        XCTAssertEqual(reserve.outlook.room, room)
        XCTAssertTrue(reserve.has(100))
    }

    func testRoom() {
        XCTAssertEqual(Reserve.room(most: 3 << 30, free: 100 << 30), 3 << 30)
        XCTAssertEqual(Reserve.room(most: 3 << 30, free: 13 << 30), 1 << 30)
        XCTAssertEqual(Reserve.room(most: 3 << 30, free: 1 << 30), 64 << 20)
        XCTAssertEqual(Reserve.room(most: 3 << 30, free: 100 << 20), 0)
    }

    /// A large index at the end of a file is fetched in one range request instead of serial 400 KB chunks,
    /// and reading it does not cancel the opening bytes transfer.
    @MainActor func testLargeIndexAtEndIsFetchedInOneRequestWithoutCancellingStart() async throws {
        // 1.5 MB cues/padding at the end of a Matroska file with 4 MB of body before it.
        let body = FilmIndexTests.matroska(clusters: 80, weight: 50_000, line: 2000)
        let server = try FakeServer { _ in .part(body, after: 0.02) }
        let reserve = try XCTUnwrap(Reserve(url: server.url.appending(path: "big-cues.mkv"), headers: [:], size: Int64(body.count), duration: 320, start: 0, reach: .start, room: 1 << 30))
        addTeardownBlock { reserve.close(); withExtendedLifetime(server) {} }
        let parsed = await eventually { reserve.index?.isExact == true }
        XCTAssertTrue(parsed)
        let asked = ranges(server)
        // Opening range starts at 0 and is never re-requested from 0 or cancelled mid-way.
        XCTAssertEqual(asked.filter { $0.lowerBound == 0 }.count, 1, "Opening range should only be requested once: \(asked)")
        // Reading a 1.5 MB contiguous slice through Reader.all fetches it in one range request.
        let reader = reserve.reader(for: .index)
        let from = Int64(body.count) - 1_500_000
        let before = ranges(server).count
        let slice = try await reader.all(of: from ..< Int64(body.count))
        XCTAssertEqual(slice.count, 1_500_000)
        let indexRanges = ranges(server).dropFirst(before).filter { $0.lowerBound >= from }
        XCTAssertLessThanOrEqual(indexRanges.count, 1, "Reader.all should fetch the whole index range in one request: \(indexRanges)")
    }

    /// Measured speed and round-trip delay are remembered per server host for the next film.
    @MainActor func testMeasuredLineIsRememberedForNextFilmOnSameHost() async throws {
        let film = Self.film
        let server = try FakeServer { _ in .part(film, after: 0.01) }
        let first = try XCTUnwrap(Reserve(url: server.url.appending(path: "a.mkv"), headers: [:], size: Int64(film.count), duration: 2400, start: 0, reach: .start, room: 1 << 30))
        addTeardownBlock { first.close(); withExtendedLifetime(server) {} }
        let done = await eventually { first.index != nil && first.has(0, seconds: 5) }
        XCTAssertTrue(done)
        let measuredRate = first.line.rate
        let second = try XCTUnwrap(Reserve(url: server.url.appending(path: "b.mkv"), headers: [:], size: Int64(film.count), duration: 2400, start: 0, reach: .start, room: 1 << 30))
        addTeardownBlock { second.close() }
        // The second Reserve immediately starts with the remembered line rate rather than the 4 MB/s cold default.
        if measuredRate > 6_000_000 {
            XCTAssertGreaterThan(second.line.rate, 5_000_000)
        }
    }

    /// Parallel Matroska info/tracks/cues reads use independent readers so uncached sections far from byte 0 do not cancel each other.
    @MainActor func testParallelMatroskaIndexReadsDoNotInterfere() async throws {
        // Build an MKV whose Info and Tracks sit past the opening 2 MB chunk and whose Cues sit at EOF,
        // forcing FilmIndex.read to issue concurrent uncached reads through Reserve.readIndex.
        func num(_ v: Int) -> [UInt8] { (0 ..< 4).reversed().map { UInt8(truncatingIfNeeded: v >> ($0 * 8)) } }
        func box(_ id: [UInt8], _ body: [UInt8]) -> [UInt8] {
            id + [UInt8(0x10 | body.count >> 24), UInt8(truncatingIfNeeded: body.count >> 16), UInt8(truncatingIfNeeded: body.count >> 8), UInt8(truncatingIfNeeded: body.count)] + body
        }
        let info = box([0x15, 0x49, 0xA9, 0x66], box([0x2A, 0xD7, 0xB1], num(1_000_000)) + box([0x44, 0x89], withUnsafeBytes(of: Double(40_000).bitPattern.bigEndian) { Array($0) }))
        let tracks = box([0x16, 0x54, 0xAE, 0x6B], box([0xAE], box([0xD7], [1]) + box([0x83], [1])))
        let seekHead = { (places: [([UInt8], Int)]) in
            box([0x11, 0x4D, 0x9B, 0x74], places.flatMap { box([0x4D, 0xBB], box([0x53, 0xAB], $0.0) + box([0x53, 0xAC], num($0.1))) })
        }
        let headLen = seekHead([([0x15, 0x49, 0xA9, 0x66], 0), ([0x16, 0x54, 0xAE, 0x6B], 0), ([0x1C, 0x53, 0xBB, 0x6B], 0)]).count
        let pad1 = box([0xEC], [UInt8](repeating: 0, count: 2_300_000))
        let pad2 = box([0xEC], [UInt8](repeating: 0, count: 500_000))
        let infoAt = headLen + pad1.count
        let tracksAt = infoAt + info.count + pad2.count
        let firstCluster = tracksAt + tracks.count
        var body: [UInt8] = [], cues: [UInt8] = []
        for index in 0 ..< 10 {
            let place = firstCluster + body.count, time = index * 4000
            cues += box([0xBB], box([0xB3], num(time)) + box([0xB7], box([0xF7], [1]) + box([0xF1], num(place))))
            body += box([0x1F, 0x43, 0xB6, 0x75], box([0xE7], num(time)) + box([0xEC], [UInt8](repeating: UInt8(index), count: 80_000)))
        }
        let cuesAt = firstCluster + body.count
        let head = seekHead([([0x15, 0x49, 0xA9, 0x66], infoAt), ([0x16, 0x54, 0xAE, 0x6B], tracksAt), ([0x1C, 0x53, 0xBB, 0x6B], cuesAt)])
        var segmentBody: [UInt8] = []
        segmentBody.append(contentsOf: head)
        segmentBody.append(contentsOf: pad1)
        segmentBody.append(contentsOf: info)
        segmentBody.append(contentsOf: pad2)
        segmentBody.append(contentsOf: tracks)
        segmentBody.append(contentsOf: body)
        segmentBody.append(contentsOf: box([0x1C, 0x53, 0xBB, 0x6B], cues))
        let ebml = box([0x1A, 0x45, 0xDF, 0xA3], box([0x42, 0x82], Array("matroska".utf8)))
        let segment = box([0x18, 0x53, 0x80, 0x67], segmentBody)
        let data = Data(ebml + segment)

        let server = try FakeServer { _ in .part(data, after: 0.04) }
        let reserve = try XCTUnwrap(Reserve(url: server.url.appending(path: "parallel-mkv.mkv"), headers: [:], size: Int64(data.count), duration: 40, start: 0, reach: .start, room: 1 << 30))
        addTeardownBlock { reserve.close(); withExtendedLifetime(server) {} }
        let parsed = await eventually { reserve.index?.isExact == true }
        XCTAssertTrue(parsed)
        let asked = ranges(server)
        let duplicates = Dictionary(grouping: asked, by: { $0.lowerBound }).values.filter { $0.count > 1 }
        XCTAssertTrue(duplicates.isEmpty, "Concurrent index reads should not cancel and retry each other: \(asked)")
    }
}

/// Skipping in a film that's read through its reserve, as the player really does it.
@MainActor
final class SkippingTests: XCTestCase {
    private var manager: PlaybackManager!
    /// It's gone as soon as nobody holds it.
    private var server: FakeServer?
    private final class Line: @unchecked Sendable { let lock = NSLock(); private var isDown = false, isOther = false, seconds = 0.0
        var down: Bool { get { lock.withLock { isDown } } set { lock.withLock { isDown = newValue } } }
        /// Another file is there now.
        var changed: Bool { get { lock.withLock { isOther } } set { lock.withLock { isOther = newValue } } }
        /// How long the server thinks about how something can be played.
        var wait: Double { get { lock.withLock { seconds } } set { lock.withLock { seconds = newValue } } }
    }

    @discardableResult private func play(from start: Double = 3, line: Line = Line(), startsWithIndex: Bool = false, reply: (@Sendable (FakeServer.Request, Data) -> FakeServer.Reply)? = nil) async throws -> FakeServer {
        let film = try await TestFilm.data(startsWithIndex: startsWithIndex)
        let server = try FakeServer { request in
            if request.path.hasSuffix("/PlaybackInfo") {
                let converts = (request.json["EnableDirectPlay"] as? Bool) == false
                return .late(#"{"MediaSources":[{"Id":"film","Container":"mp4","Size":\#(film.count),"RunTimeTicks":400000000,"SupportsDirectPlay":\#(!converts),"SupportsTranscoding":true,"TranscodingUrl":"/videos/film/master.m3u8","MediaStreams":[]}],"PlaySessionId":"s"}"#, seconds: line.wait)
            }
            if request.path.contains("/stream") { return line.down ? .status(503) : reply?(request, film) ?? .part(film, after: 0.02) }
            if request.path.contains("/master.m3u8") { return .status(500) }
            if request.path.hasPrefix("/Users/"), request.path.contains("Items") || request.path == "/Items/film" { return .json(#"{"Id":"film","Name":"film","Type":"Movie","RunTimeTicks":400000000}"#) }
            return .status(404)
        }
        self.server = server
        let defaults = UserDefaults(suiteName: "tests")!
        defaults.removePersistentDomain(forName: "tests")
        let preferences = Preferences(defaults: defaults)
        preferences.muted = true
        manager = PlaybackManager(preferences: preferences)
        manager.use(JellyfinClient(base: server.url, token: "t", userID: "user", version: "12.4.0"))
        var item = Item(id: "film", name: "film", type: "Movie")
        item.runTimeTicks = 400_000_000
        manager.play(item, from: start)
        // There's no window here, and without one the player leaves the picture out.
        let opens = await eventually(within: 20) { self.manager.openedID == "film" }
        XCTAssertTrue(opens)
        manager.player?.prepareWithoutView()
        let plays = await eventually(within: 20) { self.manager.position > start + 0.3 }
        XCTAssertTrue(plays, manager.error ?? "")
        return server
    }

    override func tearDown() async throws {
        manager?.stop()
        manager = nil
        server = nil
    }

    private var shown: Double { manager.player?.currentPosition.seconds ?? -1 }

    private func pause() async throws {
        manager.pause()
        let rests = await eventually { self.manager.player?.state == .paused }
        XCTAssertTrue(rests)
    }

    /// The film is only read in parts, and every skip lands where the number of presses says, however fast they come.
    func testPressesAddUp() async throws {
        let server = try await play()
        XCTAssertNotNil(manager.reserve)
        XCTAssertTrue(server.requests.filter { $0.path.contains("/stream") }.allSatisfy { $0.range != nil })
        // So that nothing but a skip moves it.
        try await pause()
        let before = manager.position
        for _ in 0 ..< 3 { manager.skip(10) }
        // It's shown at once, and the picture follows.
        XCTAssertEqual(manager.position, before + 30, accuracy: 2.2)
        let lands = await eventually { abs(self.shown - before - 30) < 2.6 && self.manager.player?.state == .paused }
        XCTAssertTrue(lands, "\(shown) after \(before)")
        manager.skip(-10)
        try await Task.sleep(for: .milliseconds(120))
        manager.skip(-10)
        manager.skip(10)
        XCTAssertEqual(manager.position, before + 20, accuracy: 2.8)
        let isBack = await eventually { abs(self.shown - before - 20) < 3.2 && self.manager.player?.state == .paused }
        XCTAssertTrue(isBack, "\(shown) after \(before)")
        XCTAssertNil(manager.error)
    }

    /// The place that was skipped to stays where it is once the picture is there, and goes on from there.
    func testThePlaceOnlyMovesOn() async throws {
        try await play()
        manager.skip(20)
        let first = manager.position, began = Reserve.now, end = Date().addingTimeInterval(20)
        var last = first
        while last < first + 1.5, Date() < end {
            let now = manager.position
            XCTAssertGreaterThan(now, last - 0.3, "It jumped back")
            XCTAssertLessThan(now, first + 1.5 + Reserve.now - began)
            last = now
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertGreaterThanOrEqual(last, first + 1.5, "It stayed there")
    }

    func testSkippingGoesOnWithoutTheServer() async throws {
        let line = Line()
        try await play(line: line)
        let reserve = try XCTUnwrap(manager.reserve)
        try await pause()
        manager.skip(10)
        XCTAssertEqual(reserve.outlook.presses.map(\.step), [10])
        let place = manager.position, isThere = await eventually { reserve.has(place + 10, seconds: 2) }
        XCTAssertTrue(isThere)
        line.down = true
        manager.skip(10)
        // Without what's there already it would wait for the server for longer than that.
        let lands = await eventually(within: 20) { self.shown > place + 8 && self.manager.player?.state == .paused }
        XCTAssertTrue(lands)
    }

    /// The downloads give way until there's plenty, which is what's kept of the film and not only what the player has of it.
    func testWhatIsKeptCounts() async throws {
        try await play()
        let reserve = try XCTUnwrap(manager.reserve)
        try await pause()
        let isFull = await eventually { reserve.index?.isExact == true && self.manager.stored > 25 }
        XCTAssertTrue(isFull, "\(manager.stored)")
        XCTAssertGreaterThan(reserve.span, 25)
        XCTAssertEqual(manager.mostStored, reserve.span)
    }

    /// Without an index nobody knows which part of the film the kept ones are, so the film ran dry while there seemed to be plenty.
    func testWhatIsOnlyGuessedDoesNotCount() async throws {
        try await play(from: 0, reply: { request, film in
            var film = film
            if let marks = film.range(of: Data("stss".utf8)) { film.replaceSubrange(marks, with: Data("free".utf8)) }
            return .part(film, after: 0.02)
        })
        let reserve = try XCTUnwrap(manager.reserve)
        try await pause()
        let isFull = await eventually {
            reserve.index != nil && reserve.end(from: self.manager.position) - self.manager.position > 25
                && self.manager.player?.currentBufferStatus.bufferedEnd != nil
        }
        XCTAssertTrue(isFull, "\(reserve.end(from: manager.position))")
        XCTAssertEqual(reserve.index?.isExact, false)
        // The player can read past its target in one chunk. Only the end it reports is trustworthy.
        let ownEnd = try XCTUnwrap(manager.player?.currentBufferStatus.bufferedEnd).seconds
        XCTAssertEqual(manager.bufferedEnd, max(manager.position, ownEnd), accuracy: 0.001)
        XCTAssertLessThan(manager.bufferedEnd, reserve.end(from: manager.position))
        XCTAssertLessThanOrEqual(manager.mostStored, 12)
        manager.seek(to: 24)
        let rests = await eventually { self.shown > 23 && self.manager.isPaused }
        XCTAssertTrue(rests)
        manager.seek(to: 1)
        XCTAssertLessThan(manager.bufferedEnd, 16, "The old buffer was for the end of the film")
        XCTAssertTrue(manager.needsConnection)
        let gaveBack = await eventually(within: 6) { !self.manager.needsConnection && self.shown < 2 && self.manager.isPaused }
        XCTAssertTrue(gaveBack)
    }

    /// An odd server, or one behind something that is, still plays the film the way it did before.
    func testAServerThatKnowsNoParts() async throws {
        let server = try await play(startsWithIndex: true, reply: { .whole($1) })
        XCTAssertNil(manager.reserve)
        XCTAssertNil(manager.error)
        XCTAssertFalse(server.requests(to: "/Items/film/PlaybackInfo").contains { ($0.json["EnableDirectPlay"] as? Bool) == false }, "It didn't have to be converted")
    }

    /// Choosing another quality or sound opens the film again, and whoever skips meanwhile ends up where they wanted to.
    func testASkipWhileItReopens() async throws {
        let line = Line(), server = try await play(line: line), asked = server.requests(to: "/Items/film/PlaybackInfo").count
        line.wait = 1
        manager.reload()
        let waits = await eventually { server.requests(to: "/Items/film/PlaybackInfo").count > asked }
        XCTAssertTrue(waits)
        let from = manager.position, old = manager.player?.generation
        manager.skip(20)
        XCTAssertEqual(manager.position, from + 20, accuracy: 1)
        let reopens = await eventually { self.manager.player?.generation != old }
        XCTAssertTrue(reopens)
        XCTAssertGreaterThan(manager.position, from + 15)
        let lands = await eventually(within: 20) { self.shown > from + 16 && self.shown < from + 30 && self.manager.player?.state == .playing }
        XCTAssertTrue(lands, "\(shown) after \(from)")
    }

    /// Somebody who pauses while it opens again, or leaves the app, doesn't want it to start by itself.
    func testAPauseWhileItReopens() async throws {
        let line = Line(), server = try await play(line: line), asked = server.requests(to: "/Items/film/PlaybackInfo").count
        line.wait = 1
        manager.reload()
        let waits = await eventually { server.requests(to: "/Items/film/PlaybackInfo").count > asked }
        XCTAssertTrue(waits)
        let old = manager.player?.generation
        manager.pause()
        let reopens = await eventually(within: 20) { self.manager.player?.generation != old && self.manager.player?.state == .paused }
        XCTAssertTrue(reopens)
        XCTAssertTrue(manager.isPaused)
        XCTAssertFalse(manager.isPreparing)
        manager.resume()
        let plays = await eventually { self.manager.player?.state == .playing }
        XCTAssertTrue(plays)
    }

    /// Until something else is open, the keys have nothing to skip in, and what was on before is remembered where it was left.
    func testASkipWhileSomethingElseIsLookedUp() async throws {
        let server = try await play(), before = manager.position
        var next = Item(id: "next", name: "next", type: "Episode")
        next.seriesId = "series"
        next.runTimeTicks = 400_000_000
        manager.play(next)
        manager.skip(30)
        manager.seek(to: 35)
        let stops = await eventually { !server.requests(to: "/Sessions/Playing/Stopped").isEmpty }
        XCTAssertTrue(stops)
        let left = try XCTUnwrap(server.requests(to: "/Sessions/Playing/Stopped").first?.json)
        XCTAssertEqual(left["ItemId"] as? String, "film")
        XCTAssertEqual(Double(try XCTUnwrap(left["PositionTicks"] as? Int)) / 1e7, before, accuracy: 3)
    }

    /// A film that has to be opened again because its file is another one now only plays on if it was playing.
    func testAPausedFilmStaysPaused() async throws {
        let line = Line()
        try await play(line: line) { request, film in
            if line.changed { return .part(film, stamp: "Fri, 25 Dec 2026 10:00:00 GMT") }
            // Everything is there but what's shown after about 25 seconds.
            let from = request.span?.lowerBound ?? 0, index = (film.range(of: Data("moov".utf8), options: .backwards)?.lowerBound ?? film.count) - 4, end = film.count * 6 / 10
            return from >= index ? .part(film) : from >= end ? .status(503) : .part(film, only: end - from)
        }
        try await pause()
        XCTAssertNotNil(manager.reserve)
        line.changed = true
        manager.seek(to: 35)
        let isAlone = await eventually(within: 20) { self.manager.reserve == nil && !self.manager.isPreparing && self.shown > 33 }
        XCTAssertTrue(isAlone, "\(shown)")
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertTrue(manager.isPaused)
        XCTAssertEqual(shown, 35, accuracy: 1.5)
        XCTAssertNil(manager.error)
    }

    /// Letting go of the line lands on the picture that was shown there, and what the hand slowed down for was fetched already.
    func testAHandOnTheLine() async throws {
        try await play()
        let reserve = try XCTUnwrap(manager.reserve)
        for step in 0 ... 20 { manager.look(at: 5 + Double(step), grain: 0.1); try await Task.sleep(for: .milliseconds(8)) }
        let expects = await eventually { reserve.outlook.glances.first.map { abs($0.time - 25) < 0.5 } == true }
        XCTAssertTrue(expects)
        let isThere = await eventually { reserve.has(25) }
        XCTAssertTrue(isThere)
        manager.look(at: nil)
        XCTAssertEqual(reserve.outlook.glances, [])
        let asked = Reserve.now
        manager.seek(to: 25.05, slack: Glide.slack(0.1))
        XCTAssertEqual(manager.position, 25, accuracy: 0.2)
        // It plays on, and can't get any further than that.
        let lands = await eventually { self.shown > 25 && self.shown < 27 + Reserve.now - asked }
        XCTAssertTrue(lands)
        // What's meant exactly goes there exactly.
        manager.seek(to: 12.5)
        XCTAssertEqual(manager.position, 12.5)
    }
}
