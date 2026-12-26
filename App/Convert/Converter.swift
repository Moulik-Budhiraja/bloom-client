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
        /// The server replaced the file. A retry needs the new film's tracks and size.
        case changed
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
    private(set) var readsAlone = false
    /// While mpv makes the pictures.
    private var alone: (converter: MPVConverter, writer: TransportWriter)?
    /// Up to where all of them are there, once that's in doubt.
    private var sure: Double?
    /// Until then the system may still be taking video hardware away, also from the next one of these.
    private static var settled = ContinuousClock.now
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
        let later = ContinuousClock.now + .seconds(2)
        Self.settled = later
        guard let alone else { return }
        sure = min(sure ?? .infinity, alone.writer.time)
        Task {
            try? await Task.sleep(until: later, clock: .continuous)
            alone.converter.stop()
        }
    }

    /// Goes on from what's already in the file. Progress is in seconds of the video.
    func run(_ job: Job, progress: @escaping (Double) -> Void) async -> End {
        guard !isStopped else { return .stopped }
        let version = FilmVersion(copy: job.url.isFileURL ? nil : job.file)
        // An older download has no record of which file it came from. Never put a new version's mark on those bytes.
        if version.isUnmarked {
            do { try FileManager.default.removeItem(at: job.file) } catch { return .failed(error.localizedDescription) }
        }
        let end = await convert(job, version: version, progress)
        // The writer has closed. A change takes precedence even if a decoder saw the break as the end of the film.
        switch version.problem {
        case nil: return end
        case .changed:
            try? FileManager.default.removeItem(at: job.file)
            return .changed
        case .storage: return .failed("The download's file information couldn't be saved.")
        }
    }

    private func convert(_ job: Job, version: FilmVersion, _ progress: @escaping (Double) -> Void) async -> End {
        #if os(iOS)
        // That's when it happens.
        let watches = [UIApplication.didEnterBackgroundNotification, UIApplication.willEnterForegroundNotification].map { name in
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.doubt() } }
        }
        defer { for watch in watches { NotificationCenter.default.removeObserver(watch) } }
        #endif
        var before: (video: Double?, audio: Double?)?, unread: Double?, hasMissed = false
        while true {
            guard !isStopped, version.problem == nil else { return .stopped }
            let start = await Self.place(in: job)
            guard !isStopped else { return .stopped }
            progress(start)
            if usesHardware {
                if let end = await hardware(job, from: start, version: version, progress) { return end }
                usesHardware = false
                continue
            }
            var table: URL?
            if let range = job.conversion.dropped {
                do { table = try await Task.detached(priority: .utility) { try ColorTable.file(for: range) }.value } catch { return .failed(error.localizedDescription) }
            }
            await settle()
            // This takes the connection right away.
            if isStopped || isHeld || Task.isCancelled { return .stopped }
            let film: (any MPVSeekableStream)?
            do { film = try await open(job, version: version) } catch {
                current = nil
                if isStopped { return .stopped }
                NSLog("Bloom: converting broke off: %@", "\(error)")
                return .brokeOff("The connection broke.")
            }
            defer { film?.cancel(); current = nil }
            // Where the server doesn't say how much there is, a connection that breaks looks like the end.
            let isUnsure = (film as? WholeFilm).map { !$0.showsItsEnd } ?? false
            // The app can have left the screen while the server took its time.
            await settle()
            if isStopped || isHeld || Task.isCancelled { return .stopped }
            let writer: TransportWriter
            do { writer = try TransportWriter(job.file, adding: start > 0 ? TransportFile.tracks(of: job.file) : nil) } catch { return .failed(error.localizedDescription) }
            var options = job.conversion.options(track: job.track, from: start, table: table)
            // The pictures pile up until then. Once there's sound it keeps 20 seconds of both.
            if looksFurther { (options["demuxer-max-bytes"], options["cache-secs"]) = ("256MiB", "20") }
            // Damage is no reason for the hardware to stop once more.
            if readsAlone || isDamaged || hasMissed { options["hwdec"] = "no" }
            // Decoders can leave out a picture right after they begin, and that mustn't be the one it goes on from.
            if start > 0, options["hr-seek-demuxer-offset"] == nil { options["hr-seek-demuxer-offset"] = "2" }
            let source = film.map { film in
                let handover = FilmHandover(film)
                return MPVMediaSource(filename: job.url.lastPathComponent) { try handover.take() }
            }
            let converter = MPVConverter(url: job.url, source: source, headers: job.headers, options: options, output: writer.input, hasBegun: { writer.time > start })
            current = converter.stop
            alone = (converter, writer)
            let ticks = Task {
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(400))
                    if Task.isCancelled { return }
                    if writer.isElsewhere(than: start) { converter.stop(); continue }
                    if writer.time > start { progress(writer.time) }
                    if writer.isFull { converter.stop() }
                }
            }
            let end = await converter.run()
            ticks.cancel()
            await writer.close()
            (current, alone) = (nil, nil)
            // Where the film breaks off before the place, mpv shows the last picture it had. None of what doesn't belong there stays.
            let isElsewhere = writer.isElsewhere(than: start)
            if isElsewhere { writer.takeBack() }
            // What came after a gap can be in the file already, and nobody would notice it there.
            let doubt = sure, reached = writer.time
            sure = nil
            if let place = doubt ?? (end == .leftOut || end == .unread ? reached : nil) {
                NSLog("Bloom: pictures can be missing at %.1f s", place)
                _ = await Self.place(in: job, before: max(start, place) - 10)
            }
            if writer.isFull { return .failed("There isn't enough space.") }
            if isStopped { return .stopped }
            if converter.hasLostSource {
                NSLog("Bloom: converting broke off at %.1f s", reached)
                return .brokeOff("The connection broke.")
            }
            // That was only to make those again. What the system took away says nothing about the pictures.
            if doubt != nil, [.stopped, .finished, .leftOut, .unread].contains(end) { continue }
            if isElsewhere, end == .stopped || end == .finished {
                NSLog("Bloom: it went on at %.1f s, and not at %.1f s", writer.begin ?? 0, start)
                // Some servers only send a film from its start. Where they can do more, it's worth another try before the copy goes.
                let isHopeless = hasMissed || film?.isSeekable == false
                if isHopeless { Self.empty(job.file) }
                hasMissed = !isHopeless
                continue
            }
            switch end {
            case .stopped: return .stopped
            case .leftOut: return .takenAway
            // If it's the same picture again, it's damaged. Without the hardware, only that one is missing.
            case .unread:
                readsAlone = unread.map { reached < $0 + 5 } == true
                unread = reached
                continue
            // It may begin after more pictures than mpv keeps otherwise.
            case .late where !looksFurther: looksFurther = true; continue
            case .late, .silent:
                if case let .silent(reason) = end { NSLog("Bloom: nothing came of the sound: %@", reason ?? "") }
                if isUnsure { return .brokeOff("The connection broke.") }
                // A copy that has some of its sound stays. It would only stop here again.
                return await Self.ends(job).audio == nil ? silent(job) : .failed(Self.noSound)
            case let .failed(reason):
                NSLog("Bloom: converting broke off at %.1f s: %@", reached, reason)
                // It worked until here, or the system took the hardware away, so it isn't the video.
                guard start == 0, reached == 0, doubt == nil else { return .takenAway }
                if isUnsure { return .brokeOff("The connection broke.") }
                return useless(job, "This video can't be converted.")
            case .finished: break
            }
            // mpv got to the end of the film, whatever the server says about its length. Without the picture it goes on from, that place is no good.
            if start > 0, writer.begin == nil { Self.empty(job.file); continue }
            let ends = await Self.ends(job)
            // So the same end has to be there twice.
            if isUnsure {
                guard ends.video != nil else { return .brokeOff("The connection broke.") }
                guard let last = before else {
                    before = ends
                    Self.empty(job.file)
                    continue
                }
                guard TransportFile.endAlike(ends, last) else { return .brokeOff("The connection broke.") }
            }
            return finished(job, ends)
        }
    }

    /// The system could take a new encoder away as well. If the app comes back or leaves once more meanwhile, that starts over.
    private func settle() async {
        while Self.settled > .now, !isStopped, !Task.isCancelled { try? await Task.sleep(until: Self.settled, clock: .continuous) }
    }

    /// The film as Bloom reads it for mpv. There's none for a file on this device, which can't break off.
    private func open(_ job: Job, version: FilmVersion) async throws -> (any MPVSeekableStream)? {
        if job.url.isFileURL { return nil }
        let film = ConversionStream(job.url, header: job.headers, waits: job.waits, version: version)
        current = film.cancel
        do {
            try await Task.detached(priority: .utility) { try film.open() }.value
            return film
        } catch {
            film.cancel()
            guard case FilmError.unsupported = error, !isStopped else { throw error }
        }
        let whole = WholeFilm(job.url, header: job.headers, version: version)
        current = whole.cancel
        do { try await Task.detached(priority: .utility) { try whole.open() }.value } catch {
            whole.cancel()
            throw error
        }
        return whole
    }

    /// Where to go on from in what's already in the file. Nothing stays of it if there's no such place.
    /// - Parameter limit: Up to where all the pictures are there.
    private static func place(in job: Job, before limit: Double = .infinity) async -> Double {
        await Task.detached(priority: .utility) { () -> Double in
            guard FileManager.default.fileExists(atPath: job.file.path) else { return 0 }
            // Without its sound there's nothing to go on from. Versions up to 0.1.13 began some like that, and so does one that breaks off before its sound begins.
            let isSilent = job.track != nil && TransportFile.tracks(of: job.file).audio == nil
            if !isSilent, let place = try? TransportFile.cut(job.file, before: limit) { return place }
            empty(job.file)
            return 0
        }.value
    }

    /// It's still the same try. With no file at all, the downloads would take it for a new one each time and never give up.
    private nonisolated static func empty(_ file: URL) {
        try? FileManager.default.removeItem(at: file)
        FileManager.default.createFile(atPath: file.path, contents: nil)
    }

    /// The same with the video hardware. Nothing when mpv should go on instead.
    private func hardware(_ job: Job, from start: Double, version: FilmVersion, _ progress: @escaping (Double) -> Void) async -> End? {
        do {
            let converter = try FilmConverter(job, from: start, adding: start > 0 ? TransportFile.tracks(of: job.file) : nil, version: version)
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

    /// Films often end a little before the server says, and short ones not by as much. Some have no length, so there's no telling.
    private static func isWhole(_ time: Double, _ job: Job) -> Bool { job.seconds > 0 && time >= job.seconds - max(min(5, job.seconds * 0.1), job.seconds * 0.01) }
}
