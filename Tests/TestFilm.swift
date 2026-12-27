import AVFoundation
import CoreImage
import XCTest

/// A video made here, which is red, green, blue and white for ten seconds each, with a key frame about every second and noise for sound.
@MainActor
enum TestFilm {
    static let colors: [(CGFloat, CGFloat, CGFloat)] = [(1, 0, 0), (0, 1, 0), (0, 0, 1), (1, 1, 1)]
    private static var made: [Bool: Task<Data, Error>] = [:]

    /// - Parameter startsWithIndex: Whether the list of what's in it comes first, so that it can be played by reading from the start to the end.
    static func data(startsWithIndex: Bool = false) async throws -> Data {
        let task = made[startsWithIndex] ?? Task {
            let url = FileManager.default.temporaryDirectory.appending(path: "film-\(UUID().uuidString).mp4")
            defer { try? FileManager.default.removeItem(at: url) }
            try await write(to: url, startsWithIndex: startsWithIndex)
            return try Data(contentsOf: url)
        }
        made[startsWithIndex] = task
        return try await task.value
    }

    /// A copy of it, which whoever asks for it removes.
    static func file() async throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "film-\(UUID().uuidString).mp4")
        try await data().write(to: url)
        return url
    }

    private static func write(to url: URL, startsWithIndex: Bool) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        writer.shouldOptimizeForNetworkUse = startsWithIndex
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 640, AVVideoHeightKey: 360, AVVideoCompressionPropertiesKey: [AVVideoMaxKeyFrameIntervalKey: 10]])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: 640, kCVPixelBufferHeightKey as String: 360])
        writer.add(input)
        let sound = AVAssetWriterInput(mediaType: .audio, outputSettings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44100, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 64000])
        writer.add(sound)
        writer.movieFragmentInterval = .invalid
        XCTAssertTrue(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        // Side by side, as the writer holds back one of them until it has enough of the other.
        let talking = Task {
            for part in 0 ..< 400 {
                while !sound.isReadyForMoreMediaData, writer.status == .writing { try await Task.sleep(for: .milliseconds(5)) }
                sound.append(try noise(at: part * 4410, count: 4410))
            }
            sound.markAsFinished()
        }
        let context = CIContext()
        for frame in 0 ..< 400 {
            while !input.isReadyForMoreMediaData, writer.status == .writing { try await Task.sleep(for: .milliseconds(5)) }
            var made: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, try XCTUnwrap(adaptor.pixelBufferPool), &made)
            let buffer = try XCTUnwrap(made), color = colors[frame / 100]
            context.render(CIImage(color: CIColor(red: color.0, green: color.1, blue: color.2)).cropped(to: CGRect(x: 0, y: 0, width: 640, height: 360)), to: buffer)
            adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 10))
        }
        input.markAsFinished()
        try await talking.value
        await writer.finishWriting()
        XCTAssertEqual(writer.status, .completed, writer.error?.localizedDescription ?? "")
    }

    /// A tenth of a second that's never the same twice.
    private static func noise(at start: Int, count: Int) throws -> CMSampleBuffer {
        var random = SystemRandomNumberGenerator()
        let samples = (0 ..< count).map { _ in Int16.random(in: -3000 ... 3000, using: &random) }
        var block: CMBlockBuffer?, format: CMAudioFormatDescription?, made: CMSampleBuffer?
        CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: count * 2, blockAllocator: nil, customBlockSource: nil, offsetToData: 0, dataLength: count * 2, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block)
        let bytes = try XCTUnwrap(block)
        CMBlockBufferReplaceDataBytes(with: samples, blockBuffer: bytes, offsetIntoDestination: 0, dataLength: count * 2)
        var kind = AudioStreamBasicDescription(mSampleRate: 44100, mFormatID: kAudioFormatLinearPCM, mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked, mBytesPerPacket: 2, mFramesPerPacket: 1, mBytesPerFrame: 2, mChannelsPerFrame: 1, mBitsPerChannel: 16, mReserved: 0)
        CMAudioFormatDescriptionCreate(allocator: nil, asbd: &kind, layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &format)
        CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: nil, dataBuffer: bytes, formatDescription: try XCTUnwrap(format), sampleCount: count, presentationTimeStamp: CMTime(value: CMTimeValue(start), timescale: 44100), packetDescriptions: nil, sampleBufferOut: &made)
        return try XCTUnwrap(made)
    }
}
