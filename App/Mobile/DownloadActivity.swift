import ActivityKit
import Foundation
import UIKit

/// Keeps the Lock Screen and the Dynamic Island up to date about the downloads.
/// The system runs those by itself while the app is asleep, and doesn't say how they're doing until they're all in. So the card gives the speed and
/// how much is in only while the app is awake, and takes them back before it falls asleep. The bar and the time go on by themselves, at the pace
/// it had so far, and the system says that it's still going when it takes longer than that.
@MainActor
final class DownloadActivity {
    static let shared = DownloadActivity()
    typealias State = DownloadStatus.ContentState

    private let downloads = Downloads.shared
    private var activity: Activity<DownloadStatus>?
    private var shown: State?
    /// When the downloads it's about were added.
    private var batch: Date?
    private var sent = Date.distantPast, looked = Date.distantPast
    /// What's being sent, so that nothing overtakes it.
    private var sending: Task<Void, Never>?
    private var later: Task<Void, Never>?
    private var pictures: DownloadArt.Names?
    /// Whose pictures are on their way.
    private var preparing: String?

    /// Whether it's known what was left from before, and whether the app came to the front until then.
    private var isReady = false, wasOpened = false
    /// Whether the app keeps itself awake for a while after it left the screen.
    private var isStaying = false
    /// When it left the screen.
    private var left = Date.distantPast

    private var isInFront: Bool { UIApplication.shared.applicationState == .active }
    /// Whether the app can still take back what it says.
    private var isAwake: Bool { UIApplication.shared.applicationState != .background || isStaying || ConvertingOutside.shared.isAllowed }

