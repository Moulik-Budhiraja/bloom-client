import CoreImage
import MPVUI
import XCTest
@testable import Bloom

/// Which sound and subtitles a film starts with.
@MainActor
final class TrackTests: XCTestCase {
    private var manager: PlaybackManager!

    /// "movie-2-3-1-2" has two sound tracks and three of subtitles, and the server's standard is the first and the second of those. Nought is none.
    /// The server lists subtitles in a file of their own before all that, and says there's one sound track more in a film named "long". It takes a moment to answer
    /// for one named "slow" or "apart", and only says how large "kept" is, which is then read through a reserve. At a lower quality it converts them, to a picture and one sound track.
    private func server() throws -> FakeServer {
        let picture = CIContext().jpegRepresentation(of: CIImage(color: .gray).cropped(to: CGRect(x: 0, y: 0, width: 64, height: 36)), colorSpace: CGColorSpaceCreateDeviceRGB())
        return try FakeServer { request in
            let words = request.path.split(separator: "/").map(String.init)
            if request.path.contains("/Subtitles/") { return .data(Data("1\n00:00:00,000 --> 00:01:00,000\nIn a file of its own\n".utf8)) }
            guard let id = words.first(where: { $0.contains("-") }) else { return request.path == "/GetUtcTime" ? .status(500) : .json("{}") }
            let numbers = id.split(separator: "-").compactMap { Int($0) }, sounds = numbers[0], texts = numbers[1]
            if request.path.hasSuffix("/converted.mkv") { return .file(matroska(sounds: 1, texts: 1, seconds: 30, picture: picture), breaksAt: nil) }
            if request.path.hasSuffix("/PlaybackInfo") {
                let listed = sounds + (id.hasPrefix("long") ? 1 : 0)
                let streams = [#"{"Index":0,"Type":"Subtitle","Codec":"srt","IsExternal":true,"DeliveryMethod":"External"}"#]
                    + (1 ... listed).map { #"{"Index":\#($0),"Type":"Audio","Codec":"pcm_s16le","Language":"a\#($0)"}"# }
                    + (1 ... texts).map { #"{"Index":\#(listed + $0),"Type":"Subtitle","Codec":"subrip","Language":"s\#($0)","IsExternal":false}"# }
                let subtitle = id.contains("apart") ? 0 : numbers[3] == 0 ? -1 : listed + numbers[3]
                let isConverted = (request.json["MaxStreamingBitrate"] as? Int ?? 0) < 1_000_000_000
                let size = id.hasPrefix("kept") ? #""Size":\#(matroska(sounds: sounds, texts: texts, seconds: 30, picture: nil).count),"# : ""
                let answer = #"{"MediaSources":[{"Id":"\#(id)","Container":"mkv",\#(size)"RunTimeTicks":300000000,"SupportsDirectPlay":\#(!isConverted),"TranscodingUrl":"/videos/\#(id)/converted.mkv","DefaultAudioStreamIndex":\#(numbers[2]),"DefaultSubtitleStreamIndex":\#(subtitle),"MediaStreams":[\#(streams.joined(separator: ","))]}],"PlaySessionId":"s"}"#
                return id.hasPrefix("slow") || id.contains("apart") ? .late(answer, seconds: 0.5) : .json(answer)
            }
            if request.path.contains("/stream") {
                let film = matroska(sounds: sounds, texts: texts, seconds: 30, picture: nil)
                return id.hasPrefix("kept") ? .part(film) : .file(film, breaksAt: nil)
            }
            return words.contains("Items") && words.count <= 4 ? .json(#"{"Id":"\#(id)","Name":"\#(id)","Type":"Movie","RunTimeTicks":300000000}"#) : .status(404)
        }
    }

    private func start(_ server: FakeServer) {
        let defaults = UserDefaults(suiteName: "tests")!
        defaults.removePersistentDomain(forName: "tests")
        let preferences = Preferences(defaults: defaults)
        preferences.muted = true
        manager = PlaybackManager(preferences: preferences)
        manager.use(JellyfinClient(base: server.url, token: "t", userID: "user", version: "12.4.0"))
    }

    override func tearDown() async throws {
        manager?.stop()
        manager = nil
    }

    private func item(_ id: String) -> Item {
        var item = Item(id: id, name: id, type: "Movie")
        item.runTimeTicks = 300_000_000
        return item
    }

    private var sound: Int? { manager.player?.audioTracks.first(where: \.isSelected)?.mpvID }
    private var text: MPVMediaTrack? { manager.player?.subtitleTracks.first(where: \.isSelected) }

    /// Every track that was on for even a moment. Subtitles in a file of their own count as nought.
    private func watch(_ id: String, _ action: () -> Void) async -> (sounds: Set<Int>, texts: Set<Int>) {
        var sounds: Set<Int> = [], texts: Set<Int> = []
        let watching = Task {
            while !Task.isCancelled {
                if manager.openedID == id {
                    if let sound { sounds.insert(sound) }
                    if let text { texts.insert(text.isExternal ? 0 : text.mpvID) }
                }
                try? await Task.sleep(for: .milliseconds(1))
            }
        }
        action()
        let plays = await eventually(within: 30) { self.manager.openedID == id && self.manager.position > 1 }
        XCTAssertTrue(plays, "\(id) doesn't play")
        watching.cancel()
        await watching.value
        return (sounds, texts)
    }

    /// One that's switched on later has the player read again from before the place.
    func testAFilmOpensWithTheTracksThatAreWanted() async throws {
        let server = try server()
        start(server)
        for (id, sounds, texts) in [("movie-3-4-2-3", [2], [3]), ("movie-2-4-1-0", [1], []), ("movie-3-3-3-1", [3], [1]), ("kept-3-4-2-3", [2], [3])] as [(String, Set<Int>, Set<Int>)] {
            let seen = await watch(id) { manager.play(item(id)) }
            XCTAssertEqual(seen.sounds, sounds, id)
            XCTAssertEqual(seen.texts, texts, id)
            XCTAssertEqual(manager.reserve != nil, id.hasPrefix("kept"), id)
        }
    }

    func testAFilmThatIsReadyHasThemAlready() async throws {
        let server = try server()
        start(server)
        manager.getReady(for: item("movie-3-4-2-3"), opens: true)
        let opened = await eventually(within: 30) { server.requests.contains { $0.path.contains("/stream") } }
        XCTAssertTrue(opened)
        try await Task.sleep(for: .seconds(1))
        let seen = await watch("movie-3-4-2-3") { manager.play(item("movie-3-4-2-3")) }
        XCTAssertEqual(seen.sounds, [2])
        XCTAssertEqual(seen.texts, [3])
        XCTAssertEqual(server.requests.filter { $0.path.contains("/stream") }.count, 1)
    }

    /// The next one goes on in the same languages, and may have them in other places.
    func testTheNextFilmOpensWithTheSameLanguages() async throws {
        let server = try server()
        start(server)
        manager.play([item("movie-2-2-1-0"), item("movie-3-4-1-0")])
        let plays = await eventually(within: 30) { self.manager.position > 0.5 && self.sound == 1 }
        XCTAssertTrue(plays)
        manager.selectAudio(2)
        manager.selectSubtitle(3)
        let switched = await eventually(within: 30) { self.sound == 2 && self.text?.mpvID == 1 }
        XCTAssertTrue(switched)
        let seen = await watch("movie-3-4-1-0") { manager.next() }
        XCTAssertEqual(seen.sounds, [2])
        XCTAssertEqual(seen.texts, [1])
    }

    func testSubtitlesInAFileOfTheirOwnAreStillAdded() async throws {
        let server = try server()
        start(server)
        let seen = await watch("apart-2-3-2-0") { manager.play(item("apart-2-3-2-0")) }
        XCTAssertEqual(seen.sounds, [2])
        let added = await eventually(within: 30) { self.text?.isExternal == true }
        XCTAssertTrue(added)
        XCTAssertTrue(seen.texts.isSubset(of: [0]))
    }

    /// The one before says that it has paused while the server is still being asked about this one, and its tracks aren't this one's.
    func testSubtitlesInAFileOfTheirOwnAreAddedAfterNext() async throws {
        let server = try server()
        start(server)
        manager.play([item("movie-2-2-1-0"), item("apart-2-3-2-0")])
        let plays = await eventually(within: 30) { self.manager.position > 0.5 }
        XCTAssertTrue(plays)
        let seen = await watch("apart-2-3-2-0") { manager.next() }
        XCTAssertEqual(seen.sounds, [2])
        let added = await eventually(within: 30) { self.text?.isExternal == true }
        XCTAssertTrue(added)
    }

    /// The menu says that there's no second one.
    func testASecondSubtitleStaysWithItsFilm() async throws {
        let server = try server()
        start(server)
        manager.play([item("movie-1-3-1-1"), item("slow-1-3-1-1")])
        let plays = await eventually(within: 30) { self.manager.position > 0.5 && self.text?.mpvID == 1 }
        XCTAssertTrue(plays)
        manager.selectSecondSubtitle(3)
        let both = await eventually(within: 30) { self.manager.player?.selectedSubtitle(for: .secondary)?.mpvID == 2 }
        XCTAssertTrue(both)
        let seen = await watch("slow-1-3-1-1") { manager.next() }
        XCTAssertEqual(seen.texts, [1])
        XCTAssertNil(manager.player?.selectedSubtitle(for: .secondary))
    }

    /// It plays in the same player, which still knows the track that was wanted of the file.
    func testAConvertedFilmIsHeardAfterAnotherSoundTrack() async throws {
        let server = try server()
        start(server)
        manager.play(item("movie-2-2-2-0"))
        let plays = await eventually(within: 30) { self.manager.position > 0.5 && self.sound == 2 }
        XCTAssertTrue(plays)
        let player = try XCTUnwrap(manager.player)
        manager.setBitrate(1_000_000)
        let isConverted = await eventually(within: 30) {
            player.prepareWithoutView()
            return server.requests.contains { $0.path.hasSuffix("/converted.mkv") } && self.manager.method == .transcode && player.state == .playing && player.hasVideoFrame
        }
        XCTAssertTrue(isConverted)
        XCTAssertTrue(manager.player === player)
        XCTAssertEqual(sound, 1)
    }

    /// So does a channel, and the player picks its tracks by itself.
    func testAChannelIsHeardAfterAnotherSoundTrack() async throws {
        let server = try server()
        start(server)
        manager.play(item("movie-2-2-2-0"))
        let plays = await eventually(within: 30) { self.manager.position > 0.5 && self.sound == 2 }
        XCTAssertTrue(plays)
        let player = try XCTUnwrap(manager.player)
        let channel = Item(id: "channel-1-1-1-0", name: "channel", type: "TvChannel")
        let seen = await watch(channel.id) { manager.play(channel) }
        XCTAssertTrue(manager.player === player)
        XCTAssertTrue(manager.isLive)
        XCTAssertEqual(seen.sounds, [1])
    }

    /// The file may have been replaced by one with fewer tracks since the server looked at it.
    func testAFilmWithoutTheWantedSoundIsNotSilent() async throws {
        let server = try server()
        start(server)
        manager.play(item("long-2-2-3-1"))
        let plays = await eventually(within: 30) { self.manager.position > 0.5 }
        XCTAssertTrue(plays)
        XCTAssertNotNil(sound)
        XCTAssertEqual(server.requests.filter { $0.path.contains("/stream") }.count, 1)
    }

    /// Once that file is added, the player is told all of its tracks again.
    func testAFilmWithoutTheWantedSoundIsStillHeardWithSubtitlesOfTheirOwn() async throws {
        let server = try server()
        start(server)
        manager.play(item("long-apart-2-2-3-0"))
        let added = await eventually(within: 30) { self.text?.isExternal == true }
        XCTAssertTrue(added)
        let place = manager.position
        let goesOn = await eventually(within: 30) { self.manager.position > place + 0.5 }
        XCTAssertTrue(goesOn)
        XCTAssertNotNil(sound)
    }
}

/// A film in the format most films have, with a grey picture or none.
private func matroska(sounds: Int, texts: Int, seconds: Int, picture: Data?) -> Data {
    func element(_ id: UInt32, _ content: Data) -> Data {
        var data = Data()
        for shift in [24, 16, 8, 0] where id >> UInt32(shift) > 0 { data.append(UInt8(truncatingIfNeeded: id >> UInt32(shift))) }
        // The length always takes eight bytes.
        data.append(0x01)
        for shift in stride(from: 48, through: 0, by: -8) { data.append(UInt8(truncatingIfNeeded: content.count >> shift)) }
        return data + content
    }
    func number(_ id: UInt32, _ value: Int) -> Data { element(id, withUnsafeBytes(of: UInt32(value).bigEndian) { Data($0) }) }
    func text(_ id: UInt32, _ value: String) -> Data { element(id, Data(value.utf8)) }
    func decimal(_ id: UInt32, _ value: Double) -> Data { element(id, withUnsafeBytes(of: value.bitPattern.bigEndian) { Data($0) }) }
    func block(_ track: Int) -> Data { Data([0x80 | UInt8(track), 0, 0, 0x80]) }

    let rate = 8000
    var tracks = Data()
    for track in 1 ... sounds {
        tracks += element(0xAE, number(0xD7, track) + number(0x73C5, track) + number(0x83, 2) + text(0x86, "A_PCM/INT/LIT") + text(0x22B59C, "a\(track)")
            + element(0xE1, decimal(0xB5, Double(rate)) + number(0x9F, 1) + number(0x6264, 16)))
    }
    for track in 1 ... texts {
        tracks += element(0xAE, number(0xD7, sounds + track) + number(0x73C5, sounds + track) + number(0x83, 17) + text(0x86, "S_TEXT/UTF8") + text(0x22B59C, "s\(track)"))
    }
    let shown = sounds + texts + 1
    if picture != nil {
        tracks += element(0xAE, number(0xD7, shown) + number(0x73C5, shown) + number(0x83, 1) + text(0x86, "V_MJPEG") + element(0xE0, number(0xB0, 64) + number(0xBA, 36)))
    }
    var clusters = Data()
    for second in 0 ..< seconds {
        var cluster = number(0xE7, second * 1000)
        if let picture { cluster += element(0xA3, block(shown) + picture) }
        for track in 1 ... sounds { cluster += element(0xA3, block(track) + Data(count: rate * 2)) }
        for track in 1 ... texts { cluster += element(0xA0, element(0xA1, block(sounds + track) + Data("Line \(second)".utf8)) + number(0x9B, 900)) }
        clusters += element(0x1F43B675, cluster)
    }
    let head = element(0x1A45DFA3, number(0x4286, 1) + number(0x42F7, 1) + number(0x42F2, 4) + number(0x42F3, 8) + text(0x4282, "matroska") + number(0x4287, 4) + number(0x4285, 2))
    return head + element(0x18538067, element(0x1549A966, number(0x2AD7B1, 1_000_000) + decimal(0x4489, Double(seconds * 1000))) + element(0x1654AE6B, tracks) + clusters)
}
