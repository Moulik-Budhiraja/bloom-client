import SwiftUI

struct RootView: View {
    @Environment(AppModel.self) private var model
    @State private var controls = PlayerControls()

    var body: some View {
        GeometryReader { geometry in
            let metrics = Metrics(width: geometry.size.width, height: geometry.size.height)
            ZStack {
                Theme.background
                if let locked = model.accounts.locked { PasscodePage(account: locked) }
                else if model.client == nil { SignInPage() }
                else {
                    browsing.id(model.accounts.current?.id)
                }
                NoticeLine()
            }
            .environment(\.metrics, metrics)
            .environment(controls)
        }
        .ignoresSafeArea()
        .preferredColorScheme(.dark)
        .tint(Theme.ink)
        .task(id: model.accounts.connection) { await model.connectionChanged() }
        .task(id: model.accounts.current?.id) { await model.accounts.refresh() }
        .onChange(of: model.playback.message) { _, text in if let text { model.show(text); model.playback.message = nil } }
        // A field left focused underneath would swallow the player's keys.
        .onChange(of: isCovered) { _, covered in if covered { NSApp.keyWindow?.makeFirstResponder(nil) } }
        .onChange(of: model.page.id) { if model.page.route != .search { NSApp.keyWindow?.makeFirstResponder(nil) } }
        .background(WindowSetup(model: model, controls: controls, showsButtons: showsWindowButtons))
    }

    /// Close, minimise and full screen fade out with the player's controls.
    private var showsWindowButtons: Bool {
        let playback = model.playback
        return !playback.showsPlayer || controls.isVisible || playback.error != nil || playback.asksStillWatching
    }

    private var browsing: some View {
        ZStack {
            // Earlier pages stay alive underneath, so going back is instant and lands where you left.
            ForEach(model.stack) { page in
                let isTop = page.id == model.page.id
                PageView(page: page)
                    .environment(\.isActivePage, isTop && !isCovered)
                    .opacity(isTop ? 1 : 0).allowsHitTesting(isTop && !isCovered).accessibilityHidden(!isTop || isCovered)
                    .transition(.opacity)
            }
            if model.showsFooter { PlayingBar().transition(.opacity.combined(with: .offset(y: 30))) }
            TopBar().accessibilityHidden(isCovered)
            if let show = model.photo { PhotoViewer(show: show).transition(.opacity).zIndex(2) }
            if let book = model.book { BookReader(item: book).transition(.opacity).zIndex(2) }
            if let trailer = model.trailer { TrailerView(url: trailer).transition(.opacity).zIndex(2) }
            if model.playback.showsPlayer { PlayerView(controls: controls).transition(.opacity).zIndex(3) }
        }
        .animation(.easeOut(duration: 0.3), value: model.playback.showsPlayer)
        .onChange(of: model.playback.isInPictureInPicture) { _, isOn in model.playback.pictureInPictureChanged(isOn) }
        .onChange(of: model.playback.isActive && model.playback.isAudio) { _, isOn in if !isOn { model.leaveNowPlaying() } }
        .animation(.easeOut(duration: 0.3), value: model.showsFooter)
        .animation(.easeOut(duration: 0.25), value: model.photo == nil)
        .animation(.easeOut(duration: 0.25), value: model.book?.id)
        .animation(.easeOut(duration: 0.25), value: model.trailer)
    }

    private var isCovered: Bool { model.playback.showsPlayer || model.photo != nil || model.book != nil || model.trailer != nil }
}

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

struct TopBar: View {
    @State private var submenu: String?
    @Environment(AppModel.self) private var model
    @Environment(\.metrics) private var metrics

