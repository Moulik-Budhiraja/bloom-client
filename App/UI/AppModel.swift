import Observation
import Network
import SwiftUI

enum Route: Hashable {
    case home, search, favorites, downloads, requests, settings
    case library(Item)
    case detail(Item)
    case collection(Item)
    case album(Item)
    case artist(Item)
    case person(Item)
    case genre(Item, library: Item?)
    case liveTV(Item)
    case nowPlaying
}

enum Tab: CaseIterable { case home, library, search, downloads }

struct Page: Identifiable, Equatable {
    let id = UUID()
    let route: Route
    static func == (a: Page, b: Page) -> Bool { a.id == b.id }
}

/// Something that can be done to an item. The same list makes the row of options on an item's page and the menu on a right click.
struct ItemAction: Identifiable {
    var title: String
    var isOn = false
    var children: [ItemAction]?
    var run: @MainActor () -> Void = {}
    var id: String { title }
}

/// A question or a message, shown as a line at the foot of the window.
struct Notice: Identifiable {
    struct Answer: Identifiable { var title: String; var run: @MainActor () -> Void; var id: String { title } }
    let id = UUID()
    var text: String
    var answers: [Answer] = []
    /// Asks for a line of text when set.
    var placeholder: String?
    var isSecret = false
    /// Takes what was typed as it is, also spaces and nothing at all. An account doesn't have to have a password.
    var isExact = false
    var submit: (@MainActor (String) -> Void)?
}

@MainActor @Observable
final class AppModel {
    let preferences: Preferences
    let accounts: Accounts
    let playback: PlaybackManager
    let devices: Devices
    let remembered: Remembered
    let requests: Requests

    var libraries: [Item] = []
    private(set) var stack: [Page] = [Page(route: .home)]
    /// A phone has a bar of places at the bottom, each with pages of its own. `stack` is the one in front and the others wait here.
    private(set) var usesTabs = Platform.isPhone
    private(set) var tab = Tab.home
    private var parked: [Tab: [Page]] = [:]
    /// Every page that's kept alive, in an order that doesn't change as places are switched.
    var pages: [Page] { usesTabs ? Tab.allCases.flatMap { $0 == tab ? stack : parked[$0] ?? [] } : stack }
    func isRoot(_ page: Page) -> Bool { page.id == stack[0].id || !stack.contains { $0.id == page.id } }
    /// Goes up when the place that's already open is tapped again.
    private(set) var topRequests = 0
    /// What the system keeps for itself at the foot of the screen.
    var bottomInset: CGFloat = 0
    private(set) var playlists: [Item] = []
    private(set) var collections: [Item] = []
    /// Watched and favourite states that changed since a list was loaded.
    private(set) var userData: [String: UserData] = [:]
    /// What was just taken out of a row on the home page, until the server's list goes without it.
    private(set) var withdrawn: Set<Withdrawal> = []
    /// How many titles are being taken out or put back right now. The rows glide to their new places then, and the page doesn't hold on to what's in view.
    @ObservationIgnored private(set) var glides = 0
    /// Goes up when songs were played here, which only matters to pages that go by that. What came in shortly before may not have counted them yet.
    private(set) var plays = 0 { didSet { PageStore.shared.expire() } }
    @ObservationIgnored private var playsTask: Task<Void, Never>?
    /// The songs that were played here, with their albums and folders, and whether each was a favorite when the server last spoke of it.
    @ObservationIgnored private var counted: [String: Bool] = [:]
    /// Goes up when the server's library or someone's progress changes, so open pages reload.
    private(set) var revision = 0 { didSet { PageStore.shared.expire() } }
    /// The first reload that can account for the latest change to titles, even on pages we haven't fetched.
    @ObservationIgnored private(set) var titleRevision = 0
    private(set) var isOffline = false {
        // Pages show their last copy, which looks as if nothing's wrong. Without one they say so themselves.
        didSet { if isOffline, !oldValue, !libraries.isEmpty { show("Can't reach \(accounts.current?.serverName ?? "the server").") } }
    }
    var user: User?

    /// The library that's about to be shown with its newest first.
    var newestFirst: String?

    var notice: Notice?
    /// Set while someone picks how big a download may be.
    var sizes: SizeChoice?
    /// 0 when the page is at the top, 1 when content is passing under the bar.
    var barGlass = 0.0
    /// True when the art behind the back arrow is too bright for a light arrow.
    var hasBrightArt = false
    /// Whether anything of the window's own is in the corner of the bar.
    var isFullScreen = !Platform.isMac
    var photo: PhotoShow?
    /// A picture that was clicked on its page, for as long as it's away from there.
    var enlarged: Enlarged?
    var book: Item?
    /// The page or chapter that's open in the reader, and how many there are.
    var bookPlace = 0
    var bookLength = 0
    var canEditCollections: Bool { user?.policy?.enableCollectionManagement == true || user?.policy?.isAdministrator == true }

    func turnPage(_ step: Int) { bookPlace = min(max(0, bookLength - 1), max(0, bookPlace + step)) }
    static func savedPlace(_ item: Item) -> Int { UserDefaults.standard.integer(forKey: "book/" + item.id) }
    /// A trailer that lives on the web.
    var trailer: URL?
    #if os(macOS)
    /// What's open on the page in front, the last one opened at the end.
    @ObservationIgnored var unfolded: [Unfolded] = []
    /// Something on the page in front, whose scroll view the keys move.
    @ObservationIgnored weak var scrolled: NSView?
    #endif
    @ObservationIgnored let themes = Themes()
    @ObservationIgnored private(set) lazy var prefetcher = Prefetcher(self)
    /// Items chosen with ⌘-click.
    var selection: [Item] = []

    @ObservationIgnored private var socket: ServerSocket?
    @ObservationIgnored private var networkTask: Task<Void, Never>?
    @ObservationIgnored private var noticeTask: Task<Void, Never>?
    @ObservationIgnored private var reloadTask: Task<Void, Never>?
    @ObservationIgnored private var pendingTitleChange: UUID?
    @ObservationIgnored private var openAccount: String?
    /// The account whose home page was read while the app started.
    @ObservationIgnored private var startedWith: String?
    /// Where to go once someone is signed in.
    @ObservationIgnored private var landing: Route?
    @ObservationIgnored let network = NWPathMonitor()

