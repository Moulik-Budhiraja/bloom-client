import ActivityKit
import Foundation

/// What the Lock Screen and the Dynamic Island show while something is being downloaded. The app and its extension both have this.
struct DownloadStatus: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var title: String
        /// How it's going, which is only true while the app is awake to correct it.
        var now: String?
        /// What stays true however long the app sleeps.
        var lasting: String
        /// How many of several are in.
        var done = 0
        /// From 0 to 1, at the time it was sent. None where a bar would say nothing.
        var share: Double?
        /// When it began and will end at its present pace, so that the bar and the time go on by themselves while the app is asleep.
        var began: Date?, ends: Date?
        var phase: Phase
        /// What its pictures are called in `DownloadPictures`.
        var art: String?, logo: String?

        /// The app was asleep all the time it should have taken, and still nobody said that it's over. The system says when a state has become old.
        func isLate(isOld: Bool, at date: Date = .now) -> Bool { isOld && phase == .coming && ends.map { $0 <= date } ?? false }

        func detail(isOld: Bool, at date: Date = .now) -> String { isLate(isOld: isOld, at: date) ? "Still downloading" : isOld ? lasting : now ?? lasting }
    }

    /// Waiting means that nothing happens until something else does.
    enum Phase: String, Codable { case coming, waiting, over, failed }

    static let link = URL(string: "bloom://downloads")!
}
