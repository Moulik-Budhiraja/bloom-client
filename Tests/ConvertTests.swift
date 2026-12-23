import AVFoundation
import XCTest
@testable import Bloom

@MainActor
final class ConvertTests: XCTestCase {
    private var folder: URL!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "bloom-tests-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: folder) }

    // MARK: Which sizes there are

    private func source(_ width: Int, _ height: Int, gigabytes: Double, minutes: Double = 120, range: String? = nil, transfer: String? = nil, profile: Int? = nil, rate: Double = 24, channels: Int = 6) -> MediaSource {
        MediaSource(id: "f", container: "mkv", size: Int64(gigabytes * 1e9), runTimeTicks: Int64(minutes * 60 * ticksPerSecond), defaultAudioStreamIndex: 2, defaultSubtitleStreamIndex: 4, mediaStreams: [
            MediaStream(index: 0, type: "Video", codec: "hevc", dvProfile: profile, width: width, height: height, bitDepth: range == nil ? 8 : 10, averageFrameRate: rate, videoRange: range == nil ? "SDR" : "HDR", videoRangeType: range, colorTransfer: transfer),
            MediaStream(index: 1, type: "Audio", codec: "truehd", language: "jpn", channels: 8), MediaStream(index: 2, type: "Audio", codec: "dts", language: "eng", channels: channels),
            MediaStream(index: 3, type: "Subtitle", codec: "subrip", language: "fre"), MediaStream(index: 4, type: "Subtitle", codec: "ass", language: "eng"), MediaStream(index: 5, type: "Subtitle", codec: "pgssub", language: "eng", isTextSubtitleStream: false),
            MediaStream(index: 6, type: "Subtitle", codec: "subrip", language: "ger", isExternal: true),
        ])
    }

    private func film(_ id: String, _ source: MediaSource) -> Item {
        var item = Item(id: id, name: id, type: "Movie")
        item.mediaSources = [source]
        item.runTimeTicks = source.runTimeTicks
        return item
    }

    func testAFilmInHDRStaysInHDRAtEverySize() throws {
        let choice = try XCTUnwrap(SizeChoice([film("Dune", source(3840, 1600, gigabytes: 60, range: "HDR10", transfer: "smpte2084"))], free: 10_000_000_000))
        XCTAssertEqual(choice.options.map(\.name), ["Original, 4K HDR10", "4K HDR", "1440p HDR", "1080p HDR", "720p HDR", "480p HDR"])
        XCTAssertEqual(choice.title, "Dune")
        XCTAssertEqual(choice.options[0].bytes, 60_000_000_000)
        XCTAssertFalse(choice.options[0].isEstimate)
        XCTAssertEqual(choice.options.map(\.bytes), choice.options.map(\.bytes).sorted(by: >))
        // What there's no room for can't be picked.
        XCTAssertEqual(choice.options.map(\.fits), choice.options.map { $0.bytes < 10_000_000_000 })
        XCTAssertFalse(choice.options[0].fits)
        XCTAssertTrue(choice.options[5].fits)
        // The shape stays, in even numbers.
        let small = try XCTUnwrap(Conversion(.fhd, of: source(3840, 1600, gigabytes: 60)))
        XCTAssertEqual([small.width, small.height], [1920, 800])
    }

    func testNothingIsMadeBiggerOrBarelySmaller() {
        XCTAssertEqual(SizeChoice([film("a", source(1920, 1080, gigabytes: 20))], free: nil)?.options.map(\.name), ["Original, 1080p", "1080p", "720p", "480p"])
        // Already as small as the same size would be.
        XCTAssertEqual(SizeChoice([film("a", source(1920, 1080, gigabytes: 4))], free: nil)?.options.map(\.name), ["Original, 1080p", "720p", "480p"])
        XCTAssertNil(SizeChoice([film("a", source(1280, 720, gigabytes: 0.5))], free: nil))
        XCTAssertNil(SizeChoice([Item(id: "song", type: "Audio")], free: nil))
        // Only a Dolby decoder can make sense of these colours.
        XCTAssertNil(SizeChoice([film("a", source(3840, 2160, gigabytes: 60, range: "DOVI", profile: 5))], free: nil))
    }

