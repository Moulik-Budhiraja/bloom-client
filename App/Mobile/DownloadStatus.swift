import ActivityKit
import Foundation

/// What the Lock Screen and the Dynamic Island show while something is being downloaded. The app and its extension both have this.
struct DownloadStatus: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var title: String
        var done: Int, count: Int, failed: Int
        /// From 0 to 1, at the time it was sent.
        var share: Double
        /// When it began and will end at its present pace, so that the bar and the clock go on by themselves while the app is asleep.
        var began: Date?, ends: Date?
        var isOver: Bool
        var isVideo: Bool
        /// Nothing happens until the app is open again.
        var isPaused: Bool?

        var detail: String {
            if isOver {
                if failed > 0 { return done > 0 ? "\(done) downloaded, \(failed) failed" : "Couldn't be downloaded" }
                return isVideo ? "Ready to watch" : "Downloaded"
            }
            if isPaused == true { return "Open Bloom to continue" }
            return count > 1 ? "\(done) of \(count) downloaded" : "Downloading"
        }
    }

    static let link = URL(string: "bloom://downloads")!
}
