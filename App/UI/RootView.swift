import SwiftUI

struct RootView: View {
    @Environment(AppModel.self) private var model
    @State private var controls = PlayerControls()
    /// The last upright size of a phone, which the pages keep while a video is turned on its side over them.
    @State private var upright: Metrics?
    #if os(iOS)
    @State private var hidesPages = false
    #endif

    var body: some View {
        GeometryReader { geometry in
            let metrics = Self.metrics(geometry, model.preferences.settings)
            ZStack {
                Theme.background
                if let locked = model.accounts.locked { PasscodePage(account: locked) }
                else if model.client == nil { SignInPage() }
                else {
                    browsing(metrics).id(model.accounts.current?.id)
                }
                SizesPanel()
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
        .statusBarHidden(hidesSystemBars).persistentSystemOverlays(hidesSystemBars ? .hidden : .automatic)
        .modifier(MobileSetup(model: model, controls: controls))
        #endif
        .preferredColorScheme(.dark)
        .tint(Theme.ink)
        .task(id: model.accounts.connection) { await model.connectionChanged() }
        .task(id: model.accounts.current?.id) { await model.refreshAddress() }
        .onChange(of: model.playback.isVideo) { _, isOn in model.prefetcher.rest(isOn); if !Platform.isMac { Downloads.shared.pause(.playing, isOn) } }
        .onChange(of: model.playback.message) { _, text in if let text { model.show(text); model.playback.message = nil } }
        // A field left focused underneath would swallow the player's keys.
        .onChange(of: isCovered) { _, covered in if covered { Platform.endEditing() } }
        .onChange(of: model.page.id) { if model.page.route != .search { Platform.endEditing() } }
        #if os(macOS)
        .background(WindowSetup(model: model, controls: controls, showsButtons: showsWindowButtons, showsPlayer: model.playback.showsPlayer))
        #endif
    }

    private static func metrics(_ geometry: GeometryProxy, _ settings: Settings) -> Metrics {
        let cards = settings.cardSize / 100, text = settings.textSize / 100
        #if os(macOS)
        return Metrics(width: geometry.size.width, height: geometry.size.height, cards: cards, text: text)
        #else
        let safe = geometry.safeAreaInsets
        return Metrics(width: geometry.size.width + safe.leading + safe.trailing, height: geometry.size.height + safe.top + safe.bottom, safe: safe, cards: cards, text: text)
        #endif
    }

    #if os(iOS)
    private var hidesSystemBars: Bool { model.playback.showsPlayer && !controls.isVisible || model.trailer != nil }

    private func pageMetrics(_ now: Metrics) -> Metrics {
        guard Platform.isPhone, now.width > now.height else { return now }
        return upright ?? Metrics(width: now.height, height: now.width, safe: EdgeInsets(top: 59, leading: 0, bottom: 34, trailing: 0), cards: now.cards, text: now.text)
    }
    #endif

    /// Close, minimise and full screen fade out with the player's controls.
    private var showsWindowButtons: Bool {
        let playback = model.playback
        return !playback.showsPlayer || controls.isVisible || playback.error != nil || playback.asksStillWatching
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
                PagesView(model: model, controls: controls, pages: model.pages, front: model.page.id, usesTabs: model.usesTabs, metrics: upright, isCovered: isCovered, isHidden: covers)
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
            if let book = model.book { BookReader(item: book).transition(.opacity).zIndex(2) }
            #if os(iOS)
            let isSideways = Platform.isPhone && metrics.width > metrics.height
            TurnedAway(value: model.photo, isSideways: isSideways) { PhotoViewer(show: $0) }.zIndex(2)
            TurnedAway(value: model.trailer, isSideways: isSideways) { TrailerView(url: $0) }.zIndex(2)
            // The small window's picture belongs to the player's own view, which has to stay for as long as the window does.
            let isAside = !model.playback.showsPlayer, isSmall = isAside && model.playback.isInPictureInPicture
            TurnedAway(value: !isAside || isSmall ? true : nil, isSideways: isSideways) { _ in
                PlayerView(controls: controls)
                    .onChange(of: isAside) { _, isAside in if isAside { withAnimation(Motion.turn) { controls.tray = nil; controls.isVisible = false } } else { controls.wake() } }
            }
            .allowsHitTesting(!isAside).accessibilityHidden(isAside).zIndex(isSmall ? -1 : 3)
            #else
            if let show = model.photo { PhotoViewer(show: show).transition(.opacity).zIndex(2) }
            if let trailer = model.trailer { TrailerView(url: trailer).transition(.opacity).zIndex(2) }
            if model.playback.showsPlayer { PlayerView(controls: controls).transition(.opacity).zIndex(3) }
            #endif
        }
        .animation(Motion.turn, value: model.playback.showsPlayer)
        // What was open or locked over one video has no place over the next.
        .onChange(of: model.playback.showsPlayer) { _, shows in if !shows { controls.tray = nil; controls.isLocked = false } }
        .onChange(of: model.playback.isInPictureInPicture) { _, isOn in model.playback.pictureInPictureChanged(isOn) }
        .onChange(of: model.playback.isActive && model.playback.isAudio) { _, isOn in if !isOn { model.leaveNowPlaying() } }
        .animation(.easeOut(duration: 0.3), value: model.showsFooter)
        .animation(Motion.turn, value: model.photo == nil)
        .animation(Motion.turn, value: model.book?.id)
        .animation(Motion.turn, value: model.trailer)
    }

    private var isCovered: Bool { model.playback.showsPlayer || model.photo != nil || model.book != nil || model.trailer != nil || model.enlarged?.isLeaving == false }
}

#if os(iOS)
/// What a phone may lie on its side for. When it's closed that way, it stays until the phone has turned upright under it, and then fades:
/// the page would be seen sideways otherwise.
private struct TurnedAway<Value, Content: View>: View {
    let value: Value?
    let isSideways: Bool
    @ViewBuilder let content: (Value) -> Content
    @State private var kept: Value?