    init(defaults: UserDefaults = .standard) {
        Stopwatch.launch("app starts")
        preferences = Preferences(defaults: defaults)
        accounts = Accounts(defaults: defaults)
        preferences.use(nil, account: accounts.current?.id)
        playback = PlaybackManager(preferences: preferences)
        devices = Devices()
        remembered = Remembered(defaults: defaults)
        requests = Requests(defaults: defaults)
        playback.onStart = { [weak self] in self?.started($0) }
        playback.onLibraryChange = { [weak self] in self?.stopped($0) }
        devices.model = self
        requests.model = self
        ImageLoader.screen = Platform.longestSide
        network.pathUpdateHandler = { [weak self] path in
            let isMetered = path.isExpensive || path.isConstrained
            Task { @MainActor in self?.prefetcher.isMetered = isMetered; self?.playback.isMetered = isMetered }
            guard path.status == .satisfied else { return }
            Task { @MainActor in self?.networkChanged() }
        }
        network.start(queue: .main)
        #if os(iOS)
        if let account = accounts.current?.id {
            HeadStart.begin(account: account) { [weak self] saved in
                guard let self, openAccount == nil, accounts.current?.id == account else { return }
                libraries = saved
                startedWith = account
            }
        }
        ConvertingOutside.shared.reconnect = { [weak self] in await self?.goOnWithDownloads() }
        ConvertingOutside.shared.film = { [weak self] in (self?.playback.isVideo ?? false, self?.playback.playsOutside ?? false) }
        #endif
        Downloads.shared.knows = { [weak self] in self?.accounts.client(for: $0) }
        // One that waits for the app to come back needs nothing until then, and the system would leave the downloads alone for as long.
        playback.askForConnection = { [weak self] in Downloads.shared.hold($0 && (!Downloads.shared.isAway || self?.playback.playsOutside == true)) }
        Stopwatch.launch("model made")
    }

    /// Back from the background, where the connection was cut and time passed.
    func returned() {
        accounts.wake()
        ImageLoader.shared.returning()
        guard client != nil else { return ImageLoader.shared.away(false) }
        // What the server said meanwhile wasn't heard.
        counted = [:]
        socket?.stop()
        socket?.start()
        networkChanged()
        remembered.refresh()
        preferences.refresh()
        refreshLibrary()
    }

    /// Leaving home or coming back can make the server's other address the quicker one. A network comes in several steps, and a Wi-Fi that's still joining would make the one at home look gone, so this waits for a quiet moment.
    private func networkChanged() {
        networkTask?.cancel()
        networkTask = Task {
            for wait in [1, secondLook] {
                try? await Task.sleep(for: .seconds(wait))
                guard !Task.isCancelled else { return }
                // Coming back from the background looks again anyway. Only downloads go on until then, and would do that at the slower address.
                if wait == secondLook, prefetcher.isAway, !Downloads.shared.hasMore { return networkTask = nil }
                let address = client?.base
                await refreshAddress()
                guard !Task.isCancelled else { return }
                preferences.refresh()
                requests.use(client, account: accounts.current)
                #if os(iOS)
                // No page is shown that would follow the server to its other address.
                if Downloads.shared.isAway { connectDownloads() }
                #endif
                // At another address all the server's pictures are asked for anew. The old one may not answer for a minute.
                let left = client?.base == address ? nil : address
                Task { await ImageLoader.shared.again(except: left) }
                playback.use(client)
                prefetcher.again()
                if isOffline { refreshLibrary() }
                guard accounts.leftInDoubt != nil else { break }
            }
            networkTask = nil
            accounts.leftInDoubt = nil
        }
    }

    /// An address that said nothing may only have been slow, as when the server or the Wi-Fi is still waking up. So once it's been left, it's asked again this many seconds later, counted anew when the network changes in between. That's all, or it would go on for as long as someone is away.
    @ObservationIgnored var secondLook = 4.0

    #if os(iOS)
    /// The system gave the app some time while nobody looks at it, maybe somewhere else than where it was left.
    private func goOnWithDownloads() async {
        accounts.wake()
        await refreshAddress()
        // The address may only have been slow. It's asked again in a second, and nothing has to move there and back.
        for _ in 0 ..< 40 where accounts.leftInDoubt != nil && networkTask != nil { try? await Task.sleep(for: .milliseconds(100)) }
        connectDownloads()
        await Downloads.shared.pickedUp()
    }

    private func connectDownloads() {
        // One behind a passcode isn't opened for this.
        guard let account = (accounts.current ?? accounts.locked)?.id, let client = accounts.client(for: account) else { return }
        if Downloads.shared.account == nil { Downloads.shared.account = account }
        Downloads.shared.connect(client)
    }
    #endif

    /// Moves to the server's quickest address, and says so when one turned out to be another server.
    func refreshAddress() async {
        let gone = await accounts.refresh().map { $0.host() ?? $0.absoluteString }
        if !gone.isEmpty { show("Removed \(gone.formatted()). It's a different copy of your server.") }
        if accounts.leftInDoubt != nil, networkTask == nil { networkChanged() }
    }

    var client: JellyfinClient? { accounts.client }
    var page: Page { _ = moves; return stack[stack.count - 1] }
    var canGoBack: Bool { stack.count > 1 }
    /// Whether there's a page or something open over it to go back from.
    var goesBack: Bool { canGoBack || enlarged?.isLeaving == false || sizes != nil || requests.seasons != nil || !selection.isEmpty }
    /// The bar already says where you are on its own places, and an arrow there would push them all aside.
    var showsBack: Bool {
        if usesTabs { return canGoBack }
        return switch page.route {
        case .home, .liveTV, .favorites, .search: false
        // Folders inside a library open the same way but aren't in the bar.
        case .library(let item): canGoBack && !libraries.contains { $0.id == item.id }
        default: canGoBack
        }
    }
    /// Pages that are about one thing hide the bar and leave the art alone.
    var isImmersive: Bool {
        switch page.route {
        case .detail, .nowPlaying: true
        default: false
        }
    }

    // MARK: Signing in and out

    /// Runs whenever a different account becomes active.
    /// Follows the account, and moves over to the new address when the same account is reached another way.
    func connectionChanged() async {
        socket?.stop()
        socket = nil
        playback.use(client)
        preferences.use(client, account: accounts.current?.id)
        remembered.use(client, account: accounts.current?.id)
        requests.use(client, account: accounts.current)
        if let id = accounts.current?.id, id == openAccount {
            // The open page goes first. All of this comes with it, so a reload that's still waiting has nothing left to do.
            reloadTask?.cancel()
            refreshPages()
            await loadAccount()
            await refreshCatalogIfNeeded()
            return
        }
        openAccount = accounts.current?.id
        PageStore.shared.user = client?.userID ?? ""
        let hasStarted = startedWith != nil && startedWith == openAccount
        startedWith = nil
        if hasStarted {
            // The home page is there already, with everything it needs.
            Downloads.shared.account = openAccount
            prefetcher.again()
            if let landing { self.landing = nil; jump(to: landing) }
            return await loadAccount()
        }
        PageStore.shared.clear()
        prefetcher.reset()
        devices.forget()
        Downloads.shared.account = accounts.current?.id
        isOffline = false
        libraries = []
        playlists = []
        collections = []
        userData = [:]
        counted = [:]
        withdrawn = []
        user = nil
        move(nil) {
            leavePage()
            stack = [Page(route: .home)]
            parked = [:]
            tab = .home
        }
        if let landing { self.landing = nil; jump(to: landing) }
        guard let account = accounts.current else { return }
        if let saved: [Item] = await DiskCache.shared.read("views/" + account.id) { withAnimation(Motion.arrive) { libraries = saved } }
        await loadAccount()
    }