    var body: some View {
        let isSelecting = !model.selection.isEmpty
        // A title's own page has no bar until something on it, such as an episode, is selected.
        let isImmersive = model.isImmersive && !isSelecting
        ZStack(alignment: .top) {
            Rectangle().fill(Material.ultraThin).materialActiveAppearance(.active)
                .mask(LinearGradient(stops: Gradient.eased(.black, from: 1, to: 0).stops.map { .init(color: $0.color, location: 0.3 + $0.location * 0.7) }, startPoint: .top, endPoint: .bottom))
                .frame(height: Theme.barHeight + 44).opacity(isImmersive ? 0 : isSelecting && model.isImmersive ? 1 : model.barGlass).allowsHitTesting(false)
            HStack(spacing: 10) {
                if model.showsBack {
                    IconButton("chevron.left", "Back", size: 20) { model.back() }
                        .environment(\.colorScheme, .dark)
                        .colorInvert(model.hasBrightArt && isImmersive)
                }
                if !isImmersive {
                    if isSelecting { selection } else {
                        if let menu = model.barMenu { Spacer(minLength: 0); BarMenuLine(menu: menu).transition(.opacity.combined(with: .offset(x: 14))) } else { places.transition(.opacity); Spacer(minLength: 0) }
                        icons
                    }
                } else { Spacer() }
            }
            .padding(.leading, model.isFullScreen ? metrics.margin - 12 : 84).padding(.trailing, metrics.margin - 4)
            .frame(height: Theme.barHeight)
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private var places: some View {
        FadingLine {
            HStack(spacing: 0) {
                place("Home", .home)
                ForEach(model.visibleLibraries) { library in place(library.title, library.collectionType == "livetv" ? .liveTV(library) : .library(library)) }
                place("Favorites", .favorites)
            }
        }
    }

    private func place(_ title: String, _ route: Route) -> some View {
        TextOption(title: title, isOn: model.isAt(route), size: metrics.nav, dim: 0.66, padding: 12) { model.jump(to: route) }.artShadow()
    }

    private var icons: some View {
        HStack(spacing: 4) {
            if model.user?.policy?.syncPlayAccess != "None" { IconButton("person.2", "SyncPlay", size: 18, isOn: model.barMenu == .together || model.playback.sync.isActive) { model.toggleBarMenu(.together) } }
            IconButton("tv.badge.wifi", "Play on", size: 18, isOn: model.barMenu == .devices || model.devices.target != nil) { model.toggleBarMenu(.devices) }
            IconButton("magnifyingglass", "Search", size: 18, isOn: model.page.route == .search) { model.page.route == .search ? model.back() : model.open(.search) }
            Button { model.toggleBarMenu(.account) } label: {
                Avatar(name: model.accounts.current?.userName ?? "", url: model.user.flatMap { model.client?.userImageURL($0) }, size: 30)
                    .overlay(alignment: .bottomTrailing) { if Downloads.shared.isBusy { Circle().fill(Theme.ink).frame(width: 9, height: 9) } }
            }
            .buttonStyle(PlainPress(scale: 0.93)).padding(.leading, 8).help("Account").accessibilityLabel("Account")
        }
    }

    private var selection: some View {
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
        if stack.contains(where: { $0.route == .search }) { return false }
        if route == .home { return stack.count == 1 }
        guard stack.count > 1 else { return false }
        // A library's details change when it's scanned; it's still the same place.
        switch (stack[1].route, route) {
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
                option("Downloads") { model.jump(to: .downloads) }
                option("Settings") { model.jump(to: .settings) }
                ForEach(model.accounts.all.filter { $0.id != model.accounts.current?.id }) { account in option(name(account)) { model.accounts.open(account) } }
                option("Add account") { model.accounts.showSignIn() }
                option("Sign out") { if let account = model.accounts.current { model.accounts.signOut(account) } }
            case .devices:
                label("Play on")
                option("This Mac", isOn: model.devices.target == nil) { model.devices.choose(nil) }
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
    @FocusState private var focused: Bool

    var body: some View {
        ZStack(alignment: .bottom) {
            if let notice = model.notice {
                LinearGradient(gradient: .eased(.black, from: 0, to: 0.85), startPoint: .top, endPoint: .bottom).frame(height: 190).allowsHitTesting(false)
                HStack(spacing: 8) {
                    Text(notice.text).font(.ui(metrics.menu, 580)).foregroundStyle(Theme.ink).lineLimit(2)
                    if let placeholder = notice.placeholder {
                        Group { if notice.isSecret { SecureField("", text: $text, prompt: prompt(placeholder)) } else { TextField("", text: $text, prompt: prompt(placeholder)) } }
                            .textFieldStyle(.plain).font(.ui(metrics.menu, 640)).foregroundStyle(Theme.ink).tint(Theme.ink).frame(width: 260).padding(.leading, 12)
                            .focused($focused).onSubmit { submit(notice) }
                            .onAppear { text = "" }.focusesOnArrival($focused)
                        TextOption(title: "Done", isOn: true) { submit(notice) }
                        TextOption(title: "Cancel", dim: 0.8) { model.dismissNotice() }
                    }
                    ForEach(notice.answers) { answer in TextOption(title: answer.title, isOn: answer.id == notice.answers.first?.id, dim: 0.85) { model.dismissNotice(); answer.run() } }
                }
                .id(notice.id)
                .padding(.bottom, 34 + (model.playback.showsPlayer ? 110 : model.footerHeight))
                .transition(.opacity.combined(with: .offset(y: 12)))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
    }

    private func prompt(_ text: String) -> Text { Text(text).foregroundStyle(Theme.ink.opacity(0.36)) }
    private func submit(_ notice: Notice) {
        let value = text.trimmingCharacters(in: .whitespaces)
        guard !value.isEmpty else { return }
        model.dismissNotice()
        notice.submit?(value)
    }
}
