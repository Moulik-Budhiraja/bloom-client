import SwiftUI

struct RootView: View {
    @Environment(AppModel.self) private var model
    @State private var controls = PlayerControls()
    /// The last upright size of a phone, which the pages keep while a video is turned on its side over them.
    @State private var upright: Metrics?
    #if os(iOS)
    @State private var hidesPages = false
    /// How much room the clock takes on an iPad. When it was turned while that was hidden, the system leaves none for it afterwards.
    @State private var clock: CGFloat = 0
    #endif

    var body: some View {
        GeometryReader { geometry in
            let metrics = metrics(geometry, model.preferences.settings)
            ZStack {
                Theme.background
                if let locked = model.accounts.locked { PasscodePage(account: locked) }
                else if model.client == nil { SignInPage() }
                else {
                    browsing(metrics).id(model.accounts.current?.id)
                    #if os(macOS)
                        .allowsHitTesting(model.quickSearch == nil)
                        .accessibilityHidden(model.quickSearch != nil)
                        .overlay {
                            if let search = model.quickSearch {
                                QuickSearchMenu(search: search)
                                    .onChange(of: model.page.id) { model.quickSearch = nil }
                                    .onChange(of: model.canQuickSearch) { if !model.canQuickSearch { model.quickSearch = nil } }
                            }
                        }
                    #endif
                }
                SizesPanel()
                SeasonsPanel()
                NoticeLine()
            }
            .environment(\.metrics, metrics)
            .environment(controls)
            #if os(iOS)
            .ignoresSafeArea()
            .onChange(of: metrics, initial: true) { _, new in
                if new.height > new.width { upright = new }
                // A phone on its side for a video is still a phone underneath.
                let pages = pageMetrics(new)
                model.useTabs(pages.isCompact)
                model.bottomInset = pages.safe.bottom
            }
            #endif
        }
        #if os(macOS)
        .ignoresSafeArea()
        #else
        // Pages keep their size when the keyboard comes up. What it would cover makes room by itself.
        .ignoresSafeArea(.keyboard)
        .readsKeyboard()
        .onChange(of: hidesSystemBars) { _, hides in if hides, !Platform.isPhone { clock = Platform.statusBar } }
        .statusBarHidden(hidesSystemBars).persistentSystemOverlays(hidesSystemBars ? .hidden : .automatic)
        .modifier(MobileSetup(model: model, controls: controls))
        #endif
        .preferredColorScheme(.dark)
        .tint(Theme.ink)
        .task(id: model.accounts.connection) { await model.connectionChanged() }
        .task(id: model.accounts.current?.id) { await model.refreshAddress() }
        // What's coming in shows in the bar, whatever page someone is on.
        .task(id: watches) { if watches { await model.requests.watch() } }
        .onChange(of: model.playback.isVideo) { _, isOn in model.prefetcher.rest(isOn); if !Platform.isMac { Downloads.shared.pause(.playing, isOn) } }
        .onChange(of: model.playback.message) { _, text in if let text { model.show(text); model.playback.message = nil } }
        // A field left focused underneath would swallow the player's keys.
        .onChange(of: isCovered) { _, covered in if covered { Platform.endEditing() } }
        .onChange(of: model.page.id) { if model.page.route != .search { Platform.endEditing() } }
        #if os(macOS)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in model.preferences.refresh(); model.devices.isAway = false }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in model.devices.isAway = true }
        .background(WindowSetup(model: model, controls: controls, showsButtons: showsWindowButtons, showsPlayer: model.playback.showsPlayer))
        #endif
    }

    private var watches: Bool { model.requests.isOn && !model.playback.showsPlayer }

    private func metrics(_ geometry: GeometryProxy, _ settings: Settings) -> Metrics {
        let cards = settings.cardSize / 100, text = settings.textSize / 100
        #if os(macOS)
        return Metrics(width: geometry.size.width, height: geometry.size.height, cards: cards, text: text)
        #else
        var safe = geometry.safeAreaInsets
        let width = geometry.size.width + safe.leading + safe.trailing, height = geometry.size.height + safe.top + safe.bottom
        if !hidesSystemBars { safe.top = max(safe.top, clock) }
        return Metrics(width: width, height: height, safe: safe, cards: cards, text: text)
        #endif
    }

