import AppKit
import SwiftUI

@main
struct BloomApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var model = AppModel(defaults: Self.isTesting ? UserDefaults(suiteName: "tests.app")! : .standard)
    /// Unit tests run inside the app, which should leave the signed-in accounts alone meanwhile.
    private static let isTesting = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil

    var body: some Scene {
        Window("Bloom", id: "main") {
            if Self.isTesting { Color.black } else { RootView().environment(model).onAppear { delegate.model = model } }
        }
        .windowStyle(.hiddenTitleBar)
        .windowBackgroundDragBehavior(.disabled)
        .defaultSize(width: 1440, height: 900)
        .windowResizability(.contentMinSize)
        .commands { BloomCommands(model: model, updates: delegate.updates) }
    }
}

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    var model: AppModel?
    let updates = Updates()

    func applicationShouldTerminateAfterLastWindowClosed(_: NSApplication) -> Bool { true }

    /// Gives the server the last position before quitting.
    func applicationShouldTerminate(_ app: NSApplication) -> NSApplication.TerminateReply {
        guard let model, model.playback.isActive else { return .terminateNow }
        Task {
            await withTaskGroup(of: Void.self) { group in
                group.addTask { await model.playback.finishBeforeQuitting() }
                group.addTask { try? await Task.sleep(for: .seconds(2)) }
                await group.next()
                group.cancelAll()
            }
            app.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}

struct BloomCommands: Commands {
    let model: AppModel
    let updates: Updates

    var body: some Commands {
        let playback = model.playback
        CommandGroup(after: .appInfo) { if updates.isAvailable { Button("Check for updates…") { updates.check() } } }
        CommandGroup(replacing: .appSettings) { Button("Settings…") { model.jump(to: .settings) }.keyboardShortcut(",").disabled(model.client == nil) }
        CommandGroup(replacing: .newItem) {}
        CommandGroup(after: .toolbar) {
            Button("Back") { model.back() }.keyboardShortcut("[").disabled(!model.canGoBack)
            Button("Search") { if model.page.route != .search { model.open(.search) } }.keyboardShortcut("f").disabled(model.client == nil)
            Button("Refresh") { Task { await model.loadLibraries() }; model.libraryChanged() }.keyboardShortcut("r").disabled(model.client == nil)
            Divider()
            Button("Home") { model.jump(to: .home) }.keyboardShortcut("1").disabled(model.client == nil)
            ForEach(Array(model.visibleLibraries.prefix(8).enumerated()), id: \.element.id) { index, library in
                Button(library.title) { model.jump(to: library.collectionType == "livetv" ? .liveTV(library) : .library(library)) }.keyboardShortcut(KeyEquivalent(Character("\(index + 2)")))
            }
            Divider()
        }
        CommandMenu("Playback") {
            Button(playback.isPaused ? "Play" : "Pause") { playback.togglePlay() }.disabled(!playback.isActive)
            Button("Stop") { playback.stop() }.keyboardShortcut(".").disabled(!playback.isActive)
            Divider()
            Button("Next") { playback.next() }.keyboardShortcut(.rightArrow).disabled(!playback.hasNext)
            Button("Previous") { playback.goPrevious() }.keyboardShortcut(.leftArrow).disabled(!playback.isActive)
            Button("Next chapter") { playback.nextChapter() }.keyboardShortcut(.rightArrow, modifiers: [.command, .option]).disabled(playback.chapters.isEmpty)
            Button("Previous chapter") { playback.previousChapter() }.keyboardShortcut(.leftArrow, modifiers: [.command, .option]).disabled(playback.chapters.isEmpty)
            Divider()
            Button("Louder") { playback.setVolume(playback.volume + 5) }.keyboardShortcut(.upArrow)
            Button("Quieter") { playback.setVolume(playback.volume - 5) }.keyboardShortcut(.downArrow)
            Button(playback.isMuted ? "Unmute" : "Mute") { playback.setMuted(!playback.isMuted) }
            Divider()
            Button("Faster") { playback.setSpeed(playback.speed + 0.25) }.keyboardShortcut("+").disabled(!playback.isActive)
            Button("Slower") { playback.setSpeed(playback.speed - 0.25) }.keyboardShortcut("-").disabled(!playback.isActive)
            Button("Normal speed") { playback.setSpeed(1) }.keyboardShortcut("0").disabled(!playback.isActive)
            Divider()
            Button(playback.isInPictureInPicture ? "Leave picture in picture" : "Picture in picture") { playback.togglePictureInPicture() }.keyboardShortcut("p", modifiers: [.command, .shift]).disabled(!playback.isVideo)
            Button("Shuffle") { playback.toggleShuffle() }.disabled(!playback.isActive)
            Button("Repeat") { playback.cycleRepeat() }.disabled(!playback.isActive)
        }
    }
}

/// Things SwiftUI doesn't offer: the height of the title bar, full screen state, and keys that work wherever the focus is.
struct WindowSetup: NSViewRepresentable {
    let model: AppModel
    let controls: PlayerControls
    let showsButtons: Bool

    func makeCoordinator() -> Coordinator { Coordinator(model, controls) }
    func makeNSView(context: Context) -> NSView {
        let view = Finder()
        view.found = { [coordinator = context.coordinator] window in coordinator.attach(window) }
        return view
    }

    func updateNSView(_: NSView, context: Context) { context.coordinator.showButtons(showsButtons) }

    final class Finder: NSView {
        var found: ((NSWindow) -> Void)?
        override func viewDidMoveToWindow() { if let window { found?(window) } }
    }

    @MainActor final class Coordinator {
        let model: AppModel
        let controls: PlayerControls
        private weak var window: NSWindow?
        private var observers: [NSObjectProtocol] = []
        private var monitor: Any?
        private var showsButtons = true

        init(_ model: AppModel, _ controls: PlayerControls) { self.model = model; self.controls = controls }

        func attach(_ window: NSWindow) {
            guard self.window !== window else { return }
            self.window = window
            window.minSize = NSSize(width: 880, height: 560)
            window.backgroundColor = NSColor(Theme.background)
            window.collectionBehavior.insert(.fullScreenPrimary)
            window.isMovableByWindowBackground = false
            window.tabbingMode = .disallowed
            window.acceptsMouseMovedEvents = true
            tallTitleBar(true)
            let center = NotificationCenter.default
            observers = [
                center.addObserver(forName: NSWindow.willEnterFullScreenNotification, object: window, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.tallTitleBar(false); self?.model.isFullScreen = true } },
                center.addObserver(forName: NSWindow.willExitFullScreenNotification, object: window, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.model.isFullScreen = false } },
                center.addObserver(forName: NSWindow.didExitFullScreenNotification, object: window, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.tallTitleBar(true) } },
            ]
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .swipe, .mouseMoved, .leftMouseDragged]) { [weak self] event in
                MainActor.assumeIsolated { self?.handle(event) == true } ? nil : event
            }
        }

        func showButtons(_ on: Bool) {
            guard showsButtons != on else { return }
            showsButtons = on
            let buttons = [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].compactMap { window?.standardWindowButton($0) }
            NSAnimationContext.runAnimationGroup { context in
                context.duration = on ? 0.2 : 0.35
                for button in buttons { button.animator().alphaValue = on ? 1 : 0 }
            }
        }

        /// An empty toolbar gives the window a taller title bar, which centres the traffic lights in ours.
        private func tallTitleBar(_ on: Bool) {
            guard let window else { return }
            if on {
                let toolbar = NSToolbar()
                window.toolbar = toolbar
                window.toolbarStyle = .unified
                window.titlebarSeparatorStyle = .none
            } else { window.toolbar = nil }
        }

        private func handle(_ event: NSEvent) -> Bool {
            if event.type == .mouseMoved || event.type == .leftMouseDragged {
                if event.window === window, model.playback.showsPlayer { controls.wake() }
                return false
            }
            if event.type == .swipe {
                guard event.deltaX > 0, !model.playback.showsPlayer else { return false }
                model.back()
                return true
            }
            guard event.window === window else { return false }
            let isTyping = window?.firstResponder is NSText
            let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
            if event.keyCode == 53 { return escape() }
            guard !isTyping, modifiers.isSubset(of: .shift) else { return false }
            if model.photo != nil { return photoKey(event) }
            if model.trailer != nil || model.book != nil { return bookKey(event) }
            if model.playback.showsPlayer { return playerKey(event, shift: modifiers.contains(.shift)) }
            switch event.charactersIgnoringModifiers {
            case "/": if model.client != nil, model.page.route != .search { model.open(.search); return true }
            case " ": if model.playback.isActive { model.playback.togglePlay(); return true }
            default: break
            }
            return false
        }

        private func escape() -> Bool {
            if let notice = model.notice, notice.placeholder != nil || !notice.answers.isEmpty { model.dismissNotice(); return true }
            if model.playback.showsPlayer {
                if controls.tray != nil { controls.close() } else if model.isFullScreen, !model.preferences.openFullScreen { window?.toggleFullScreen(nil) } else { model.closePlayer() }
                return true
            }
            if model.trailer != nil { model.trailer = nil; return true }
            if model.photo != nil { model.photo = nil; return true }
            if model.book != nil { model.book = nil; return true }
            if model.barMenu != nil || model.canGoBack || !model.selection.isEmpty { model.back(); return true }
            return false
        }

        private func photoKey(_ event: NSEvent) -> Bool {
            guard let show = model.photo else { return false }
            let next = show.index + (event.keyCode == 124 || event.keyCode == 49 ? 1 : event.keyCode == 123 ? -1 : 0)
            guard next != show.index, show.items.indices.contains(next) else { return event.keyCode == 123 || event.keyCode == 124 }
            withAnimation(.easeOut(duration: 0.25)) { model.photo?.index = next }
            return true
        }

        private func bookKey(_ event: NSEvent) -> Bool {
            guard model.book != nil, event.keyCode == 123 || event.keyCode == 124 else { return false }
            model.turnPage(event.keyCode == 124 ? 1 : -1)
            return true
        }

        private func playerKey(_ event: NSEvent, shift: Bool) -> Bool {
            let playback = model.playback, forward = Double(model.preferences.skipForward), back = Double(model.preferences.skipBack)
            // With a question on screen, Return and Space answer it and the playback keys wait.
            if playback.asksStillWatching || playback.error != nil {
                if event.keyCode == 36 || event.keyCode == 49 { if playback.asksStillWatching { playback.keepWatching() } else { playback.reload() } }
                else if event.charactersIgnoringModifiers?.lowercased() == "f" { window?.toggleFullScreen(nil) }
                return true
            }
            switch event.keyCode {
            case 49: playback.togglePlay(); controls.wake()
            case 36: if playback.showsUpNext { playback.next() } else if playback.currentSegment != nil { playback.skipSegment() } else { window?.toggleFullScreen(nil) }
            case 123: skip(-(shift ? 60 : back))
            case 124: skip(shift ? 60 : forward)
            case 126: playback.setVolume(playback.volume + 5); controls.flash("Volume \(Int(playback.volume))%")
            case 125: playback.setVolume(playback.volume - 5); controls.flash("Volume \(Int(playback.volume))%")
            default:
                switch event.charactersIgnoringModifiers?.lowercased() {
                case "k": playback.togglePlay(); controls.wake()
                case "j": skip(-10)
                case "l": skip(10)
                case "f": window?.toggleFullScreen(nil)
                case "m": playback.setMuted(!playback.isMuted); controls.flash(playback.isMuted ? "Muted" : "Sound on")
                case "n": playback.next()
                case "p": playback.goPrevious()
                case "s": if playback.currentSegment != nil { playback.skipSegment() }
                case "c": toggleSubtitles()
                case "i": controls.showsStats.toggle()
                case "a": let all = VideoFit.allCases; playback.fit = all[(all.firstIndex(of: playback.fit)! + 1) % all.count]; playback.applyFit(); controls.flash(playback.fit.title)
                case ".", ">": if shift { speed(0.25) } else { playback.stepFrame(forward: true) }
                case ",", "<": if shift { speed(-0.25) } else { playback.stepFrame(forward: false) }
                case "]": playback.nextChapter()
                case "[": playback.previousChapter()
                case let key? where key.count == 1 && key.first!.isNumber && !playback.isLive: playback.seek(to: playback.duration * Double(key)! / 10); controls.wake()
                default: return false
                }
            }
            return true
        }

        private func skip(_ seconds: Double) {
            guard !model.playback.isLive else { return }
            model.playback.skip(seconds)
            controls.flash("\(seconds > 0 ? "+" : "−")\(Int(abs(seconds))) s")
        }

        private func speed(_ change: Double) { model.playback.setSpeed(model.playback.speed + change); controls.flash("\(model.playback.speed.formatted())×") }

        private func toggleSubtitles() {
            let playback = model.playback
            if playback.subtitleIndex != nil { lastSubtitle = playback.subtitleIndex; playback.selectSubtitle(nil); controls.flash("Subtitles off") }
            else if let stream = playback.source?.subtitles.first(where: { $0.index == lastSubtitle }) ?? playback.source?.subtitles.first { playback.selectSubtitle(stream.index); controls.flash(stream.menuTitle) }
        }
        private var lastSubtitle: Int?
    }
}
