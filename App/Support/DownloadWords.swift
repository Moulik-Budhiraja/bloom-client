import Foundation

/// How downloads are going, in the same words on their page, on the Lock Screen and on the system's own card.
enum DownloadWords {
    static let waiting = "Waiting", afterVideo = "Goes on after the video", forServer = "Waiting for the server", adding = "Adding to your library"

    /// What's made smaller only has a size once it's done.
    static func size(_ bytes: Int64, isAbout: Bool) -> String { isAbout ? "about " + Format.aboutBytes(bytes) : Format.bytes(bytes) }
    static func percent(_ share: Double) -> String { "\(Int(share * 100 + 1e-6))%" }
    /// "5.2 of 8.2 GB", in the same unit.
    static func part(_ share: Double, of bytes: Int64) -> String {
        let unit = bytes >= 999_500_000 ? 1e9 : 1e6, digits = unit == 1e9 ? 1 : 0
        func number(_ value: Double) -> String { (value / unit).formatted(.number.precision(.fractionLength(digits))) }
        return "\(number(Double(bytes) * share)) of \(number(Double(bytes))) \(unit == 1e9 ? "GB" : "MB")"
    }
    static func share(_ share: Double, of bytes: Int64, isAbout: Bool) -> String { percent(share) + " of " + size(bytes, isAbout: isAbout) }
}

extension Downloads.Overview {
    /// How it ended, or what has to happen before it goes on.
    var standing: String? {
        if isOver {
            if failed > 0 { return done > 0 ? "\(done) downloaded, \(failed) failed" : "Couldn't be downloaded" }
            return isVideo ? "Ready to watch" : "Downloaded"
        }
        return switch waits {
        case .app, .server: "Open Bloom to continue"
        case .answer: DownloadWords.forServer
        case .video: DownloadWords.afterVideo
        case nil: nil
        }
    }

    /// How it's going at this moment.
    var progress: String {
        if waits == .server || isDelayed { return DownloadWords.forServer }
        if let standing { return standing }
        guard hasBegun else { return DownloadWords.waiting }
        return words([count > 1 || bytes == 0 ? amount : DownloadWords.share(share, of: bytes, isAbout: isAbout), speed.map(Format.speed)])
    }

    /// The same with the time that's left, for where that has no place of its own.
    var summary: String { standing ?? (isDelayed ? DownloadWords.forServer : hasBegun ? words([amount, speed.map(Format.speed), left.map(Format.left)]) : DownloadWords.waiting) }

    /// What it is, which is as true in an hour as it is now.
    var contents: String {
        if let standing { return standing }
        // Several that have only one name are from one show or album. Any others are called by their number already.
        if count > 1, !title.hasPrefix("\(count) ") { return "\(count) \(isVideo ? "episodes" : "songs")" }
        return bytes > 0 ? DownloadWords.size(bytes, isAbout: isAbout) : "Downloading"
    }

    private var hasBegun: Bool { share > 0 || done > 0 }
    private var amount: String { count > 1 ? "\(done) of \(count)" : DownloadWords.percent(share) }
    private func words(_ parts: [String?]) -> String { parts.compactMap { $0 }.joined(separator: " · ") }
}