    #if os(iOS)
    private var hidesSystemBars: Bool { model.playback.showsPlayer && !controls.isVisible || model.trailer != nil || model.wrapped != nil }

    private func pageMetrics(_ now: Metrics) -> Metrics {
        guard Platform.isPhone else {
            var pages = now
            pages.safe.top = max(now.safe.top, clock)
            return pages
        }
        guard now.width > now.height else { return now }
        return upright ?? Metrics(width: now.height, height: now.width, safe: EdgeInsets(top: 59, leading: 0, bottom: 34, trailing: 0), cards: now.cards, text: now.text)
    }
    #endif

    /// Close, minimise and full screen fade out with the player's controls.
    private var showsWindowButtons: Bool {
        let playback = model.playback
        // Wrapped has its own things where they are.
        guard playback.showsPlayer else { return model.wrapped == nil }
        return controls.isVisible || playback.error != nil || playback.asksStillWatching
    }

    #if os(macOS)
    // Earlier pages stay alive underneath, so going back is instant and lands where you left.
    @ViewBuilder private func pages(_ metrics: Metrics) -> some View {
        ForEach(Array(model.stack.enumerated()), id: \.element.id) { place, page in
            let isTop = page.id == model.page.id
            PageView(page: page)
                .environment(\.isActivePage, isTop && !isCovered)
                // The page under another stays whole until that one has faded in over it, or is there at once when the other fades away.
                .opacity(isTop ? 1 : 0).animation(.linear(duration: 0.01).delay(isTop ? 0 : Motion.turning), value: isTop)
                .allowsHitTesting(isTop && !isCovered).accessibilityHidden(!isTop || isCovered)
                .transition(.opacity).zIndex(Double(place))
        }
    }
    #endif