    /// What someone set on the server that changes what pages ask for: the libraries they keep out of the latest titles, and "missing" to see missing episodes. Until the server has said who this is, it's what it was the last time.
    var listSettings: [String] {
        guard let user else { return accounts.current?.listSettings ?? [] }
        return (user.configuration?.latestItemsExcludes ?? []) + (user.configuration?.displayMissingEpisodes == true ? ["missing"] : [])
    }

    private func loadAccount() async {
        guard let client else { return }
        await loadLibraries()
        guard self.client === client else { return }
        await loadUser()
        guard self.client === client else { return }
        connect(client)
        await loadLists()
    }

    /// Whoever was there before stays when the server can't say.
    private func loadUser() async {
        guard let client, let found = try? await client.me(), self.client === client, var account = accounts.current else { return }
        let before = listSettings, isNew = user == nil
        user = found
        account.userName = found.name ?? account.userName
        account.userImageTag = found.primaryImageTag
        account.listSettings = listSettings
        if account != accounts.current { accounts.update(account) }
        // The home page already went by the ones from the last time. Any other page didn't, and may lack the missing episodes.
        if listSettings != before || isNew && page.route != .home && listSettings.contains("missing") { refreshPages() }
    }

    func loadLibraries() async {
        guard let client, let account = accounts.current else { return }
        do {
            let views = try await client.views()
            guard self.client === client else { return }
            isOffline = false
            Downloads.shared.connect(client)
            Task { await Downloads.shared.sendPlaces(to: client) }
            if views != libraries { withAnimation(Motion.arrive) { libraries = views } }
            await DiskCache.shared.write(views, "views/" + account.id)
        } catch JellyfinError.unauthorized {
            // Another of its addresses may still take the sign-in.
            await refreshAddress()
            guard self.client === client else { return }
            // On another network the address can belong to something else entirely.
            guard let info = try? await JellyfinClient.publicInfo(at: client.base), info.id == account.serverID else { return isOffline = true }
            guard self.client === client else { return }
            show("Your sign-in has expired.")
            accounts.expire()
        } catch is CancellationError {
        } catch { if self.client === client { isOffline = true } }
    }

    func loadLists() async {
        guard let client else { return }
        async let lists = try? client.items(["includeItemTypes": "Playlist", "recursive": "true", "sortBy": "SortName"])
        async let sets = try? client.items(["includeItemTypes": "BoxSet", "recursive": "true", "sortBy": "SortName"])
        let found = await (lists, sets)
        guard self.client === client else { return }
        playlists = found.0?.items ?? playlists
        collections = found.1?.items ?? collections
    }

    // MARK: Moving around

    /// Whether the page that's open now came with a movement, and wasn't just there.
    @ObservationIgnored private(set) var movesPages = false

    /// Counts what `animate` has done. Whoever asks for the page also looks at this, so the window always does.
    private var moves = 0

    /// When something has just changed without an animation, SwiftUI draws in the middle of the first change that comes with one. It still sees the value from before, and never
    /// hears that there's a new one. So a number that nobody sees goes first, and everything after that is noticed.
    private func animate(_ animation: Animation?, _ change: () -> Void) {
        var transaction = Transaction(animation: animation)
        transaction.disablesAnimations = animation == nil
        withTransaction(transaction) { moves += 1; change() }
    }

    /// Changes which page is open, together with everything that changes along with it.
    private func move(_ animation: Animation?, _ change: () -> Void) {
        movesPages = animation != nil
        animate(animation, change)
    }

    /// What belongs to the page that's being left.
    private func leavePage() { enlarged = nil; selection = []; hasBrightArt = false }

    func open(_ route: Route) {
        guard page.route != route else { return }
        Stopwatch.begin("open")
        // Before the page goes, or the keyboard comes back along with it.
        if !Platform.isMac { Platform.endEditing() }
        move(turning) {
            sizes = nil
            requests.seasons = nil
            leavePage()
            barGlass = 0
            stack.append(Page(route: route))
        }
    }

    func back() {
        if let enlarged, !enlarged.isLeaving { return shrink() }
        if sizes != nil { return closeSizes() }
        if requests.seasons != nil { return requests.closeSeasons() }
        if !selection.isEmpty { return selection = [] }
        guard canGoBack else { return }
        let open = page
        move(turning) { leavePage(); leave(open) }
    }

    /// Only this page goes. When the music stops at the same moment, the page about it leaves by itself, and taking away the last one after that would take away home.
    private func leave(_ page: Page) { stack.removeAll { $0 == page } }

    /// Sends the picture that's enlarged back into its place.
    func shrink() { enlarged?.isLeaving = true }

    /// How pages change places: they slide on a phone and fade everywhere else.
    private var turning: Animation { usesTabs ? .spring(response: 0.3, dampingFraction: 1) : Motion.turn }

    /// The app was opened from what the Lock Screen says about the downloads. Nobody may be signed in yet when it has just started.
    func follow(_ link: URL) {
        guard link.host() == "downloads" else { return }
        // A video in the small window stays there. One that was left paused would cover the page.
        playback.carriesOn = false
        if playback.showsPlayer, !playback.isInPictureInPicture { closePlayer() }
        if openAccount == nil { landing = .downloads } else { jump(to: .downloads) }
    }

    /// The page has already been swiped away by hand.
    func finishSwipe() {
        guard canGoBack else { return }
        let open = page
        move(nil) { leavePage(); leave(open) }
    }

    func select(_ new: Tab) {
        if new != tab { go(to: new) } else if canGoBack { goToRoot() } else { leavePage(); topRequests += 1 }
    }

    private func goToRoot() { move(turning) { leavePage(); stack = [stack[0]] } }

    /// Changes to another place, with the pages that were open there or only the one that's given.
    private func go(to new: Tab, _ only: Page? = nil) {
        move(nil) {
            leavePage()
            if new != tab {
                parked[tab] = stack
                stack = parked[new] ?? [Page(route: root(of: new))]
                parked[new] = nil
                tab = new
            }
            if let only { stack = [only] }
        }
    }

