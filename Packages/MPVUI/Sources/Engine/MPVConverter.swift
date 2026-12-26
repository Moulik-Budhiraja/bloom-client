import CMPV
import Foundation
import Synchronization

/// Writes a video again in another size or format with mpv's own encoder, without playing it.
///
/// What comes out goes to a file descriptor, so it can be a pipe. It's used once, and keeps to a thread of its own.
public final class MPVConverter: @unchecked Sendable {

    public enum End: Equatable, Sendable {
        case finished, stopped
        /// Nothing could be made of the sound it was asked for. mpv would go on without one that it can't open, and not say so.
        case silent(String?)
        case failed(String)
    }

    private let url: URL
    private let options: [String: String]
    private let isStopped = Atomic(false)

    /// - Parameters:
    ///   - headers: Sent along with every request, one "Name: value".
    ///   - options: mpv's options for the encoder, such as `ovc` and `oac`.
    ///   - output: Where to write. It stays open.
    public init(url: URL, headers: String? = nil, options: [String: String], output: Int32) {
        self.url = url
        var all = [
            "config": "no", "terminal": "no", "ytdl": "no", "load-scripts": "no", "osd-level": "0", "keep-open": "no", "idle": "once",
            "sid": "no", "sub-auto": "no", "audio-file-auto": "no", "cover-art-auto": "no", "ocopy-metadata": "no",
            "hwdec": "videotoolbox-copy", "tls-verify": "yes", "network-timeout": "30",
            "cache": "yes", "demuxer-max-bytes": "64MiB", "demuxer-max-back-bytes": "0", "demuxer-readahead-secs": "20",
            "o": "pipe:\(output)",
        ]
        for script in ["console", "stats-overlay", "select", "positioning", "commands", "auto-profiles", "context-menu"] { all["load-" + script] = "no" }
        if let headers { all["http-header-fields"] = headers }
        all.merge(options) { _, new in new }
        self.options = all
    }

    /// Returns once everything is written, or it has been stopped.
    public func run() async -> End {
        await withCheckedContinuation { continuation in
            let thread = Thread { continuation.resume(returning: self.work()) }
            thread.name = "mpvui.converter"
            thread.qualityOfService = .utility
            thread.start()
        }
    }

    public func stop() { isStopped.store(true, ordering: .relaxed) }

    /// Whether a line has to do with reaching the server.
    public static func isAboutConnection(_ line: String) -> Bool {
        ["http", "tcp", "tls", "connection", "network", "timed out", "loading failed", "failed to open", "resolve"].contains { line.localizedCaseInsensitiveContains($0) }
    }

    private static func text(_ handle: OpaquePointer, _ name: String) -> String? {
        guard let text = mpv_get_property_string(handle, name) else { return nil }
        defer { mpv_free(text) }
        return String(cString: text)
    }

    private func work() -> End {
        guard let handle = mpv_create() else { return .failed("The converter couldn't be started.") }
        // This also writes out what the encoder still holds.
        defer { mpv_terminate_destroy(handle) }
        // Builds without scripts don't know the options about them.
        for (name, value) in options { mpv_set_option_string(handle, name, value) }
        mpv_request_log_messages(handle, "error")
        guard mpv_initialize(handle) >= 0 else { return .failed("The converter couldn't be started.") }
        let words: [UnsafeMutablePointer<CChar>?] = ["loadfile", url.isFileURL ? url.path : url.absoluteString].map { (word: String) in strdup(word) }
        defer { words.forEach { free($0) } }
        var arguments: [UnsafePointer<CChar>?] = words.map { UnsafePointer($0) } + [nil]
        guard mpv_command(handle, &arguments) >= 0 else { return .failed("The video couldn't be opened.") }

        var problem: String?, end: (isWhole: Bool, reason: String)?, isHeard = false, quiet = 0
        let wantsSound = options["aid"] != nil && options["aid"] != "no", hasPictures = options["vid"] != "no"
        func note(_ event: mpv_event) {
            guard let text = event.data?.assumingMemoryBound(to: mpv_event_log_message.self).pointee.text else { return }
            let line = String(cString: text).trimmingCharacters(in: .whitespacesAndNewlines)
            // The first one says what went wrong, and the others follow from it. Only a broken connection counts whenever it shows.
            if problem == nil || !Self.isAboutConnection(problem!) && Self.isAboutConnection(line) { problem = line }
        }
        while true {
            guard let event = mpv_wait_event(handle, 0.25)?.pointee else { continue }
            if isStopped.load(ordering: .relaxed) { return .stopped }
            // Damaged sound comes with a line for every piece of it.
            if event.event_id == MPV_EVENT_LOG_MESSAGE { note(event); continue }
            if wantsSound, end == nil {
                // One that only begins later stays chosen.
                if Self.text(handle, "aid") == "no" { return .silent(problem) }
                isHeard = isHeard || Self.text(handle, "current-ao") != nil
                // mpv doesn't begin with the pictures before it has some sound, and it would wait forever. Once it has read all it can keep, none comes anymore.
                let isWaiting = hasPictures && !isHeard && event.event_id == MPV_EVENT_NONE && Self.text(handle, "demuxer-cache-idle") == "yes"
                quiet = isWaiting ? quiet + 1 : 0
                // That's five seconds, which is plenty for what it has read.
                if quiet == 20 { return .silent(problem) }
            }
            switch event.event_id {
            case MPV_EVENT_END_FILE:
                guard let file = event.data?.assumingMemoryBound(to: mpv_event_end_file.self).pointee else { continue }
                end = (file.reason == MPV_END_FILE_REASON_EOF, String(cString: mpv_error_string(file.error)))
            // This comes once the encoder has written out everything.
            case MPV_EVENT_SHUTDOWN:
                // Lines wait for as long as there are other events, and the last one can say what went wrong.
                for _ in 0 ..< 5000 {
                    guard let event = mpv_wait_event(handle, 0)?.pointee, event.event_id != MPV_EVENT_NONE else { break }
                    if event.event_id == MPV_EVENT_LOG_MESSAGE { note(event) }
                }
                return end?.isWhole == true ? .finished : .failed(problem ?? end?.reason ?? "The converter stopped.")
            default: break
            }
        }
    }
}