    private func browsing(_ metrics: Metrics) -> some View {
        ZStack {
            #if os(iOS)
            let upright = pageMetrics(metrics), covers = hidesPages && model.playback.showsPlayer
            ZStack {
                PagesView(model: model, controls: controls, metrics: upright, isCovered: isCovered, isHidden: covers)
                if covers {} else if model.showsFooter { PlayingBar().transition(.opacity.combined(with: .offset(y: 30))).zIndex(2) }
                if covers {} else if model.usesTabs { TabBar().accessibilityElement(children: .contain).accessibilityHidden(isCovered || model.isImmersive).zIndex(3) } else if !isCovered { TopBar().zIndex(3) }
            }
            .environment(\.metrics, upright)
            .frame(width: upright.width, height: upright.height)
            .clipped()
            // Once a video fills the screen, nothing under it is drawn.
            .task(id: model.playback.showsPlayer) {
                if model.playback.showsPlayer { try? await Task.sleep(for: .milliseconds(300)) }
                if !Task.isCancelled { hidesPages = model.playback.showsPlayer }
            }
            // The upright pages mustn't push a player that lies on its side out of place.
            .frame(width: metrics.width, height: metrics.height, alignment: .top)
            #else
            ZStack { pages(metrics) }
            if model.showsFooter { PlayingBar().transition(.opacity.combined(with: .offset(y: 30))) }
            TopBar().accessibilityElement(children: .contain).accessibilityHidden(isCovered)
            #endif
            if let enlarged = model.enlarged { EnlargedView(enlarged).id(enlarged.id).transition(.identity).zIndex(2) }
            #if os(iOS)
            let isSideways = Platform.isPhone && metrics.width > metrics.height
            // The upright pages under a phone that lies on its side aren't for seeing.
            let behind = isSideways ? PulledDown.Behind.black : .page
            // A video lies over all of these.
            let isFree = !model.playback.showsPlayer
            if let book = model.book { BookReader(item: book).modifier(PulledDown(isOpen: isFree) { model.book = nil }).transition(.opacity).zIndex(2) }
            TurnedAway(value: model.photo, isSideways: isSideways) { PhotoViewer(show: $0).modifier(PulledDown(isOpen: isFree && model.photo != nil, behind: behind) { model.photo = nil }) }.zIndex(2)
            TurnedAway(value: model.trailer, isSideways: isSideways) { TrailerView(url: $0).modifier(PulledDown(isOpen: isFree && model.trailer != nil, behind: behind) { model.trailer = nil }) }.zIndex(2)
            TurnedAway(value: model.wrapped, isSideways: isSideways) { WrappedView(show: $0).modifier(PulledDown(isOpen: isFree && model.wrapped != nil, behind: behind) { model.wrapped = nil }) }.zIndex(2)
            // The small window's picture belongs to the player's own view, which has to stay for as long as the window does.
            let isAside = !model.playback.showsPlayer, isSmall = isAside && model.playback.isInPictureInPicture
            TurnedAway(value: !isAside || isSmall ? true : nil, isSideways: isSideways) { _ in
                PlayerView(controls: controls)
                    .onChange(of: isAside) { _, isAside in if isAside { withAnimation(Motion.turn) { controls.tray = nil; controls.isVisible = false } } else { controls.wake() } }
            }
            .accessibilityAction(.escape) { if controls.tray != nil { controls.close() } else { model.closePlayer() } }
            .allowsHitTesting(!isAside).accessibilityHidden(isAside).zIndex(isSmall ? -1 : 3)
            #else
            if let book = model.book { BookReader(item: book).transition(.opacity).zIndex(2) }
            if let show = model.photo { PhotoViewer(show: show).transition(.opacity).zIndex(2) }
            if let trailer = model.trailer { TrailerView(url: trailer).transition(.opacity).zIndex(2) }
            if let wrapped = model.wrapped { WrappedView(show: wrapped).transition(.opacity).zIndex(2) }
            if model.playback.showsPlayer { PlayerView(controls: controls).transition(.opacity).zIndex(3) }
            #endif
        }
        .animation(Motion.turn, value: model.playback.showsPlayer)
        // What was open or locked over one video has no place over the next.
        .onChange(of: model.playback.showsPlayer) { _, shows in if !shows { controls.tray = nil; controls.isLocked = false } }
        .onChange(of: model.playback.isInPictureInPicture) { _, isOn in model.playback.pictureInPictureChanged(isOn) }
        .onChange(of: model.playback.isActive && model.playback.isAudio) { _, isOn in if !isOn { model.leave(.nowPlaying) } }
        .animation(.easeOut(duration: 0.3), value: model.showsFooter)
        .animation(Motion.turn, value: model.photo == nil)
        .animation(Motion.turn, value: model.book?.id)
        .animation(Motion.turn, value: model.trailer)
        .animation(Motion.turn, value: model.wrapped)
        .onChange(of: model.playback.isActive && !model.playback.isPaused) { _, plays in if plays { model.wrapped?.sleep() } }
    }

    private var isCovered: Bool { model.pagesAreCovered }
}

extension AppModel {
    var pagesAreCovered: Bool { playback.showsPlayer || photo != nil || book != nil || trailer != nil || wrapped != nil || enlarged?.isLeaving == false }
}

#if os(iOS)
/// What a phone may lie on its side for. When it's closed that way, it stays until the phone has turned upright under it, and then fades:
/// the page would be seen sideways otherwise.
private struct TurnedAway<Value: Equatable, Content: View>: View {
    let value: Value?
    let isSideways: Bool
    @ViewBuilder let content: (Value) -> Content
    @State private var kept: Value?

    private struct Place: Equatable { let isOpen, isSideways: Bool }

    var body: some View {
        ZStack { if let shown = value ?? kept { content(shown).allowsHitTesting(value != nil).transition(.opacity) } }
            // The one that's seen last stays, not the one it was opened with.
            .onChange(of: value) { _, new in if isSideways, let new { kept = new } }
            .task(id: Place(isOpen: value != nil, isSideways: isSideways)) {
                if let value { kept = isSideways ? value : nil; return }
                guard kept != nil else { return }
                try? await Task.sleep(for: .milliseconds(300))
                guard !Task.isCancelled else { return }
                withAnimation(Motion.turn) { kept = nil }
            }
    }
}
#endif

