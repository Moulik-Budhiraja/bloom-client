import AVFoundation
import SwiftUI

@main
struct MobileApp: App {
    @UIApplicationDelegateAdaptor(MobileDelegate.self) private var delegate
    @State private var model = AppModel()

    var body: some Scene {
        WindowGroup { RootView().environment(model).onOpenURL { model.follow($0) } }
    }
}

final class MobileDelegate: NSObject, UIApplicationDelegate {
    func application(_: UIApplication, didFinishLaunchingWithOptions _: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        Stopwatch.launch("did finish launching")
        ConvertingOutside.shared.start()
        DownloadActivity.shared.start()
        HeadStart.land()
        return true
    }

    func application(_: UIApplication, supportedInterfaceOrientationsFor _: UIWindow?) -> UIInterfaceOrientationMask { Orientation.allowed }

    func application(_: UIApplication, handleEventsForBackgroundURLSession _: String, completionHandler: @escaping () -> Void) { Downloads.shared.caughtUp = completionHandler }
}

/// Pages stay upright on a phone. Videos, trailers and photos turn with it, and a video starts on its side.
@MainActor
enum Orientation {
    private(set) static var allowed: UIInterfaceOrientationMask = Platform.isPhone ? .portrait : .all

    static func turn(free: Bool, sideways: Bool) {
        guard Platform.isPhone else { return }
        allowed = free ? .allButUpsideDown : .portrait
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
            scene.keyWindow?.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
            if sideways, scene.effectiveGeometry.interfaceOrientation.isPortrait { scene.requestGeometryUpdate(.iOS(interfaceOrientations: .landscapeRight)) }
            if !free { scene.requestGeometryUpdate(.iOS(interfaceOrientations: .portrait)) }
        }
    }
}

/// The sound of the whole app. mpv plays into whatever session the app has set up.
@MainActor
enum AudioSession {
    private static var isActive = false

    /// Says what kind of sound is coming without interrupting whatever else plays now.
    /// The first time, the system takes a while to answer, which nothing on the screen should wait for.
    static func prepare() async {
        guard !isActive else { return }
        await Task.detached { try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback) }.value
    }

    static func set(active: Bool, video: Bool) {
        let session = AVAudioSession.sharedInstance()
        if active {
            try? session.setCategory(.playback, mode: video ? .moviePlayback : .default)
            try? session.setActive(true)
            isActive = true
        } else if isActive {
            isActive = false
            // The player lets go of the speaker a moment after it stops.
            Task {
                try? await Task.sleep(for: .seconds(1))
                if !isActive { try? session.setActive(false, options: .notifyOthersOnDeactivation) }
            }
        }
    }
}

/// What the app does about calls, headphones, the background and being turned around.
struct MobileSetup: ViewModifier {
    let model: AppModel
    let controls: PlayerControls
    @Environment(\.scenePhase) private var phase
    @State private var wasAway = false
    @State private var resumes = false
    @State private var hasTurned = false

    private var turns: Bool { model.playback.showsPlayer || model.photo != nil || model.trailer != nil || model.wrapped != nil }

    func body(content: Content) -> some View {
        content
            .task(id: turns) {
                guard turns || hasTurned else { return }
                // The page underneath would be seen turning, and cut short by the new shape, so the video covers it first.
                if turns { try? await Task.sleep(for: .seconds(Motion.turning)) }
                guard !Task.isCancelled else { return }
                hasTurned = turns
                Orientation.turn(free: turns, sideways: model.playback.showsPlayer || model.trailer != nil)
            }
            .task(id: phase) {
                if phase == .active { ConvertingOutside.shared.returned() }
                guard phase == .active, let new = await Updates.shared.check(), !turns, model.notice == nil else { return }
                model.show("Bloom \(new.version) is ready", answers: [.init(title: "Install") { Updates.shared.install() }, .init(title: "Later") {}])
            }
            .onChange(of: phase) { _, new in
                model.playback.leaving(new != .active)
                if new == .active { DownloadActivity.shared.opened(); model.playback.cameBack() }
                if new == .background { wasAway = true; model.devices.rest(); ConvertingOutside.shared.left(); model.prefetcher.away(true); Task { await wentAway() } }
                if new == .active, wasAway {
                    wasAway = false
                    model.prefetcher.away(false)
                    if model.client != nil { model.devices.follow() }
                    model.returned()
                    // The system puts everything upright again, going by how the phone was held meanwhile.
                    if turns { Orientation.turn(free: true, sideways: model.playback.showsPlayer || model.trailer != nil) }
                    if model.playback.showsPlayer { controls.wake() }
                } else if new == .active {
                    // The system can have started the app while the phone was locked.
                    model.accounts.wake()
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in ImageLoader.forget(); model.playback.dropReadiness(all: true) }
            .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)) { note in
                guard let kind = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt).flatMap(AVAudioSession.InterruptionType.init), model.playback.isActive || model.playback.isPreparing else { return }
                if kind == .began { resumes = !model.playback.isPaused; model.playback.pause(); return }
                let options = (note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt).map(AVAudioSession.InterruptionOptions.init) ?? []
                if resumes, options.contains(.shouldResume) { model.playback.resume() }
            }
            .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification).receive(on: RunLoop.main)) { note in
                // Pulling out the headphones shouldn't carry on out loud.
                if (note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt).flatMap(AVAudioSession.RouteChangeReason.init) == .oldDeviceUnavailable, !model.playback.airPlay.isActive { model.playback.pause() }
            }
    }

    /// Music carries on, and so does a video in picture in picture or on another screen. Any other video waits.
    private func wentAway() async {
        let playback = model.playback
        guard playback.isVideo || playback.isPreparing && playback.showsPlayer, !playback.airPlay.isActive else { return }
        try? await Task.sleep(for: .milliseconds(700))
        if wasAway, !playback.isInPictureInPicture, !playback.isEnteringPictureInPicture { playback.pause() }
    }
}

/// Other players that take a video from here.
enum ExternalPlayer: String, CaseIterable {
    case infuse, vlc
    var title: String { switch self { case .infuse: "Infuse"; case .vlc: "VLC" } }

    func link(to stream: URL) -> URL? {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        guard let address = stream.absoluteString.addingPercentEncoding(withAllowedCharacters: allowed) else { return nil }
        return URL(string: self == .infuse ? "infuse://x-callback-url/play?url=\(address)" : "vlc-x-callback://x-callback-url/stream?url=\(address)")
    }

    @MainActor var isInstalled: Bool { UIApplication.shared.canOpenURL(URL(string: self == .infuse ? "infuse://" : "vlc-x-callback://")!) }
}