    private struct Place: Equatable { let isOpen, isSideways: Bool }

    var body: some View {
        ZStack { if let shown = value ?? kept { content(shown).allowsHitTesting(value != nil).transition(.opacity) } }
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
                        if let menu = model.barMenu { Spacer(minLength: 0); BarMenuLine(menu: menu).transition(.opacity.combined(with: .offset(x: 14))) } else { Places(current: current).transition(.opacity); Spacer(minLength: 0) }
                        BarIcons()
                    }
                } else { Spacer() }
            }
            .padding(.leading, model.isFullScreen ? metrics.margin - 12 : 84).padding(.trailing, metrics.margin - 4)
            .frame(height: Theme.barHeight).background(WindowHandle()).touchRow().padding(.top, metrics.safe.top)
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private var current: String? {
        if model.isAt(.home) { return "home" }
        if model.isAt(.favorites) { return "favorites" }
        return model.visibleLibraries.first { model.isAt(AppModel.place($0)) }?.id
    }
}

/// Home, the libraries and favourites. The bar says which one is current: a line that had to find out for itself kept the old one marked when a menu closed and the page changed at once.
private struct Places: View {
    @Environment(AppModel.self) private var model
    @Environment(\.metrics) private var metrics
    let current: String?

    var body: some View {
        ScrollViewReader { reader in
            FadingLine {
                HStack(spacing: 0) {
                    place("Home", "home", .home)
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

/// Watching together, playing on something else, search and who's signed in.
struct BarIcons: View {
    @Environment(AppModel.self) private var model
    var showsSearch = true

    var body: some View {
        HStack(spacing: 4) {
            if model.user?.policy?.syncPlayAccess != "None" { IconButton("person.2", "SyncPlay", size: 18, isOn: model.barMenu == .together || model.playback.sync.isActive) { model.toggleBarMenu(.together) } }
            IconButton("tv.badge.wifi", "Play on", size: 18, isOn: model.barMenu == .devices || model.devices.target != nil) { model.toggleBarMenu(.devices) }
            if showsSearch { IconButton("magnifyingglass", "Search", size: 18, isOn: model.page.route == .search) { model.page.route == .search ? model.back() : model.open(.search) } }
            Button { model.toggleBarMenu(.account) } label: {
                Avatar(name: model.accounts.current?.userName ?? "", url: model.user.flatMap { model.client?.userImageURL($0) }, size: 30)
                    .overlay(alignment: .bottomTrailing) { if Downloads.shared.isBusy { Circle().fill(Theme.ink).frame(width: 9, height: 9) } }
            }
            .buttonStyle(PlainPress(scale: 0.93)).padding(.leading, 8).help("Account").accessibilityLabel("Account")
        }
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
        // What was found by searching has no place in the bar.
        if !usesTabs, stack.contains(where: { $0.route == .search }) { return false }
        if route == .home { return usesTabs ? tab == .home : stack.count == 1 }
        guard usesTabs ? tab == .library : stack.count > 1 else { return false }
        // A library's details change when it's scanned; it's still the same place.
        switch (stack[usesTabs ? 0 : 1].route, route) {
        case let (.library(a), .library(b)), let (.liveTV(a), .liveTV(b)): return a.id == b.id
        case let (a, b): return a == b
        }
    }
}

/// A menu that takes over the bar's own line.
struct BarMenuLine: View {
    @Environment(AppModel.self) private var model
    @Environment(\.metrics) private var metrics
    let menu: BarMenu
    @State private var groups: [SyncGroup] = []
    @State private var isLoading = true

    var body: some View {
        HStack(spacing: 0) {
            switch menu {
            case .account:
                if !model.usesTabs { option("Downloads") { model.jump(to: .downloads) } }
                option("Settings") { model.jump(to: .settings) }
                ForEach(model.accounts.all.filter { $0.id != model.accounts.current?.id }) { account in option(name(account)) { model.accounts.open(account) } }
                option("Add account") { model.accounts.showSignIn() }
                option("Sign out") { if let account = model.accounts.current { model.accounts.signOut(account) } }
            case .devices:
                label("Play on")
                option(Platform.thisDevice, isOn: model.devices.target == nil) { model.devices.choose(nil) }
                ForEach(model.devices.available) { device in option(device.deviceName ?? device.client ?? "Device", isOn: model.devices.target?.id == device.id) { model.devices.choose(device) } }
                if !isLoading, model.devices.available.isEmpty { Text("Open Jellyfin on another device to control it here").font(.ui(metrics.nav)).foregroundStyle(Theme.soft).padding(.leading, 11) }
            case .together:
                label("SyncPlay")
                if let name = model.playback.sync.groupName {
                    HStack(spacing: 8) {
                        Text(name).font(.ui(metrics.nav, 640)).foregroundStyle(Theme.ink)
                        Text(model.playback.sync.participants.joined(separator: ", ")).font(.ui(metrics.nav)).foregroundStyle(Theme.soft)
                    }
                    .lineLimit(1).padding(.horizontal, 11)
                    if model.playback.sync.canRejoin { option("Back to the video") { model.playback.sync.rejoin() } }
                    option("Leave") { model.playback.sync.leave() }
                } else {
                    ForEach(groups) { group in option(group.groupName ?? "Group") { join(group) } }
                    if model.user?.policy?.syncPlayAccess != "JoinGroups" {
                        option("Start a group") {
                            let name = "\(model.accounts.current?.userName ?? "My")’s group"
                            Task { do { try await model.playback.sync.create(name: name); model.show("Started \(name). Anything you play now, everyone sees.") } catch { model.show("The server couldn't start a group.") } }
                        }
                    }
                }
            }
        }
        .padding(.trailing, 10)
        .task(id: menu) {
            isLoading = true
            if menu == .devices { await model.devices.refresh() }
            if menu == .together { groups = (try? await model.client?.syncGroups()) ?? [] }
            isLoading = false
        }
    }

    private func name(_ account: Account) -> String {
        let isAmbiguous = model.accounts.all.filter { $0.userName == account.userName }.count > 1
        return isAmbiguous ? "\(account.userName) on \(account.serverName)" : account.userName
    }

    private func label(_ text: String) -> some View { Text(text).font(.ui(metrics.nav, 550)).foregroundStyle(Theme.soft).padding(.trailing, 10).fixedSize() }
    private func option(_ title: String, isOn: Bool = false, _ run: @escaping () -> Void) -> some View {
        TextOption(title: title, isOn: isOn, size: metrics.nav, dim: 0.82) { model.closeBarMenu(); run() }.artShadow()
    }

    private func join(_ group: SyncGroup) { Task { do { try await model.playback.sync.join(group) } catch { model.show("That group couldn't be joined.") } } }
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
        let value = text.trimmingCharacters(in: .whitespaces)
        guard !value.isEmpty else { return }
        model.dismissNotice()
        notice.submit?(value)
    }
}
