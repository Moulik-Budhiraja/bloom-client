import BackgroundTasks
import UIKit

/// Making a video smaller is work the phone does itself, which normally stops the moment the app leaves the screen.
/// From iOS 26 on, the system can be asked to let it go on. It shows how far it is, and can still end it at any time. Before that,
/// or when it says no, the work waits until the app is back and goes on from there.
@MainActor
final class ConvertingOutside {
    static let shared = ConvertingOutside()

    private let downloads = Downloads.shared
    private let name = (Bundle.main.bundleIdentifier ?? "dev.moulik.Bloom") + ".convert"
    /// The system's permission, kept as what every version of iOS knows.
    private var task: BGTask?
    private var isAsked = false, isRegistered = false, keepsAwake = false
    private var isAway: Bool { get { downloads.isAway } set { downloads.isAway = newValue } }

    var isAllowed: Bool { task != nil }

    /// Something about the downloads changed.
    func update() {
        let isWorking = downloads.convertsNow && downloads.pauses.isEmpty
        if isWorking {
            if task == nil, !isAsked, UIApplication.shared.applicationState == .active { ask() }
            tell()
        } else { finish(!downloads.convertsNow || !isAway) }
        keepAwake(isWorking && task == nil)
    }

    func left() {
        isAway = true
        // Asked for only a moment ago, it may not have been given yet.
        if task == nil { downloads.pause(.away, true) }
    }

    func returned() {
        isAway = false
        isAsked = false
        downloads.pause(.away, false)
        update()
    }

    private func ask() {
        guard #available(iOS 26.0, *) else { return }
        isAsked = true
        if !isRegistered {
            isRegistered = BGTaskScheduler.shared.register(forTaskWithIdentifier: name, using: .main) { task in
                nonisolated(unsafe) let task = task
                MainActor.assumeIsolated { ConvertingOutside.shared.begin(task) }
            }
        }
        guard isRegistered else { return }
        let request = BGContinuedProcessingTaskRequest(identifier: name, title: title, subtitle: "Making it smaller")
        request.strategy = .fail
        do { try BGTaskScheduler.shared.submit(request) } catch { NSLog("Bloom: converting stays inside the app: %@", error.localizedDescription) }
    }

    private var title: String { downloads.converts?.item.title ?? "Download" }

    private func begin(_ new: BGTask) {
        guard downloads.convertsNow else { return new.setTaskCompleted(success: true) }
        task = new
        new.expirationHandler = { MainActor.assumeIsolated { ConvertingOutside.shared.expired() } }
        if isAway { downloads.pause(.away, false) }
        tell()
        keepAwake(false)
    }

    /// Without news it would be taken for stuck.
    private func tell() {
        guard #available(iOS 26.0, *), let task = task as? BGContinuedProcessingTask, let entry = downloads.converts else { return }
        let share = downloads.progress(for: entry.item.id) ?? 0
        task.progress.totalUnitCount = 1000
        task.progress.completedUnitCount = Int64(share * 1000)
        if task.title != entry.item.title { task.updateTitle(entry.item.title, subtitle: "Making it smaller") }
    }

    private func expired() {
        if isAway { downloads.pause(.away, true) }
        finish(false)
    }

    private func finish(_ isDone: Bool) {
        task?.setTaskCompleted(success: isDone)
        task = nil
        if isDone { isAsked = false }
    }

    private func keepAwake(_ on: Bool) {
        // While a video plays, the player decides.
        guard on != keepsAwake, !downloads.pauses.contains(.playing) else { return }
        keepsAwake = on
        UIApplication.shared.isIdleTimerDisabled = on
    }
}
