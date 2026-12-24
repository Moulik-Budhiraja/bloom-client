import Foundation
import MPVUI

/// Makes a smaller copy of a video while it's read from the server. The original is never kept, and what's done stays done when it breaks off.
@MainActor
final class Converter {
    struct Job: Sendable {
        var url: URL
        var headers: String?
        var conversion: Conversion
        var track: Int?
        var file: URL
        var seconds: Double
    }

    enum End: Equatable, Sendable {
        case finished, stopped
        /// Something that can pass, such as the connection.
        case brokeOff(String)
        case failed(String)
    }

    private var current: MPVConverter?
    private var isStopped = false

    func stop() { isStopped = true; current?.stop() }

    /// Goes on from what's already in the file. Progress is in seconds of the video.
    func run(_ job: Job, progress: @escaping (Double) -> Void) async -> End {
        var before: Double?
        while true {
            let start = await Task.detached(priority: .utility) { () -> Double in
                guard FileManager.default.fileExists(atPath: job.file.path) else { return 0 }
                if let place = try? TransportFile.cut(job.file) { return place }
                try? FileManager.default.removeItem(at: job.file)
                return 0
            }.value
            guard !isStopped else { return .stopped }
            progress(start)
            var table: URL?
            if let range = job.conversion.dropped {
                do { table = try await Task.detached(priority: .utility) { try ColorTable.file(for: range) }.value } catch { return .failed(error.localizedDescription) }
                guard !isStopped else { return .stopped }
            }
            let writer: TransportWriter
            do { writer = try TransportWriter(job.file, adding: start > 0 ? TransportFile.tracks(of: job.file) : nil) } catch { return .failed(error.localizedDescription) }
            let converter = MPVConverter(url: job.url, headers: job.headers, options: job.conversion.options(track: job.track, from: start, table: table), output: writer.input)
            current = converter
            let ticks = Task {
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(400))
                    if Task.isCancelled { return }
                    if writer.time > start { progress(writer.time) }
                    if writer.isFull { converter.stop() }
                }
            }
            let end = await converter.run()
            ticks.cancel()
            await writer.close()
            current = nil
            if writer.isFull { return .failed("There isn't enough space.") }
            if isStopped { return .stopped }
            switch end {
            case .stopped: return .stopped
            case let .failed(reason):
                NSLog("Bloom: converting broke off at %.1f s: %@", writer.time, reason)
                return start == 0 && writer.time == 0 && before == nil && !Self.isPassing(reason) ? .failed("This video can't be converted.") : .brokeOff("The connection broke.")
            case .finished: break
            }
            let ends = await Task.detached(priority: .utility) { TransportFile.ends(job.file) }.value
            guard let video = ends.video else { return .failed("This video can't be converted.") }
            // A connection that breaks looks like the end. If it ends in the same place again, the file really is that short.
            if video >= job.seconds - max(5, job.seconds * 0.01) || before.map({ video < $0 + 2 }) == true { return .finished }
            before = video
        }
    }

    /// Whether what went wrong has to do with reaching the server.
    private static func isPassing(_ reason: String) -> Bool {
        ["http", "tcp", "tls", "connection", "network", "timed out", "loading failed", "failed to open", "resolve"].contains { reason.localizedCaseInsensitiveContains($0) }
    }
}
