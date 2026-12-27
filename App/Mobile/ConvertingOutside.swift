import UIKit

/// Making a video smaller is work the phone does itself, which normally stops the moment the app leaves the screen.
/// From iOS 26 on, the system can be asked to let it go on. It shows how far it is, and can still end it at any time. Before that,
/// or when it says no, the work waits until the app is back or the system has time for it, and goes on from there.
@MainActor
final class ConvertingOutside {
    static let shared = ConvertingOutside(.shared)

    private let downloads: Downloads
    private var time: (any BackgroundTime)?
    private let isInFront: @MainActor () -> Bool
    /// Finds the server from wherever the phone is now, and lets the downloads go on with it.
    var reconnect: (@MainActor () async -> Void)?

    /// Whether a film is open, and whether it plays on although the app isn't on the screen.
    var film: (@MainActor () -> (isOpen: Bool, plays: Bool))?

    private var permission: (any BackgroundPermission)?
    /// Looks after it every second. The system ends what doesn't move, and says that it has failed.
    private var watch: Task<Void, Never>?
    /// What was told last, how far the downloads were then, and for how many seconds nothing has got any further.
    private var share = 0.0, steps = 0, stood = 0
    /// When the downloads on the card were added. An older one that failed says nothing about them.
    private var batch: Date?
    /// Tests don't wait for real.
    var second = 1.0
    /// How many seconds a server may be gone before the permission is given back.
    var patience = 300
    /// When the system was asked. It isn't asked again right after it has taken its permission back.
    private var asked: Date?
    /// It was started for the downloads and is still finding the server, so what they say doesn't count yet.
    private var isConnecting = false
    private var keepsAwake = false
    private var isAway: Bool { get { downloads.isAway } set { downloads.isAway = newValue } }

    init(_ downloads: Downloads, time: (any BackgroundTime)? = nil, isInFront: @escaping @MainActor () -> Bool = { UIApplication.shared.applicationState == .active }) {
        (self.downloads, self.time, self.isInFront) = (downloads, time, isInFront)
    }

    /// Whether the system lets it go on and shows how far it is.
    var isAllowed: Bool { permission?.isShown == true }

    /// Has to be called while the app starts. Whether anyone is looking at it is only known later.
    func start() {
        isAway = true
        time = SystemBackgroundTime { [weak self] in self?.woken($0) }
    }

    /// Something about the downloads changed.
    func update() {
        guard !isConnecting else { return }
        // A film that plays outside the app keeps its permission, because it can't be asked for there.
        let goesOn = downloads.hasToConvert && (downloads.pauses.isEmpty || isAway && permission != nil && downloads.pauses == [.playing])
        if goesOn {
            if permission == nil, isInFront(), asked.map({ Date.now.timeIntervalSince($0) > 60 }) ?? true {
                asked = .now
                let overview = downloads.conversions
                time?.ask(overview?.title ?? "Download", overview?.summary ?? DownloadWords.waiting) { [weak self] in self?.begin($0) }
            }
        } else { finish() }
        keepAwake(goesOn && permission == nil)
    }

    func left() {
        isAway = true
        // The app can stand still from any moment on, and the system goes on with the others by itself. A film in the small window asks again.
        downloads.hold(false)
        downloads.handOver()
        // Asked for only a moment ago, it may not have been given yet.
        if permission == nil { downloads.pause(.away, true) }
        stood = 0
        waitForLater()
    }

    func returned() {
        isAway = false
        asked = nil
        time?.forget()
        if let film { downloads.pause(.playing, film().isOpen) }
        downloads.pause(.away, false)
        // What the system gave while nobody was there ends soon now. The kind that lasts can only be asked for on the screen.
        if permission?.isShown == false { letGo()?.end(isSuccess: true) }
        update()
    }

    private func begin(_ new: any BackgroundPermission) {
        guard downloads.hasToConvert else { return new.end(isSuccess: true) }
        hold(new)
        if isAway { downloads.pause(.away, false) }
        tell()
        keepAwake(false)
    }

