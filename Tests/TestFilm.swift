import AVFoundation
import CoreImage
import XCTest

/// A video made here, which is red, green, blue and white for ten seconds each, with a key frame about every second.
@MainActor
enum TestFilm {
    static let colors: [(CGFloat, CGFloat, CGFloat)] = [(1, 0, 0), (0, 1, 0), (0, 0, 1), (1, 1, 1)]
    private static var made: Task<Data, Error>?

    static func data() async throws -> Data {
        let task = made ?? Task {
            let url = FileManager.default.temporaryDirectory.appending(path: "film-\(UUID().uuidString).mp4")
            defer { try? FileManager.default.removeItem(at: url) }
            try await write(to: url)
            return try Data(contentsOf: url)
        }
        made = task
        return try await task.value
    }

    /// A copy of it, which whoever asks for it removes.
    static func file() async throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "film-\(UUID().uuidString).mp4")
        try await data().write(to: url)
        return url
    }

    private static func write(to url: URL) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 640, AVVideoHeightKey: 360, AVVideoCompressionPropertiesKey: [AVVideoMaxKeyFrameIntervalKey: 10]])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: 640, kCVPixelBufferHeightKey as String: 360])
        writer.add(input)
        XCTAssertTrue(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        let context = CIContext()
        for frame in 0 ..< 400 {
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
            var made: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, try XCTUnwrap(adaptor.pixelBufferPool), &made)
            let buffer = try XCTUnwrap(made), color = colors[frame / 100]
            context.render(CIImage(color: CIColor(red: color.0, green: color.1, blue: color.2)).cropped(to: CGRect(x: 0, y: 0, width: 640, height: 360)), to: buffer)
            adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 10))
        }
        input.markAsFinished()
        await writer.finishWriting()
    }
}