    private func root(of tab: Tab) -> Route {
        switch tab {
        case .home: .home
        case .search: .search
        case .downloads: .downloads
        case .library: (visibleLibraries.first { $0.id == preferences.lastLibrary[accounts.current?.id ?? ""] } ?? visibleLibraries.first { ["movies", "tvshows"].contains($0.collectionType ?? "") } ?? visibleLibraries.first).map(Self.place) ?? .favorites
        }
    }

    static func place(_ library: Item) -> Route { library.collectionType == "livetv" ? .liveTV(library) : .library(library) }

    /// Moves between the layout with a bar of places at the bottom and the one with it at the top, without losing the page that's open.
    func useTabs(_ on: Bool) {
        guard usesTabs != on else { return }
        movesPages = false
        if on {
            guard stack.count > 1 else { return usesTabs = true }
            tab = switch stack[1].route {
            case .library, .liveTV, .favorites: .library
            case .search: .search
            case .downloads: .downloads
            default: .home
            }
            if tab != .home { parked[.home] = [stack.removeFirst()] }
        } else {
            if tab != .home { stack.insert(parked[.home]?.first ?? Page(route: .home), at: 0) }
            parked = [:]
            tab = .home
        }
        usesTabs = on
    }

    /// The page about the current song has nothing to show once the music is over or a video took its place.
    func leaveNowPlaying() {
        func isIt(_ page: Page) -> Bool { page.route == .nowPlaying }
        guard stack.contains(where: isIt) || parked.values.contains(where: { $0.contains(where: isIt) }) else { return }
        move(turning) {
            for tab in parked.keys { parked[tab]?.removeAll(where: isIt) }
            stack.removeAll(where: isIt)
        }
    }

    /// Opens a library with its newest first, where the row of what was just added goes on.
    func jumpToNewest(_ library: Item) {
        newestFirst = library.id
        jump(to: Self.place(library))
    }

    /// Goes straight to one of the places in the bar.
    func jump(to route: Route) {
        Stopwatch.begin("jump")
        if usesTabs { return jumpInTabs(to: route) }
        move(Motion.turn) {
            leavePage()
            barGlass = 0
            stack = route == .home ? [Page(route: .home)] : [stack.first { $0.route == .home } ?? Page(route: .home), Page(route: route)]
        }
    }

    private func jumpInTabs(to route: Route) {
        switch route {
        case .home: if tab != .home { go(to: .home, parked[.home]?.first) } else if canGoBack { goToRoot() } else { leavePage() }
        case .search: select(.search)
        case .downloads: if tab != .downloads { go(to: .downloads) } else { leavePage() }
        case .library, .liveTV, .favorites:
            // The one that's open there already keeps its place.
            let before = (tab == .library ? stack : parked[.library])?.first
            go(to: .library, before?.route == route ? before : Page(route: route))
            switch route {
            case .library(let item), .liveTV(let item): preferences.lastLibrary[accounts.current?.id ?? ""] = item.id
            default: break
            }
        default: open(route)
        }
    }

    func open(_ item: Item) {
        // What came from Seerr may have arrived in the meantime.
        let item = requests.resolve(item)
        if let id = requests.place(of: item) { return open(id: id, name: item.title, type: item.type ?? "Movie") }
        switch item.type {
        case "MusicAlbum", "Playlist": open(.album(item))
        case "MusicArtist": open(.artist(item))
        case "Person": open(.person(item))
        case "Genre", "MusicGenre", "Studio": open(.genre(item, library: nil))
        case "BoxSet": open(.collection(item))
        case "CollectionFolder", "UserView", "Folder", "PhotoAlbum", "AggregateFolder", "ManualPlaylistsFolder":
            open(item.collectionType == "livetv" ? .liveTV(item) : .library(item))
        case "TvChannel", "LiveTvChannel": play(item)
        case "Audio": play(item)
        case "Photo": photo = PhotoShow(items: [item], index: 0)
        case "Season":
            guard let series = item.seriesId else { return open(.detail(item)) }
            Task { if let full = try? await client?.item(series) { open(.detail(full)) } }
        default:
            prefetcher.opening(item)
            open(.detail(item))
        }
    }

    func open(id: String?, name: String? = nil, type: String) {
        guard let id else { return }
        open(Item(id: id, name: name, type: type))
    }

    // MARK: Playing

    func play(_ item: Item, from position: Double? = nil, source: String? = nil, shuffled: Bool = false) {
        if !Platform.isMac { Platform.endEditing() }
        if item.isBook, item.type != "AudioBook" { book = item; return }
        if item.isPhoto { photo = PhotoShow(items: [item], index: 0); return }
        if devices.target != nil { return devices.play(item, from: position, shuffled: shuffled) }
        if item.isVideo, !preferences.externalPlayer.isEmpty, let client { return openExternally(item, client: client) }
        playback.play(item, from: position, source: source, shuffled: shuffled)
    }

    func play(_ items: [Item], at index: Int = 0, shuffled: Bool = false) {
        if !Platform.isMac { Platform.endEditing() }
        if devices.target != nil { return devices.play(items, at: index) }
        playback.play(items, at: index, shuffled: shuffled)
    }

    private func openExternally(_ item: Item, client: JellyfinClient) {
        #if os(macOS)
        let app = URL(fileURLWithPath: preferences.externalPlayer)
        NSWorkspace.shared.open([client.streamURL(item)], withApplicationAt: app, configuration: .init()) { _, error in
            guard error != nil else { return }
            Task { @MainActor in self.show("\(app.deletingPathExtension().lastPathComponent) couldn't open this.") }
        }
        #else
        guard let player = ExternalPlayer(rawValue: preferences.externalPlayer), let url = player.link(to: client.streamURL(item)) else { return playback.play(item) }
        UIApplication.shared.open(url) { opened in if !opened { self.show("\(player.title) couldn't open this.") } }
        #endif
    }

    private func contents(_ item: Item) async -> [Item] {
        guard let client else { return [] }
        if item.isFolder == true || item.isPlayableFolder { return (try? await QueueBuilder(client: client).contents(of: item)) ?? [] }
        return [item]
    }

    // MARK: Watched and favourite

    func data(_ item: Item) -> UserData? { userData[item.id] ?? item.userData }
    func isPlayed(_ item: Item) -> Bool { data(item)?.played ?? false }
    func isFavorite(_ item: Item) -> Bool { data(item)?.isFavorite ?? false }

    func progress(_ item: Item) -> Double? {
        guard let data = userData[item.id] else { return item.progress }
        var copy = item
        copy.userData = data
        return copy.progress
    }

    func setPlayed(_ played: Bool, _ item: Item) {
        var data = data(item) ?? UserData()
        let before = data
        data.played = played
        data.playbackPositionTicks = 0
        data.playedPercentage = nil
        if played { data.unplayedItemCount = 0 }
        withAnimation(Motion.arrive) { userData[item.id] = data }
        Task {
            do { try await client?.setPlayed(played, item.id); libraryChanged() } catch {
                userData[item.id] = before
                show("The server didn't save that.")
            }
        }
    }