    /// The system has time to spare, and may have started the app just for this.
    func woken(_ new: any BackgroundPermission) {
        // This chance is used up, and the system can close the app without a word.
        waitForLater()
        // Someone opened it meanwhile, or it's still at it.
        guard isAway, permission == nil else { return new.end(isSuccess: true) }
        hold(new)
        isConnecting = true
        Task {
            await reconnect?()
            guard permission === new else { return }
            followFilm()
            downloads.pause(.away, false)
            // Only once nothing is in the way anymore, or the permission would go back in between.
            isConnecting = false
            // It's known now whether any of it is hard work.
            waitForLater()
            // What the system downloads by itself only had to be told where the server is now.
            update()
        }
    }

    private func hold(_ new: any BackgroundPermission) {
        permission?.end(isSuccess: true)
        permission = new
        (share, steps, stood, batch, isConnecting) = (0, downloads.steps, 0, nil, false)
        new.whenEnded { [weak self, weak new] in if let self, let new, permission === new { expired() } }
        watch?.cancel()
        watch = Task { [weak self] in
            while !Task.isCancelled, let wait = self?.second {
                try? await Task.sleep(for: .seconds(wait))
                if !Task.isCancelled { self?.look() }
            }
        }
    }

    private func look() {
        guard permission != nil, !isConnecting else { return }
        followFilm()
        let now = downloads.conversions?.share ?? 0
        // Another one was added, so together they're less far.
        if now < share - 0.02 { share = now }
        // A film that plays can last as long as it likes.
        stood = downloads.steps == steps && downloads.pauses.isEmpty ? stood + 1 : 0
        steps = downloads.steps
        // A server that's gone for this long won't be back soon.
        if isAway, stood > patience { return expired() }
        // While it only waits, it moves by next to nothing.
        share = min(max(now, share + 0.000_001), max(now, 0.999))
        tell()
    }

    /// One that was paused before the phone was locked keeps nothing from going on.
    private func followFilm() { if isAway, let film { downloads.pause(.playing, film().plays) } }

    /// How the downloads on the card are doing. Nothing once they've been cancelled.
    private func overview() -> Downloads.Overview? {
        let overview = downloads.conversions
        if downloads.hasToConvert { batch = overview?.batch }
        return overview?.batch == batch ? overview : nil
    }

    /// The system draws its card by itself, from a title, a line of text and how much is done.
    private func tell() {
        guard let permission, let overview = overview() else { return }
        share = max(share, overview.share)
        permission.tell(overview.title, overview.summary, share: share)
    }

    private func expired() {
        if isAway { downloads.pause(.away, true) }
        finish()
        asked = .now
    }

    private func finish() {
        if permission == nil, asked != nil, !isAway { time?.forget() }
        asked = nil
        // The last word stays on the card.
        tell()
        guard let permission = letGo() else { return }
        if isAway { downloads.handOver() }
        // What only waits doesn't stay on the Lock Screen as a failure, and neither do the others because of one that can't be made.
        permission.end(isSuccess: downloads.hasMore || overview()?.hasFailed != true)
        waitForLater()
    }

    private func letGo() -> (any BackgroundPermission)? {
        defer { permission = nil; isConnecting = false; watch?.cancel() }
        return permission
    }

    /// Asked for even while it goes on, because the system can close the app at any moment without saying so.
    private func waitForLater() {
        guard isAway else { return }
        if downloads.hasMore { time?.askForLater(isHard: downloads.hasHardWork) } else { time?.forget() }
    }

    private func keepAwake(_ on: Bool) {
        // While a video plays, the player decides, and it lets the screen go dark again afterwards.
        guard !downloads.pauses.contains(.playing) else { keepsAwake = false; return }
        // Music that begins lets it go dark again too.
        guard on || keepsAwake else { return }
        keepsAwake = on
        UIApplication.shared.isIdleTimerDisabled = on
    }
}
