import AVFoundation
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
        for number in 0 ..< 48 {
            while !picture.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(2)) }
            var buffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pixels.pixelBufferPool!, &buffer)
            CVBufferSetAttachments(buffer!, [kCVImageBufferColorPrimariesKey: kCVImageBufferColorPrimaries_ITU_R_2020, kCVImageBufferTransferFunctionKey: transfer, kCVImageBufferYCbCrMatrixKey: kCVImageBufferYCbCrMatrix_ITU_R_2020] as CFDictionary, .shouldPropagate)
            CVPixelBufferLockBaseAddress(buffer!, [])
            for plane in 0 ..< 2 {
                let base = CVPixelBufferGetBaseAddressOfPlane(buffer!, plane)!, row = CVPixelBufferGetBytesPerRowOfPlane(buffer!, plane)
                for y in 0 ..< 720 >> plane {
                    let line = (base + y * row).assumingMemoryBound(to: UInt16.self)
                    for x in 0 ..< 1280 {
                        let color = colors[x / 320], gray = 0.2627 * color.x + 0.678 * color.y + 0.0593 * color.z
                        let value = plane == 0 ? 64 + 876 * gray : 512 + 896 * (x % 2 == 0 ? (color.z - gray) / 1.8814 : (color.x - gray) / 1.4746)
                        line[x] = UInt16(value.rounded()) << 6
                    }
                }
            }
            CVPixelBufferUnlockBaseAddress(buffer!, [])
            pixels.append(buffer!, withPresentationTime: CMTime(value: Int64(number), timescale: 24))
        }
        picture.markAsFinished()
        await writer.finishWriting()
        XCTAssertEqual(writer.status, .completed)
        return try Data(contentsOf: url)
    }

    /// What's in the middle of each of the four fields, read the way ordinary video is.
    private func colors(in file: URL) throws -> [SIMD3<Double>] {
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
        XCTAssertEqual(details[.colorPrimaries], .colorPrimaries(.itu_R_709_2))
        XCTAssertEqual(details[.transferFunction], .transferFunction(.itu_R_709_2))
        XCTAssertEqual(details[.yCbCrMatrix], .yCbCrMatrix(.itu_R_709_2))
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
            let gray = (value(0, x) - 64) / 876, blue = gray + 1.8556 * (value(1, x) - 512) / 896, red = gray + 1.5748 * (value(1, x + 1) - 512) / 896
            return SIMD3(red, (gray - 0.2126 * red - 0.0722 * blue) / 0.7152, blue)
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
        // Seconds on a quiet machine, and more than 90 of them when the one that runs the checks is busy.
        let isDone = await eventually(within: 300) { downloads.file(for: "film") != nil }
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
        let server = try server(try await video(seconds: 12), seconds: 12, claims: 60), downloads = Downloads(folder: folder.appending(path: "downloads"))
        downloads.account = "one"
        downloads.add([Item(id: "film", type: "Movie")], size: .sd, client: client(server))
        let isDone = await eventually(within: 300) { downloads.file(for: "film") != nil }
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