    func setFavorite(_ favorite: Bool, _ item: Item) {
        var data = data(item) ?? UserData()
        let before = data
        data.isFavorite = favorite
        withAnimation(Motion.arrive) { userData[item.id] = data }
        // Lists of favorites load again once the server says so, which mustn't pass for one more play. Films stay out of this, or one that's watched elsewhere would pass for that too.
        if ["Audio", "MusicAlbum"].contains(item.type) || counted[item.id] != nil { counted[item.id] = !favorite }
        Task {
            do { try await client?.setFavorite(favorite, item.id) } catch {
                userData[item.id] = before
                show("The server didn't save that.")
            }
        }
    }

    // MARK: Taking things out of the rows on the home page

    enum HomeRow: String { case watching = "Continue watching", next = "Next up", listening = "Continue listening" }
    struct Withdrawal: Hashable { var item: String; var row: HomeRow }

    func isShown(_ item: Item, in row: HomeRow) -> Bool {
        !withdrawn.contains(Withdrawal(item: item.id, row: row)) && !(row == .next && remembered.isHidden(item))
    }

    func withdrawing(_ item: Item, from row: HomeRow) -> [ItemAction] { [ItemAction(title: "Remove from \(row.rawValue)") { self.withdraw(item, from: row) }] }

    func withdraw(_ item: Item, from row: HomeRow) {
        // What's left of a half-watched episode would only move over to the row below.
        let hides = row == .next || item.type == "Episode", place = Withdrawal(item: item.id, row: row), before = data(item)
        glide {
            // What's hidden needs nothing more, and comes back by itself when its show is watched.
            if row != .next { withdrawn.insert(place) }
            if hides { remembered.change { $0.hide(item) } }
            if row != .next { setPosition(0, item) }
        }
        let clearing = row == .next ? nil : Task { () -> [Item] in
            do {
                let copies = await copies(of: item)
                for copy in copies { try await client?.setPosition(0, copy.id) }
                libraryChanged()
                return copies
            } catch {
                restore(item, place, before, hides: hides)
                show("The server didn't save that.")
                return []
            }
        }
        show("Removed from \(row.rawValue)", answers: [.init(title: "Undo") {
            self.restore(item, place, before, hides: hides)
            guard let clearing else { return }
            Task {
                do {
                    for copy in await clearing.value { try await self.client?.setPosition(copy.userData?.playbackPositionTicks ?? 0, copy.id) }
                    self.libraryChanged()
                } catch { self.show("The server didn't save that.") }
            }
        }], for: 7)
    }

    private func restore(_ item: Item, _ place: Withdrawal, _ before: UserData?, hides: Bool) {
        glide {
            withdrawn.remove(place)
            userData[item.id] = before
            if hides { remembered.change { $0.unhide(item) } }
        }
    }

    private func glide(_ change: () -> Void) {
        glides += 1
        withAnimation(Motion.arrive, change) { self.glides -= 1 }
    }

    private func setPosition(_ ticks: Int64, _ item: Item) {
        var data = data(item) ?? UserData()
        data.playbackPositionTicks = ticks
        data.playedPercentage = nil
        userData[item.id] = data
    }

    /// Jellyfin 10.8 keeps a place for every file of a title, and the home page shows one of them.
    private func copies(of item: Item) async -> [Item] {
        var own = item
        own.userData = data(item).flatMap { ($0.playbackPositionTicks ?? 0) > 0 ? $0 : nil } ?? item.userData
        guard let client, !client.isModern, let all = try? await client.resume(mediaType: item.isAudio ? "Audio" : "Video", limit: 100) else { return [own] }
        return [own] + all.filter { $0.id != item.id && HomePage.isSameTitle($0, item) }
    }

    /// The home page has a new list, so there's no need to leave out what it doesn't have.
    func settle(_ row: HomeRow, _ items: [Item]) {
        let left = withdrawn.filter { place in place.row != row || items.contains { $0.id == place.item } }
        if left != withdrawn { withdrawn = left }
    }

    /// Watching something puts it, or the show it's from, back where it was.
    private func started(_ item: Item) {
        remembered.change { $0.unhide(item) }
        withdrawn = withdrawn.filter { $0.item != item.id }
        note(item)
    }

    /// A song has no place to go on from and no mark for having been played, so its end changes nothing on most pages.
    /// When the server didn't hear of it, or was away until now, loading them shows how things stand.
    private func stopped(_ item: Item?) {
        guard let item, note(item), !isOffline else { return libraryChanged() }
        songsPlayed()
    }

    /// Remembers what the server tells about when it counts a song. That's also the album or the folder it's in.
    @discardableResult private func note(_ item: Item) -> Bool {
        guard item.type == "Audio", (item.userData?.playbackPositionTicks ?? 0) == 0 else { return false }
        counted[item.id] = counted[item.id] ?? userData[item.id]?.isFavorite ?? item.userData?.isFavorite ?? false
        for parent in [item.albumId, item.parentId].compactMap(\.self) { counted[parent] = counted[parent] ?? userData[parent]?.isFavorite ?? false }
        return true
    }

    /// Whether the server only says that it counted songs played here. A favorite, or a place to go on from, changes lists.
    private func isOnlyPlays(_ changes: [UserData]) -> Bool {
        if let item = playback.item { note(item) }
        var isOnly = !changes.isEmpty
        for data in changes {
            guard let id = data.itemId?.replacingOccurrences(of: "-", with: ""), let known = counted[id] else { isOnly = false; continue }
            let isFavorite = data.isFavorite ?? false
            if isFavorite != known || (data.playbackPositionTicks ?? 0) > 0 { isOnly = false }
            counted[id] = isFavorite
        }
        return isOnly
    }

    /// Pages that go by what's been played load again, and the others when they're next opened. The end of one song and the start of the next count as one.
    private func songsPlayed() {
        PageStore.shared.expire()
        playsTask?.cancel()
        playsTask = Task {
            try? await Task.sleep(for: .seconds(1))
            if !Task.isCancelled { plays += 1 }
        }
    }

    /// A new address or different list settings can change what's on unseen pages too.
    private func refreshPages() {
        titleRevision = revision + 1
        revision += 1
    }

    /// Only a known change to titles calls for downloading the recommendation catalog again.
    func libraryChanged(titles: Bool = false) {
        if titles { pendingTitleChange = UUID() }
        refreshLibrary(checkTitles: titles || isOffline)
    }

    /// A replacement refresh still needs the catalog if this one was cancelled or another title changed.
    private func refreshCatalogIfNeeded() async {
        guard let change = pendingTitleChange, !Task.isCancelled else { return }
        await requests.libraryChanged()
        if !Task.isCancelled, pendingTitleChange == change { pendingTitleChange = nil }
    }

