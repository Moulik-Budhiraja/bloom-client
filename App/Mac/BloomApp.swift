import AppKit
import SwiftUI

@main
struct BloomApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var model = AppModel(defaults: Self.isTesting ? UserDefaults(suiteName: "tests.app")! : .standard)
    /// Unit tests run inside the app, which should leave the signed-in accounts alone meanwhile.
    fileprivate static let isTesting = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil

    var body: some Scene {
        Window("Bloom", id: "main") {
            if Self.isTesting { Color.black } else { RootView().environment(model).onAppear { delegate.model = model } }
        }
        .windowStyle(.hiddenTitleBar)
        .windowBackgroundDragBehavior(.disabled)
        .defaultSize(width: 1440, height: 900)
        .windowResizability(.contentMinSize)
        .defaultLaunchBehavior(Self.isTesting ? .suppressed : .automatic)
        .commands { BloomCommands(model: model, updates: delegate.updates) }
    }
}

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    var model: AppModel?
    let updates = Updates()
    lazy var downloads = Downloads.shared
    /// Tests wait for the reply without quitting the app.
    var reply: @MainActor () -> Void = { NSApp.reply(toApplicationShouldTerminate: true) }

    private var pressure: DispatchSourceMemoryPressure?

    func applicationWillFinishLaunching(_: Notification) {
        // Tests run in the background and never take focus.
        if BloomApp.isTesting { NSApp.setActivationPolicy(.prohibited); return }
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
        source.setEventHandler { [weak self] in
            ImageLoader.forget()
            self?.model?.prefetcher.releaseIdleVideo()
        }
        source.activate()
        pressure = source
    }

    func applicationShouldTerminateAfterLastWindowClosed(_: NSApplication) -> Bool { !BloomApp.isTesting }

    /// Hidden, minimized, behind other windows or with the screen off.
    func applicationDidChangeOcclusionState(_: Notification) {
        // The tests go on behind other windows.
        guard !BloomApp.isTesting else { return }
        let hidden = !NSApp.occlusionState.contains(.visible)
        if !hidden || model == nil { ImageLoader.shared.away(hidden) }
        model?.prefetcher.away(hidden)
    }

    /// Gives the server the last position before quitting, and puts away what's still being downloaded.
    func applicationShouldTerminate(_: NSApplication) -> NSApplication.TerminateReply {
        guard model?.playback.isActive == true || downloads.isLoading else { return .terminateNow }
        Task {
            await finish()
            reply()
        }
        return .terminateLater
    }

    /// Gives the server the last position and keeps what there is of the downloads, both at once and in two seconds at most.
    func finish() async {
        let playback = model?.playback, downloads = downloads
        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                async let kept: Void = downloads.close()
                if await playback?.isActive == true { await playback?.finishBeforeQuitting() }
                await kept
            }
            group.addTask { try? await Task.sleep(for: .seconds(2)) }
            await group.next()
            group.cancelAll()
        }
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
            Button("Quick Search") { model.toggleQuickSearch() }.keyboardShortcut("k").disabled(!model.canQuickSearch)
            Button("Search") { model.quickSearch = nil; model.search() }.keyboardShortcut("f").disabled(model.client == nil)
            Button("Refresh") { Task { await model.loadLibraries() }; model.refreshLibrary() }.keyboardShortcut("r").disabled(model.client == nil)
            Divider()
            Button("Home") { model.jump(to: .home) }.keyboardShortcut("1").disabled(model.client == nil)
            ForEach(Array(model.visibleLibraries.prefix(8).enumerated()), id: \.element.id) { index, library in
                Button(library.title) { model.jump(to: AppModel.place(library)) }.keyboardShortcut(KeyEquivalent(Character("\(index + 2)")))
            }
            Divider()
        }
        CommandMenu("Playback") {
            Button(playback.offersPlay ? "Play" : "Pause") { playback.togglePlay() }.disabled(!playback.isActive)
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
            Button("Faster") { playback.setSpeed(playback.speed + 0.25) }.keyboardShortcut("+").disabled(!playback.isActive || playback.sync.isShared)
            Button("Slower") { playback.setSpeed(playback.speed - 0.25) }.keyboardShortcut("-").disabled(!playback.isActive || playback.sync.isShared)
            Button("Normal speed") { playback.setSpeed(1) }.keyboardShortcut("0").disabled(!playback.isActive || playback.sync.isShared)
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
    let showsPlayer: Bool

    func makeCoordinator() -> Coordinator { Coordinator(model, controls) }
    func makeNSView(context: Context) -> NSView {
        let view = Finder()
        view.found = { [coordinator = context.coordinator] window in coordinator.attach(window) }
        return view
    }

    func updateNSView(_: NSView, context: Context) { context.coordinator.showButtons(showsButtons); context.coordinator.playerChanged(showsPlayer) }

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

        private let keys: PlayerKeys

        init(_ model: AppModel, _ controls: PlayerControls) { self.model = model; self.controls = controls; keys = PlayerKeys(model, controls) }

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
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .swipe, .otherMouseDown, .mouseMoved, .leftMouseDragged]) { [weak self] event in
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

        /// Fills the screen for a video when asked to in the settings, and gives it back afterwards.
        func playerChanged(_ shows: Bool) {
            guard shows != showedPlayer else { return }
            showedPlayer = shows
            if shows, model.preferences.openFullScreen, !model.isFullScreen { filledScreen = true; window?.toggleFullScreen(nil) }
            else if !shows, filledScreen { filledScreen = false; if model.isFullScreen { window?.toggleFullScreen(nil) } }
        }
        private var showedPlayer = false, filledScreen = false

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
            if event.type == .keyDown, event.window === window,
               event.modifierFlags.intersection([.command, .option, .control, .shift]) == .command,
               event.charactersIgnoringModifiers == "k", model.canQuickSearch {
                if !event.isARepeat { model.toggleQuickSearch() }
                return true
            }
            if let search = model.quickSearch, event.window === window {
                if event.type == .swipe || event.type == .otherMouseDown && event.buttonNumber == 3 {
                    model.quickSearch = nil
                    return true
                }
                if event.type == .keyDown, search.holdUntilFocused(event) { return true }
                guard event.type == .keyDown, event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty,
                      (window?.firstResponder as? NSTextView)?.hasMarkedText() != true else { return false }
                switch event.keyCode {
                case 53: model.quickSearch = nil
                case 125: search.move(1)
                case 126: search.move(-1)
                default: return false
                }
                return true
            }
            if event.type == .mouseMoved || event.type == .leftMouseDragged {
                if event.window === window, model.playback.showsPlayer { controls.wake() }
                return false
            }
            // A swipe across the trackpad, or the button for it on a mouse.
            if event.type == .swipe || event.type == .otherMouseDown {
                guard event.type == .swipe ? event.deltaX > 0 : event.buttonNumber == 3 && event.window === window, !model.playback.showsPlayer else { return false }
                if !closeTop() { model.back() }
                return true
            }
            guard event.window === window else { return false }
            // Text that was selected on a page is only there to be copied.
            let isTyping = (window?.firstResponder as? NSText)?.isEditable == true
            let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
            if event.keyCode == 53 { return escape() }
            guard !isTyping, modifiers.isSubset(of: .shift) else { return false }
            if model.photo != nil { return photoKey(event) }
            if model.trailer != nil || model.book != nil { return bookKey(event) }
            if let wrapped = model.wrapped, !model.playback.showsPlayer { return wrappedKey(event, wrapped) }
            if model.playback.showsPlayer { return playerKey(event, shift: modifiers.contains(.shift)) }
            switch event.charactersIgnoringModifiers {
            case "/": if model.client != nil { model.search(); return true }
            case " ": if model.playback.isActive { model.playback.togglePlay(); return true }
            default: break
            }
            return scroll(event)
        }

        private let pageKeys = PageKeys()

        private func scroll(_ event: NSEvent) -> Bool {
            guard model.enlarged == nil, !event.modifierFlags.contains(.shift), let key = PageKey(event.keyCode), let scroll = model.scrolled?.enclosingScrollView else { return false }
            // The arrows belong to what's chosen for those who get around with the keyboard.
            if NSApp.isFullKeyboardAccessEnabled, key == .up || key == .down { return false }
            return pageKeys.press(key, on: scroll, hidden: Theme.barHeight)
        }

        /// Closes what lies over the pages.
        private func closeTop() -> Bool {
            if model.trailer != nil { model.trailer = nil }
            else if model.photo != nil { model.photo = nil }
            else if let enlarged = model.enlarged, !enlarged.isLeaving { model.shrink() }
            else if model.book != nil { model.book = nil }
            else if model.wrapped != nil { model.wrapped = nil }
            else { return false }
            return true
        }

        private func escape() -> Bool {
            if let notice = model.notice, notice.placeholder != nil || !notice.answers.isEmpty { model.dismissNotice(); return true }
            if model.playback.showsPlayer {
                if controls.tray != nil { controls.close() } else if model.isFullScreen, !model.preferences.openFullScreen { window?.toggleFullScreen(nil) } else { model.closePlayer() }
                return true
            }
            if closeTop() { return true }
            if model.sizes == nil, model.requests.seasons == nil, model.selection.isEmpty, let part = model.unfolded.last { part.close(); return true }
            if model.goesBack { model.back(); return true }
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

        private func wrappedKey(_ event: NSEvent, _ show: WrappedShow) -> Bool {
            let keys: [UInt16: String] = [49: "space", 36: "ok", 76: "ok", 123: "left", 124: "right", 125: "down", 126: "up"]
            guard let key = keys[event.keyCode] ?? (event.charactersIgnoringModifiers?.lowercased() == "m" ? "mute" : nil) else { return false }
            show.press(key)
            return true
        }

        private func playerKey(_ event: NSEvent, shift: Bool) -> Bool {
            let key: PlayerKeys.Key = switch event.keyCode {
            case 49: .space
            case 36: .enter
            case 123: .left
            case 124: .right
            case 126: .up
            case 125: .down
            default: .letter(event.charactersIgnoringModifiers?.lowercased() ?? "")
            }
            return keys.press(key, shift: shift)
        }
    }
}
