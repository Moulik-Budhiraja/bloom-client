import Foundation
import MPVUI
#if os(iOS)
import UIKit
#endif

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
        /// How long to wait before each new try when the connection breaks.
        var waits: [Double] = [2, 10, 30]
    }

    enum End: Equatable, Sendable {
        case finished, stopped
        /// Something that can pass, such as the connection.
        case brokeOff(String)
        /// The system took the video hardware away, and may give it back.
        case takenAway
        case failed(String)
    }

    private var current: (() -> Void)?
    private var holding: ((Bool) -> Void)?
    private var isStopped = false, isHeld = false
    /// The video hardware makes them many times faster. mpv takes over for what it can't read.
    private var usesHardware = true
    /// Whether mpv keeps much more of the film in memory while it waits for the sound to begin.
    private var looksFurther = false
    /// Whether mpv reads the pictures without the video hardware.
    private var readsAlone = false
    /// While mpv makes the pictures.
    private var alone: (converter: MPVConverter, writer: TransportWriter)?
    /// Up to where all of them are there, once that's in doubt.
    private var sure: Double?
    /// Whether it's because of damaged pictures. Asked to go on with this film later, the hardware would only stop at the same one again.
    private(set) var isDamaged = false

    init(usesHardware: Bool = true) { self.usesHardware = usesHardware }

    func stop() { isStopped = true; current?() }

    /// Leaves the connection to something else for a while. mpv can't wait, so it stops and goes on from there later.
    func hold(_ isOn: Bool) {
        isHeld = isOn
        if let holding { holding(isOn) } else if isOn { stop() }
    }

    /// The system may have taken mpv's encoder away. FFmpeg gets itself a new one, and nobody says whether pictures were still in the old one.
    /// So the last seconds are made again, once the system is done with it.
    func doubt() {
        guard let alone else { return }
        sure = min(sure ?? .infinity, alone.writer.time)
        Task {
            try? await Task.sleep(for: .seconds(2))
            alone.converter.stop()
        }
    }

    /// Goes on from what's already in the file. Progress is in seconds of the video.
    func run(_ job: Job, progress: @escaping (Double) -> Void) async -> End {
        #if os(iOS)
        // That's when it happens.
        let watches = [UIApplication.didEnterBackgroundNotification, UIApplication.willEnterForegroundNotification].map { name in
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.doubt() } }
        }
        defer { for watch in watches { NotificationCenter.default.removeObserver(watch) } }
        #endif
        var before: Double?
        while true {
            let start = await Self.place(in: job)
            guard !isStopped else { return .stopped }
            progress(start)
            if usesHardware {
                if let end = await hardware(job, from: start, progress) { return end }
                usesHardware = false
                continue
            }
            // mpv would take the connection right away.
            if isHeld { return .stopped }
            var table: URL?
            if let range = job.conversion.dropped {
                do { table = try await Task.detached(priority: .utility) { try ColorTable.file(for: range) }.value } catch { return .failed(error.localizedDescription) }
                guard !isStopped else { return .stopped }
            }
            let writer: TransportWriter
            do { writer = try TransportWriter(job.file, adding: start > 0 ? TransportFile.tracks(of: job.file) : nil) } catch { return .failed(error.localizedDescription) }
            var options = job.conversion.options(track: job.track, from: start, table: table)
            // The pictures pile up until then. Once there's sound it keeps 20 seconds of both.
            if looksFurther { (options["demuxer-max-bytes"], options["cache-secs"]) = ("256MiB", "20") }
            // Damage is no reason for the hardware to stop once more.
            if readsAlone || isDamaged { options["hwdec"] = "no" }
            let converter = MPVConverter(url: job.url, headers: job.headers, options: options, output: writer.input, hasBegun: { writer.time > start })
            current = converter.stop
            alone = (converter, writer)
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
            (current, alone) = (nil, nil)
            // What came after a gap can be in the file already, and nobody would notice it there.
            let doubt = sure
            sure = nil
            if let place = doubt ?? (end == .leftOut || end == .unread ? writer.time : nil) {
                NSLog("Bloom: pictures can be missing at %.1f s", place)
                _ = await Self.place(in: job, before: max(start, place) - 10)
            }
            if writer.isFull { return .failed("There isn't enough space.") }
            if isStopped { return .stopped }
            // That was only to make those again.
            if doubt != nil, end == .stopped || end == .finished { continue }
            switch end {
            case .stopped: return .stopped
            case .leftOut: return .takenAway
            // Without the hardware, only what's damaged is missing.
            case .unread: readsAlone = true; continue
            // It may begin after more pictures than mpv keeps otherwise.
            case .late where !looksFurther: looksFurther = true; continue
            case .late, .silent:
                if case let .silent(reason, place) = end {
                    NSLog("Bloom: nothing came of the sound: %@", reason ?? "")
                    // A connection that breaks before the sound begins looks the same, but then the rest of the film never came either.
                    if reason.map(MPVConverter.isAboutConnection) == true || place.map({ !Self.isWhole($0, job) }) == true { return .brokeOff("The connection broke.") }
                }
                // A copy that has some of its sound stays. It would only stop here again.
                return await Self.ends(job).audio == nil ? silent(job) : .failed(Self.noSound)
            case let .failed(reason):
                NSLog("Bloom: converting broke off at %.1f s: %@", writer.time, reason)
                if MPVConverter.isAboutConnection(reason) { return .brokeOff("The connection broke.") }
                // It worked until here, so it isn't the video.
                return start == 0 && writer.time == 0 && before == nil ? useless(job, "This video can't be converted.") : .takenAway
            case .finished: break
            }
            let ends = await Self.ends(job)
            guard let video = ends.video else { return useless(job, "This video can't be converted.") }
            // A connection that breaks looks like the end. If it ends in the same place again, the file really is that short.
            if Self.isWhole(video, job) || before.map({ video < $0 + 2 }) == true { return finished(job, ends) }
            before = video
        }
    }

    /// Where to go on from in what's already in the file. Nothing stays of it if there's no such place.
    /// - Parameter limit: Up to where all the pictures are there.
    private static func place(in job: Job, before limit: Double = .infinity) async -> Double {
        await Task.detached(priority: .utility) { () -> Double in
            guard FileManager.default.fileExists(atPath: job.file.path) else { return 0 }
            // Without its sound there's nothing to go on from. Versions up to 0.1.13 began some like that, and so does one that breaks off before its sound begins.
            let isSilent = job.track != nil && TransportFile.tracks(of: job.file).audio == nil
            if !isSilent, let place = try? TransportFile.cut(job.file, before: limit) { return place }
            try? FileManager.default.removeItem(at: job.file)
            // It's still the same try. With no file at all, the downloads would take it for a new one each time and never give up.
            if limit < .infinity { FileManager.default.createFile(atPath: job.file.path, contents: nil) }
            return 0
        }.value
    }

    /// The same with the video hardware. Nothing when mpv should go on instead.
    private func hardware(_ job: Job, from start: Double, _ progress: @escaping (Double) -> Void) async -> End? {
        do {
            let converter = try FilmConverter(job, from: start, adding: start > 0 ? TransportFile.tracks(of: job.file) : nil)
            current = converter.stop
            holding = converter.hold
            defer { current = nil; holding = nil }
            if isStopped { converter.stop() }
            if isHeld { converter.hold(true) }
            let ticks = Task {
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(400))
                    if Task.isCancelled { return }
                    if converter.time > start { progress(converter.time) }
                    if converter.isFull { converter.stop() }
                }
            }
            defer { ticks.cancel() }
            do { try await converter.run() } catch where converter.isFull {} catch FilmError.stopped { return .stopped }
            if converter.isFull { return .failed("There isn't enough space.") }
            // Damage in the middle looks like the end. mpv finds what comes after it, or that there's nothing.
            guard Self.isWhole(converter.time, job) else { throw FilmError.unsupported("It ends at \(Int(converter.time)) s.") }
            return finished(job, await Self.ends(job))
        } catch FilmError.takenAway {
            return .takenAway
        } catch let FilmError.connection(reason) {
            NSLog("Bloom: converting broke off: %@", reason)
            return .brokeOff("The connection broke.")
        } catch {
            NSLog("Bloom: mpv goes on with converting: %@", "\(error)")
            isDamaged = error as? FilmError == .damaged
            return nil
        }
    }

    /// Nobody would notice that something is missing before the film is watched, and by then the server can be far away.
    private func finished(_ job: Job, _ ends: (video: Double?, audio: Double?)) -> End {
        guard ends.video != nil else { return useless(job, "This video can't be converted.") }
        return job.track == nil || ends.audio != nil ? .finished : silent(job)
    }

    private static func ends(_ job: Job) async -> (video: Double?, audio: Double?) { await Task.detached(priority: .utility) { TransportFile.ends(job.file) }.value }

    private static let noSound = "The sound of this video can't be converted."

    private func silent(_ job: Job) -> End { useless(job, Self.noSound) }

    private func useless(_ job: Job, _ reason: String) -> End {
        try? FileManager.default.removeItem(at: job.file)
        return .failed(reason)
    }

    /// Films often end a little before the server says, and short ones not by as much.
    private static func isWhole(_ time: Double, _ job: Job) -> Bool { time >= job.seconds - max(min(5, job.seconds * 0.1), job.seconds * 0.01) }
}