    /// Check the letter index after a gap in updates. A watched change alone can skip it.
    func refreshLibrary(checkTitles: Bool = true) {
        if checkTitles { titleRevision = revision + 1 }
        // Changes arrive in bursts, so wait for a quiet moment.
        reloadTask?.cancel()
        reloadTask = Task {
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            revision += 1
            // The first playlist or collection adds a library of its own.
            await loadLibraries()
            if user == nil, !isOffline { await loadUser() }
            await loadLists()
            await refreshCatalogIfNeeded()
        }
    }

    // MARK: Messages

    /// - Parameter seconds: how long it stays. A question waits for its answer unless it has one.
    func show(_ text: String, answers: [Notice.Answer] = [], for seconds: Double? = nil) {
        present(Notice(text: text, answers: answers))
        guard let seconds = seconds ?? (answers.isEmpty ? 3.2 : nil) else { return }
        noticeTask = Task {
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            dismissNotice()
        }
    }

    func ask(_ text: String, placeholder: String, secret: Bool = false, isExact: Bool = false, submit: @escaping @MainActor (String) -> Void) {
        present(Notice(text: text, placeholder: placeholder, isSecret: secret, isExact: isExact, submit: submit))
    }

    private func present(_ new: Notice) {
        noticeTask?.cancel()
        animate(.easeOut(duration: 0.25)) { notice = new }
    }

    func dismissNotice() {
        noticeTask?.cancel()
        animate(.easeOut(duration: 0.25)) { notice = nil }
    }

    // MARK: What can be done to an item

    /// A card that plays when it's pressed (`plays`) has no other sure way to its page than its name.
    /// - Parameter extra: what only makes sense where the item is shown. It goes above the longer list of things that are always there.
    func actions(for item: Item, onPage: Bool = false, plays: Bool = false, extra: [ItemAction] = []) -> [ItemAction] {
        let item = requests.resolve(item)
        if item.isListed { return listedActions(for: item) + extra }
        var list: [ItemAction] = []
        let isMedia = item.isVideo || item.isAudio || item.isPlayableFolder
        if !onPage, isMedia || item.isChannel || item.isBook {
            list.append(ItemAction(title: item.isBook ? "Read" : (data(item)?.playbackPositionTicks ?? 0) > 0 ? "Resume" : "Play") { self.play(item) })
        }
        if item.isVideo, (data(item)?.playbackPositionTicks ?? 0) > 0 { list.append(ItemAction(title: "Play from the start") { self.play(item, from: 0) }) }
        if plays, let place = Self.pageName(item) { list.append(ItemAction(title: "Go to \(place)") { self.open(item) }) }
        if item.type == "Episode", let series = item.seriesId { list.append(ItemAction(title: "Go to show") { self.open(id: series, name: item.seriesName, type: "Series") }) }
        if item.isPlayableFolder { list.append(ItemAction(title: "Shuffle") { self.play(item, shuffled: true) }) }
        if let sources = item.mediaSources, sources.count > 1 {
            list.append(ItemAction(title: "Versions", children: Self.versionNames(sources).enumerated().map { index, name in
                ItemAction(title: name) { self.play(item, source: sources[index].id) }
            }))
        }
        if isMedia {
            if playback.isActive {
                list.append(ItemAction(title: "Play next") { Task { self.playback.playNext(await self.contents(item)) } })
            }
            list.append(ItemAction(title: "Add to queue") { Task { self.playback.addToQueue(await self.contents(item)) } })
        }
        if ["Audio", "MusicAlbum", "MusicArtist", "MusicGenre"].contains(item.type ?? "") || item.type == "Playlist" && item.mediaType == "Audio" {
            list.append(ItemAction(title: "Instant mix") {
                Task { if let mix = try? await self.client?.instantMix(from: item), !mix.isEmpty { self.play(mix) } else { self.show("There's nothing to mix.") } }
            })
        }
        if !onPage, isMedia || item.isBook {
            let played = isPlayed(item)
            if !item.isAudio, item.type != "MusicAlbum", item.type != "MusicArtist", item.type != "Playlist" {
                list.append(ItemAction(title: item.isBook ? (played ? "Mark as unread" : "Mark as read") : played ? "Mark as unwatched" : "Mark as watched") { self.setPlayed(!played, item) })
            }
        }
        if item.type == "Series", requests.isOn, let known = item.titleID == nil ? requests.copies[item.id] : item, known.titleID != nil {
            list.append(ItemAction(title: "Request more seasons…") { self.requests.request(known) })
        }
        list += extra
        if !onPage {
            let favorite = isFavorite(item)
            list.append(ItemAction(title: favorite ? "Remove from favorites" : "Add to favorites") { self.setFavorite(!favorite, item) })
        }
        if isMedia, item.type != "Playlist" {
            list.append(ItemAction(title: "Add to playlist", children: playlists.map { list in ItemAction(title: list.title) { self.add([item], to: list) } }
                    + [ItemAction(title: "New playlist…") { self.newPlaylist([item]) }]))
        }
        if canEditCollections, ["Movie", "Series", "Video", "MusicAlbum", "Book"].contains(item.type ?? "") {
            list.append(ItemAction(title: "Add to collection", children: collections.map { set in ItemAction(title: set.title) { self.add([item], to: set) } }
                    + [ItemAction(title: "New collection…") { self.newCollection([item]) }]))
        }
        if item.type == "Audio", let album = item.albumId { list.append(ItemAction(title: "Go to album") { self.open(id: album, name: item.album, type: "MusicAlbum") }) }
        if item.type == "Audio" || item.type == "MusicAlbum", let artist = item.albumArtists?.first ?? item.artistItems?.first {
            list.append(ItemAction(title: "Go to artist") { self.open(id: artist.id, name: artist.name, type: "MusicArtist") })
        }
        if user?.policy?.enableContentDownloading != false, isMedia || item.isBook, item.type != "Playlist" {
            if Downloads.shared.entry(for: item.id)?.isComplete == true {
                list.append(ItemAction(title: "Remove download") { Downloads.shared.remove(item: item.id) })
            } else {
                list.append(ItemAction(title: "Download") { self.download([item]) })
            }
        }
        if item.isVideo || item.isAudio { list.append(ItemAction(title: "Copy stream URL") { self.copyStream(item) }) }
        if item.canDelete == true { list.append(ItemAction(title: "Delete") { self.confirmDelete([item]) }) }
        return list
    }

    /// Extras and what's on a channel now have no page of their own.
    private static func pageName(_ item: Item) -> String? {
        switch item.type {
        case "Movie": "movie"
        case "Episode": "episode"
        case "Video", "MusicVideo": item.extraType == nil ? "video" : nil
        default: nil
        }
    }