    func testAWholeShowIsAddedUp() throws {
        let big = film("e1", source(3840, 2160, gigabytes: 20, minutes: 60)), small = film("e2", source(1920, 1080, gigabytes: 1, minutes: 60))
        let choice = try XCTUnwrap(SizeChoice([big, small], free: nil))
        XCTAssertEqual(choice.options[0].name, "Original")
        XCTAssertEqual(choice.options[0].bytes, 21_000_000_000)
        // The one that's small already stays as it is.
        let made = try XCTUnwrap(Conversion(.fhd, of: big.mediaSources![0])).bytes(for: 3600)
        XCTAssertEqual(choice.options.first { $0.size == .fhd }?.bytes, made + 1_000_000_000)
    }

    func testThePlayerIsToldWhatIsInTheFile() throws {
        let original = source(3840, 2160, gigabytes: 60, range: "DOVIWithHDR10", transfer: "smpte2084", profile: 8)
        let conversion = try XCTUnwrap(Conversion(.fhd, of: original)), made = conversion.result(of: original, bytes: 5, subtitles: [4: "a.ass"])
        XCTAssertEqual(conversion.track(in: original), 2)
        XCTAssertEqual(made.video?.rangeLabel, "HDR10")
        XCTAssertEqual(made.video?.resolution, "1080p")
        XCTAssertEqual(made.audio.map(\.index), [2])
        XCTAssertEqual(made.subtitles.map(\.index), [4])
        XCTAssertEqual(made.subtitles.first?.isExternal, true)
        XCTAssertEqual(made.defaultSubtitleStreamIndex, 4)
        // It takes the ones this device's language asks for, and what's already a file of its own.
        var entry = Downloads.Entry(item: film("f", original), fileName: "f.ts")
        entry.size = .fhd
        XCTAssertEqual(Downloads.subtitles(of: entry, languages: ["en-CA"]).compactMap(\.index), [6, 4])
        XCTAssertEqual(Downloads.subtitles(of: entry, languages: ["fr-CA"]).compactMap(\.index), [6, 4, 3])
        entry.size = nil
        XCTAssertEqual(Downloads.subtitles(of: entry, languages: ["en-CA"]).compactMap(\.index), [6])
    }

    // MARK: Making them

    /// The simulator has none in hardware and makes about five pictures a second. The Mac runs the same code.
    private func needsAnEncoder() throws {
        #if targetEnvironment(simulator)
        throw XCTSkip("The simulator is too slow to make whole videos")
        #endif
    }

