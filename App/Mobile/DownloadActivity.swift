import ActivityKit
import Foundation
import UIKit

/// Keeps the Lock Screen and the Dynamic Island up to date about the downloads.
/// The system runs those by itself while the app is asleep, and doesn't say how they're doing until they're all in. What's shown
/// meanwhile is worked out from the pace so far, and the system says that it's still going when it takes longer than that.
@MainActor
final class DownloadActivity {
    static let shared = DownloadActivity()
    typealias State = DownloadStatus.ContentState

    private let downloads = Downloads.shared
    private var activity: Activity<DownloadStatus>?
    private var shown: State?
    private var sent = Date.distantPast
    private var later: Task<Void, Never>?

    /// Whether it's known what was left from before, and whether the app came to the front until then.
    private var isReady = false, wasOpened = false

    func start() {
        downloads.onChange = { [weak self] in self?.update(); ConvertingOutside.shared.update() }
        Task {
            // One can be left from before the app was closed. The system takes a while to say, which the first window shouldn't wait for.
            let all = await Task.detached { Activity<DownloadStatus>.activities }.value
            activity = all.first { $0.activityState == .active || $0.activityState == .stale }
            for old in all where old.id != activity?.id { Task { await old.end(nil, dismissalPolicy: .immediate) } }
            shown = activity?.content.state
            isReady = true
            if wasOpened { opened() } else { update() }
        }
    }

    /// Someone looks at the app itself now, where finished downloads are listed.
    func opened() {
        guard isReady else { return wasOpened = true }
        if downloads.overview?.isOver != false { for old in Activity<DownloadStatus>.activities { Task { await old.end(nil, dismissalPolicy: .immediate) } }; activity = nil; shown = nil }
        update()
    }

    func update() {
        guard isReady else { return }
        // The system shows how converting goes by itself when it has allowed that outside the app.
        guard let overview = downloads.overview, !(overview.onlyConverts && ConvertingOutside.shared.isAllowed) else { return end(nil) }
        let state = Self.state(overview)
        if overview.isOver { return end(state) }
        guard let activity, activity.activityState == .active || activity.activityState == .stale else { return begin(state) }
        guard let shown, Self.isWorthSending(state, after: shown) else { return }
        let wait = 1 - Date().timeIntervalSince(sent)
        guard wait <= 0 || state.done != shown.done else {
            if later == nil { later = Task { try? await Task.sleep(for: .seconds(wait)); self.later = nil; self.update() } }
            return
        }
        self.shown = state
        sent = .now
        Task { await activity.update(Self.content(state)) }
    }

    /// A build without the part that draws it would only hold an empty place on the Lock Screen.
    private static let canBeDrawn = Bundle.main.builtInPlugInsURL.map { FileManager.default.fileExists(atPath: $0.appending(path: "BloomActivity.appex").path) } ?? false

    private func begin(_ state: State) {
        // Only an app that's on the screen may start one.
        guard Self.canBeDrawn, ActivityAuthorizationInfo().areActivitiesEnabled, UIApplication.shared.applicationState == .active else { return }
        activity = try? Activity.request(attributes: DownloadStatus(), content: Self.content(state))
        shown = state
        sent = .now
    }

    private func end(_ state: State?) {
        guard let activity else { return }
        self.activity = nil
        shown = nil
        // The app may have been woken for this moment only.
        let time = UIApplication.shared.beginBackgroundTask(withName: "Downloads")
        Task {
            await activity.end(state.map { ActivityContent(state: $0, staleDate: nil) }, dismissalPolicy: state == nil ? .immediate : .after(.now + 900))
            UIApplication.shared.endBackgroundTask(time)
        }
    }

    private static func content(_ state: State) -> ActivityContent<State> { ActivityContent(state: state, staleDate: state.ends.map { $0 + 2 }) }

    static func state(_ overview: Downloads.Overview, now: Date = .now) -> State {
        var state = State(title: overview.title, done: overview.done, count: overview.count, failed: overview.failed, share: overview.share, isOver: overview.isOver, isVideo: overview.isVideo, isPaused: overview.isPaused)
        // The last bytes take a moment to be put in their place.
        if let left = overview.left, overview.share < 1, left.isFinite, left < 86400 {
            let left = max(1, left), whole = left / (1 - overview.share)
            state.began = now - (whole - left)
            state.ends = now + left
        }
        return state
    }

    /// The bar moves by itself, so it only has to be told when it's going wrong.
    static func isWorthSending(_ new: State, after old: State, now: Date = .now) -> Bool {
        if (new.title, new.done, new.count, new.failed, new.isOver) != (old.title, old.done, old.count, old.failed, old.isOver) || (new.isPaused ?? false) != (old.isPaused ?? false) { return true }
        guard let began = old.began, let ends = old.ends else { return new.ends != nil || new.share - old.share > 0.01 }
        guard let due = new.ends else { return false }
        let expected = min(1, now.timeIntervalSince(began) / ends.timeIntervalSince(began)), left = due.timeIntervalSince(now)
        return abs(expected - new.share) > 0.02 || abs(due.timeIntervalSince(ends)) > max(5, left * 0.08)
    }
}