    /// Names versions by what sets them apart.
    static func versionNames(_ sources: [MediaSource]) -> [String] {
        let labels = sources.map(\.formatLabel)
        if Set(labels).count == labels.count, !labels.contains("") { return labels }
        let names = sources.enumerated().map { $1.name ?? "Version \($0 + 1)" }
        return names.enumerated().map { index, name in names.filter { $0 == name }.count > 1 ? "\(name) (\(index + 1))" : name }
    }

    func download(_ items: [Item]) {
        guard let client else { return }
        Task {
            var all: [Item] = []
            for item in items { all += await contents(item) }
            guard !all.isEmpty else { return show("There's nothing to download.") }
            all = await withSizes(all, client)
            guard self.client === client else { return }
            guard let choice = SizeChoice(all, free: Downloads.shared.free) else { return start(all, size: nil) }
            dismissNotice()
            animate(.easeOut(duration: 0.25)) { sizes = choice }
        }
    }

    func choose(_ option: SizeChoice.Option, of choice: SizeChoice) {
        guard option.fits else { return }
        closeSizes()
        start(choice.items, size: option.size)
    }

    func closeSizes() { animate(.easeOut(duration: 0.2)) { sizes = nil } }

    private func start(_ items: [Item], size: DownloadSize?) {
        guard let client else { return }
        Downloads.shared.add(items, size: size, client: client)
        show(items.count == 1 ? "Downloading \(items[0].title)" : "Downloading \(items.count) items")
    }

    /// Lists don't say how big their files are, so that's asked for here.
    private func withSizes(_ items: [Item], _ client: JellyfinClient) async -> [Item] {
        let unknown = items.filter { $0.isVideo && $0.mediaSources == nil }.map(\.id)
        guard !unknown.isEmpty else { return items }
        var known: [String: Item] = [:]
        for start in stride(from: 0, to: unknown.count, by: 100) {
            let ids = unknown[start ..< min(start + 100, unknown.count)].joined(separator: ",")
            for item in (try? await client.items(["ids": ids, "fields": "MediaSources,MediaStreams", "enableTotalRecordCount": "false"]).items) ?? [] { known[item.id] = item }
        }
        return items.map { item in
            guard let sources = known[item.id]?.mediaSources else { return item }
            var item = item
            item.mediaSources = sources
            return item
        }
    }

    private func copyStream(_ item: Item) {
        guard let client else { return }
        Platform.copy(client.streamURL(item).absoluteString)
        show("Copied")
    }

    func add(_ items: [Item], to list: Item) {
        Task {
            do {
                if list.type == "BoxSet" { try await client?.addToCollection(list.id, ids: items.map(\.id)) } else { try await client?.addToPlaylist(list.id, ids: items.map(\.id)) }
                show("Added to \(list.title)")
                libraryChanged()
            } catch { show("That couldn't be added to \(list.title).") }
        }
    }

    func newPlaylist(_ items: [Item]) {
        ask("New playlist", placeholder: "Name") { name in
            Task {
                do {
                    _ = try await self.client?.createPlaylist(name: name, ids: items.map(\.id), mediaType: items.first?.isAudio == true || items.first?.type == "MusicAlbum" ? "Audio" : "Video")
                    self.show("Created \(name)")
                    await self.loadLists()
                    self.libraryChanged()
                } catch { self.show("The playlist couldn't be created.") }
            }
        }
    }

    func newCollection(_ items: [Item]) {
        ask("New collection", placeholder: "Name") { name in
            Task {
                do {
                    _ = try await self.client?.createCollection(name: name, ids: items.map(\.id))
                    self.show("Created \(name)")
                    await self.loadLists()
                    self.libraryChanged()
                } catch { self.show("The collection couldn't be created.") }
            }
        }
    }

    func confirmDelete(_ items: [Item]) {
        let name = items.count == 1 ? items[0].title : "\(items.count) items"
        show("Delete \(name) and its files from the server?", answers: [
            .init(title: "Delete") {
                Task {
                    var failed = 0
                    for item in items { do { try await self.client?.delete(item.id) } catch { failed += 1 } }
                    self.selection = []
                    if case let .detail(open) = self.page.route, items.contains(where: { $0.id == open.id }) { self.back() }
                    self.libraryChanged(titles: true)
                    self.show(failed == 0 ? "Deleted" : "The server didn't delete \(failed == items.count ? "that" : "\(failed) of them").")
                }
            },
            .init(title: "Keep") { self.dismissNotice() },
        ])
    }

    // MARK: Live updates and remote control

    private func connect(_ client: JellyfinClient) {
        let socket = ServerSocket(client: client)
        socket.onConnect = { [weak self] in
            guard let self else { return }
            // What's on the screen is from before it went away.
            if isOffline { isOffline = false; refreshLibrary() }
            Task { await ImageLoader.shared.again() }
            Downloads.shared.connect(client)
            let wasTogether = playback.sync.isActive
            Task { [weak self, weak socket] in
                try? await client.announce()
                guard let self, let socket, socket === self.socket else { return }
                if wasTogether { playback.sync.reconnect() }
                await Downloads.shared.sendPlaces(to: client)
            }
        }
        socket.onMessage = { [weak self] message in self?.handle(message) }
        self.socket = socket
        socket.start()
    }

    private struct ChangedData: Decodable { var userDataList: [UserData]? }
    private struct PlayRequest: Decodable { var itemIds: [String]?; var startPositionTicks: Int64?; var playCommand: String?; var startIndex: Int?; var audioStreamIndex: Int?; var subtitleStreamIndex: Int? }
    private struct PlaystateRequest: Decodable { var command: String?; var seekPositionTicks: Int64? }
    private struct GeneralCommand: Decodable { var name: String?; var arguments: [String: String]? }