    /// Pictures that keep changing, with a tone, as an MP4.
    private func video(seconds: Int, rate: Int32 = 24) async throws -> Data {
        let url = folder.appending(path: "original.mp4"), writer = try AVAssetWriter(url: url, fileType: .mp4)
        let picture = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 1280, AVVideoHeightKey: 720])
        let pixels = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: picture, sourcePixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: 1280, kCVPixelBufferHeightKey as String: 720])
        let sound = AVAssetWriterInput(mediaType: .audio, outputSettings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48000, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 64000])
        picture.expectsMediaDataInRealTime = true
        sound.expectsMediaDataInRealTime = true
        writer.add(picture)
        writer.add(sound)
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)
        let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 1)!
        for number in 0 ..< seconds * Int(rate) {
            while !picture.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(2)) }
            var buffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pixels.pixelBufferPool!, &buffer)
            CVPixelBufferLockBaseAddress(buffer!, [])
            let row = CVPixelBufferGetBytesPerRow(buffer!)
            for line in 0 ..< 720 { memset(CVPixelBufferGetBaseAddress(buffer!)! + line * row, Int32((line + number * 5) & 0xFF), row) }
            CVPixelBufferUnlockBaseAddress(buffer!, [])
            pixels.append(buffer!, withPresentationTime: CMTime(value: Int64(number), timescale: rate))
            guard number % Int(rate) == 0 else { continue }
            while !sound.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(2)) }
            let second = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 48000)!
            second.frameLength = 48000
            for place in 0 ..< 48000 { second.floatChannelData![0][place] = sin(Float(place) * 0.05) * 0.2 }
            var sample: CMSampleBuffer?, timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 48000), presentationTimeStamp: CMTime(value: Int64(number / Int(rate)), timescale: 1), decodeTimeStamp: .invalid)
            CMSampleBufferCreate(allocator: nil, dataBuffer: nil, dataReady: false, makeDataReadyCallback: nil, refcon: nil, formatDescription: format.formatDescription, sampleCount: 48000, sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleSizeEntryCount: 0, sampleSizeArray: nil, sampleBufferOut: &sample)
            CMSampleBufferSetDataBufferFromAudioBufferList(sample!, blockBufferAllocator: nil, blockBufferMemoryAllocator: nil, flags: 0, bufferList: second.audioBufferList)
            sound.append(sample!)
        }
        picture.markAsFinished()
        sound.markAsFinished()
        await writer.finishWriting()
        XCTAssertEqual(writer.status, .completed)
        return try Data(contentsOf: url)
    }

    /// When each picture in a converted file is shown.
    private func pictures(_ url: URL) throws -> [Double] {
        let data = try Data(contentsOf: url), video = TransportFile.tracks(in: data).video
        return (0 ..< data.count / TransportFile.size).compactMap { TransportFile.Packet(data, $0) }.filter { $0.track == video }.compactMap(\.time)
    }

    private let streams = #""MediaStreams":[{"Index":0,"Type":"Video","Codec":"h264","Width":1280,"Height":720,"AverageFrameRate":24},{"Index":1,"Type":"Audio","Codec":"aac","Channels":1},{"Index":2,"Type":"Subtitle","Codec":"subrip","IsTextSubtitleStream":true}]"#

    private func server(_ film: Data, seconds: Int, claims: Int? = nil) throws -> FakeServer {
        try FakeServer { [streams] request in
            if request.path.contains("/Subtitles/") { return .data(Data("1\n00:00:01,000 --> 00:00:02,000\nHello\n".utf8)) }
            if request.path.contains("/stream") { return .data(film) }
            if request.path.contains("/Images/") { return .status(404) }
            let ticks = (claims ?? seconds) * 10_000_000
            return .json(#"{"Id":"film","Name":"Film","Type":"Movie","RunTimeTicks":\#(ticks),"MediaSources":[{"Id":"film","Container":"mp4","Size":900000000,"RunTimeTicks":\#(ticks),\#(streams)}]}"#)
        }
    }

    private func client(_ server: FakeServer) -> JellyfinClient { JellyfinClient(base: server.url, token: "t", userID: "11111111", version: "12.4.0") }

    func testASmallerCopyGoesOnFromWhereItBrokeOff() async throws {
        try needsAnEncoder()
        let server = try server(try await video(seconds: 40), seconds: 40), downloads = Downloads(folder: folder.appending(path: "downloads"))
        downloads.account = "one"
        downloads.add([Item(id: "film", type: "Movie")], size: .sd, client: client(server))
        let isDone = await eventually(within: 90) { downloads.file(for: "film") != nil }
        XCTAssertTrue(isDone, downloads.entries.first?.failed ?? "")
        let file = try XCTUnwrap(downloads.file(for: "film"))
        let entry = try XCTUnwrap(downloads.entry(for: "film"))
        XCTAssertEqual(entry.kept?.video?.height, 480)
        XCTAssertEqual(Int64(try Data(contentsOf: file).count), entry.bytes)
        let whole = try pictures(file)
        XCTAssertEqual(whole.count, 960)
        let hasText = await eventually { downloads.subtitle(2, for: "film") != nil }
        XCTAssertTrue(hasText)

        // The app is closed at any moment, in the middle of a packet, and later goes on.
        let copy = folder.appending(path: "copy.ts"), item = entry.item, source = try XCTUnwrap(entry.source), conversion = try XCTUnwrap(entry.conversion)
        let job = Converter.Job(url: server.url.appending(path: "Videos/film/stream.mp4"), conversion: conversion, track: conversion.track(in: source), file: copy, seconds: item.runtime)
        for share in [0.31, 0.77] {
            try Data(contentsOf: file).prefix(Int(Double(entry.bytes) * share)).write(to: copy)
            var starts: [Double] = []
            let end = await Converter().run(job) { starts.append($0) }
            XCTAssertEqual(end, .finished)
            XCTAssertGreaterThan(try XCTUnwrap(starts.first), 40 * share - 10, "what's there is kept")
            let again = try pictures(copy)
            XCTAssertEqual(again.count, whole.count)
            XCTAssertEqual(zip(again, whole).map { abs($0 - $1) }.max() ?? 1, 0, accuracy: 0.001)
        }
        // So short that there's nothing to go on from.
        try Data(contentsOf: file).prefix(5000).write(to: copy)
        let end = await Converter().run(job) { _ in }
        XCTAssertEqual(end, .finished)
        XCTAssertEqual(try pictures(copy).count, whole.count)

        downloads.remove(item: "film")
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    func testConvertingWaitsForAFilmAndCanBeCancelled() async throws {
        let server = try server(try await video(seconds: 40), seconds: 40), downloads = Downloads(folder: folder.appending(path: "downloads"))
        downloads.account = "one"
        downloads.pause(.playing, true)
        downloads.add([Item(id: "film", type: "Movie")], size: .sd, client: client(server))
        let isWaiting = await eventually { downloads.convertsNow }
        XCTAssertTrue(isWaiting)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertTrue(server.requests.allSatisfy { !$0.path.contains("/stream") })
        downloads.pause(.playing, false)
        let isGoing = await eventually(within: 30) { (downloads.progress(for: "film") ?? 0) > 0 }
        XCTAssertTrue(isGoing)
        downloads.remove(item: "film")
        XCTAssertTrue(downloads.entries.isEmpty)
        let isGone = await eventually { ((try? FileManager.default.contentsOfDirectory(atPath: downloads.folder.path)) ?? ["?"]).allSatisfy { !$0.hasSuffix(".ts") } && !downloads.convertsNow }
        XCTAssertTrue(isGone)
    }

    /// Some files end before their time. The rest will never come, so what there is counts.
    func testAFileThatEndsEarlyIsFinished() async throws {
        try needsAnEncoder()
        let server = try server(try await video(seconds: 12), seconds: 12, claims: 60), downloads = Downloads(folder: folder.appending(path: "downloads"))
        downloads.account = "one"
        downloads.add([Item(id: "film", type: "Movie")], size: .sd, client: client(server))
        let isDone = await eventually(within: 60) { downloads.file(for: "film") != nil }
        XCTAssertTrue(isDone, downloads.entries.first?.failed ?? "")
        XCTAssertEqual(try pictures(try XCTUnwrap(downloads.file(for: "film"))).count, 288)
    }

    func testTracksThatChangedPlacesAreSetRight() async throws {
        // Pictures on 256 and sound on 257, with a table that says so.
        func packet(_ track: Int, _ body: [UInt8]) -> [UInt8] { [0x47, 0x40 | UInt8(track >> 8), UInt8(track & 0xFF), 0x10] + body + [UInt8](repeating: 0xFF, count: 184 - body.count) }
        let list: [UInt8] = [0, 0, 0xB0, 13, 0, 1, 0xC1, 0, 0, 0, 1, 0xF0, 0, 0, 0, 0, 0]
        let table: [UInt8] = [0, 2, 0xB0, 23, 0, 1, 0xC1, 0, 0, 0xE1, 0, 0xF0, 0, 0x24, 0xE1, 0, 0xF0, 0, 0x0F, 0xE1, 1, 0xF0, 0, 0, 0, 0, 0]
        let time: [UInt8] = [0, 0, 1, 0xE0, 0, 0, 0x80, 0x80, 5, 0x21, 0, 7, 0xE9, 0x21]
        let data = Data(packet(0, list) + packet(0x1000, table) + packet(256, time) + packet(257, time))
        XCTAssertEqual(TransportFile.tracks(in: data), .init(video: 256, audio: 257))
        let file = folder.appending(path: "swapped.ts"), writer = try TransportWriter(file, adding: .init(video: 257, audio: 256))
        data.withUnsafeBytes { _ = write(writer.input, $0.baseAddress, $0.count) }
        await writer.close()
        let made = try Data(contentsOf: file)
        XCTAssertEqual((0 ..< made.count / 188).compactMap { TransportFile.Packet(made, $0)?.track }, [257, 256])
    }

    /// Trying again has to end at some point. An app that isn't on the screen waits until it's back instead.
    func testWhatKeepsBreakingOffIsLeftAlone() async throws {
        let server = try FakeServer { [streams] request in
            if request.path.contains("/stream") { return .status(503) }
            return .json(#"{"Id":"film","Name":"Film","Type":"Movie","RunTimeTicks":400000000,"MediaSources":[{"Id":"film","Container":"mp4","Size":900000000,"RunTimeTicks":400000000,\#(streams)}]}"#)
        }
        let downloads = Downloads(folder: folder.appending(path: "downloads"))
        downloads.account = "one"
        downloads.waits = [0.05, 0.05]
        downloads.add([Item(id: "film", type: "Movie")], size: .sd, client: client(server))
        let hasFailed = await eventually(within: 30) { downloads.entries.first?.failed != nil }
        XCTAssertTrue(hasFailed)
        XCTAssertEqual(downloads.entries.first?.isInterrupted, true)

        downloads.isAway = true
        downloads.retry(try XCTUnwrap(downloads.entries.first), client: client(server))
        let isPaused = await eventually(within: 30) { downloads.pauses.contains(.away) }
        XCTAssertTrue(isPaused)
        XCTAssertNil(downloads.entries.first?.failed)
        XCTAssertEqual(downloads.overview?.isPaused, true)
        XCTAssertNil(downloads.overview?.left)
    }
}
