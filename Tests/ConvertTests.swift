import AVFoundation
import MPVUI
import VideoToolbox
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

    func testAFilmInHDRStaysInHDRWhereItShows() throws {
        let choice = try XCTUnwrap(SizeChoice([film("Dune", source(3840, 1600, gigabytes: 60, range: "HDR10", transfer: "smpte2084"))], free: 10_000_000_000))
        XCTAssertEqual(choice.options.map(\.name), ["Original, 4K HDR10", "4K HDR", "1440p HDR", "1080p", "720p", "480p"])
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

    func testNothingBelow1440pTakesSpaceForHDR() throws {
        for (range, transfer) in [("HDR10", "smpte2084"), ("HLG", "arib-std-b67"), ("DOVIWithHDR10", "smpte2084"), ("HDR10Plus", "smpte2084")] {
            // Also when the original isn't any bigger.
            for film in [source(3840, 2160, gigabytes: 60, range: range, transfer: transfer), source(1920, 1080, gigabytes: 20, range: range, transfer: transfer)] {
                for size in [DownloadSize.fhd, .hd, .sd] {
                    let made = try XCTUnwrap(Conversion(size, of: film)), before = try XCTUnwrap(Conversion(size, of: film, keepsHDR: true))
                    XCTAssertEqual(made.name, size.name)
                    XCTAssertEqual(made.dropped, transfer == "smpte2084" ? .pq : .hlg)
                    XCTAssertLessThan(made.bytes(for: 7200), before.bytes(for: 7200) * 9 / 10)
                    XCTAssertNil(made.result(of: film, bytes: 5, subtitles: [:]).video?.rangeLabel)
                    XCTAssertEqual(before.name, size.name + " HDR")
                }
            }
            let big = try XCTUnwrap(Conversion(.qhd, of: source(3840, 2160, gigabytes: 60, range: range, transfer: transfer)))
            XCTAssertEqual(big.name, "1440p HDR")
            XCTAssertNil(big.dropped)
        }
        XCTAssertNil(try XCTUnwrap(Conversion(.fhd, of: source(3840, 2160, gigabytes: 60))).dropped)
    }

    /// Its colours would be changed as if it were still in HDR.
    func testAnOrdinaryPictureThatSaysDolbyVisionKeepsItsColours() throws {
        let made = try XCTUnwrap(Conversion(.fhd, of: source(3840, 2160, gigabytes: 60, range: "DOVIWithHDR10", transfer: "bt709", profile: 8)))
        XCTAssertNil(made.dropped)
        XCTAssertEqual(made.range, .standard)
    }

    /// 0.1.7 kept HDR at every size. One of those that's half done has to go on the way it began.
    func testWhatWasMadeInHDRStaysThatWay() throws {
        var entry = Downloads.Entry(item: film("f", source(3840, 2160, gigabytes: 60, range: "HDR10", transfer: "smpte2084")), fileName: "f.ts")
        entry.size = .fhd
        let old = try JSONDecoder().decode(Downloads.Entry.self, from: JSONEncoder().encode(entry))
        XCTAssertEqual(old.conversion?.range, .pq)
        XCTAssertEqual(old.kept?.video?.rangeLabel, "HDR10")
        entry.dropsHDR = true
        let new = try JSONDecoder().decode(Downloads.Entry.self, from: JSONEncoder().encode(entry))
        XCTAssertEqual(new.conversion?.range, .standard)
        XCTAssertNil(new.kept?.video?.rangeLabel)
    }

    func testOnlyH264AsksTheDecoderToWaitForReorderedPictures() throws {
        var film = source(1920, 1080, gigabytes: 30)
        let avc = ["h264", "H.264", "AVC", "avc1", "avc3"]
        for codec in avc + ["hevc", "av1", "vp9", "mpeg2video", ""] {
            film.mediaStreams?[0].codec = codec
            let conversion = try XCTUnwrap(Conversion(.hd, of: film))
            for start in [0.0, 8.0] {
                XCTAssertEqual(conversion.options(track: 2, from: start)["vd-lavc-o"], avc.contains(codec) ? "strict=1" : nil, codec)
                XCTAssertNil(conversion.soundOptions(from: start, origin: 0)["vd-lavc-o"])
            }
        }
    }

    func testARecordingKeepsOnePictureSizeThroughout() throws {
        var film = source(1920, 1080, gigabytes: 30)
        for container in ["ts", "M2TS", "ts,mpegts", "mpg", "vob", "mp4", "mkv"] {
            film.container = container
            let conversion = try XCTUnwrap(Conversion(.fhd, of: film))
            XCTAssertFalse(conversion.isScaled)
            for start in [0.0, 8.0] {
                let filters = try XCTUnwrap(conversion.options(track: 2, from: start)["vf"])
                XCTAssertEqual(filters.contains("scale=1920:1080:"), !["mp4", "mkv"].contains(container), container)
                XCTAssertNil(conversion.soundOptions(from: start, origin: 0)["vf"])
            }
        }
    }

    func testResumingATransportStreamReadsBeforeTheCut() throws {
        var film = source(1920, 1080, gigabytes: 30)
        let reference = try XCTUnwrap(Conversion(.hd, of: film)).options(track: 2, from: 8)
        XCTAssertNil(reference["hr-seek-demuxer-offset"])
        for container in ["ts", "M2TS", "mpegts", "mts", "m2t", "vob", "mpeg", "mpg", "vro", "ts,mpegts", "mp4", "mkv"] {
            film.container = container
            let conversion = try XCTUnwrap(Conversion(.hd, of: film))
            XCTAssertNil(conversion.options(track: 2, from: 0)["hr-seek-demuxer-offset"])
            var resumed = conversion.options(track: 2, from: 8)
            let offset = resumed.removeValue(forKey: "hr-seek-demuxer-offset")
            XCTAssertEqual(offset, ["mp4", "mkv"].contains(container) ? nil : "15", container)
            XCTAssertEqual(resumed, reference, container)
        }
    }

    func testHDRColoursBecomeOrdinaryOnes() {
        func close(_ color: SIMD3<Double>, _ other: SIMD3<Double>, _ accuracy: Double = 0.01, line: UInt = #line) {
            for part in 0 ..< 3 { XCTAssertEqual(color[part], other[part], accuracy: accuracy, line: line) }
        }
        for range in [Conversion.Range.pq, .hlg] {
            close(ColorTable.color(.zero, range), .zero)
            close(ColorTable.color(.one, range), .one)
            // Grays stay gray and get brighter all the way.
            let grays = stride(from: 0.0, through: 1, by: 0.05).map { ColorTable.color(SIMD3(repeating: $0), range) }
            for gray in grays { close(gray, SIMD3(repeating: gray.x), 0.002) }
            XCTAssertEqual(grays.map(\.x), grays.map(\.x).sorted())
        }
        // 50 nits, a quarter of white, is as dark as it was. 203 nits leaves room for highlights.
        close(ColorTable.color(SIMD3(repeating: 0.4403), .pq), SIMD3(repeating: pow(50 / 203, 1 / 2.4)), 0.01)
        XCTAssertEqual(ColorTable.color(SIMD3(repeating: 0.5807), .pq).x, 0.87, accuracy: 0.06)
        // The reddest that ordinary video has, at 100 nits, stays just that.
        close(ColorTable.color(SIMD3(0.4621, 0.2713, 0.1767), .pq), SIMD3(pow(100 / 203, 1 / 2.4), 0, 0), 0.05)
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
        XCTAssertNil(made.video?.rangeLabel)
        XCTAssertEqual(made.video?.resolution, "1080p")
        XCTAssertEqual(try XCTUnwrap(Conversion(.qhd, of: original)).result(of: original, bytes: 5, subtitles: [:]).video?.rangeLabel, "HDR10")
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

    /// The video hardware alone, because the converter would quietly go on with mpv. A virtual machine has none, and the project is checked in one.
    private func useHardware(_ job: Converter.Job) async throws {
        do { try await FilmConverter(job, from: 0, adding: nil).run() } catch let FilmError.unsupported(reason) {
            let isMissing = [kVTCouldNotFindVideoDecoderErr, kVTCouldNotFindVideoEncoderErr].contains { reason.hasSuffix("returned error \($0).") }
            if isMissing { throw XCTSkip("There's no video hardware here") }
            XCTFail(reason)
            throw FilmError.unsupported(reason)
        }
    }

    /// Most tests are about which pictures come through, and small ones are made much sooner without video hardware.
    private static let small = (width: 320, height: 180), large = (width: 1280, height: 720)

    /// Pictures that keep changing, with a tone, as an MP4.
    /// - Parameter keys: After how many pictures one comes that needs no other.
    private func video(seconds: Int, rate: Int32 = 24, isIndexFirst: Bool = false, keys: Int? = nil, isLarge: Bool = false) async throws -> Data {
        let (width, height) = isLarge ? Self.large : Self.small
        let url = folder.appending(path: "original.mp4")
        // It doesn't write over the one before.
        try? FileManager.default.removeItem(at: url)
        let writer = try AVAssetWriter(url: url, fileType: .mp4)
        var settings: [String: Any] = [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height]
        if let keys { settings[AVVideoCompressionPropertiesKey] = [AVVideoMaxKeyFrameIntervalKey: keys, AVVideoAllowFrameReorderingKey: false] }
        let picture = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        let pixels = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: picture, sourcePixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height])
        let sound = AVAssetWriterInput(mediaType: .audio, outputSettings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48000, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 64000])
        writer.shouldOptimizeForNetworkUse = isIndexFirst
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
            for line in 0 ..< height { memset(CVPixelBufferGetBaseAddress(buffer!)! + line * row, Int32((line + number * 5) & 0xFF), row) }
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

    /// Every picture is there once, each at its time.
    private func checkPictures(_ file: URL, seconds: Int, line: UInt = #line) throws {
        let times = try pictures(file)
        XCTAssertEqual(times.count, seconds * 24, line: line)
        for (number, time) in times.enumerated() {
            let wanted = TransportFile.offset + Double(number) / 24
            if abs(time - wanted) > 0.002 { return XCTFail("\(time) instead of \(wanted)", line: line) }
        }
    }

    /// Four fields of one colour each in HDR, as an MP4.
    private func fields(_ colors: [SIMD3<Double>], _ range: Conversion.Range) async throws -> Data {
        let url = folder.appending(path: UUID().uuidString + ".mp4"), writer = try AVAssetWriter(url: url, fileType: .mp4), transfer = range == .hlg ? AVVideoTransferFunction_ITU_R_2100_HLG : AVVideoTransferFunction_SMPTE_ST_2084_PQ
        let picture = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.hevc, AVVideoWidthKey: 1280, AVVideoHeightKey: 720,
            AVVideoColorPropertiesKey: [AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_2020, AVVideoTransferFunctionKey: transfer, AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_2020],
            AVVideoCompressionPropertiesKey: [AVVideoProfileLevelKey: kVTProfileLevel_HEVC_Main10_AutoLevel as String, AVVideoAverageBitRateKey: 8_000_000]])
        let pixels = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: picture, sourcePixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange, kCVPixelBufferWidthKey as String: 1280, kCVPixelBufferHeightKey as String: 720])
        writer.add(picture)
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)
        // All of them are the same, and working one out takes a while.
        var drawn: [Data] = []
        for number in 0 ..< 48 {
            while !picture.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(2)) }
            var buffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pixels.pixelBufferPool!, &buffer)
            CVBufferSetAttachments(buffer!, [kCVImageBufferColorPrimariesKey: kCVImageBufferColorPrimaries_ITU_R_2020, kCVImageBufferTransferFunctionKey: transfer, kCVImageBufferYCbCrMatrixKey: kCVImageBufferYCbCrMatrix_ITU_R_2020] as CFDictionary, .shouldPropagate)
            CVPixelBufferLockBaseAddress(buffer!, [])
            for plane in 0 ..< 2 {
                let base = CVPixelBufferGetBaseAddressOfPlane(buffer!, plane)!, row = CVPixelBufferGetBytesPerRowOfPlane(buffer!, plane)
                if drawn.count == plane {
                    let line = (0 ..< 1280).map { x in
                        let color = colors[x / 320], gray = 0.2627 * color.x + 0.678 * color.y + 0.0593 * color.z
                        let value = plane == 0 ? 64 + 876 * gray : 512 + 896 * (x % 2 == 0 ? (color.z - gray) / 1.8814 : (color.x - gray) / 1.4746)
                        return UInt16(value.rounded()) << 6
                    }
                    drawn.append(line.withUnsafeBytes { Data($0) })
                }
                drawn[plane].withUnsafeBytes { line in for y in 0 ..< 720 >> plane { memcpy(base + y * row, line.baseAddress!, line.count) } }
            }
            CVPixelBufferUnlockBaseAddress(buffer!, [])
            pixels.append(buffer!, withPresentationTime: CMTime(value: Int64(number), timescale: 24))
        }
        picture.markAsFinished()
        await writer.finishWriting()
        XCTAssertEqual(writer.status, .completed)
        return try Data(contentsOf: url)
    }

    /// What's in the middle of each of the four fields, read the way a player does.
    private func colors(in file: URL, _ range: Conversion.Range = .standard) throws -> [SIMD3<Double>] {
        // The system doesn't open transport streams, so this takes the first picture out of it.
        let data = try Data(contentsOf: file), track = TransportFile.tracks(in: data).video
        let packets = (0 ..< data.count / TransportFile.size).compactMap { place in TransportFile.Packet(data, place).map { (packet: $0, place: place) } }.filter { $0.packet.track == track }
        var bytes: [UInt8] = []
        for (number, one) in packets.enumerated() {
            if one.packet.starts, number > 0 { break }
            let body = one.packet.starts ? one.packet.body + 9 + one.packet[one.packet.body + 8] : one.packet.body
            bytes += data[(one.place * TransportFile.size + body) ..< ((one.place + 1) * TransportFile.size)]
        }
        let starts = (0 ..< bytes.count - 3).filter { bytes[$0] == 0 && bytes[$0 + 1] == 0 && bytes[$0 + 2] == 1 }
        let units = starts.enumerated().map { number, start in
            var end = number + 1 < starts.count ? starts[number + 1] : bytes.count
            while end > start + 3, bytes[end - 1] == 0 { end -= 1 }
            return Array(bytes[(start + 3) ..< end])
        }
        func kind(_ unit: [UInt8]) -> Int { Int(unit[0] >> 1 & 0x3F) }
        let sets = [32, 33, 34].compactMap { wanted in units.first { kind($0) == wanted } }
        XCTAssertEqual(sets.count, 3)
        var format: CMFormatDescription?
        let pointers = sets.map { set in let copy = UnsafeMutablePointer<UInt8>.allocate(capacity: set.count); copy.initialize(from: set, count: set.count); return copy }
        defer { pointers.forEach { $0.deallocate() } }
        CMVideoFormatDescriptionCreateFromHEVCParameterSets(allocator: nil, parameterSetCount: 3, parameterSetPointers: pointers.map { UnsafePointer($0) }, parameterSetSizes: sets.map(\.count), nalUnitHeaderLength: 4, extensions: nil, formatDescriptionOut: &format)
        let details = try XCTUnwrap(format).extensions
        XCTAssertEqual(details[.colorPrimaries], .colorPrimaries(range == .standard ? .itu_R_709_2 : .itu_R_2020))
        XCTAssertEqual(details[.transferFunction], .transferFunction(range == .standard ? .itu_R_709_2 : range == .hlg ? .itu_R_2100_HLG : .smpte_ST_2084_PQ))
        XCTAssertEqual(details[.yCbCrMatrix], .yCbCrMatrix(range == .standard ? .itu_R_709_2 : .itu_R_2020))
        // Brightness data for HDR would make a TV switch over.
        XCTAssertFalse(units.contains { kind($0) == 39 && [137, 144].contains($0[2]) })

        var slices = Data()
        for unit in units where kind(unit) < 32 { withUnsafeBytes(of: UInt32(unit.count).bigEndian) { slices.append(contentsOf: $0) }; slices.append(contentsOf: unit) }
        var block: CMBlockBuffer?, sample: CMSampleBuffer?, session: VTDecompressionSession?, size = slices.count
        CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: size, blockAllocator: nil, customBlockSource: nil, offsetToData: 0, dataLength: size, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block)
        slices.withUnsafeBytes { _ = CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block!, offsetIntoDestination: 0, dataLength: size) }
        CMSampleBufferCreateReady(allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: 1, sampleTimingEntryCount: 0, sampleTimingArray: nil, sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &sample)
        VTDecompressionSessionCreate(allocator: nil, formatDescription: format!, decoderSpecification: nil, imageBufferAttributes: [kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange] as CFDictionary, outputCallback: nil, decompressionSessionOut: &session)
        var picture: CVImageBuffer?
        VTDecompressionSessionDecodeFrame(try XCTUnwrap(session), sampleBuffer: try XCTUnwrap(sample), flags: [], infoFlagsOut: nil) { _, _, buffer, _, _ in picture = buffer }
        let buffer = try XCTUnwrap(picture)
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let wide = CVPixelBufferGetWidth(buffer), high = CVPixelBufferGetHeight(buffer)
        func value(_ plane: Int, _ x: Int) -> Double {
            let line = CVPixelBufferGetBaseAddressOfPlane(buffer, plane)! + ((high / 2) >> plane) * CVPixelBufferGetBytesPerRowOfPlane(buffer, plane)
            return Double(line.assumingMemoryBound(to: UInt16.self)[x] >> 6)
        }
        return (0 ..< 4).map { field in
            let x = (wide * (2 * field + 1) / 8) & ~1
            // The numbers of BT.709, or of BT.2020 for HDR.
            let (forBlue, forRed, partRed, partBlue) = range == .standard ? (1.8556, 1.5748, 0.2126, 0.0722) : (1.8814, 1.4746, 0.2627, 0.0593)
            let gray = (value(0, x) - 64) / 876, blue = gray + forBlue * (value(1, x) - 512) / 896, red = gray + forRed * (value(1, x + 1) - 512) / 896
            return SIMD3(red, (gray - partRed * red - partBlue * blue) / (1 - partRed - partBlue), blue)
        }
    }

    func testAFilmInHDRHasTheRightColoursWithoutIt() async throws {
        try needsAnEncoder()
        let paper = 0.5807, colors = [SIMD3(paper, paper, paper), SIMD3(0.5, 0.25, 0.2), SIMD3(0.2, 0.3, 0.55), SIMD3(0.75, 0.7, 0.6)]
        for (range, kind, transfer) in [(Conversion.Range.pq, "HDR10", "smpte2084"), (.hlg, "HLG", "arib-std-b67")] {
            let film = try await fields(colors, range), file = folder.appending(path: "made-\(kind).ts")
            let server = try FakeServer { _ in .data(film) }
            let original = MediaSource(id: "f", container: "mp4", size: 900_000_000, runTimeTicks: 20_000_000, mediaStreams: [MediaStream(index: 0, type: "Video", codec: "hevc", width: 1280, height: 720, bitDepth: 10, averageFrameRate: 24, videoRange: "HDR", videoRangeType: kind, colorTransfer: transfer)])
            for size in [DownloadSize.hd, .sd] {
                try? FileManager.default.removeItem(at: file)
                let conversion = try XCTUnwrap(Conversion(size, of: original))
                let end = await Converter().run(.init(url: server.url.appending(path: "stream.mp4"), conversion: conversion, track: nil, file: file, seconds: 2)) { _ in }
                XCTAssertEqual(end, .finished)
                for (made, original) in zip(try self.colors(in: file), colors) {
                    let wanted = ColorTable.color(original, range)
                    for part in 0 ..< 3 { XCTAssertEqual(made[part], wanted[part], accuracy: 0.025, "\(kind) \(size) \(original) became \(made) and not \(wanted)") }
                }
            }
        }
    }

    /// What stays in HDR is only made smaller. The video hardware changes the colours of a film when it isn't told what they are.
    func testAFilmThatStaysInHDRKeepsItsColours() async throws {
        try needsAnEncoder()
        let colors = [SIMD3(0.5807, 0.5807, 0.5807), SIMD3(0.5, 0.25, 0.2), SIMD3(0.2, 0.3, 0.55), SIMD3(0.75, 0.7, 0.6)]
        for (range, kind, transfer) in [(Conversion.Range.pq, "HDR10", "smpte2084"), (.hlg, "HLG", "arib-std-b67")] {
            let film = folder.appending(path: "film-\(kind).mp4"), file = folder.appending(path: "kept-\(kind).ts")
            try (try await fields(colors, range)).write(to: film)
            let original = MediaSource(id: "f", container: "mp4", size: 900_000_000, runTimeTicks: 20_000_000, mediaStreams: [MediaStream(index: 0, type: "Video", codec: "hevc", width: 1280, height: 720, bitDepth: 10, averageFrameRate: 24, videoRange: "HDR", videoRangeType: kind, colorTransfer: transfer)])
            let conversion = try XCTUnwrap(Conversion(.sd, of: original, keepsHDR: true))
            try await useHardware(.init(url: film, conversion: conversion, track: nil, file: file, seconds: 2))
            XCTAssertEqual(try pictures(file).count, 48)
            for (made, original) in zip(try self.colors(in: file, range), colors) { for part in 0 ..< 3 { XCTAssertEqual(made[part], original[part], accuracy: 0.01, "\(kind) \(original) became \(made)") } }
        }
    }

    /// The same table in two forms: mpv reads it from a file, and the video hardware's pictures go through it here.
    func testBothColourTablesAreTheSame() throws {
        func buffer(_ kind: OSType) throws -> CVPixelBuffer { var made: CVPixelBuffer?; CVPixelBufferCreate(nil, 64, 64, kind, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &made); return try XCTUnwrap(made) }
        let from = try buffer(kCVPixelFormatType_444YpCbCr10BiPlanarVideoRange), to = try buffer(kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange), grid = ColorTable.grid(for: .pq)
        // Colours that are in the table as they are, in every order of red, green and blue.
        let colors: [SIMD3<Double>] = [SIMD3(18, 18, 18), SIMD3(19, 10, 3), SIMD3(3, 10, 19), SIMD3(6, 22, 13), SIMD3(13, 6, 22), SIMD3(22, 6, 16), SIMD3(10, 19, 3), SIMD3(0, 0, 0), SIMD3(32, 32, 32)]
        for color in colors.map({ $0 / 32 }) {
            let gray = 0.2627 * color.x + 0.678 * color.y + 0.0593 * color.z, blue = (color.z - gray) / 1.8814, red = (color.x - gray) / 1.4746
            let stored = [64 + 876 * gray, 512 + 896 * blue, 512 + 896 * red].map { UInt16($0.rounded()) << 6 }
            CVPixelBufferLockBaseAddress(from, [])
            for y in 0 ..< 64 {
                let one = (CVPixelBufferGetBaseAddressOfPlane(from, 0)! + y * CVPixelBufferGetBytesPerRowOfPlane(from, 0)).assumingMemoryBound(to: UInt16.self), two = (CVPixelBufferGetBaseAddressOfPlane(from, 1)! + y * CVPixelBufferGetBytesPerRowOfPlane(from, 1)).assumingMemoryBound(to: UInt16.self)
                for x in 0 ..< 64 { (one[x], two[2 * x], two[2 * x + 1]) = (stored[0], stored[1], stored[2]) }
            }
            CVPixelBufferUnlockBaseAddress(from, [])
            grid.apply(from, to: to)
            CVPixelBufferLockBaseAddress(to, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(to, .readOnly) }
            func value(_ plane: Int, _ x: Int) -> Double { Double((CVPixelBufferGetBaseAddressOfPlane(to, plane)! + 20 * CVPixelBufferGetBytesPerRowOfPlane(to, plane)).assumingMemoryBound(to: UInt16.self)[x] >> 6) }
            let wanted = ColorTable.color(color, .pq), light = 0.2126 * wanted.x + 0.7152 * wanted.y + 0.0722 * wanted.z
            // What's stored has steps as well, and strong colours change a lot from one to the next.
            XCTAssertEqual(value(0, 30), 64 + 876 * light, accuracy: 4, "\(color)")
            XCTAssertEqual(value(1, 30), 512 + 896 * (wanted.z - light) / 1.8556, accuracy: 4, "\(color)")
            XCTAssertEqual(value(1, 31), 512 + 896 * (wanted.x - light) / 1.5748, accuracy: 4, "\(color)")
        }
    }

    // MARK: Who does the work

    private func job(_ url: URL, _ name: String, seconds: Double, isLarge: Bool = false) throws -> Converter.Job {
        let (width, height) = isLarge ? Self.large : Self.small
        let original = MediaSource(id: "f", container: "mp4", size: 900_000_000, runTimeTicks: Int64(seconds * ticksPerSecond), mediaStreams: [
            MediaStream(index: 0, type: "Video", codec: "h264", width: width, height: height, bitDepth: 8, averageFrameRate: 24, videoRange: "SDR"), MediaStream(index: 1, type: "Audio", codec: "aac", channels: 1)])
        let conversion = try XCTUnwrap(Conversion(.sd, of: original))
        // A large one is also made smaller.
        XCTAssertEqual(conversion.isScaled, isLarge)
        return .init(url: url, conversion: conversion, track: conversion.track(in: original), file: folder.appending(path: name), seconds: seconds, waits: [1, 1])
    }

    /// The same film in both kinds of file is taken apart into the same pictures and sound.
    func testMP4AndMatroskaAreTakenApartAlike() async throws {
        let film = try await video(seconds: 6), url = folder.appending(path: "original.mp4"), other = folder.appending(path: "original.mkv")
        XCTAssertFalse(film.isEmpty)
        let first = try Film.open(FilmSource(url), sound: 1)
        XCTAssertTrue(first is MP4File)
        var parts: [FilmPart] = []
        while let part = try first.next() { parts.append(part) }
        let pictures = parts.filter(\.isPicture)
        XCTAssertEqual(pictures.count, 144)
        XCTAssertEqual(pictures.map(\.time).sorted(), (0 ..< 144).map { $0 * 3750 })
        XCTAssertTrue(try XCTUnwrap(pictures.first).isKey)
        XCTAssertGreaterThan(parts.count - pictures.count, 270)

        try Matroska.write(pictures, format: first.format, sound: parts.filter { !$0.isPicture }, head: XCTUnwrap(first.soundHead), to: other)
        let second = try Film.open(FilmSource(other), sound: 1)
        XCTAssertTrue(second is MatroskaFile)
        var again: [FilmPart] = []
        while let part = try second.next() { again.append(part) }
        XCTAssertEqual(again.filter(\.isPicture).map(\.data), pictures.map(\.data))
        XCTAssertEqual(again.filter(\.isPicture).map(\.isKey), pictures.map(\.isKey))
        // Its times are whole milliseconds.
        XCTAssertLessThanOrEqual(zip(again.filter(\.isPicture), pictures).map { abs($0.time - $1.time) }.max() ?? 100, 45)
        XCTAssertEqual(again.count, parts.count)
        XCTAssertEqual(CMVideoFormatDescriptionGetDimensions(second.format).width, Int32(Self.small.width))
        // The file says more about its colours than its pictures do.
        XCTAssertEqual(CMFormatDescriptionGetExtension(second.format, extensionKey: kCMFormatDescriptionExtension_MasteringDisplayColorVolume) as? Data, Matroska.screen)

        for film in [first, second] {
            try film.move(to: 90000 * 4 + 1234)
            let next = try XCTUnwrap(sequence(state: film, next: { try? $0.next() }).first(where: \.isPicture))
            XCTAssertTrue(next.isKey)
            XCTAssertLessThanOrEqual(next.time, 90000 * 4 + 1234)
        }
    }

    /// The same film as MP4 and as MKV, in the tests' folder.
    private func both(seconds: Int, later: Int64 = 0, without early: Int64 = 0, soundFirst: Bool = false, keys: Int? = nil, chapters: [Matroska.Chapter] = [], change: (inout [FilmPart]) -> Void = { _ in }) async throws -> (mp4: URL, mkv: URL) {
        _ = try await video(seconds: seconds, keys: keys)
        let url = folder.appending(path: "original.mp4"), other = folder.appending(path: "original.mkv"), film = try Film.open(FilmSource(url), sound: 1)
        var parts: [FilmPart] = []
        while var part = try film.next() { part.time += later; parts.append(part) }
        change(&parts)
        try Matroska.write(parts.filter { $0.isPicture && $0.time >= early }, format: film.format, sound: parts.filter { !$0.isPicture }, head: XCTUnwrap(film.soundHead), soundFirst: soundFirst, chapters: chapters, to: other)
        return (url, other)
    }

    /// Whatever is in a file, the app has to live through it. It would open the same one again at the next start.
    func testDamagedFilesDoNoHarm() async throws {
        let files = try await both(seconds: 3), url = folder.appending(path: "damaged")
        var state: UInt64 = 7
        func random(_ limit: Int) -> Int { state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407; return Int(state >> 33) % limit }
        var whole = 0, broken = 0
        for file in [files.mp4, files.mkv] {
            let good = try Data(contentsOf: file)
            // What an MP4 says about itself is at its end here, and an MKV has it at the start.
            let index = good.range(of: Data("moov".utf8))?.lowerBound ?? 0, length = file == files.mp4 ? good.count - index : 1500
            for round in 0 ..< 400 {
                var data = good
                for _ in 0 ... random(4) {
                    let place = round % 4 == 0 ? random(good.count - 8) : index + random(length - 8), worst: [UInt8] = [0xFF, 0x7F, 0x80, 0, 1]
                    for part in 0 ..< [1, 2, 4, 8][random(4)] { data[place + part] = round % 2 == 0 ? worst[random(5)] : UInt8(random(256)) }
                }
                try data.write(to: url)
                do {
                    let film = try Film.open(FilmSource(url), sound: 1)
                    try film.move(to: film.origin + FilmPart.second * 2)
                    var count = 0
                    while try film.next() != nil { count += 1; if count > 5000 { break } }
                    whole += 1
                } catch is FilmError { broken += 1 }
            }
        }
        XCTAssertGreaterThan(whole, 50)
        XCTAssertGreaterThan(broken, 50)
    }

    /// Files that play in another order than they're stored in, which only mpv knows about.
    func testOddFilesAreLeftToMpv() async throws {
        let good = try Data(contentsOf: try await both(seconds: 8).mp4), url = folder.appending(path: "odd.mp4")
        /// Changes the numbers of one table of a track, counted from the end of its name.
        func change(_ name: String, track: Int, _ at: Int, to value: UInt32) throws -> Data {
            var data = good, from = good.startIndex
            for _ in 0 ... track { from = try XCTUnwrap(data.range(of: Data(name.utf8), in: from ..< data.endIndex)).upperBound }
            withUnsafeBytes(of: value.bigEndian) { data.replaceSubrange((from + at) ..< (from + at + 4), with: $0) }
            return data
        }
        func problem(_ data: Data) throws -> String {
            try data.write(to: url)
            do {
                let film = try Film.open(FilmSource(url), sound: 1)
                while try film.next() != nil {}
                return ""
            } catch let FilmError.unsupported(reason) { return reason }
        }
        let sound = try XCTUnwrap(good.range(of: Data("soun".utf8))).lowerBound, picture = try XCTUnwrap(good.range(of: Data("vide".utf8))).lowerBound, track = sound > picture ? 1 : 0
        XCTAssertEqual(try problem(good), "")
        XCTAssertEqual(try problem(change("stts", track: track, 12, to: 0xFFFF_FC17)), "Its times go back.")
        XCTAssertEqual(try problem(change("stsc", track: track, 16, to: 2)), "It changes in the middle.")
        XCTAssertEqual(try problem(change("stts", track: track, 12, to: 4096)), "Its pictures and its sound are far apart.")
        // How long the first part is that's played.
        XCTAssertEqual(try problem(change("elst", track: 1 - track, 8, to: 600)), "Parts of it are left out.")
        // The last picture is bigger than any can be, or longer than what's left. It was left out, and nobody noticed.
        for size: UInt32 in [0x7FFF_FFFF, 0x0200_0000] { XCTAssertEqual(try problem(change("stsz", track: 1 - track, 12 + 4 * (8 * 24 - 1), to: size)), "It ends too early.") }
        // Filmed upright with a phone and copied to the other kind of file, which has its own way to say so.
        try good.write(to: url)
        let film = try Film.open(FilmSource(url), sound: 1), other = folder.appending(path: "turned.mkv")
        var parts: [FilmPart] = []
        while let part = try film.next() { parts.append(part) }
        for (turned, reason) in [(-90.0, "It's shown turned."), (0, "")] {
            try Matroska.write(parts.filter(\.isPicture), format: film.format, sound: parts.filter { !$0.isPicture }, head: XCTUnwrap(film.soundHead), turned: turned, to: other)
            XCTAssertEqual(try problem(Data(contentsOf: other)), reason)
        }
    }

    /// Damage in the middle of a film looked like its end, and half of it counted as the whole.
    func testADamagedPlaceIsNotTheEnd() async throws {
        try needsAnEncoder()
        let url = try await both(seconds: 40).mkv
        var data = try Data(contentsOf: url), places: [Int] = [], from = data.startIndex
        while let next = data.range(of: Data([0x1F, 0x43, 0xB6, 0x75, 0x01]), in: from ..< data.endIndex) { places.append(next.lowerBound); from = next.upperBound }
        XCTAssertGreaterThan(places.count, 4)
        // One of the pictures says that it's longer than all that's left.
        let middle = places[places.count / 2], block = try XCTUnwrap(data.range(of: Data([0xA3, 0x01]), in: middle ..< data.endIndex)).lowerBound
        data.replaceSubrange((block + 1) ..< (block + 9), with: [0x01, 0x7F, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF] as [UInt8])
        try data.write(to: url)
        let job = try job(url, "damaged.ts", seconds: 40), end = await Converter().run(job) { _ in }
        XCTAssertEqual(end, .finished)
        XCTAssertGreaterThan(try XCTUnwrap(TransportFile.ends(job.file).video), 38)
        XCTAssertGreaterThan(try pictures(job.file).count, 800)
    }

    /// The video hardware leaves out a damaged picture without a word. It can have more to show for mpv, so that goes on from the first one.
    func testADamagedPictureIsForMPV() async throws {
        try needsAnEncoder()
        /// So many pictures towards the end say that they're longer than they are. No other needs them, because the next one always stands on its own.
        func film(_ name: String, seconds: Int, damaged count: Int) async throws -> URL {
            let film = try await both(seconds: seconds, keys: 12) { parts in
                let places = parts.indices.filter { parts[$0].isPicture }, last = zip(places, places.dropFirst()).filter { !parts[$0].isKey && parts[$1].isKey }.map(\.0)
                XCTAssertGreaterThan(last.count, count)
                for place in last.suffix(count) { parts[place].data = Data([0x7F, 0xFF, 0xFF, 0xFF]) + parts[place].data.dropFirst(4) }
            }
            let url = folder.appending(path: name + ".mkv")
            try FileManager.default.moveItem(at: film.mkv, to: url)
            return url
        }
        try await useHardware(job(film("good", seconds: 3, damaged: 0), "good.ts", seconds: 3))
        for (seconds, count) in [(3, 1), (40, 1), (40, 40), (40, 60)] {
            let name = "\(count) of \(seconds) s", url = try await film(name, seconds: seconds, damaged: count)
            func job(_ kind: String) throws -> Converter.Job { try self.job(url, name + kind + ".ts", seconds: Double(seconds)) }
            let slow = try job("slow"), part = try job("part"), whole = try job("whole")
            let alone = await Converter(usesHardware: false).run(slow) { _ in }
            XCTAssertEqual(alone, .finished, name)
            do {
                try await FilmConverter(part, from: 0, adding: nil).run()
                XCTFail("\(name): \(try seconds * 24 - pictures(part.file).count) are missing")
            } catch { XCTAssertEqual(error as? FilmError, .damaged, "\(name): \(error)") }
            // Everything up to there, and nothing after it.
            let begun = try pictures(part.file)
            XCTAssertLessThan(zip(begun, begun.dropFirst()).map { $1 - $0 }.max() ?? 0, 0.05, name)
            XCTAssertLessThan(begun.count, seconds * 24 - count * 12 + 12, name)
            let converter = Converter(), end = await converter.run(whole) { _ in }
            XCTAssertEqual(end, .finished, name)
            XCTAssertTrue(converter.isDamaged, "or the hardware would only find the same one again each time it goes on")
            let made = try pictures(whole.file), wanted = try pictures(slow.file)
            XCTAssertGreaterThanOrEqual(wanted.count, seconds * 24 - count, name)
            XCTAssertEqual(made.count, wanted.count, name)
            XCTAssertEqual(zip(made, wanted).map { abs($0 - $1) }.max() ?? 1, 0, accuracy: 0.002, name)
        }
    }

    /// None of its pictures can be read, and it's so short that this looked like one that ends a little early.
    func testAShortFilmWithoutPicturesIsNotDone() async throws {
        try needsAnEncoder()
        let url = try await both(seconds: 4) { parts in for place in parts.indices where parts[place].isPicture { parts[place].data = Data([0x7F, 0xFF, 0xFF, 0xFF]) + parts[place].data.dropFirst(4) } }.mkv
        for usesHardware in [true, false] {
            for hasSound in [true, false] {
                var job = try job(url, "none.ts", seconds: 4)
                if !hasSound { job.track = nil }
                let end = await Converter(usesHardware: usesHardware).run(job) { _ in }
                if case .failed = end {} else { XCTFail("\(end) \(usesHardware) \(hasSound)") }
                XCTAssertFalse(FileManager.default.fileExists(atPath: job.file.path))
            }
        }
    }

    /// A film that was cut from a longer one can keep its times. mpv counts from its start, and what one of the two began the other goes on with.
    func testAFilmThatDoesNotBeginAtZero() async throws {
        try needsAnEncoder()
        let url = try await both(seconds: 12, later: 10 * FilmPart.second).mkv, one = try job(url, "hardware.ts", seconds: 12), other = try job(url, "mpv.ts", seconds: 12)
        XCTAssertEqual(try Film.open(FilmSource(url), sound: 1).origin, 10 * FilmPart.second)
        try await useHardware(one)
        let end = await Converter(usesHardware: false).run(other) { _ in }
        XCTAssertEqual(end, .finished)
        // The film doesn't say how its pictures have to be put in order, and mpv left out the second one.
        try checkPictures(one.file, seconds: 12)
        try checkPictures(other.file, seconds: 12)
        XCTAssertEqual(try XCTUnwrap(TransportFile.ends(one.file).audio), try XCTUnwrap(TransportFile.ends(other.file).audio), accuracy: 0.1)
    }

    /// With a lot of sound before the first picture, nobody found out that there are pictures, and it began anew each time.
    func testAFilmWhosePicturesComeLaterGoesOn() async throws {
        try needsAnEncoder()
        let url = try await both(seconds: 24, without: 3 * FilmPart.second, soundFirst: true).mkv, job = try job(url, "later.ts", seconds: 24)
        try await useHardware(job)
        XCTAssertEqual(try Film.open(FilmSource(url), sound: 1).origin, 0)
        let made = try Data(contentsOf: job.file), tracks = TransportFile.tracks(in: made)
        XCTAssertNotNil(tracks.video)
        let first = try XCTUnwrap(try TransportFile.cut(job.file)), size = try Data(contentsOf: job.file).count
        XCTAssertGreaterThan(first, 14)
        // A server that's gone for a while is asked again and again. That mustn't take a few seconds each time.
        for _ in 0 ..< 3 { XCTAssertEqual(try TransportFile.cut(job.file), first) }
        XCTAssertEqual(try Data(contentsOf: job.file).count, size)
        // The same when it breaks off again before there are new pictures and the sound to go with them.
        for track in [tracks.video, tracks.audio] {
            let part = (0 ..< made.count / TransportFile.size).filter { TransportFile.Packet(made, $0)?.track == track }.suffix(400).reduce(Data()) { $0 + made[$1 * TransportFile.size ..< ($1 + 1) * TransportFile.size] }
            let file = try FileHandle(forWritingTo: job.file)
            try file.seekToEnd()
            try file.write(contentsOf: part)
            try file.close()
            XCTAssertEqual(try TransportFile.cut(job.file), first)
            XCTAssertEqual(try Data(contentsOf: job.file).count, size)
        }
        var starts: [Double] = []
        let end = await Converter().run(job) { starts.append($0) }
        XCTAssertEqual(end, .finished)
        XCTAssertEqual(try XCTUnwrap(starts.first), first)
        // The pictures before the first whole one can't be shown.
        let film = try Film.open(FilmSource(url), sound: 1)
        var wanted: [FilmPart] = []
        while let part = try film.next() { if part.isPicture, part.isKey || !wanted.isEmpty { wanted.append(part) } }
        XCTAssertGreaterThan(wanted.count, 24 * 20)
        XCTAssertEqual(try pictures(job.file).count, wanted.count)
    }

    /// It's stopped before it has begun, such as when the server's address changes in that moment.
    func testStoppedBeforeItBegins() throws {
        let source = FilmSource(URL(string: "http://127.0.0.1:9/film")!)
        source.stop()
        XCTAssertThrowsError(try source.open()) { XCTAssertEqual($0 as? FilmError, .stopped) }
    }

    func testTheHardwareTakesBothKindsOfFile() async throws {
        try needsAnEncoder()
        _ = try await video(seconds: 6, isLarge: true)
        let url = folder.appending(path: "original.mp4"), other = folder.appending(path: "original.mkv"), film = try Film.open(FilmSource(url), sound: 1)
        var parts: [FilmPart] = []
        while let part = try film.next() { parts.append(part) }
        try Matroska.write(parts.filter(\.isPicture), format: film.format, sound: parts.filter { !$0.isPicture }, head: XCTUnwrap(film.soundHead), to: other)
        for url in [url, other] {
            let job = try job(url, url.pathExtension + ".ts", seconds: 6, isLarge: true)
            try await useHardware(job)
            XCTAssertEqual(try pictures(job.file).count, 144)
            let ends = TransportFile.ends(job.file)
            XCTAssertEqual(try XCTUnwrap(ends.video), 6 - 1 / 24, accuracy: 0.01)
            XCTAssertEqual(try XCTUnwrap(ends.audio), 6, accuracy: 0.1)
        }
    }

    /// Some servers only send a file from the start to the end. mpv can do with that.
    func testMpvTakesWhatTheHardwareCannot() async throws {
        try needsAnEncoder()
        let film = try await video(seconds: 6, isLarge: true), server = try FakeServer { _ in .whole(film) }, job = try job(server.url.appending(path: "stream.mp4"), "whole.ts", seconds: 6, isLarge: true)
        do { try await FilmConverter(job, from: 0, adding: nil).run(); XCTFail("It has nothing to read from") } catch FilmError.unsupported {}
        let end = await Converter().run(job) { _ in }
        XCTAssertEqual(end, .finished)
        XCTAssertEqual(try pictures(job.file).count, 144)
    }

    /// How far a film was when it last got any further.
    private final class Last { var place = -1.0, moved = Date() }

    /// Stops one that stands still for a minute, which is a fault as well.
    private func convert(_ job: Converter.Job, usesHardware: Bool = true, progress: @escaping (Double) -> Void = { _ in }) async -> Converter.End {
        let converter = Converter(usesHardware: usesHardware), last = Last()
        let watch = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                if Date().timeIntervalSince(last.moved) > 60 { converter.stop() }
            }
        }
        defer { watch.cancel() }
        return await converter.run(job) { place in
            if place != last.place { (last.place, last.moved) = (place, Date()) }
            progress(place)
        }
    }

    /// FFmpeg tells only the oldest player in the app what goes wrong. Here that's one that never gets anything to play, as music would be one.
    private func besideAnotherPlayer(_ work: () async throws -> Void) async throws {
        var ends: [Int32] = [0, 0]
        XCTAssertEqual(pipe(&ends), 0)
        let nowhere = open("/dev/null", O_WRONLY)
        let player = MPVConverter(url: URL(string: "fd://\(ends[0])")!, options: ["vid": "no", "aid": "1", "of": "mpegts", "oac": "aac"], output: nowhere)
        let run = Task { await player.run() }
        try await Task.sleep(for: .seconds(1))
        var problem: (any Error)?
        do { try await work() } catch { problem = error }
        player.stop()
        close(ends[1])
        _ = await run.value
        close(ends[0])
        close(nowhere)
        if let problem { throw problem }
    }

    /// mpv goes on when its encoder doesn't take a picture, and only a line in its log says so.
    func testMpvStopsWhereAPictureIsMissing() async throws {
        try needsAnEncoder()
        _ = try await video(seconds: 4)
        // This encoder takes no second picture for the same moment. It takes none from before the last one either, but that's how the film is, and it will be the same each time.
        try await besideAnotherPlayer {
            for (name, times, wanted) in [("same", "PREV_OUTPTS+1", MPVConverter.End.leftOut), ("back", "PTS-1/TB", MPVConverter.End.finished)] {
                let writer = try TransportWriter(folder.appending(path: name + ".ts"), adding: nil)
                let options = ["of": "mpegts", "orawts": "yes", "aid": "no", "ovc": "mpeg4", "ovcopts": "b=2000000", "vf": "lavfi=[setpts='if(between(N,48,52),\(times),PTS)',format=yuv420p]"]
                let end = await MPVConverter(url: folder.appending(path: "original.mp4"), options: options, output: writer.input).run()
                await writer.close()
                XCTAssertEqual(end, wanted, name)
            }
        }
    }

    /// The lines are mpv's and FFmpeg's own. Nothing here can take the video hardware away.
    func testWhichLinesSayThatPicturesAreMissing() {
        func end(_ lines: (source: String, text: String)...) -> MPVConverter.End? {
            var gaps = MPVConverter.Gaps()
            for line in lines { gaps.read(line.text, from: line.source) }
            return gaps.end
        }
        XCTAssertEqual(end(("vo/lavc", "error encoding at 12.5")), .leftOut)
        XCTAssertEqual(end(("ffmpeg", "hevc_videotoolbox: Error encoding frame: -12912")), .leftOut)
        XCTAssertEqual(end(("ffmpeg", "hevc_videotoolbox: Error flushing frames: -12903")), .leftOut)
        XCTAssertEqual(end(("ffmpeg", "hevc_videotoolbox: VT session restarted because of a kVTInvalidSessionErr error.")), .leftOut)
        XCTAssertEqual(end(("vd", "Error while decoding frame (hardware decoding)!")), .unread)
        // That was before the place it begins at.
        var early = MPVConverter.Gaps()
        early.read("Error while decoding frame (hardware decoding)!", from: "vd") { false }
        XCTAssertNil(early.end)
        // Without the hardware it's damaged, and stays that way. So does the sound.
        XCTAssertNil(end(("vd", "Error while decoding frame!")))
        XCTAssertNil(end(("ao/lavc", "error encoding at 12.5")))
        // There was no picture at all.
        XCTAssertNil(end(("vo/lavc", "error encoding at EOF")))
        let back = ("cplayer", "Invalid video timestamp: 12.500000 -> 3.000000")
        XCTAssertNil(end(back, ("vo/lavc", "error encoding at 3"), ("vo/lavc", "error encoding at 12.5")))
        XCTAssertEqual(end(back, ("vo/lavc", "error encoding at 12.5417")), .leftOut)
    }

    /// The system can take the encoder away without anyone saying what was in it, such as when the app leaves the screen.
    func testWhatTheEncoderMayHaveLostIsMadeAgain() async throws {
        try needsAnEncoder()
        let job = try job(try await both(seconds: 40).mkv, "doubt.ts", seconds: 40), converter = Converter(usesHardware: false)
        var places: [Double] = [], asked: Double?
        let end = await converter.run(job) { place in
            places.append(place)
            if asked == nil, place > 11 { asked = place; converter.doubt() }
        }
        XCTAssertEqual(end, .finished)
        let back = zip(places, places.dropFirst()).filter { $1 < $0 }.map(\.1)
        XCTAssertEqual(back.count, 1, "it goes back once")
        XCTAssertLessThan(try XCTUnwrap(back.first), try XCTUnwrap(asked) - 9)
        try checkPictures(job.file, seconds: 40)
    }

    /// To mpv a connection that breaks looks like the end of the film. In the same place each time, it looked like a film that's shorter than the server says.
    func testAFilmWithAPartMissingIsNotDone() async throws {
        try needsAnEncoder()
        // Decoders leave out this part of a picture. It makes the film about 30 MB long, so that it's asked for in several pieces.
        let filler = withUnsafeBytes(of: UInt32(60_000).bigEndian) { Data($0) } + Data([0x0C]) + Data(repeating: 0xFF, count: 59_998) + Data([0x80])
        let film = try Data(contentsOf: try await both(seconds: 20) { parts in for place in parts.indices where parts[place].isPicture { parts[place].data += filler } }.mkv)
        // The compiler takes too long over all of this in a closure.
        func check() async throws {
            // The server can't read a part in the middle, but what comes after it. Or it breaks off so close to the end that the film could be over.
            let breaks: [(Int, Int, Int, Int)] = [(2, 3, 3, 4), (37, 40, 1, 1), (39, 40, 1, 1)]
            for (part, parts, next, nexts) in breaks {
                let limit = film.count * part / parts, rest = film.count * next / nexts
                let isBack = Flag(), server = try FakeServer { request in isBack.isSet || request.start > rest ? .data(film) : .cut(film, after: limit) }
                let job = try self.job(server.url.appending(path: "stream.mkv"), "\(limit).ts", seconds: 20), end = await convert(job, usesHardware: false)
                XCTAssertEqual(end, .brokeOff("The connection broke."), "\(limit) of \(film.count)")
                // What's there is kept, and the rest comes later.
                isBack.isSet = true
                var starts: [Double] = []
                let again = await convert(job, usesHardware: false) { starts.append($0) }
                XCTAssertEqual(again, .finished)
                XCTAssertGreaterThan(try XCTUnwrap(starts.first), 2)
                try checkPictures(job.file, seconds: 20)
            }
            // It's only gone for a moment. The film goes on by itself, and nothing is made again.
            let restored = Flag(), limit = film.count * 37 / 40, recovering = try FakeServer { request in
                if restored.isSet || request.start > limit { return .data(film) }
                guard request.start == limit else { return .cut(film, after: limit) }
                restored.isSet = true
                return .status(503)
            }
            let resumed = try self.job(recovering.url.appending(path: "stream.mkv"), "recovered.ts", seconds: 20)
            var places: [Double] = []
            let result = await convert(resumed, usesHardware: false) { places.append($0) }
            XCTAssertTrue(restored.isSet)
            XCTAssertEqual(result, .finished)
            XCTAssertTrue(zip(places, places.dropFirst()).allSatisfy { $0 <= $1 })
            try checkPictures(resumed.file, seconds: 20)
            // A file that really is shorter than advertised still finishes.
            let shorter = try self.job(recovering.url.appending(path: "stream.mkv"), "shorter.ts", seconds: 20.5)
            let complete = await convert(shorter, usesHardware: false)
            XCTAssertEqual(complete, .finished)
            try checkPictures(shorter.file, seconds: 20)
            // Before the first picture it looked like one that can't be converted.
            let early = try FakeServer { _ in .cut(film, after: 3000) }
            for hasSound in [true, false] {
                var job = try self.job(early.url.appending(path: "stream.mkv"), "early.ts", seconds: 20)
                if !hasSound { job.track = nil }
                let end = await convert(job, usesHardware: false)
                XCTAssertEqual(end, .brokeOff("The connection broke."), "\(hasSound)")
            }
        }
        try await besideAnotherPlayer(check)
    }

    /// Nearly every film ends a little before the server says, and some have no length at all. The end was made again then, and a connection that broke meanwhile took something from a film that was whole.
    func testAFilmThatEndsBeforeItsTimeIsLeftAsItIs() async throws {
        try needsAnEncoder()
        let film = try Data(contentsOf: try await both(seconds: 7).mkv), server = try FakeServer { _ in .data(film) }
        for seconds in [7.5, 60, 0] {
            let job = try job(server.url.appending(path: "stream.mkv"), "\(seconds).ts", seconds: seconds)
            var places: [Double] = []
            let end = await convert(job, usesHardware: false) { places.append($0) }
            XCTAssertEqual(end, .finished, "\(seconds)")
            XCTAssertTrue(zip(places, places.dropFirst()).allSatisfy { $0 <= $1 }, "nothing is made again")
            // It was never cut to go on from somewhere.
            XCTAssertEqual(getxattr(job.file.path, "dev.moulik.Bloom.cut", nil, 0, 0, 0), -1)
            try checkPictures(job.file, seconds: 7)
        }
    }

    /// A film can say in which order to play its chapters, and that some are in other files. mpv then opened it a second time, which counted as a connection that broke. The copy has all that's in the film, in its own order.
    func testChaptersLeaveNothingOut() async throws {
        try needsAnEncoder()
        let film = try Data(contentsOf: try await both(seconds: 8, chapters: [(4, 8, false), (0, 2, true)]).mkv), server = try FakeServer { _ in .data(film) }
        let job = try job(server.url.appending(path: "stream.mkv"), "chapters.ts", seconds: 8), end = await convert(job, usesHardware: false)
        XCTAssertEqual(end, .finished)
        try checkPictures(job.file, seconds: 8)
    }

    /// A reply that always breaks off in the same place close to the end looked like the end of the film as well. Shorter ones may work.
    func testAConnectionThatAlwaysBreaksInOnePlaceIsNotTheEnd() async throws {
        try needsAnEncoder()
        let film = try Data(contentsOf: try await both(seconds: 20).mkv)
        for (partsWork, seconds) in [(true, 20.0), (false, 20), (false, 0)] {
            let isBack = Flag(), server = try FakeServer { request in isBack.isSet || partsWork && request.isForAPart ? .data(film) : .cut(film, after: film.count * 39 / 40) }
            let job = try job(server.url.appending(path: "stream.mkv"), "\(partsWork) \(seconds).ts", seconds: seconds)
            var end = await convert(job, usesHardware: false)
            if !partsWork {
                XCTAssertEqual(end, .brokeOff("The connection broke."), "\(seconds)")
                XCTAssertGreaterThan(try pictures(job.file).count, 400)
                isBack.isSet = true
                end = await convert(job, usesHardware: false)
            }
            XCTAssertEqual(end, .finished, "\(partsWork), \(seconds)")
            try checkPictures(job.file, seconds: 20)
        }
    }

    /// mpv begins a little before the place it goes on from. When the film breaks off in between, it shows the last picture it has, and the whole copy was thrown away because that one didn't belong there.
    func testAConnectionThatBreaksBeforeThePlaceTakesNothing() async throws {
        try needsAnEncoder()
        // The pictures at eight seconds need all the ones before.
        let film = try await video(seconds: 14, isIndexFirst: true, keys: 240), limit = Flag.Value(film.count), server = try FakeServer { _ in .cut(film, after: limit.value) }
        for hasSound in [true, false] {
            var job = try job(server.url.appending(path: "stream.mp4"), "\(hasSound).ts", seconds: 14)
            if !hasSound { job.track = nil }
            limit.value = film.count
            let whole = await convert(job, usesHardware: false), times = try pictures(job.file)
            XCTAssertEqual(whole, .finished)
            XCTAssertEqual(times.count, 336)
            // It broke off somewhere after nine seconds.
            try interrupt(job.file, after: 0.75)
            let place = try XCTUnwrap(try TransportFile.cut(job.file)), kept = try Data(contentsOf: job.file)
            XCTAssertGreaterThan(place, 7)
            for share in [0.3, 0.4, 0.5] {
                limit.value = Int(Double(film.count) * share)
                let end = await convert(job, usesHardware: false)
                XCTAssertEqual(end, .brokeOff("The connection broke."), "\(hasSound), \(share)")
                XCTAssertEqual(try Data(contentsOf: job.file), kept, "\(hasSound), \(share)")
            }
            limit.value = film.count
            var starts: [Double] = []
            let end = await convert(job, usesHardware: false) { starts.append($0) }
            XCTAssertEqual(end, .finished)
            XCTAssertEqual(starts.first, place)
            let again = try pictures(job.file)
            XCTAssertEqual(again.count, times.count)
            XCTAssertEqual(zip(again, times).map { abs($0 - $1) }.max() ?? 1, 0, accuracy: 0.002)
        }
    }

    /// Some servers send nothing but whole files. mpv can't go on in the middle of one, so it began at the start again, and the film was in there twice.
    func testAServerThatOnlySendsWholeFilesGivesNoFilmTwice() async throws {
        try needsAnEncoder()
        let film = try Data(contentsOf: try await both(seconds: 12).mkv), limit = film.count * 19 / 20, isBroken = Flag(), times = Flag.Value(0)
        let server = try FakeServer { request in
            guard request.path.contains("unmeasured") else { return isBroken.isSet ? .cutWhole(film, after: limit) : .whole(film) }
            if !request.isForAPart { times.value += 1 }
            return .unmeasured(times.value == 1 ? Data(film.prefix(limit)) : film)
        }, url = server.url.appending(path: "stream.mkv")
        // It's a little shorter than the server says.
        let whole = try job(url, "whole.ts", seconds: 12.5)
        var places: [Double] = []
        let end = await convert(whole, usesHardware: false) { places.append($0) }
        XCTAssertEqual(end, .finished)
        XCTAssertTrue(zip(places, places.dropFirst()).allSatisfy { $0 <= $1 }, "nothing is made again")
        try checkPictures(whole.file, seconds: 12)
        // One that broke off begins again.
        for usesHardware in [true, false] {
            let job = try job(url, "\(usesHardware).ts", seconds: 12)
            try FileManager.default.copyItem(at: whole.file, to: job.file)
            try interrupt(job.file, after: 2.0 / 3)
            var starts: [Double] = []
            let end = await convert(job, usesHardware: usesHardware) { starts.append($0) }
            XCTAssertEqual(end, .finished, "\(usesHardware)")
            XCTAssertGreaterThan(try XCTUnwrap(starts.first), 2)
            XCTAssertTrue(starts.contains(0))
            try checkPictures(job.file, seconds: 12)
        }
        // It always goes away shortly before the end.
        isBroken.isSet = true
        let part = try job(url, "part.ts", seconds: 12), broken = await convert(part, usesHardware: false)
        XCTAssertEqual(broken, .brokeOff("The connection broke."))
        // Another one doesn't even say how long the file is. The first time it goes away shortly before the end, and that looks just like it.
        let unmeasured = try job(server.url.appending(path: "unmeasured.mkv"), "unmeasured.ts", seconds: 12.5), first = await convert(unmeasured, usesHardware: false)
        XCTAssertEqual(first, .brokeOff("The connection broke."))
        let last = await convert(unmeasured, usesHardware: false)
        XCTAssertEqual(last, .finished)
        try checkPictures(unmeasured.file, seconds: 12)
    }

    /// Without the length of a film, all its pictures can have come before the last of its sound. That copy counted as whole, and one that broke off at once as a film that can't be converted.
    func testAFilmIsOnlyWholeWithAllItsSound() async throws {
        try needsAnEncoder()
        func film(soundUntil end: Int64) async throws -> Data {
            try Data(contentsOf: try await both(seconds: 12) { parts in parts.removeAll { !$0.isPicture && $0.time >= end * FilmPart.second } }.mkv)
        }
        let whole = try await film(soundUntil: 12), short = try await film(soundUntil: 9), silent = try await film(soundUntil: -1)
        // Its index and the last second of its sound are at the end.
        let cut = Data(whole.prefix(whole.count * 19 / 20)), broken = Converter.End.brokeOff("The connection broke.")
        let answers: [(name: String, first: Data, second: Data, end: Converter.End)] = [
            ("cut", cut, whole, broken), ("less first", short, whole, broken), ("less later", whole, short, broken),
            ("silent first", silent, whole, broken), ("silent later", whole, silent, broken),
            ("nothing first", Data(), whole, broken), ("nothing later", whole, Data(), broken),
            ("ends early", short, short, .finished), ("whole", whole, whole, .finished),
        ]
        for answer in answers {
            let times = Flag.Value(0), server = try FakeServer { request in
                if !request.isForAPart { times.value += 1 }
                return .unmeasured(times.value == 2 ? answer.second : answer.first)
            }
            let job = try job(server.url.appending(path: "stream.mkv"), answer.name + ".ts", seconds: 12), end = await convert(job, usesHardware: false)
            XCTAssertEqual(end, answer.end, answer.name)
            guard answer.end == .finished else { continue }
            XCTAssertEqual(times.value, 2, answer.name)
            try checkPictures(job.file, seconds: 12)
            XCTAssertEqual(try XCTUnwrap(TransportFile.ends(job.file).audio), answer.name == "whole" ? 12 : 9, accuracy: 0.1, answer.name)
        }
    }

    /// Everything a film is made from comes in order and once, and one that breaks off is no film.
    func testAWholeFileIsReadFromStartToEnd() throws {
        let film = (0 ..< 40).reduce(into: Data()) { $0 += Data(repeating: UInt8($1), count: 1 << 20) }, limit = 30 << 20, server = try FakeServer { request in
            switch request.path {
            case "/unmeasured": .unmeasured(film)
            case "/chunks": .chunked(film, after: nil)
            case "/cut": .cutWhole(film, after: limit)
            case "/cut-chunks": .chunked(film, after: limit)
            case "/moved": .moved("/elsewhere")
            default: .whole(film)
            }
        }
        for name in ["whole", "unmeasured", "chunks", "cut", "cut-chunks", "moved"] {
            let source = WholeFilm(server.url.appending(path: name)), isCut = name.hasPrefix("cut"), buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: 300_000, alignment: 1)
            defer { source.cancel(); buffer.deallocate() }
            try source.open()
            XCTAssertEqual(source.byteCount, ["whole", "cut", "moved"].contains(name) ? Int64(film.count) : .max, name)
            var read = Data()
            do {
                while read.count <= film.count, case let count = try source.read(at: Int64(read.count), into: buffer), count > 0 { read += buffer[..<count] }
                XCTAssertFalse(isCut, name)
                XCTAssertEqual(read.count, film.count, name)
            } catch {
                XCTAssertTrue(isCut, "\(name): \(error)")
                XCTAssertLessThan(read.count, film.count, name)
            }
            XCTAssertGreaterThan(read.count, 0, name)
            XCTAssertTrue(read == film.prefix(read.count), name)
            // There's no way back.
            XCTAssertThrowsError(try source.read(at: 0, into: buffer))
            XCTAssertEqual(server.requests(to: "/" + name).count, 1, name)
        }
    }

    /// Only what's certainly the end is the end of a film.
    func testAnAnswerThatMakesNoSenseIsNotTheEnd() throws {
        // What comes after the first line, and how many bytes of a film that is.
        let answers: [(String, Int?)] = [
            ("Transfer-Encoding: chunked\r\n\r\n3;name=value\r\nabc\r\n2 \r\nde\r\n0;last\r\nName: value\r\n\r\n", 5),
            ("Transfer-Encoding: chunked\r\n\r\n3\r\nabc\r\n0\r\n\r\n", 3),
            ("Transfer-Encoding: chunked\r\n\r\n3\r\nabc\r\n0junk\r\n\r\n", nil),
            ("Transfer-Encoding: chunked\r\n\r\n3\r\nabc\r\n-0\r\n\r\n", nil),
            ("Transfer-Encoding: chunked\r\n\r\n3\r\nabc\r\n;last\r\n\r\n", nil),
            ("Transfer-Encoding: chunked\r\n\r\n3\r\nabc\r\n0\r\n", nil),
            ("Transfer-Encoding: chunked\r\n\r\n3\r\nabc\r\n0\r\nName: value\r\n", nil),
            ("Transfer-Encoding: chunked\r\n\r\n3\r\nabc0\r\n\r\n", nil),
            ("Transfer-Encoding: chunked\r\n\r\n3\r\nabcde\r\n0\r\n\r\n", nil),
            ("Transfer-Encoding: chunked\r\n\r\n3\r\nab", nil),
            ("X-Empty:\r\nContent-Length: 5\r\n\r\nabcde", 5),
            ("Content-Length: 6\r\n\r\nabcde", nil),
            ("Content-Length: 5x\r\n\r\nabcde", nil),
            ("Content-Length: -5\r\n\r\nabcde", nil),
            ("Content-Length: 5\r\nContent-Length: 6\r\n\r\nabcde", nil),
            ("Transfer-Encoding: gzip, chunked\r\n\r\n3\r\nabc\r\n0\r\n\r\n", nil),
            ("Content-Le", nil),
        ]
        for (number, (answer, count)) in answers.enumerated() {
            let server = try FakeServer { _ in .raw("HTTP/1.1 200 X\r\nConnection: close\r\n" + answer) }, source = WholeFilm(server.url.appending(path: "film"), patience: 5), buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: 100, alignment: 1)
            defer { source.cancel(); buffer.deallocate() }
            var read = 0
            do {
                try source.open()
                while read < 100, case let more = try source.read(at: Int64(read), into: buffer), more > 0 { read += more }
                XCTAssertEqual(read, count, "\(number)")
            } catch { XCTAssertNil(count, "\(number): \(error)") }
        }
    }

    /// A server that goes quiet isn't the end of a film, and it can be left at any time.
    func testAWholeFileThatStopsComingIsNotTheEnd() throws {
        let film = Data(count: 1 << 20), server = try FakeServer { _ in .stuck(film, after: 500_000) }
        for isStopped in [true, false] {
            let source = WholeFilm(server.url.appending(path: "film"), patience: isStopped ? 30 : 2), buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: 100_000, alignment: 1), began = Date()
            defer { source.cancel(); buffer.deallocate() }
            try source.open()
            if isStopped { DispatchQueue.global().asyncAfter(deadline: .now() + 1) { source.cancel() } }
            var read = 0
            do {
                while read <= film.count, case let count = try source.read(at: Int64(read), into: buffer), count > 0 { read += count }
                XCTFail("It came to an end at \(read)")
            } catch { XCTAssertEqual(error as? FilmError == .stopped, isStopped, "\(error)") }
            XCTAssertLessThanOrEqual(read, 500_000)
            XCTAssertLessThan(Date().timeIntervalSince(began), 20)
        }
    }

    /// When a server says that a film is elsewhere, the sign-in only goes along if that's the same server.
    func testTheSignInStaysWithItsServer() throws {
        let film = Data(count: 1000), other = try FakeServer { _ in .whole(film) }, port = try XCTUnwrap(other.url.port)
        let server = try FakeServer { request in
            switch request.path {
            case "/here": .moved("/film")
            case "/port": .moved("http://127.0.0.1:\(port)/film")
            case "/name": .moved("http://localhost:\(port)/film")
            default: .whole(film)
            }
        }
        for name in ["here", "port", "name"] {
            let source = WholeFilm(server.url.appending(path: name), header: "Authorization: secret")
            defer { source.cancel() }
            try source.open()
            XCTAssertEqual(source.byteCount, 1000, name)
        }
        XCTAssertEqual(server.requests.map(\.authorization), ["secret", "secret", "secret", "secret"])
        XCTAssertEqual(other.requests.map(\.path), ["/film", "/film"])
        XCTAssertEqual(other.requests.map(\.authorization), [nil, nil])
    }

    /// mpv looks for the index at the end of a film first. When that doesn't come, everything before it still does.
    func testWhatDoesNotComeIsOnlyMissingThere() throws {
        let film = (0 ..< 30).reduce(into: Data()) { $0 += Data(repeating: UInt8($1), count: 1 << 20) }, limit = film.count * 39 / 40, server = try FakeServer { _ in .cut(film, after: limit) }
        let source = ConversionStream(server.url.appending(path: "film"), waits: [0]), buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: 100_000, alignment: 1)
        defer { source.cancel(); buffer.deallocate() }
        try source.open()
        XCTAssertEqual(source.byteCount, Int64(film.count))
        XCTAssertThrowsError(try source.read(at: Int64(film.count) - 1000, into: buffer)) { XCTAssertTrue($0 is MPVStreamGap, "\($0)") }
        var read = Data()
        do {
            while read.count <= film.count, case let count = try source.read(at: Int64(read.count), into: buffer), (1 ... buffer.count).contains(count) { read += buffer[..<count] }
            XCTFail("It came to an end at \(read.count)")
        } catch { XCTAssertTrue(error is MPVStreamGap, "\(error)") }
        XCTAssertGreaterThan(read.count, limit - 20_000)
        XCTAssertLessThanOrEqual(read.count, limit)
        XCTAssertTrue(read == film.prefix(read.count))
        source.cancel()
        XCTAssertThrowsError(try source.read(at: 0, into: buffer)) { XCTAssertEqual($0 as? FilmError, .stopped) }
    }

    /// mpv could skip a part that doesn't come and go on behind it, and that would be missing in the copy.
    func testNothingComesAfterAMissingPart() throws {
        let film = Data(count: 30 << 20), piece = 4 << 20, server = try FakeServer { $0.range?.hasPrefix("bytes=\(3 * piece)-") == true ? .status(503) : .data(film) }
        let source = ConversionStream(server.url.appending(path: "film"), waits: [0]), buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: 100_000, alignment: 1)
        defer { source.cancel(); buffer.deallocate() }
        try source.open()
        XCTAssertGreaterThan(try source.read(at: Int64(5 * piece), into: buffer), 0)
        for part in [3, 5] { XCTAssertThrowsError(try source.read(at: Int64(part * piece), into: buffer)) { XCTAssertTrue($0 is MPVStreamGap, "\($0)") } }
        XCTAssertGreaterThan(try source.read(at: Int64(2 * piece), into: buffer), 0)
    }

    /// Some films have all their sound after the pictures, and mpv goes from one to the other for each picture. Everything that was on its way was thrown away and asked for again each time.
    func testGoingBackAndForthAsksForNothingTwice() throws {
        let film = (0 ..< 40).reduce(into: Data()) { $0 += Data(repeating: UInt8($1), count: 1 << 20) }, piece = 4 << 20, server = try FakeServer { _ in .data(film) }
        // More comes with each read than is needed, so the next one of its kind is a little further back again. Both kinds get to the end of a piece on the way.
        let size = 700, rounds = 300, before = size * rounds / 2, first = piece - before, far = 7 * piece - before / 2, near = 2 * piece - before / 2
        for (name, places) in [("far", [first, far]), ("near", [first, near])] {
            let source = ConversionStream(server.url.appending(path: name), waits: [0]), buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: 32 << 10, alignment: 1)
            defer { source.cancel(); buffer.deallocate() }
            try source.open()
            for round in 0 ..< rounds {
                for place in places {
                    var offset = place + round * size
                    let end = offset + size
                    while offset < end {
                        let count = try source.read(at: Int64(offset), into: buffer)
                        guard (1 ... buffer.count).contains(count) else { return XCTFail("\(count) bytes at \(offset), \(name)") }
                        XCTAssertTrue(Data(buffer.prefix(count)) == film[offset ..< offset + count], "\(name), \(offset)")
                        offset += count
                    }
                }
            }
            // There are ten pieces, and up to two places to read at.
            XCTAssertLessThanOrEqual(server.requests(to: "/" + name).count, 24, name)
        }
    }

    /// Where a film breaks off, the decoder still gives out what it has, and some pictures before the last can be missing. Without sound, a copy went on right from the last one.
    func testWithoutSoundTheLastPictureIsNoPlaceToGoOnFrom() async throws {
        try needsAnEncoder()
        var job = try job(try await both(seconds: 9).mkv, "silent.ts", seconds: 9)
        job.track = nil
        let end = await convert(job, usesHardware: false)
        XCTAssertEqual(end, .finished)
        let data = try Data(contentsOf: job.file), video = TransportFile.tracks(in: data).video, limit = 8.02 + TransportFile.offset
        // The one at eight seconds needs none of the others.
        let next = try XCTUnwrap((0 ..< data.count / TransportFile.size).first { TransportFile.Packet(data, $0).map { $0.track == video && ($0.time ?? 0) > limit } == true })
        try data.prefix(next * TransportFile.size).write(to: job.file)
        XCTAssertEqual(try pictures(job.file).last ?? 0, 8 + TransportFile.offset, accuracy: 0.02)
        XCTAssertEqual(try XCTUnwrap(try TransportFile.cut(job.file)), 4, accuracy: 0.1)
    }

    /// The sound can be further ahead in a film than the pictures. The copy then went on right from the last picture as well.
    func testSoundThatIsAheadMakesTheLastPictureNoBetter() async throws {
        try needsAnEncoder()
        let job = try job(try await both(seconds: 10).mkv, "ahead.ts", seconds: 10), end = await convert(job, usesHardware: false)
        XCTAssertEqual(end, .finished)
        let data = try Data(contentsOf: job.file), video = TransportFile.tracks(in: data).video
        var part = Data(), isLater = false
        for place in 0 ..< data.count / TransportFile.size {
            let packet = try XCTUnwrap(TransportFile.Packet(data, place))
            if packet.track == video, let time = packet.time { isLater = time > 8.2 + TransportFile.offset }
            if packet.track != video || !isLater { part += data[place * TransportFile.size ..< (place + 1) * TransportFile.size] }
        }
        try part.write(to: job.file)
        // There's one at eight seconds that needs none of the others.
        let ends = TransportFile.ends(job.file)
        XCTAssertEqual(try XCTUnwrap(ends.video), 8.2, accuracy: 0.05)
        XCTAssertGreaterThan(try XCTUnwrap(ends.audio), 9.5)
        XCTAssertEqual(try XCTUnwrap(try TransportFile.cut(job.file)), 4, accuracy: 0.1)
    }

    /// There's one place to read at, so mpv can't have it twice.
    func testAFilmIsHandedOverOnce() throws {
        let handover = FilmHandover(ConversionStream(folder))
        _ = try handover.take()
        XCTAssertThrowsError(try handover.take())
    }

    /// While the system takes the video hardware away, a new encoder would go the same way.
    func testNothingBeginsWhileTheHardwareIsTakenAway() async throws {
        try needsAnEncoder()
        let film = try Data(contentsOf: try await both(seconds: 3).mkv), server = try FakeServer { _ in .data(film) }
        let job = try job(server.url.appending(path: "stream.mkv"), "later.ts", seconds: 3), converter = Converter(usesHardware: false)
        // It happens to the one before, and the next one begins right after that.
        var asked = ContinuousClock.now
        Converter(usesHardware: false).doubt()
        let run = Task { await converter.run(job) { _ in } }
        try await Task.sleep(for: .seconds(1))
        var isQuiet = server.requests.isEmpty
        // On a busy machine that can last longer.
        if ContinuousClock.now - asked < .seconds(2) { XCTAssertTrue(isQuiet, "the next one") }
        // Someone comes back before it's over.
        asked = ContinuousClock.now
        converter.doubt()
        try await Task.sleep(for: .seconds(1.5))
        isQuiet = server.requests.isEmpty
        if ContinuousClock.now - asked < .seconds(2) { XCTAssertTrue(isQuiet, "once more") }
        let end = await run.value
        XCTAssertEqual(end, .finished)
        try checkPictures(job.file, seconds: 3)
    }

    /// The system can take the decoder away, or the connection breaks in the middle of a picture. Only one that can't be read twice is damaged, and without the hardware the rest takes much longer.
    func testOnlyADamagedPictureIsReadWithoutTheHardware() async throws {
        try needsAnEncoder()
        try await useHardware(job(try await both(seconds: 3).mkv, "good.ts", seconds: 3))
        func film(isDamaged: Bool) async throws -> Data {
            try Data(contentsOf: try await both(seconds: 40, keys: 12) { parts in
                guard isDamaged else { return }
                // No other needs it, because the next one stands on its own.
                let places = parts.indices.filter { parts[$0].isPicture && parts[$0].time > 20 * FilmPart.second }
                guard let place = zip(places, places.dropFirst()).first(where: { !parts[$0].isKey && parts[$1].isKey })?.0 else { return XCTFail("There's no such picture") }
                parts[place].data = Data([0x7F, 0xFF, 0xFF, 0xFF]) + parts[place].data.dropFirst(4)
            }.mkv)
        }
        let good = try await film(isDamaged: false), bad = try await film(isDamaged: true)
        for isLasting in [false, true] {
            let isGood = Flag(), server = try FakeServer { _ in .data(isGood.isSet ? good : bad) }
            let job = try job(server.url.appending(path: "stream.mkv"), "\(isLasting).ts", seconds: 40), converter = Converter(usesHardware: false)
            var last = 0.0, times = 0
            let end = await converter.run(job) { place in
                // It goes back a little each time it stops at that picture.
                if place < last {
                    times += 1
                    if !isLasting { isGood.isSet = true }
                }
                last = place
            }
            XCTAssertEqual(end, .finished)
            XCTAssertEqual(converter.readsAlone, isLasting)
            // On a busy machine it can take a moment longer until it's clear that it's the same one.
            if isLasting { XCTAssertGreaterThanOrEqual(times, 2) } else { XCTAssertEqual(times, 1) }
            let made = try pictures(job.file)
            XCTAssertEqual(made.count, 960, accuracy: isLasting ? 1 : 0)
            XCTAssertLessThan(zip(made, made.dropFirst()).map { $1 - $0 }.max() ?? 1, isLasting ? 0.1 : 0.05)
        }
    }

    /// What comes after missing pictures goes as well. Nobody would notice the gap until the film is watched.
    func testWhatComesAfterAGapIsMadeAgain() async throws {
        try needsAnEncoder()
        let job = try job(try await both(seconds: 14).mkv, "gap.ts", seconds: 14), end = await convert(job)
        XCTAssertEqual(end, .finished)
        let made = try Data(contentsOf: job.file), whole = try pictures(job.file), video = TransportFile.tracks(in: made).video
        XCTAssertEqual(whole.count, 336)
        var rest = Data(), isLost = false
        for place in 0 ..< made.count / TransportFile.size {
            let part = try XCTUnwrap(TransportFile.Packet(made, place))
            if part.track == video, let time = part.time { isLost = (9 ..< 9.5).contains(time - TransportFile.offset) }
            if part.track != video || !isLost { rest += made[place * TransportFile.size ..< (place + 1) * TransportFile.size] }
        }
        try rest.write(to: job.file)
        XCTAssertEqual(try pictures(job.file).count, 324)
        XCTAssertEqual(try XCTUnwrap(TransportFile.cut(job.file, before: 8.9)), 8, accuracy: 0.1)
        var starts: [Double] = []
        let again = await convert(job) { starts.append($0) }
        XCTAssertEqual(again, .finished)
        XCTAssertEqual(try XCTUnwrap(starts.first), 8, accuracy: 0.1)
        let times = try pictures(job.file)
        XCTAssertEqual(times.count, whole.count)
        XCTAssertEqual(zip(times, whole).map { abs($0 - $1) }.max() ?? 1, 0, accuracy: 0.002)
    }

    /// A copy without its sound would only be noticed once it's watched somewhere without the server.
    func testAFilmWhoseSoundCannotBeReadFails() async throws {
        try needsAnEncoder()
        var film = try Data(contentsOf: try await both(seconds: 6).mkv)
        try film.replaceSubrange(XCTUnwrap(film.range(of: Data("A_AAC".utf8))), with: Data("A_XYZ".utf8))
        let unknown = folder.appending(path: "unknown.mkv")
        try film.write(to: unknown)
        // This one can be opened, but there's nothing to hear in it.
        let damaged = try await both(seconds: 6) { parts in for place in parts.indices where !parts[place].isPicture { parts[place].data = MatroskaFile.cluster(at: 0, Data(repeating: 0xFF, count: 200)) } }.mkv
        for url in [unknown, damaged] {
            // The server can be wrong about how long it is. That's no broken connection, which would be tried again and again.
            for (usesHardware, seconds) in [(true, 6.0), (false, 6.0), (false, 60.0)] {
                let job = try job(url, "silent.ts", seconds: seconds), end = await convert(job, usesHardware: usesHardware)
                XCTAssertEqual(end, .failed("The sound of this video can't be converted."), "\(url.lastPathComponent), \(usesHardware), \(seconds)")
                XCTAssertFalse(FileManager.default.fileExists(atPath: job.file.path))
            }
        }
    }

    /// Up to 0.1.13 a film whose sound couldn't be read became a copy without it. One of those that's half done would have gone on that way.
    func testACopyThatBeganWithoutItsSoundBeginsAgain() async throws {
        try needsAnEncoder()
        let url = try await both(seconds: 6).mkv
        for usesHardware in [true, false] {
            var job = try job(url, "\(usesHardware).ts", seconds: 6)
            let track = job.track
            job.track = nil
            let begun = await convert(job, usesHardware: usesHardware)
            XCTAssertEqual(begun, .finished)
            XCTAssertNotNil(TransportFile.tracks(of: job.file).video)
            XCTAssertNil(TransportFile.tracks(of: job.file).audio)
            job.track = track
            var starts: [Double] = []
            let end = await convert(job, usesHardware: usesHardware) { starts.append($0) }
            XCTAssertEqual(end, .finished)
            XCTAssertEqual(starts.first, 0)
            XCTAssertEqual(try XCTUnwrap(TransportFile.ends(job.file).audio), 6, accuracy: 0.1)
        }
    }

    /// When the first sound in a converted file is heard.
    private func firstSound(_ url: URL) throws -> Double? {
        let data = try Data(contentsOf: url), audio = TransportFile.tracks(in: data).audio
        return (0 ..< data.count / TransportFile.size).lazy.compactMap { TransportFile.Packet(data, $0) }.first { $0.track == audio && $0.time != nil }?.time.map { $0 - TransportFile.offset }
    }

    /// The sound of a film can begin long after its pictures. Until then it looks like one without any.
    func testASoundThatBeginsLaterIsKept() async throws {
        try needsAnEncoder()
        for isDamaged in [false, true] { try await besideAnotherPlayer {
            var lost = 0
            let url = try await both(seconds: 8, keys: 12) { parts in
                parts.removeAll { !$0.isPicture && $0.time < 5 * FilmPart.second }
                // The first pictures can't be read either, and that's the first thing mpv complains about.
                let places = parts.indices.filter { parts[$0].isPicture }, second = places.dropFirst().first { parts[$0].isKey } ?? 0
                guard isDamaged else { return }
                for place in places where place < second { parts[place].data = Data([0x7F, 0xFF, 0xFF, 0xFF]) + parts[place].data.dropFirst(4); lost += 1 }
            }.mkv
            let film = try Data(contentsOf: url), isBack = Flag(), server = try FakeServer { _ in isBack.isSet ? .data(film) : .cut(film, after: film.count / 3) }
            // The connection breaks before it begins, which isn't the fault of the sound. It breaks in the same place each time.
            let broken = try job(server.url.appending(path: "stream.mkv"), "broken.ts", seconds: 8)
            let first = await convert(broken, usesHardware: false)
            XCTAssertEqual(first, .brokeOff("The connection broke."), "\(isDamaged)")
            isBack.isSet = true
            let whole = try job(url, "whole.ts", seconds: 8)
            for job in [broken, whole] {
                let end = await convert(job, usesHardware: false)
                XCTAssertEqual(end, .finished, "\(isDamaged)")
                XCTAssertEqual(try pictures(job.file).count, 192 - lost)
                XCTAssertEqual(try XCTUnwrap(firstSound(job.file)), 5, accuracy: 0.1)
                XCTAssertEqual(try XCTUnwrap(TransportFile.ends(job.file).audio), 8, accuracy: 0.1)
                try FileManager.default.removeItem(at: job.file)
            }
        } }
    }

    /// mpv keeps 64 MB of a film in memory. A sound that begins after that looked like one that never comes.
    func testASoundAfterManyBigPicturesIsKept() async throws {
        try needsAnEncoder()
        // Decoders leave out this part of a picture. It only takes space.
        let size = withUnsafeBytes(of: UInt32(800_000).bigEndian) { Data($0) }, filler = size + Data([0x0C]) + Data(repeating: 0xFF, count: 799_998) + Data([0x80])
        let url = try await both(seconds: 5) { parts in
            parts.removeAll { !$0.isPicture && $0.time < 4 * FilmPart.second }
            for place in parts.indices where parts[place].isPicture && parts[place].time < 4 * FilmPart.second { parts[place].data += filler }
        }.mkv
        XCTAssertGreaterThan(try Data(contentsOf: url, options: .alwaysMapped).count, 72 << 20)
        let job = try job(url, "big.ts", seconds: 5), end = await convert(job, usesHardware: false)
        XCTAssertEqual(end, .finished)
        try checkPictures(job.file, seconds: 5)
        XCTAssertEqual(try XCTUnwrap(firstSound(job.file)), 4, accuracy: 0.1)
        XCTAssertEqual(try XCTUnwrap(TransportFile.ends(job.file).audio), 5, accuracy: 0.1)
    }

    /// The sound of a film can end before its pictures. Going on right there, mpv found none, and what was there was thrown away.
    func testAFilmWhoseSoundEndsEarlyGoesOn() async throws {
        try needsAnEncoder()
        // The converted film has a place to go on from at eight seconds.
        for last in [8.0, 8.03] {
            let url = try await both(seconds: 12) { parts in parts.removeAll { !$0.isPicture && Double($0.time) >= last * Double(FilmPart.second) } }.mkv
            let whole = try job(url, "whole.ts", seconds: 12), end = await convert(whole, usesHardware: false)
            XCTAssertEqual(end, .finished)
            let made = try Data(contentsOf: whole.file)
            try checkPictures(whole.file, seconds: 12)
            // It broke off a second before the end.
            let video = TransportFile.tracks(in: made).video, limit = 11 + TransportFile.offset
            let place = try XCTUnwrap((0 ..< made.count / TransportFile.size).first { place in TransportFile.Packet(made, place).map { $0.track == video && $0.time ?? 0 > limit } == true })
            for usesHardware in [true, false] {
                let job = try job(url, "\(last) \(usesHardware).ts", seconds: 12)
                try made.prefix(place * TransportFile.size).write(to: job.file)
                var starts: [Double] = []
                let end = await convert(job, usesHardware: usesHardware) { starts.append($0) }
                XCTAssertEqual(end, .finished, "\(last), \(usesHardware)")
                // At eight seconds there would be a moment of it left, or none.
                XCTAssertEqual(try XCTUnwrap(starts.first), 4, accuracy: 0.1)
                try checkPictures(job.file, seconds: 12)
                XCTAssertEqual(try XCTUnwrap(TransportFile.ends(job.file).audio), try XCTUnwrap(TransportFile.ends(whole.file).audio), accuracy: 0.1)
            }
        }
    }

    /// The hardware doesn't keep more than 20 seconds of pictures in memory to wait for it.
    func testTheHardwareDoesNotWaitForeverForTheSound() async throws {
        try needsAnEncoder()
        let url = try await both(seconds: 26) { parts in parts.removeAll { !$0.isPicture && $0.time < 23 * FilmPart.second } }.mkv, job = try job(url, "late.ts", seconds: 26)
        try await useHardware(job)
        XCTAssertEqual(try pictures(job.file).count, 624)
        XCTAssertEqual(try XCTUnwrap(firstSound(job.file)), 23, accuracy: 0.1)
        XCTAssertEqual(try XCTUnwrap(TransportFile.ends(job.file).audio), 26, accuracy: 0.1)
        let end = await Converter().run(job) { _ in }
        XCTAssertEqual(end, .finished)
    }

    /// Waits for as long as the film gets any further, because where the project is checked there's no video hardware and it can take minutes. One that stands still is a fault.
    private func inTime(_ downloads: Downloads, _ condition: () -> Bool) async -> Bool {
        let start = Date()
        var share = downloads.progress(for: "film"), moved = start
        while !condition() {
            let now = downloads.progress(for: "film")
            if now != share { (share, moved) = (now, .now) }
            guard Date().timeIntervalSince(moved) < 120, Date().timeIntervalSince(start) < 900 else { return false }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return true
    }

    /// Tells one that's too slow from one that stands still or began again.
    private func standing(_ downloads: Downloads, _ server: FakeServer) -> String {
        "\(downloads.entries.first?.failed ?? "No problem"), \(Int((downloads.progress(for: "film") ?? 0) * 100))% done, asked for \(server.requests(to: "/Videos/film/stream.mp4").count) times, waits for \(downloads.pauses)"
    }

    /// The film ends in the middle because the server is gone, and what's there stays.
    func testALostConnectionLosesNothing() async throws {
        try needsAnEncoder()
        let film = try await video(seconds: 40, isIndexFirst: true), server = try server(film, seconds: 40), isGone = Flag(), stream = #"{"Id":"film","Name":"Film","Type":"Movie","RunTimeTicks":400000000,"MediaSources":[{"Id":"film","Container":"mp4","Size":900000000,"RunTimeTicks":400000000,\#(streams)}]}"#
        let broken = try FakeServer { request in
            if request.path.contains("/stream") { return isGone.isSet ? .status(503) : .cut(film, after: film.count * 2 / 3) }
            return request.path.contains("/Images/") || request.path.contains("/Subtitles/") ? .status(404) : .json(stream)
        }
        let downloads = Downloads(folder: folder.appending(path: "downloads"))
        downloads.account = "one"
        downloads.waits = [0.1, 0.1]
        downloads.isAway = true
        downloads.add([Item(id: "film", type: "Movie")], size: .sd, client: client(broken))
        let hasAsked = await inTime(downloads) { broken.requests(to: "/Videos/film/stream.mp4").count > 2 }
        XCTAssertTrue(hasAsked, standing(downloads, broken))
        let hasBegun = await inTime(downloads) { downloads.conversions?.share ?? 0 > 0 }
        XCTAssertTrue(hasBegun, standing(downloads, broken))
        isGone.isSet = true
        try await Task.sleep(for: .seconds(1))
        XCTAssertNil(downloads.entries.first?.failed, "nobody looks, so it goes on trying")
        XCTAssertTrue(downloads.hasToConvert)
        XCTAssertTrue(downloads.pauses.isEmpty)
        XCTAssertLessThan(try XCTUnwrap(downloads.conversions).share, 1)
        // Home again, or the server is back at another address.
        downloads.connect(client(server))
        let isDone = await inTime(downloads) { downloads.file(for: "film") != nil }
        XCTAssertTrue(isDone, standing(downloads, server))
        XCTAssertEqual(try pictures(XCTUnwrap(downloads.file(for: "film"))).count, 960)
        XCTAssertEqual(downloads.conversions?.hasFailed, false)
    }

    func testWhatIsDoneAboutOneThatBrokeOff() {
        func next(_ tried: Int, away: Bool = false, taken: Bool = false) -> Downloads.Next { Downloads.next(tried: tried, isAway: away, isTakenAway: taken, waits: [2, 10, 30]) }
        // The connection: it waits longer each time, and only gives up when someone can see it.
        XCTAssertEqual((0 ... 3).map { next($0) }, [.again(after: 2), .again(after: 10), .again(after: 30), .ends])
        XCTAssertEqual((0 ... 4).map { next($0, away: true) }, [.again(after: 2), .again(after: 10), .again(after: 30), .again(after: 30), .again(after: 30)])
        // The hardware: at once, because leaving the app only breaks what was going on. If the system keeps it, the rest waits.
        XCTAssertEqual((0 ... 3).map { next($0, away: true, taken: true) }, [.again(after: 0), .again(after: 2), .again(after: 10), .rests])
        XCTAssertEqual(next(3, taken: true), .ends)
    }

    private let streams = #""MediaStreams":[{"Index":0,"Type":"Video","Codec":"h264","Width":320,"Height":180,"AverageFrameRate":24},{"Index":1,"Type":"Audio","Codec":"aac","Channels":1},{"Index":2,"Type":"Subtitle","Codec":"subrip","IsTextSubtitleStream":true}]"#

    private func server(_ film: Data, seconds: Int, claims: Int? = nil, isLarge: Bool = false) throws -> FakeServer {
        let streams = isLarge ? streams.replacing(#""Width":320,"Height":180"#, with: #""Width":1280,"Height":720"#) : streams
        return try FakeServer { request in
            if request.path.contains("/Subtitles/") { return .data(Data("1\n00:00:01,000 --> 00:00:02,000\nHello\n".utf8)) }
            if request.path.contains("/stream") { return .data(film) }
            if request.path.contains("/Images/") { return .status(404) }
            let ticks = (claims ?? seconds) * 10_000_000
            return .json(#"{"Id":"film","Name":"Film","Type":"Movie","RunTimeTicks":\#(ticks),"MediaSources":[{"Id":"film","Container":"mp4","Size":900000000,"RunTimeTicks":\#(ticks),\#(streams)}]}"#)
        }
    }

    private func client(_ server: FakeServer) -> JellyfinClient { JellyfinClient(base: server.url, token: "t", userID: "11111111", version: "12.4.0") }

    /// Like closing the app partway through, leaving the source information on the file.
    private func interrupt(_ url: URL, after share: Double) throws {
        let file = try FileHandle(forWritingTo: url)
        defer { try? file.close() }
        let size = try file.seekToEnd()
        try file.truncate(atOffset: UInt64(Double(size) * share))
    }

    func testAChangedFilmCannotContinueAPartialCopy() async throws {
        try needsAnEncoder()
        let film = try await video(seconds: 8, keys: 48), changed = Flag()
        let server = try FakeServer { _ in
            if !changed.isSet { return .file(film, breaksAt: nil) }
            return .raw("HTTP/1.1 206 X\r\nContent-Range: bytes 0-127/\(film.count)\r\nContent-Length: 128\r\nLast-Modified: Tue, 22 Dec 2026 10:00:00 GMT\r\nETag: \"two\"\r\nConnection: close\r\n\r\n" + String(repeating: "x", count: 128))
        }
        let first = try job(server.url.appending(path: "film.mp4"), "first.ts", seconds: 8)
        let made = await convert(first)
        XCTAssertEqual(made, .finished)
        // An older version left a usable cut without recording which file it came from.
        var old = first, bytes = try Data(contentsOf: first.file)
        old.file = folder.appending(path: "old.ts")
        guard bytes.count >= TransportFile.size * 4 else { return XCTFail("There is no partial copy") }
        bytes[TransportFile.size * 4 - 1] ^= 1
        try bytes.write(to: old.file)
        XCTAssertGreaterThan(try XCTUnwrap(TransportFile.cut(old.file)), 0)
        var oldStarts: [Double] = []
        let restarted = await convert(old) { oldStarts.append($0) }
        XCTAssertEqual(restarted, .finished)
        XCTAssertEqual(oldStarts.first, 0)
        try checkPictures(old.file, seconds: 8)

        let place = try XCTUnwrap(TransportFile.cut(first.file))
        XCTAssertGreaterThan(place, 0)
        // A new converter after relaunch can still resume the same film.
        var same = first, starts: [Double] = []
        same.file = folder.appending(path: "same.ts")
        try FileManager.default.copyItem(at: first.file, to: same.file)
        let resumed = await convert(same) { starts.append($0) }
        XCTAssertEqual(resumed, .finished)
        XCTAssertEqual(starts.first, place)
        try checkPictures(same.file, seconds: 8)

        changed.isSet = true
        for hardware in [true, false] {
            var copy = first
            copy.file = folder.appending(path: "changed-\(hardware).ts")
            try FileManager.default.copyItem(at: first.file, to: copy.file)
            let end = await convert(copy, usesHardware: hardware)
            XCTAssertEqual(end, .changed)
            XCTAssertFalse(FileManager.default.fileExists(atPath: copy.file.path))
        }
    }

    func testChangingDecodersCannotChangeTheFilm() async throws {
        // The first reader doesn't recognise this film. The second gets a different one, of the very same length.
        for whole in [false, true] {
            let first = Flag()
            let server = try FakeServer { _ in
                let again = first.isSet
                first.isSet = true
                let head = again && whole ? "200 OK" : "206 X\r\nContent-Range: bytes 0-127/128"
                return .raw("HTTP/1.1 \(head)\r\nContent-Length: 128\r\nETag: \"\(again ? "two" : "one")\"\r\nConnection: close\r\n\r\n" + String(repeating: "x", count: 128))
            }
            let job = try job(server.url.appending(path: "film.mp4"), "fallback-\(whole).ts", seconds: 8)
            let end = await convert(job)
            XCTAssertEqual(end, .changed)
            XCTAssertFalse(FileManager.default.fileExists(atPath: job.file.path))
            XCTAssertEqual(server.requests.count, whole ? 3 : 2)
        }
    }

    func testASmallerCopyGoesOnFromWhereItBrokeOff() async throws {
        try needsAnEncoder()
        let server = try server(try await video(seconds: 40), seconds: 40), downloads = Downloads(folder: folder.appending(path: "downloads"))
        downloads.account = "one"
        downloads.add([Item(id: "film", type: "Movie")], size: .sd, client: client(server))
        let isDone = await inTime(downloads) { downloads.file(for: "film") != nil }
        XCTAssertTrue(isDone, standing(downloads, server))
        XCTAssertGreaterThan(downloads.steps, 1, "that it gets on is what keeps the system's permission")
        let file = try XCTUnwrap(downloads.file(for: "film"))
        let entry = try XCTUnwrap(downloads.entry(for: "film"))
        XCTAssertEqual(entry.kept?.video?.height, 180)
        XCTAssertEqual(Int64(try Data(contentsOf: file).count), entry.bytes)
        let whole = try pictures(file)
        XCTAssertEqual(whole.count, 960)
        let hasText = await eventually { downloads.subtitle(2, for: "film") != nil }
        XCTAssertTrue(hasText)

        // The app is closed at any moment, in the middle of a packet, and later goes on.
        let copy = folder.appending(path: "copy.ts"), item = entry.item, source = try XCTUnwrap(entry.source), conversion = try XCTUnwrap(entry.conversion)
        let job = Converter.Job(url: server.url.appending(path: "Videos/film/stream.mp4"), conversion: conversion, track: conversion.track(in: source), file: copy, seconds: item.runtime)
        for share in [0.31, 0.77] {
            if FileManager.default.fileExists(atPath: copy.path) { try FileManager.default.removeItem(at: copy) }
            try FileManager.default.copyItem(at: file, to: copy)
            try interrupt(copy, after: share)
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
        // Four seconds on a quiet machine. The simulator encodes in software, so a busy one takes far longer.
        let isGoing = await eventually(within: 180) { (downloads.progress(for: "film") ?? 0) > 0 }
        XCTAssertTrue(isGoing)
        downloads.remove(item: "film")
        XCTAssertTrue(downloads.entries.isEmpty)
        let isGone = await eventually(within: 60) { ((try? FileManager.default.contentsOfDirectory(atPath: downloads.folder.path)) ?? ["?"]).allSatisfy { !$0.hasSuffix(".ts") } && !downloads.convertsNow }
        XCTAssertTrue(isGone)
    }

    /// Some files end before their time. The rest will never come, so what there is counts.
    func testAFileThatEndsEarlyIsFinished() async throws {
        try needsAnEncoder()
        let server = try server(try await video(seconds: 12, isLarge: true), seconds: 12, claims: 60, isLarge: true), downloads = Downloads(folder: folder.appending(path: "downloads"))
        downloads.account = "one"
        downloads.add([Item(id: "film", type: "Movie")], size: .sd, client: client(server))
        let isDone = await inTime(downloads) { downloads.file(for: "film") != nil }
        XCTAssertTrue(isDone, standing(downloads, server))
        XCTAssertEqual(try pictures(try XCTUnwrap(downloads.file(for: "film"))).count, 288)
        XCTAssertEqual(downloads.entry(for: "film")?.kept?.video?.height, 480)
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

    /// Trying again has to end at some point, and it doesn't count as failed when it only waits for the server.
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
        XCTAssertEqual(downloads.steps, 0, "it never got any further")
        XCTAssertFalse(downloads.hasToConvert)
        XCTAssertTrue(downloads.hasHardWork, "it's still to be made once the server is back")
        XCTAssertEqual(downloads.overview?.failed, 0)
        XCTAssertEqual(downloads.overview?.isPaused, true)
        XCTAssertEqual(downloads.overview?.isOver, false)
        XCTAssertNil(downloads.overview?.left)
        XCTAssertEqual(downloads.conversions?.hasFailed, false)
    }
}

private extension FakeServer.Request {
    /// Which byte it wants first.
    var start: Int { range.flatMap { Int($0.dropFirst(6).prefix { $0.isNumber }) } ?? 0 }
    /// Whether it says where the part ends.
    var isForAPart: Bool { range?.last?.isNumber == true }
}

/// Writes a film as MKV, as far as the tests need it.
enum Matroska {
    private static func element(_ id: UInt32, _ data: Data) -> Data {
        let name = withUnsafeBytes(of: id.bigEndian) { Data($0.drop { $0 == 0 }) }
        return name + withUnsafeBytes(of: (UInt64(data.count) | 1 << 56).bigEndian) { Data($0) } + data
    }
    private static func number(_ id: UInt32, _ value: Int64) -> Data { element(id, withUnsafeBytes(of: value.bigEndian) { Data($0) }) }
    private static func real(_ id: UInt32, _ value: Double) -> Data { element(id, withUnsafeBytes(of: value.bitPattern.bigEndian) { Data($0) }) }

    /// The screen a film in HDR is usually made on, as a video has it: green, blue, red and white, and then how bright and how dark.
    static let screen: Data = {
        let colors: [UInt16] = [13250, 34500, 7500, 3000, 34000, 16000, 15635, 16450], light: [UInt32] = [10_000_000, 50]
        return Data(colors.flatMap { withUnsafeBytes(of: $0.bigEndian, Array.init) } + light.flatMap { withUnsafeBytes(of: $0.bigEndian, Array.init) })
    }()

    /// From when until when in seconds, and whether it's in another file.
    typealias Chapter = (from: Int64, to: Int64, isElsewhere: Bool)

    /// Has them played in this order.
    private static func order(_ chapters: [Chapter]) -> Data {
        let all = chapters.enumerated().reduce(Data()) { all, next in
            let (from, to, isElsewhere) = next.element, times = number(0x91, from * 1_000_000_000) + number(0x92, to * 1_000_000_000)
            return all + element(0xB6, number(0x73C4, Int64(next.offset + 1)) + times + (isElsewhere ? element(0x6E67, Data(repeating: 7, count: 16)) : Data()))
        }
        return chapters.isEmpty ? Data() : element(0x1043_A770, element(0x45B9, number(0x45DB, 1) + number(0x45DD, 1) + all))
    }

    static func write(_ pictures: [FilmPart], format: CMVideoFormatDescription, sound: [FilmPart], head: Data, soundFirst: Bool = false, turned: Double? = nil, chapters: [Chapter] = [], to url: URL) throws {
        let atoms = try XCTUnwrap(CMFormatDescriptionGetExtension(format, extensionKey: kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms) as? [String: Any]), setup = try XCTUnwrap(atoms["avcC"] as? Data)
        let screen: [Double] = [0.68, 0.32, 0.265, 0.69, 0.15, 0.06, 0.3127, 0.329, 1000, 0.005]
        let places = Data(screen.enumerated().flatMap { real(0x55D1 + UInt32($0.offset), $0.element) })
        let size = CMVideoFormatDescriptionGetDimensions(format)
        var details = number(0xB0, Int64(size.width)) + number(0xBA, Int64(size.height)) + element(0x55B0, number(0x55B1, 1) + number(0x55BA, 1) + number(0x55BB, 1) + element(0x55D0, places))
        if let turned { details += element(0x7670, real(0x7675, turned)) }
        let picture = element(0xAE, number(0xD7, 2) + number(0x73C5, 2) + number(0x83, 1) + element(0x86, Data("V_MPEG4/ISO/AVC".utf8)) + element(0x63A2, setup) + element(0xE0, details))
        // What was made for mpv has the sound's own track in it.
        let own = try XCTUnwrap(head.range(of: Data([0x16, 0x54, 0xAE, 0x6B]))).upperBound + 8
        let info = element(0x1549_A966, number(0x2AD7B1, 1_000_000)), tracks = element(0x1654_AE6B, head[own...] + picture)
        var cues = Data(), body = info + tracks + order(chapters)
        let keys = pictures.indices.filter { pictures[$0].isKey }
        func start(_ part: FilmPart, _ track: UInt8, _ ticks: Int64) -> Data { Data([track]) + withUnsafeBytes(of: Int16((part.time + 45) / 90 - ticks).bigEndian) { Data($0) } + Data([part.isPicture && !part.isKey ? 0 : 0x80]) }
        /// It comes in a cluster of its own, where it's after the block's first four bytes.
        func block(_ part: FilmPart, _ ticks: Int64) throws -> Data {
            let block = try XCTUnwrap(MatroskaFile.parts(XCTUnwrap(MatroskaFile.parts(part.data).first).data).first { $0.id == 0xA3 }).data
            return element(0xA3, start(part, 0x81, ticks) + block.dropFirst(4))
        }
        // The film begins with it, and the pictures come later.
        let first = keys.first.map { pictures[$0].time } ?? 0
        if soundFirst { body += element(0x1F43_B675, try sound.filter { $0.time < first }.reduce(number(0xE7, 0)) { try $0 + block($1, 0) }) }
        for (number, key) in keys.enumerated() {
            let isLast = number + 1 == keys.count, group = pictures[key ..< (isLast ? pictures.count : keys[number + 1])], from = pictures[key].time, until = isLast ? .max : pictures[keys[number + 1]].time, ticks = (from + 45) / 90
            cues += element(0xBB, self.number(0xB3, ticks) + element(0xB7, self.number(0xF7, 2) + self.number(0xF1, Int64(body.count))))
            var cluster = self.number(0xE7, ticks)
            for picture in group { cluster += element(0xA3, start(picture, 0x82, ticks) + picture.data) }
            for part in sound where part.time < until && (part.time >= from || number == 0 && !soundFirst) { cluster += try block(part, ticks) }
            body += element(0x1F43_B675, cluster)
        }
        // The list of places comes at the end, as most programs write it. The start has to say where.
        func seek(_ place: Int) -> Data { element(0x114D_9B74, element(0x4DBB, element(0x53AB, Data([0x1C, 0x53, 0xBB, 0x6B])) + number(0x53AC, Int64(place)))) }
        let shift = seek(0).count
        let start = element(0x1A45_DFA3, number(0x4286, 1) + element(0x4282, Data("matroska".utf8)))
        try (start + element(0x1853_8067, seek(shift + body.count) + body + element(0x1C53_BB6B, moved(cues, by: Int64(shift))))).write(to: url)
    }

    /// The places in the list count from the start of the segment, which has more in front in the end.
    private static func moved(_ cues: Data, by shift: Int64) -> Data {
        MatroskaFile.parts(cues).reduce(Data()) { all, cue in
            let parts = MatroskaFile.parts(cue.data), time = parts[0].data.number(0, 8), place = MatroskaFile.parts(parts[1].data)[1].data.number(0, 8)
            return all + element(0xBB, number(0xB3, time) + element(0xB7, number(0xF7, 2) + number(0xF1, place + shift)))
        }
    }
}
