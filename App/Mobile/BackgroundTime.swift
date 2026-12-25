import BackgroundTasks
import UIKit

/// What the system gives an app to work with while it isn't on the screen. Tests have one of their own.
@MainActor
protocol BackgroundTime: AnyObject {
    /// Asks to go on with something someone has just started. It's given at once, or as soon as there's room for it.
    func ask(_ title: String, _ subtitle: String, _ given: @escaping @MainActor (any BackgroundPermission) -> Void)
    /// Asks to be woken when there's time and a connection to spare, for what couldn't go on until then.
    /// - Parameter isHard: It keeps the processor busy, so it waits until the phone is charging. The system would end it after a minute otherwise.
    func askForLater(isHard: Bool)
    /// Nothing is needed anymore.
    func forget()
}

@MainActor
protocol BackgroundPermission: AnyObject {
    /// Whether the system shows on the Lock Screen how it's doing.
    var isShown: Bool { get }
    /// The system shows this, and ends first what doesn't move.
    func tell(_ title: String, _ subtitle: String, share: Double)
    /// Called when the system wants it back, or someone ended it on the Lock Screen.
    func whenEnded(_ work: @escaping @MainActor () -> Void)
    /// Anything but a success stays on the Lock Screen as a failure.
    func end(isSuccess: Bool)
}

@MainActor
final class SystemBackgroundTime: BackgroundTime {
    private let now = (Bundle.main.bundleIdentifier ?? "dev.moulik.Bloom") + ".convert", later = (Bundle.main.bundleIdentifier ?? "dev.moulik.Bloom") + ".later"
    private var given: (@MainActor (any BackgroundPermission) -> Void)?
    private var isRegistered = false

    /// The system can start the app only for this, and has to be told what to do before the app has finished starting.
    init(woken: @escaping @MainActor (any BackgroundPermission) -> Void) {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: later, using: .main) { task in
            nonisolated(unsafe) let task = task
            MainActor.assumeIsolated { woken(Permission(task)) }
        }
    }

    func ask(_ title: String, _ subtitle: String, _ given: @escaping @MainActor (any BackgroundPermission) -> Void) {
        guard #available(iOS 26.0, *) else { return }
        self.given = given
        if !isRegistered {
            isRegistered = BGTaskScheduler.shared.register(forTaskWithIdentifier: now, using: .main) { [weak self] task in
                nonisolated(unsafe) let task = task
                MainActor.assumeIsolated { if let given = self?.given { given(Permission(task)) } else { task.setTaskCompleted(success: true) } }
            }
        }
        guard isRegistered else { return }
        do { try BGTaskScheduler.shared.submit(BGContinuedProcessingTaskRequest(identifier: now, title: title, subtitle: subtitle)) } catch { NSLog("Bloom: converting stays inside the app: %@", error.localizedDescription) }
    }

    func askForLater(isHard: Bool) {
        let request = BGProcessingTaskRequest(identifier: later)
        request.requiresNetworkConnectivity = true
        request.requiresExternalPower = isHard
        // Woken for something that only waits for the server, it would ask for the next time at once, over and over.
        request.earliestBeginDate = .now + 900
        do { try BGTaskScheduler.shared.submit(request) } catch { NSLog("Bloom: downloads wait for the app: %@", error.localizedDescription) }
    }

    func forget() {
        given = nil
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: now)
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: later)
    }

    private final class Permission: BackgroundPermission {
        private let task: BGTask
        init(_ task: BGTask) { self.task = task }
        var isShown: Bool { if #available(iOS 26.0, *) { task is BGContinuedProcessingTask } else { false } }

        func tell(_ title: String, _ subtitle: String, share: Double) {
            guard #available(iOS 26.0, *), let task = task as? BGContinuedProcessingTask else { return }
            // Fine enough to move with every second of a long film.
            task.progress.totalUnitCount = 1_000_000
            task.progress.completedUnitCount = Int64(share * 1_000_000)
            if task.title != title || task.subtitle != subtitle { task.updateTitle(title, subtitle: subtitle) }
        }

        /// The system doesn't say from which thread it calls. The app would crash on any but the first, and that counts as a failure.
        func whenEnded(_ work: @escaping @MainActor () -> Void) { task.expirationHandler = { DispatchQueue.main.async { work() } } }
        func end(isSuccess: Bool) { task.setTaskCompleted(success: isSuccess) }
    }
}