struct PageView: View {
    let page: Page
    var body: some View {
        ZStack {
            Theme.background
            switch page.route {
            case .home: HomePage()
            case .search: SearchPage()
            case .favorites: FavoritesPage()
            case .downloads: DownloadsPage()
            case .serverDownloads: ServerDownloadsPage()
            case let .category(category): CategoryPage(category)
            case .taste: TastePage()
            case .settings: SettingsPage()
            case let .library(item): LibraryPage(library: item)
            case let .detail(item): DetailPage(initial: item)
            case let .collection(item): CollectionPage(initial: item)
            case let .album(item): AlbumPage(initial: item)
            case let .artist(item): ArtistPage(initial: item)
            case let .person(item): PersonPage(initial: item)
            case let .genre(item, library): GenrePage(genre: item, library: library)
            case let .liveTV(item): LiveTVPage(library: item)
            case .nowPlaying: NowPlayingPage()
            case .elsewhere: ElsewherePage()
            }
        }
    }
}

// MARK: - The bar

/// What the page scrolls under: thin glass that fades out below the bar.
struct BarGlass: View {
    @Environment(\.metrics) private var metrics
    var body: some View {
        // Solid behind the status bar of a phone, where a title would shine through otherwise.
        let height = metrics.bar + 44, solid = max(0.3, (metrics.safe.top + 26) / height)
        Rectangle().fill(Material.ultraThin).materialActiveAppearance(.active)
            .mask(LinearGradient(stops: Gradient.eased(.black, from: 1, to: 0).stops.map { .init(color: $0.color, location: solid + $0.location * (1 - solid)) }, startPoint: .top, endPoint: .bottom))
            .frame(height: height).allowsHitTesting(false)
    }
}

struct TopBar: View {
    @Environment(AppModel.self) private var model
    @Environment(\.metrics) private var metrics

