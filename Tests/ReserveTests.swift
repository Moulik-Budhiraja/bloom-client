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
    private static func number(_ value: Int, _ long: Int = 4) -> [UInt8] { (0 ..< long).reversed().map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) } }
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
    static func matroska(begin: Int = 0, clusters: Int = 10, weight: Int = 20_000, line: Int? = nil) -> Data {
        let info = part([0x15, 0x49, 0xA9, 0x66], part([0x2A, 0xD7, 0xB1], number(1_000_000)) + part([0x44, 0x89], [UInt8](withUnsafeBytes(of: Double(clusters * 4000).bitPattern.bigEndian) { Array($0) })))
        func track(_ index: Int, _ kind: Int) -> [UInt8] { part([0xAE], part([0xD7], [UInt8(index)]) + part([0x83], [UInt8(kind)])) }
        let tracks = part([0x16, 0x54, 0xAE, 0x6B], track(1, 17) + track(2, 1))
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
        var random = SystemRandomNumberGenerator()
        let index = try XCTUnwrap(film.pins.last)
        for _ in 0 ..< 300 {
            var broken = data
            for _ in 0 ..< 6 { broken[Int.random(in: Int(index.lowerBound) ..< Int(index.upperBound), using: &random)] = UInt8.random(in: 0 ... 255, using: &random) }
            let film = try await read(broken)
            XCTAssertEqual(film.offsets, film.offsets.sorted())
            XCTAssertTrue(film.offsets.allSatisfy { $0 >= 0 && $0 < Int64(broken.count) })
        }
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

    /// Forward and back again ends up on a multiple of what both steps have in common.
    func testCombinationsAreExpected() {
        let places = Set(mind([30]).landings(at: 100.1).map(\.offset))
        XCTAssertTrue(places.isSuperset(of: [30, 60, 90, -10, 20, 10, 50]), "\(places)")
        XCTAssertTrue(places.allSatisfy { $0.truncatingRemainder(dividingBy: 10) == 0 && $0 != 0 })
    }

    func testNothingBeforeTheStart() {
        let places = mind(at: 4, [-10]).landings(at: 100.1)
        XCTAssertTrue(places.allSatisfy { 4 + $0.offset >= 0 })
        // One more step back ends at the very start.
        XCTAssertEqual(places.first?.offset, -4)
        XCTAssertTrue(mind(at: 4, [-10]).wishes(in: film, at: 100.1).contains { $0.reason == .landing && $0.range.lowerBound == 0 })
        XCTAssertTrue(mind(at: 0, [-10]).landings(at: 100.1).allSatisfy { $0.offset > 0 })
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
        mind.readsText = true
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

    func testAHandOnTheLineGoesBeforeSkips() {
        var mind = mind([30])
        mind.glances = [.init(time: 5000, around: 4, slack: 3)]
        let list = mind.wishes(in: film, at: 100.1)
        XCTAssertEqual(list[1].reason, .glance)
        XCTAssertEqual(list[1].range.lowerBound, film.start(of: 5000))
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

    private func start(_ mood: Mood, at start: Double = 0, reach: Foresight.Reach = .all, room: Int64 = 1 << 30, lanes: Int = 3, patience: Double = 12, size: Int? = nil) throws -> (Reserve, FakeServer) {
        let server = try FakeServer { _ in mood.next() }
        let reserve = try XCTUnwrap(Reserve(url: server.url.appending(path: "film.mkv"), headers: ["Authorization": "x"], size: Int64(size ?? Self.film.count), duration: 2400, start: start, reach: reach, room: room, lanes: lanes, patience: patience))
        // The server is gone as soon as nobody holds on to it.
        addTeardownBlock { reserve.close(); withExtendedLifetime(server) {} }
        return (reserve, server)
    }

    /// Reads a stretch as the player does, on a thread of its own.
    private func read(_ reader: Reserve.Reader, _ range: Range<Int>) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global().async {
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
        server.requests.compactMap { $0.range?.dropFirst(6).split(separator: "-").compactMap { Int($0) } }.filter { $0.count == 2 }.map { $0[0] ..< $0[1] + 1 }
    }

    @MainActor func testItGivesBackTheSameBytes() async throws {
        let film = Self.film
        // Every third answer breaks off half way, and every fifth isn't one.
        let (reserve, server) = try start(Mood { $0 % 5 == 4 ? .status(503) : .part(film, only: $0 % 3 == 0 ? 30_000 : nil) }, at: 1000)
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
        XCTAssertFalse(reserve.has(1800))
        reserve.go(to: 1200, step: 200)
        let places = [1200.0, 1400, 1600, 1800, 1160, 1360]
        let isThere = await eventually { places.allSatisfy { reserve.has($0, seconds: 1) } }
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

    /// What the player still reads from before doesn't hold up the place that somebody went to.
    @MainActor func testWhatIsLeftBehindWaits() async throws {
        let film = Self.film, (reserve, server) = try start(Mood { _ in .part(film, after: 0.1) }, at: 1000, lanes: 1)
        let opens = await eventually { reserve.index?.isExact == true && reserve.has(1000, seconds: 20) }
        XCTAssertTrue(opens)
        let index = try XCTUnwrap(reserve.index), reader = reserve.reader(for: .film), far = Int(index.start(of: 2000))
        let old = Task { [self] in await trouble { _ = try await read(reader, far ..< far + 2_000_000) } }
        let isAsked = await eventually { self.ranges(server).contains { $0.contains(far) } }
        XCTAssertTrue(isAsked)
        let before = ranges(server).count
        reserve.go(to: 300, step: -10)
        let isThere = await eventually { reserve.has(300) }
        XCTAssertTrue(isThere)
        let asked = ranges(server).dropFirst(before), turn = try XCTUnwrap(asked.firstIndex { $0.contains(Int(index.start(of: 300))) }) - before
        XCTAssertLessThanOrEqual(turn, 1, "\(asked)")
        reader.cancel()
        _ = await old.value
    }

    /// Pictures for the timeline don't wait until the next minutes of the film are here.
    @MainActor func testPicturesGoBeforeWhatIsFarAhead() async throws {
        let film = Self.film, (reserve, server) = try start(Mood { _ in .part(film, after: 0.1) }, at: 1000, lanes: 1)
        let opens = await eventually { reserve.index?.isExact == true && reserve.has(1000, seconds: 4) }
        XCTAssertTrue(opens)
        for (place, isLooking) in [(2100.0, false), (2200, true)] {
            // The hand moves too fast to tell where it's going.
            reserve.look(at: isLooking ? [] : nil)
            let from = Int(try XCTUnwrap(reserve.index).start(of: place)), before = ranges(server).count
            _ = try await read(reserve.reader(for: .picture), from ..< from + 30_000)
            let turn = try XCTUnwrap(ranges(server).firstIndex { $0.contains(from) }) - before
            XCTAssertLessThanOrEqual(turn, isLooking ? 1 : 8, "at \(place)")
        }
    }

    /// What's most likely comes first on a slow line.
    @MainActor func testTheOrderOnTheLine() async throws {
        let film = Self.film, (reserve, server) = try start(Mood { _ in .part(film, after: 0.05) }, at: 1000, lanes: 1)
        let knows = await eventually { reserve.index != nil }
        XCTAssertTrue(knows)
        let index = try XCTUnwrap(reserve.index), before = server.requests.count
        reserve.look(at: [.init(time: 2000, around: 0)])
        reserve.go(to: 300, step: 600)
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
        let (whole, _) = try start(Mood { _ in .file(film.prefix(100_000), breaksAt: nil) }, size: 100_000)
        _ = await trouble { _ = try await read(whole.reader(for: .film), 0 ..< 100) }
        let (refused, _) = try start(Mood { _ in .status(404) })
        let answer = await trouble { _ = try await read(refused.reader(for: .film), 0 ..< 100) }
        XCTAssertEqual(answer, .refused(404))
    }

    @MainActor func testAServerThatIsAway() async throws {
        let film = Self.film, mood = Mood { _ in .part(film) }, (reserve, _) = try start(mood, reach: .start, patience: 1.5)
        let reader = reserve.reader(for: .film)
        _ = try await read(reader, 0 ..< 50_000)
        // Back in time.
        mood.set { $0 <= 2 ? .status(503) : .part(film) }
        _ = try await read(reader, 8_000_000 ..< 8_050_000)
        XCTAssertFalse(reserve.isCutOff)
        mood.set { _ in .status(503) }
        let began = Date(), gone = await trouble { _ = try await read(reader, 12_000_000 ..< 12_050_000) }
        XCTAssertEqual(gone, .gone)
        XCTAssertEqual(Date().timeIntervalSince(began), 2.5, accuracy: 1.5)
        XCTAssertTrue(reserve.isCutOff)
        XCTAssertFalse(reserve.isBroken)
        // The player asks once more to make sure that it's the end, and shouldn't wait for that all over again.
        let asked = Date(), again = await trouble { _ = try await read(reader, 12_000_000 ..< 12_050_000) }
        XCTAssertEqual(again, .gone)
        XCTAssertLessThan(Date().timeIntervalSince(asked), 1)
        // Back too late, but it's still the same film.
        mood.set { _ in .part(film) }
        try await Task.sleep(for: .seconds(1.6))
        let data = try await read(reader, 12_000_000 ..< 12_050_000)
        XCTAssertTrue(data == film.subdata(in: 12_000_000 ..< 12_050_000))
        XCTAssertFalse(reserve.isCutOff)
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
            let from = request.range?.dropFirst(6).split(separator: "-").first.flatMap { Int($0) } ?? 0
            return from > film.count - 100_000 ? isAway.next() : .part(film)
        }
        let reserve = try XCTUnwrap(Reserve(url: server.url.appending(path: "film.mkv"), headers: [:], size: Int64(film.count), duration: 2400, start: 0, reach: .start, room: 1 << 30, patience: 1))
        addTeardownBlock { reserve.close(); withExtendedLifetime(server) {} }
        let guesses = await eventually { reserve.index != nil }
        XCTAssertTrue(guesses)
        XCTAssertEqual(reserve.index?.isExact, false)
        isAway.set { _ in .part(film) }
        let knows = await eventually { reserve.index?.isExact == true }
        XCTAssertTrue(knows)
    }

    @MainActor func testWaitsEndAtOnce() async throws {
        let film = Self.film, mood = Mood { _ in .part(film) }
        func asked(_ server: FakeServer) -> Int { ranges(server).filter { $0.contains(12_000_000) }.count }
        func wait(_ server: FakeServer, _ reader: Reserve.Reader, _ end: () -> Void) async -> (Reserve.Trouble?, Double) {
            let before = asked(server), waiting = Task { [self] in await trouble { _ = try await read(reader, 12_000_000 ..< 12_000_100) } }
            let waits = await eventually { asked(server) > before }
            XCTAssertTrue(waits)
            let began = Date()
            end()
            return (await waiting.value, Date().timeIntervalSince(began))
        }
        let (reserve, server) = try start(mood, reach: .start)
        let knows = await eventually { reserve.index != nil }
        XCTAssertTrue(knows)
        mood.set { _ in .status(503) }
        let reader = reserve.reader(for: .film)
        // On its way somewhere else, so nobody needs this any more. It isn't tried again until it reads another place.
        let left = await wait(server, reader) { reserve.go(to: 300); reader.abandon(before: Reserve.now) }
        XCTAssertEqual(left.0, .abandoned)
        XCTAssertLessThan(left.1, 3)
        let again = await trouble { _ = try await read(reader, 12_000_000 ..< 12_000_100) }
        XCTAssertEqual(again, .abandoned)
        let index = try await read(reader, 0 ..< 100)
        XCTAssertTrue(index == film.subdata(in: 0 ..< 100))
        // One read after another belongs together, so whoever goes on with what began before that is meant too.
        mood.set { _ in .part(film) }
        let other = reserve.reader(for: .film)
        _ = try await read(other, 8_000_000 ..< 8_000_100)
        let moment = Reserve.now
        mood.set { _ in .status(503) }
        let before = server.requests.count, goingOn = Task { [self] in await trouble { _ = try await read(other, 8_000_100 ..< 20_000_000) } }
        let waits = await eventually { server.requests.count > before }
        XCTAssertTrue(waits)
        other.abandon(before: moment)
        let passed = await goingOn.value
        XCTAssertEqual(passed, .abandoned)
        // Whoever began to wait after that isn't.
        let later = await wait(server, reader) { reader.abandon(before: Reserve.now - 5); reader.cancel() }
        XCTAssertEqual(later.0, .closed)
        XCTAssertLessThan(later.1, 3)
        let closed = await wait(server, reserve.reader(for: .film)) { reserve.close() }
        XCTAssertEqual(closed.0, .closed)
        XCTAssertLessThan(closed.1, 3)
    }

    /// From home to somewhere else, the film goes on from the other address.
    @MainActor func testItMovesToAnotherAddress() async throws {
        let film = Self.film, (reserve, _) = try start(Mood { $0 < 3 ? .part(film) : .late("", seconds: 60) }, reach: .start)
        let other = try FakeServer { $0.authorization == "y" ? .part(film) : .status(401) }, reader = reserve.reader(for: .film)
        let waiting = Task { [self] in try await read(reader, 12_000_000 ..< 12_050_000) }
        try await Task.sleep(for: .milliseconds(200))
        reserve.move(to: other.url.appending(path: "film.mkv"), headers: ["Authorization": "y"])
        let data = try await waiting.value
        XCTAssertTrue(data == film.subdata(in: 12_000_000 ..< 12_050_000))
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

    func testRoom() {
        XCTAssertEqual(Reserve.room(most: 3 << 30, free: 100 << 30), 3 << 30)
        XCTAssertEqual(Reserve.room(most: 3 << 30, free: 13 << 30), 1 << 30)
        XCTAssertEqual(Reserve.room(most: 3 << 30, free: 1 << 30), 64 << 20)
        XCTAssertEqual(Reserve.room(most: 3 << 30, free: 100 << 20), 0)
    }
}

/// Skipping in a film that's read through its reserve, as the player really does it.
@MainActor
final class SkippingTests: XCTestCase {
    private var manager: PlaybackManager!
    private final class Line: @unchecked Sendable { let lock = NSLock(); private var isDown = false; var down: Bool { get { lock.withLock { isDown } } set { lock.withLock { isDown = newValue } } } }

    private func play(from start: Double = 3, line: Line = Line(), reply: (@Sendable (Data) -> FakeServer.Reply)? = nil) async throws -> FakeServer {
        let film = try await TestFilm.data()
        let server = try FakeServer { request in
            if request.path.hasSuffix("/PlaybackInfo") {
                let converts = (request.json["EnableDirectPlay"] as? Bool) == false
                return .json(#"{"MediaSources":[{"Id":"film","Container":"mp4","Size":\#(film.count),"RunTimeTicks":400000000,"SupportsDirectPlay":\#(!converts),"SupportsTranscoding":true,"TranscodingUrl":"/videos/film/master.m3u8","MediaStreams":[]}],"PlaySessionId":"s"}"#)
            }
            if request.path.contains("/stream") { return line.down ? .status(503) : reply?(film) ?? .part(film, after: 0.02) }
            if request.path.contains("/master.m3u8") { return .status(500) }
            if request.path.hasPrefix("/Users/"), request.path.contains("Items") || request.path == "/Items/film" { return .json(#"{"Id":"film","Name":"film","Type":"Movie","RunTimeTicks":400000000}"#) }
            return .status(404)
        }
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
    }

    private var shown: Double { manager.player?.currentPosition.seconds ?? -1 }

    /// The film is only read in parts, and every skip lands where the number of presses says, however fast they come.
    func testPressesAddUp() async throws {
        let server = try await play()
        XCTAssertNotNil(manager.reserve)
        XCTAssertTrue(server.requests.filter { $0.path.contains("/stream") }.allSatisfy { $0.range != nil })
        let before = manager.position
        for _ in 0 ..< 3 { manager.skip(10) }
        // It's shown at once, and the picture follows.
        XCTAssertEqual(manager.position, before + 30, accuracy: 2.2)
        let lands = await eventually { abs(self.shown - before - 30) < 2.6 && self.manager.player?.state == .playing }
        XCTAssertTrue(lands, "\(shown) after \(before)")
        manager.skip(-10)
        try await Task.sleep(for: .milliseconds(120))
        manager.skip(-10)
        manager.skip(10)
        XCTAssertEqual(manager.position, before + 20, accuracy: 2.8)
        let isBack = await eventually { abs(self.shown - before - 20) < 3.2 && self.manager.player?.state == .playing }
        XCTAssertTrue(isBack, "\(shown) after \(before)")
        XCTAssertNil(manager.error)
    }

    /// The place that was skipped to stays where it is once the picture is there, and goes on from there.
    func testThePlaceOnlyMovesOn() async throws {
        _ = try await play()
        manager.skip(20)
        var last = manager.position
        for _ in 0 ..< 60 {
            let now = manager.position
            XCTAssertGreaterThan(now, last - 0.3, "It jumped back")
            XCTAssertLessThan(now, last + 1.5)
            last = now
            try await Task.sleep(for: .milliseconds(25))
        }
    }

    func testSkippingGoesOnWithoutTheServer() async throws {
        let line = Line(), _ = try await play(line: line), reserve = try XCTUnwrap(manager.reserve)
        manager.skip(10)
        XCTAssertEqual(reserve.outlook.presses.map(\.step), [10])
        let place = manager.position, isThere = await eventually { reserve.has(place + 10, seconds: 2) }
        XCTAssertTrue(isThere)
        line.down = true
        manager.skip(10)
        let lands = await eventually(within: 3) { self.shown > place + 8 && self.manager.player?.state == .playing }
        XCTAssertTrue(lands)
    }

    /// An odd server, or one behind something that is, still plays the film the way it did before.
    func testAServerThatKnowsNoParts() async throws {
        let server = try await play(reply: { .data($0) })
        XCTAssertNil(manager.reserve)
        XCTAssertNil(manager.error)
        XCTAssertFalse(server.requests(to: "/Items/film/PlaybackInfo").contains { ($0.json["EnableDirectPlay"] as? Bool) == false }, "It didn't have to be converted")
    }

    /// Letting go of the line lands on the picture that was shown there, and what the hand slowed down for was fetched already.
    func testAHandOnTheLine() async throws {
        _ = try await play()
        let reserve = try XCTUnwrap(manager.reserve)
        for step in 0 ... 20 { manager.look(at: 5 + Double(step), grain: 0.1); try await Task.sleep(for: .milliseconds(8)) }
        let expects = await eventually { reserve.outlook.glances.first.map { abs($0.time - 25) < 0.5 } == true }
        XCTAssertTrue(expects)
        let isThere = await eventually { reserve.has(25) }
        XCTAssertTrue(isThere)
        manager.look(at: nil)
        XCTAssertEqual(reserve.outlook.glances, [])
        manager.seek(to: 25.05, slack: Glide.slack(0.1))
        XCTAssertEqual(manager.position, 25, accuracy: 0.2)
        let lands = await eventually { self.shown > 25 && self.shown < 27 }
        XCTAssertTrue(lands)
        // What's meant exactly goes there exactly.
        manager.seek(to: 12.5)
        XCTAssertEqual(manager.position, 12.5)
    }
}
