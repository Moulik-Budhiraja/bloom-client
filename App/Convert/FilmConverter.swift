import Foundation

/// Converts a film with the video hardware. It ends with an error for anything that isn't made for it, and mpv does those.
final class FilmConverter: @unchecked Sendable {
    private let job: Converter.Job
    private let start: Double
    private let source: FilmSource
    private let mixer: TransportMixer
    private let lock = NSLock()
    private var isStopped = false
    private var pictures: PictureLine?, sound: SoundLine?

    init(_ job: Converter.Job, from start: Double, adding known: TransportFile.Tracks?, version: FilmVersion = FilmVersion()) throws {
        guard !job.conversion.isInterlaced else { throw FilmError.unsupported("Its pictures come in halves.") }
        self.job = job
        self.start = start
        source = FilmSource(job.url, header: job.headers, waits: job.waits, version: version)
        mixer = try TransportMixer(job.file, adding: known, hasSound: job.track != nil)
    }

    /// How far it is, in seconds of the original.
    var time: Double { mixer.time }
    var isFull: Bool { mixer.isFull }

    func hold(_ isOn: Bool) { source.hold(isOn) }

    func stop() {
        lock.withLock { isStopped = true }
        end()
    }

    private func end() {
        source.stop()
        let (pictures, sound) = lock.withLock { (self.pictures, self.sound) }
        pictures?.stop()
        sound?.stop()
    }

    func run() async throws {
        let result: Result<Void, any Error> = await withCheckedContinuation { continuation in
            let thread = Thread { continuation.resume(returning: Result { try self.work() }) }
            thread.name = "film converter"
            thread.qualityOfService = .utility
            thread.start()
        }
        // Whatever still works on it lets go, and what's done already is written.
        if case .failure = result { end() } else { source.stop() }
        await mixer.close()
        if lock.withLock({ isStopped }) { throw FilmError.stopped }
        try result.get()
    }

    private func work() throws {
        let film = try Film.open(source, sound: job.track), from = Int64(start * Double(FilmPart.second)), origin = film.origin
        try film.move(to: from + origin)
        let table = job.conversion.dropped.map(ColorTable.grid)
        let pictures = try PictureLine(film.format, job.conversion, start: from, table: table) { [mixer] in mixer.add($0) }
        let sound = try film.soundHead.map { head in
            try SoundLine(head: head, options: job.conversion.soundOptions(from: start, origin: Double(origin) / Double(FilmPart.second))) { [mixer] in mixer.add(sound: $0, at: $1) }
        }
        lock.withLock { (self.pictures, self.sound) = (pictures, sound) }
        var first: Int64?
        while !lock.withLock({ isStopped }), var part = try film.next() {
            if part.isPicture {
                part.time -= origin
                // The ones right after this can still need pictures from before it. They're shown before it too.
                if first == nil { guard part.isKey else { continue }; first = part.time }
                if part.time >= first! { try pictures.add(part) }
            } else if part.time - origin >= from - FilmPart.second { try sound?.add(part.data) }
        }
        guard !lock.withLock({ isStopped }) else { throw FilmError.stopped }
        guard first != nil else { throw FilmError.unsupported("There are no pictures in it.") }
        try pictures.finish()
        try sound?.finish()
        mixer.endSound()
    }
}