    var body: some View {
        let isSelecting = !model.selection.isEmpty
        // A title's own page has no bar until something on it, such as an episode, is selected.
        let isImmersive = model.isImmersive && !isSelecting
        ZStack(alignment: .top) {
            #if os(iOS)
            ClockShade(isOn: isImmersive && model.hasBrightArt)
            #endif
            BarGlass().opacity(isImmersive ? 0 : isSelecting && model.isImmersive ? 1 : model.barGlass)
            HStack(spacing: 10) {
                if model.showsBack {
                    IconButton("chevron.left", "Back", size: 20) { model.back() }
                        .environment(\.colorScheme, .dark)
                        .colorInvert(Platform.isMac && model.hasBrightArt && isImmersive)
                }
                if !isImmersive {
                    if isSelecting { SelectionLine() } else {
                        Places(current: current).transition(.opacity)
                        Spacer(minLength: 0)
                        BarIcons()
                    }
                } else {
                    if model.page.route == .elsewhere { DeviceNames() }
                    Spacer()
                }
            }
            .padding(.leading, model.isFullScreen ? metrics.margin - 12 : 84).padding(.trailing, metrics.margin - 4)
            .frame(height: Theme.barHeight).background(WindowHandle()).touchRow().padding(.top, metrics.safe.top)
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private var current: String? {
        if model.isAt(.home) { return "home" }
        if model.isAt(.search) { return "explore" }
        if model.isAt(.favorites) { return "favorites" }
        return model.visibleLibraries.first { model.isAt(AppModel.place($0)) }?.id
    }
}

/// Home, Explore, the libraries and favourites. The bar says which one is current: a line that had to find out for itself kept the old one marked when it came back and the page changed at once.
private struct Places: View {
    @Environment(AppModel.self) private var model
    @Environment(\.metrics) private var metrics
    let current: String?

    var body: some View {
        ScrollViewReader { reader in
            FadingLine {
                HStack(spacing: 0) {
                    place("Home", "home", .home)
                    place("Explore", "explore", .search)
                    ForEach(model.visibleLibraries) { library in place(library.title, library.id, AppModel.place(library)) }
                    place("Favorites", "favorites", .favorites)
                }
            }
            // A narrow window can't show them all, but always the one you're in.
            .onAppear { if let current { reader.scrollTo(current, anchor: .center) } }
            .onChange(of: metrics.width) { _, _ in if let current { reader.scrollTo(current, anchor: .center) } }
            .onChange(of: current) { _, new in if let new { withAnimation(.easeOut(duration: 0.25)) { reader.scrollTo(new, anchor: .center) } } }
        }
    }

    private func place(_ title: String, _ id: String, _ route: Route) -> some View {
        TextOption(title: title, isOn: current == id, size: metrics.nav, dim: 0.66, padding: 12) { model.jump(to: route) }.artShadow().id(id)
    }
}

/// What can be done to the chosen items, in place of the bar.
struct SelectionLine: View {
    @Environment(AppModel.self) private var model
    @Environment(\.metrics) private var metrics
    @State private var submenu: String?

    var body: some View {
        HStack(spacing: 0) {
            Text(model.selection.count == 1 ? "1 selected" : "\(model.selection.count) selected").font(.ui(metrics.nav, 640)).foregroundStyle(Theme.ink).monospacedDigit().fixedSize().padding(.leading, 12).padding(.trailing, 14)
            FadingLine {
                HStack(spacing: 0) {
                    if let submenu = model.selectionActions.first(where: { $0.id == submenu }) {
                        BackOption(title: submenu.title, size: metrics.nav) { withAnimation(.easeOut(duration: 0.18)) { self.submenu = nil } }
                        ForEach(submenu.children ?? []) { child in TextOption(title: child.title, size: metrics.nav, dim: 0.88) { child.run() } }
                    } else {
                        ForEach(model.selectionActions) { action in
                            TextOption(title: action.title, size: metrics.nav, dim: 0.8) {
                                if action.children != nil { withAnimation(.easeOut(duration: 0.18)) { submenu = action.id } } else { action.run() }
                            }
                        }
                    }
                }
            }
            TextOption(title: "Done", isOn: true, size: metrics.nav) { model.selection = [] }
            Spacer(minLength: 0)
        }
        .onDisappear { submenu = nil }
    }
}

private extension View {
    @ViewBuilder func colorInvert(_ on: Bool) -> some View { if on { self.colorInvert() } else { self } }
}

extension AppModel {
    var allLibraries: [Item] { libraries }
    /// Two servers can give a library the same ID, so a hidden one is remembered with its account.
    private func hiddenKey(_ library: Item) -> String { (accounts.current?.id ?? "") + "/" + library.id }
    func isHidden(_ library: Item) -> Bool { preferences.hiddenLibraries.contains(hiddenKey(library)) }
    func hide(_ library: Item, _ hidden: Bool) {
        preferences.hiddenLibraries.removeAll { $0 == hiddenKey(library) }
        if hidden { preferences.hiddenLibraries.append(hiddenKey(library)) }
    }

    var visibleLibraries: [Item] { libraries.filter { !isHidden($0) } }

    /// Whether the bar should mark a place as the one we're in, including pages opened from it.
    func isAt(_ route: Route) -> Bool {
        // What was found by searching belongs there, wherever the search began.
        if !usesTabs, route == .search || stack.contains(where: { $0.route == .search }) { return route == .search && stack.contains { $0.route == .search } }
        if route == .home { return usesTabs ? tab == .home : stack.count == 1 }
        guard usesTabs ? tab == .library : stack.count > 1 else { return false }
        // A library's details change when it's scanned; it's still the same place.
        switch (stack[usesTabs ? 0 : 1].route, route) {
        case let (.library(a), .library(b)), let (.liveTV(a), .liveTV(b)): return a.id == b.id
        case let (a, b): return a == b
        }
    }
}

// MARK: - Messages

extension View {
    /// A field that's still fading in can't take the keyboard yet, so this asks once it has settled.
    func focusesOnArrival(_ focused: FocusState<Bool>.Binding) -> some View {
        task {
            for _ in 0 ..< 5 where !focused.wrappedValue {
                focused.wrappedValue = true
                try? await Task.sleep(for: .milliseconds(80))
            }
        }
    }
}

struct NoticeLine: View {
    @Environment(AppModel.self) private var model
    @Environment(\.metrics) private var metrics
    @State private var text = ""
    @Environment(\.keyboard) private var keyboard
    @FocusState private var focused: Bool

    /// A title's page on a phone has its buttons at the foot, so there the line comes in from the top.
    private var isAtTop: Bool { metrics.isCompact && model.isImmersive && !model.playback.showsPlayer && model.notice?.placeholder == nil }

    var body: some View {
        let isAtTop = isAtTop
        // How far the line is from its edge, and the shade behind it: at full strength where the words are, so that nothing reads through them.
        let foot: CGFloat = isAtTop || keyboard > 0 || model.playback.showsPlayer ? 0 : model.isImmersive ? model.pageFooterHeight : model.footerHeight
        let edge: CGFloat = isAtTop ? metrics.bar : keyboard > 0 ? keyboard + 14 : (metrics.isCompact ? 18 : 34) + (model.playback.showsPlayer ? 110 : foot)
        let line: CGFloat = metrics.isCompact && model.notice?.placeholder != nil ? 130 : 44
        // Above a bar the shade fades out again, so the bar stays as it was.
        let hasBar = foot > 40
        let under: CGFloat = hasBar ? foot - 14 : 0
        let shade = edge + line + 130 - under
        ZStack(alignment: isAtTop ? .top : .bottom) {
            if let notice = model.notice {
                LinearGradient(gradient: .band(.black.opacity(model.playback.showsPlayer ? 0.7 : 0.93), rising: 118 / shade, falling: hasBar ? (edge - under) / shade : 0), startPoint: isAtTop ? .bottom : .top, endPoint: isAtTop ? .top : .bottom)
                    .frame(height: shade).padding(.bottom, under).allowsHitTesting(false)
                AdaptiveStack(leading: .center, spacing: metrics.isCompact ? 2 : 8) {
                    Text(notice.text).font(.ui(metrics.menu, 580)).foregroundStyle(Theme.ink).lineLimit(metrics.isCompact ? 4 : 2).multilineTextAlignment(.center)
                    if let placeholder = notice.placeholder {
                        Group { if notice.isSecret { SecureField("", text: $text, prompt: prompt(placeholder)) } else { TextField("", text: $text, prompt: prompt(placeholder)) } }
                            .textFieldStyle(.plain).font(.ui(metrics.menu, 640)).foregroundStyle(Theme.ink).tint(Theme.ink).multilineTextAlignment(metrics.isCompact ? .center : .leading)
                            .frame(width: 260, height: metrics.isCompact ? 44 : nil).padding(.leading, metrics.isCompact ? 0 : 12)
                            .focused($focused).onSubmit { submit(notice) }
                            .onAppear { text = "" }.focusesOnArrival($focused)
                        HStack(spacing: 0) {
                            TextOption(title: "Done", isOn: true) { submit(notice) }
                            TextOption(title: "Cancel", dim: 0.8) { model.dismissNotice() }
                        }
                    }
                    HStack(spacing: 0) { ForEach(notice.answers) { answer in TextOption(title: answer.title, isOn: answer.id == notice.answers.first?.id, dim: 0.85) { model.dismissNotice(); answer.run() } } }
                }
                .id(notice.id)
                .padding(.horizontal, metrics.margin)
                .padding(isAtTop ? .top : .bottom, edge)
                .transition(.opacity.combined(with: .offset(y: isAtTop ? -12 : 12)))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: isAtTop ? .top : .bottom)
    }

    private func prompt(_ text: String) -> Text { Text(text).foregroundStyle(Theme.ink.opacity(0.36)) }
    private func submit(_ notice: Notice) {
        let value = notice.isExact ? text : text.trimmingCharacters(in: .whitespaces)
        guard notice.isExact || !value.isEmpty else { return }
        model.dismissNotice()
        notice.submit?(value)
    }
}