    func start() {
        downloads.onChange = { [weak self] in ConvertingOutside.shared.update(); self?.update() }
        // Whoever pulls down the notifications or locks the phone sees the card from then on.
        on(UIApplication.willResignActiveNotification) { DispatchQueue.main.async { self.update() } }
        on(UIApplication.didEnterBackgroundNotification) { self.stay() }
        on(UIApplication.willTerminateNotification) { self.closed() }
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

    private func on(_ name: Notification.Name, _ work: @escaping @MainActor () -> Void) {
        NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { _ in MainActor.assumeIsolated(work) }
    }

    /// Someone looks at the app itself now, where finished downloads are listed.
    func opened() {
        guard isReady else { return wasOpened = true }
        if downloads.overview?.isOver != false {
            for old in Activity<DownloadStatus>.activities { Task { await old.end(nil, dismissalPolicy: .immediate) } }
            activity = nil
            shown = nil
            pictures = nil
            Task.detached(priority: .utility) { DownloadArt.keep(only: []) }
        }
        // The server may answer now.
        if pictures?.art == nil { pictures = nil }
        update()
    }

    func update() {
        guard isReady else { return }
        // The system shows how converting goes by itself when it has allowed that outside the app.
        guard let overview = downloads.overview, !(overview.onlyConverts && ConvertingOutside.shared.isAllowed) else { return end(nil) }
        // The ones it was about were cancelled.
        if Self.isAnother(overview, than: batch) { return end(nil) }
        batch = overview.batch
        // Nobody sees the card while the app is in front, and the news comes many times a second.
        if isInFront, activity != nil, !overview.isOver, Date().timeIntervalSince(looked) < 1 { return }
        looked = .now
        let state = drawn(Self.state(overview, isAwake: isAwake, after: shown), overview)
        if overview.isOver { return end(state) }
        guard let activity, activity.activityState == .active || activity.activityState == .stale else { return begin(state) }
        let age = Date().timeIntervalSince(sent)
        guard let shown, Self.isWorthSending(state, after: shown, age: age, isSeen: !isInFront) else { return }
        // Numbers that change all the time can't be read. While music keeps the app awake for hours, hardly anyone looks.
        let pause = isInFront || Date().timeIntervalSince(left) < 60 ? 2.0 : 10
        guard age >= pause || state.phase != shown.phase || state.now == nil && shown.now != nil else {
            if later == nil { later = Task { try? await Task.sleep(for: .seconds(pause - age)); self.later = nil; self.update() } }
            return
        }
        send(state, to: activity)
    }

    // MARK: Telling the system

    /// A build without the part that draws it would only hold an empty place on the Lock Screen.
    private static let canBeDrawn = Bundle.main.builtInPlugInsURL.map { FileManager.default.fileExists(atPath: $0.appending(path: "BloomActivity.appex").path) } ?? false

    private func begin(_ state: State) {
        // Only an app that's on the screen may start one, and one that only waits would be back every time the app opens.
        guard state.phase == .coming, isInFront, Self.canBeDrawn, ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        activity = try? Activity.request(attributes: DownloadStatus(), content: Self.content(state))
        shown = state
        sent = .now
    }

    private func send(_ state: State, to activity: Activity<DownloadStatus>) {
        shown = state
        sent = .now
        // The app may be about to fall asleep, or have been woken for this moment only.
        let time = UIApplication.shared.beginBackgroundTask(withName: "Lock Screen"), before = sending
        sending = Task {
            await before?.value
            await activity.update(Self.content(state))
            UIApplication.shared.endBackgroundTask(time)
        }
    }

    private func end(_ state: State?) {
        guard let activity else { return }
        self.activity = nil
        shown = nil
        batch = nil
        let time = UIApplication.shared.beginBackgroundTask(withName: "Lock Screen"), before = sending
        sending = Task {
            await before?.value
            await activity.end(state.map { Self.content($0) }, dismissalPolicy: state == nil ? .immediate : .after(.now + 900))
            UIApplication.shared.endBackgroundTask(time)
        }
    }

    /// The card is looked at most right after the app is left, so it's kept right for as long as the system lets the app stay. That's about half a minute, or longer while music plays.
    private func stay() {
        left = .now
        guard !isStaying, activity != nil else { return }
        let time = UIApplication.shared.beginBackgroundTask(withName: "Lock Screen") { MainActor.assumeIsolated { self.isStaying = false; self.update() } }
        isStaying = time != .invalid
        Task {
            while isStaying, activity != nil, UIApplication.shared.applicationState == .background, UIApplication.shared.backgroundTimeRemaining > 8 {
                update()
                try? await Task.sleep(for: .seconds(1))
            }
            isStaying = false
            update()
            await sending?.value
            UIApplication.shared.endBackgroundTask(time)
        }
    }

    /// Someone closed the app by hand. The system drops its downloads then, until it's open again.
    private func closed() {
        guard let activity, var overview = downloads.overview, !overview.isOver else { return }
        overview.waits = .app
        let content = Self.content(drawn(Self.state(overview, isAwake: false), overview)), done = DispatchSemaphore(value: 0)
        Task.detached { await activity.update(content); done.signal() }
        _ = done.wait(timeout: .now() + 2)
    }

    // MARK: What it shows

    /// Whether these are older ones that only came up because those on the card are gone. How they ended was told long ago.
    static func isAnother(_ overview: Downloads.Overview, than batch: Date?) -> Bool { batch.map { overview.batch < $0 } == true && (overview.isOver || overview.isPaused) }

    /// Adds the pictures, which are only ready a moment after the first download is.
    private func drawn(_ state: State, _ overview: Downloads.Overview) -> State {
        var state = state
        guard let item = overview.item, Self.canBeDrawn else { return state }
        let id = DownloadArt.id(of: item)
        if pictures?.id != id, preparing != id, isAwake, !overview.isOver, let client = downloads.client {
            preparing = id
            Task {
                let new = await DownloadArt.prepare(item, client: client, showsLogo: Preferences().showsLogos)
                pictures = new
                preparing = nil
                update()
                Task.detached(priority: .utility) {
                    // The card of what was over before can still be there.
                    let used = Activity<DownloadStatus>.activities.flatMap { [$0.content.state.art, $0.content.state.logo] } + [new.art, new.logo]
                    DownloadArt.keep(only: Set(used.compactMap { $0 }))
                }
            }
        }
        // After a start in the background, only the card itself knows them.
        let known = pictures?.id == id ? pictures : shown.flatMap { $0.art?.hasPrefix(id) == true ? .init(id: id, art: $0.art, logo: $0.logo) : nil }
        state.art = known?.art
        // It stands for the name, so it has to say the same.
        if state.title == Downloads.name([item]) { state.logo = known?.logo }
        return state
    }

    /// - Parameter shown: What the card says so far.
    static func state(_ overview: Downloads.Overview, isAwake: Bool = true, after shown: State? = nil, now: Date = .now) -> State {
        let phase: DownloadStatus.Phase = overview.hasFailed ? .failed : overview.isOver ? .over : overview.waits == nil ? .coming : .waiting
        let progress = overview.progress, contents = overview.contents
        var state = State(title: overview.title, now: overview.isDelayed || isAwake && progress != contents ? progress : nil, lasting: contents, done: overview.done, share: overview.isOver || overview.waits == .server || overview.waits == .answer && overview.share == 0 ? nil : overview.share, phase: phase)
        // The last bytes take a moment to be put in their place.
        if phase == .coming, let left = overview.left, overview.share < 1, left.isFinite, left < 86400 {
            let left = max(1, left), whole = left / (1 - overview.share)
            state.began = now - (whole - left)
            state.ends = now + left
            state.isLateWhenOld = state.now == nil || left < correction
        } else if !overview.isDelayed, phase == .coming || phase == .waiting, let shown, shown.title == state.title {
            if !isAwake, phase == .coming, shown.phase == .coming, shown.ends != nil, shown.lasting == state.lasting {
                // Woken for a moment, the app hasn't seen yet how fast it goes. What it said before it fell asleep still counts, and once that end has passed it's late.
                (state.share, state.began, state.ends, state.isLateWhenOld) = (shown.share, shown.began, shown.ends, true)
            } else if !isAwake, phase == .coming, shown.phase == .waiting, let gone = shown.gone, let span = shown.span {
                // What it waited for is there, and the app falls asleep again before it knows more.
                (state.began, state.ends, state.isLateWhenOld) = (now - gone, now + (span - gone), true)
                state.share = max(overview.share, gone / span)
            } else if let began = shown.began, let ends = shown.ends {
                state.span = max(1, ends.timeIntervalSince(began))
                state.gone = min(max(0, now.timeIntervalSince(began)), state.span!)
            } else { (state.gone, state.span) = (shown.gone, shown.span) }
            // The bar went on while the app was asleep, so what the app heard last is behind that.
            if !isAwake, phase == .waiting, let share = state.share, let gone = state.gone, let span = state.span { state.share = max(share, gone / span) }
        }
        return state
    }

    /// The numbers are corrected more often than this.
    private static let correction = 30.0

    /// When the system should take it for old. If the app is gone without having had the time to take back the speed, the card drops it by itself.
    /// The system looks at that two minutes after it was sent at the earliest.
    static func content(_ state: State, now: Date = .now) -> ActivityContent<State> {
        ActivityContent(state: state, staleDate: state.isLateWhenOld ? state.ends.map { $0 + 2 } : state.now.map { _ in now + correction })
    }

    /// The bar moves by itself, so it only has to be told when it's going wrong. The words have to be right only while they're seen, and before they're taken for old.
    static func isWorthSending(_ new: State, after old: State, age: TimeInterval = 0, isSeen: Bool = false, now: Date = .now) -> Bool {
        if (new.title, new.lasting, new.done, new.phase) != (old.title, old.lasting, old.done, old.phase) || (new.art, new.logo) != (old.art, old.logo) { return true }
        // It says what it said before.
        if new == old, new.now == nil { return false }
        if isSeen, new.now != old.now || (new.ends == nil) != (old.ends == nil) || (new.now != nil && age > 15) { return true }
        guard let began = old.began, let ends = old.ends else { return new.ends != nil || (new.share ?? 0) - (old.share ?? 0) > 0.01 }
        guard let due = new.ends, let share = new.share else { return false }
        let expected = min(1, now.timeIntervalSince(began) / ends.timeIntervalSince(began)), left = due.timeIntervalSince(now)
        return abs(expected - share) > 0.02 || abs(due.timeIntervalSince(ends)) > max(5, left * 0.08)
    }
}