    func handle(_ message: ServerSocket.Message) {
        switch message.type {
        case "UserDataChanged":
            PageStore.shared.expire()
            let changes = (try? JSONDecoder.jellyfin.decode(ChangedData.self, from: message.data))?.userDataList ?? []
            // Goes by what was known before.
            let isOnlyPlays = isOnlyPlays(changes)
            var all = userData
            for data in changes {
                if let id = data.itemId { all[id.replacingOccurrences(of: "-", with: "")] = data }
            }
            withAnimation(Motion.arrive) { userData = all }
            if isOnlyPlays { songsPlayed() } else if !playback.showsPlayer { libraryChanged() }
        case "LibraryChanged":
            Task { await loadLibraries() }
            libraryChanged(titles: true)
        case "TimerCreated", "TimerCancelled", "SeriesTimerCreated", "SeriesTimerCancelled": libraryChanged()
        case "SyncPlayCommand", "SyncPlayGroupUpdate": playback.sync.handle(message)
        case "Play":
            guard let request = try? JSONDecoder.jellyfin.decode(PlayRequest.self, from: message.data), let ids = request.itemIds, !ids.isEmpty, let client else { return }
            Task {
                guard let found = try? await client.items(["ids": ids.prefix(100).joined(separator: ",")]).items else { return }
                let items = ids.compactMap { id in found.first { $0.id == id } }
                switch request.playCommand {
                case "PlayNext": playback.playNext(items)
                case "PlayLast": playback.addToQueue(items)
                default:
                    let start = Double(request.startPositionTicks ?? 0) / ticksPerSecond
                    if items.count == 1, items[0].isPlayableFolder || items[0].isVideo { playback.play(items[0], from: start) } else {
                        let (list, index) = QueueBuilder.sent(items, start: min(request.startIndex ?? 0, max(0, items.count - 1)))
                        playback.play(list, at: index, from: start, shuffled: request.playCommand == "PlayShuffle")
                    }
                }
            }
        case "Playstate":
            guard let request = try? JSONDecoder.jellyfin.decode(PlaystateRequest.self, from: message.data) else { return }
            switch request.command {
            case "Stop": playback.stop()
            case "Pause": playback.pause()
            case "Unpause": playback.resume()
            case "PlayPause": playback.togglePlay()
            case "NextTrack": playback.next()
            case "PreviousTrack": playback.previous()
            case "Seek": playback.seek(to: Double(request.seekPositionTicks ?? 0) / ticksPerSecond)
            case "FastForward": playback.skip(Double(preferences.skipForward))
            case "Rewind": playback.skip(-Double(preferences.skipBack))
            default: break
            }
        case "GeneralCommand":
            guard let command = try? JSONDecoder.jellyfin.decode(GeneralCommand.self, from: message.data) else { return }
            let value = command.arguments ?? [:]
            func argument(_ name: String) -> String? { value.first { $0.key.lowercased() == name.lowercased() }?.value }
            switch command.name {
            case "SetVolume": if let volume = argument("Volume").flatMap(Double.init) { playback.setVolume(volume) }
            case "VolumeUp": playback.setVolume(playback.volume + 5)
            case "VolumeDown": playback.setVolume(playback.volume - 5)
            case "Mute": playback.setMuted(true)
            case "Unmute": playback.setMuted(false)
            case "ToggleMute": playback.setMuted(!playback.isMuted)
            case "SetAudioStreamIndex": if let index = argument("Index").flatMap(Int.init) { playback.selectAudio(index) }
            case "SetSubtitleStreamIndex": if let index = argument("Index").flatMap(Int.init) { playback.selectSubtitle(index < 0 ? nil : index) }
            case "SetRepeatMode": if let mode = argument("RepeatMode").flatMap(RepeatMode.init(rawValue:)) { playback.setRepeat(mode) }
            case "SetShuffleQueue", "SetPlaybackOrder":
                let wants = (argument("ShuffleMode") ?? argument("PlaybackOrder")) == "Shuffle"
                if wants != playback.isShuffled { playback.toggleShuffle() }
            case "ToggleFullscreen": Platform.toggleFullScreen()
            case "DisplayMessage": if let text = argument("Text") { show(text) }
            case "DisplayContent":
                if let id = argument("ItemId") { Task { if let item = try? await client?.item(id) { open(item) } } }
            case "GoHome": jump(to: .home)
            case "GoToSearch": jump(to: .search)
            default: break
            }
        default: break
        }
    }
}

/// Another screen or speaker that this device is controlling.
@MainActor @Observable
final class Devices {
    private(set) var available: [RemoteSession] = []
    private(set) var target: RemoteSession?
    @ObservationIgnored weak var model: AppModel?
    @ObservationIgnored private var pollTask: Task<Void, Never>?

    func refresh() async {
        guard let client = model?.client else { return available = [] }
        available = (try? await client.controllableSessions()) ?? []
        if let id = target?.id { target = available.first { $0.id == id } ?? target }
    }

    func choose(_ session: RemoteSession?) {
        target = session
        pollTask?.cancel()
        guard session != nil else { return }
        pollTask = Task {
            while !Task.isCancelled {
                await refresh()
                try? await Task.sleep(for: .seconds(1.5))
            }
        }
    }

    func disconnect() { choose(nil) }
    /// Another account has other devices.
    func forget() { choose(nil); available = [] }

    func play(_ item: Item, from position: Double?, shuffled: Bool) {
        guard let client = model?.client else { return }
        Task {
            guard let (items, start) = try? await QueueBuilder(client: client).build(for: item, shuffled: shuffled), !items.isEmpty else { return }
            let ticks = position.map { Int64($0 * ticksPerSecond) } ?? items[start].userData?.playbackPositionTicks ?? 0
            await send(items, at: start, ticks: ticks)
        }
    }

    func play(_ items: [Item], at index: Int) { Task { await send(items, at: index, ticks: 0) } }

    private func send(_ items: [Item], at index: Int, ticks: Int64) async {
        guard let target, let id = target.id, let client = model?.client else { return }
        // The list travels in the URL, so send what's ahead rather than everything.
        let ahead = Array(items[index...].prefix(100))
        do {
            try await client.play(on: id, ids: ahead.map(\.id), startTicks: ticks)
            model?.show("Playing on \(target.deviceName ?? "the other device")")
        } catch { model?.show("\(target.deviceName ?? "That device") didn't answer.") }
    }

    func command(_ name: String, seek: Double? = nil) {
        guard let id = target?.id, let client = model?.client else { return }
        Task {
            try? await client.sendPlaystate(name, to: id, seekTicks: seek.map { Int64($0 * ticksPerSecond) })
            try? await Task.sleep(for: .milliseconds(250))
            await refresh()
        }
    }

    func setVolume(_ value: Int) {
        guard let id = target?.id, let client = model?.client else { return }
        Task { try? await client.sendCommand("SetVolume", to: id, arguments: ["Volume": "\(value)"]) }
    }
}

extension JellyfinClient {
    /// Tells the server what this device can be asked to do from another device.
    func announce() async throws {
        struct Body: Encodable, Sendable {
            let playableMediaTypes = ["Video", "Audio", "Photo", "Book"]
            let supportedCommands = [
                "VolumeUp", "VolumeDown", "Mute", "Unmute", "ToggleMute", "SetVolume", "SetAudioStreamIndex", "SetSubtitleStreamIndex",
                "DisplayContent", "GoHome", "GoToSearch", "DisplayMessage", "SetRepeatMode", "SetShuffleQueue", "PlayNext", "PlayState", "ToggleFullscreen", "PlayMediaSource",
            ]
            let supportsMediaControl = true
            let supportsPersistentIdentifier = true
        }
        try await post("/Sessions/Capabilities/Full", body: Body())
    }
}
