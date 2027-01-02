import Foundation

/// Fetches what might be opened next, so that it's there by the time it is: first what belongs to the title under the pointer,
/// then to what's on the screen, then the places in the bar, and then whatever is further along.
/// Pictures go to the disk and pages to a small store in memory, so having a lot ready doesn't take a lot of memory.
@MainActor
final class Prefetcher {
    enum Rank: Int { case shown, places, further }

    /// Work that's under way can outlast the app's model, as it does in tests.
    private weak var model: AppModel?
    private struct Step { let id: String; var rank: Rank; let order: Int; let work: @MainActor () async -> Void }
    private var steps: [String: Step] = [:]
    private var done: [String: Date] = [:]
    /// How many cards on the screen show a title. The same one can be in two rows.
    private(set) var onScreen: [String: Int] = [:]
    /// Titles in lists that are fetched whole, wherever those are.
    private var listed = Set<String>()
    /// Titles whose pages are being fetched, and whether they've come back onto the screen meanwhile.
    private var underWay: [String: Bool] = [:]
    private var orders = 0
    private var running = 0
    private var startTask: Task<Void, Never>?
    private var pointed: (id: String, task: Task<Void, Never>)?
    private var leaveTask: Task<Void, Never>?
    /// What Play would start on the page that's open.
    private var opened: Item?
    /// What the home page would most likely play while it's in front, and what else it offers.
    private var offered: Item?
    private var others: [Item] = []
    private var likely: Item? { opened ?? offered }
    private var keepTask: Task<Void, Never>?
    /// On a mobile connection only what's on the screen is looked up, and nothing big is fetched.
    var isMetered = false {
        // All the covers of a library may still be in line.
        didSet { if isMetered, !oldValue { Task { await ImageLoader.shared.dropAhead() } } }
    }
    private var isSaving: Bool { isMetered || ProcessInfo.processInfo.isLowPowerModeEnabled }
    private var isResting = false
    private var client: JellyfinClient? { model?.client }

    init(_ model: AppModel) { self.model = model }

    /// Another account, or the server has something new.
    func reset() {
        steps = [:]
        done = [:]
        listed = []
        pointed?.task.cancel()
        pointed = nil
        opened = nil
        keepTask?.cancel()
    }

    /// A video needs the server and the connection for itself.
    func rest(_ on: Bool) {
        guard isResting != on else { return }
        isResting = on
        Task { await ImageLoader.shared.rest(on) }
        if !on { start(); again() }
    }

    // MARK: The line

    func add(_ id: String, _ rank: Rank, _ work: @escaping @MainActor () async -> Void) {
        if let date = done[id], Date().timeIntervalSince(date) < 900 { return }
        if let known = steps[id] {
            if rank.rawValue < known.rank.rawValue { steps[id]?.rank = rank }
            return
        }
        orders += 1
        steps[id] = Step(id: id, rank: rank, order: orders, work: work)
        start()
    }

    /// Waits for a moment of quiet, so that what's coming onto the screen gets the server first.
    private func start() {
        guard startTask == nil else { return }
        startTask = Task {
            try? await Task.sleep(for: .milliseconds(200))
            startTask = nil
            pump()
        }
    }

    private func pump() {
        while running < 2, !isResting, let step = steps.values.min(by: { ($0.rank.rawValue, $0.order) < ($1.rank.rawValue, $1.order) }) {
            if isSaving, step.rank != .shown { return }
            steps[step.id] = nil
            done[step.id] = .now
            running += 1
            Task {
                // What goes wrong here has nothing to do with the page that's open.
                await Reach().follow(step.work)
                running -= 1
                pump()
            }
        }
    }

    // MARK: Titles

    func shown(_ item: Item) {
        guard Self.hasPage(item) else { return }
        onScreen[item.id, default: 0] += 1
        if underWay[item.id] != nil { underWay[item.id] = true }
        addPage(item, .shown)
    }

    /// One that was only scrolled past isn't worth its page, or going through a long list would fetch every page there is.
    func hidden(_ item: Item) {
        guard let count = onScreen[item.id] else { return }
        onScreen[item.id] = count > 1 ? count - 1 : nil
        guard count == 1 else { return }
        if listed.contains(item.id) { steps["page/" + item.id]?.rank = .further } else { steps["page/" + item.id] = nil }
    }

    private func addPage(_ item: Item, _ rank: Rank) {
        let id = "page/" + item.id
        add(id, rank) { [weak self] in
            guard let self else { return }
            underWay[item.id] = false
            let isThere = await preparePage(item, rank == .shown ? .soon : .later), isBack = underWay.removeValue(forKey: item.id) == true
            guard !isThere else { return }
            // Whatever is missing is fetched when the title is next seen, which may have been just now.
            done[id] = nil
            if isBack, onScreen[item.id] != nil { addPage(item, .shown) }
        }
    }

    /// Titles that aren't on the screen yet. Their covers come first, because scrolling needs those before anything is opened.
    func further(_ items: [Item], _ shape: Artwork.Shape, width: Int, pages: Bool) {
        guard let client, !isSaving else { return }
        let covers = items.compactMap { Artwork.url($0, shape, client: client, width: width) }
        Task { await ImageLoader.shared.fetch(covers, .later) }
        if pages { for item in items where Self.hasPage(item) { listed.insert(item.id); addPage(item, .further) } }
    }

    /// What only Seerr knows is looked up when someone shows interest in it. There are too many to ask about all that are on the screen.
    private static func hasPage(_ item: Item) -> Bool { !item.isListed && ["Movie", "Series", "Episode", "BoxSet", "Person", "MusicAlbum", "Playlist", "MusicArtist"].contains(item.type ?? "") }

    private func page(_ item: Item, _ user: String) -> DetailData? { PageStore.shared.value(PageRequest.detail(item.id, user: user).key) }

    /// Has a page's contents in memory and its pictures on the disk. Says whether all of it is there.
    @discardableResult
    private func preparePage(_ item: Item, _ urgency: ImageLoader.Urgency) async -> Bool {
        guard let client else { return false }
        let user = client.userID
        if item.isListed, item.titleID == nil { return false }
        switch item.type {
        case "BoxSet": return await have(.collection(item.id, user: user), client)
        case "Person": return await have(.person(item.id, user: user), client)
        case "MusicAlbum", "Playlist": return await have(.album(item, user: user), client)
        case "MusicArtist": return await have(.artist(item, user: user), client)
        default:
            let isKnown: Bool
            if item.isListed, let title = item.titleID {
                guard let requests = model?.requests, requests.isOn else { return false }
                isKnown = await have(.listed(title, requests, user: user), client)
            } else { isKnown = await have(.detail(item.id, user: user, missing: model?.user?.configuration?.displayMissingEpisodes == true, known: item), client) }
            guard !isSaving, !Task.isCancelled else { return false }
            // It may have left the screen meanwhile, and its pictures are far bigger than what's on its page.
            if urgency == .soon, onScreen[item.id] == nil, !listed.contains(item.id) { return false }
            let full = page(item, user)?.item ?? item
            let art = Artwork.page(full, client: client, showsLogo: model?.preferences.showsLogos ?? true)
            if urgency == .later { await ImageLoader.shared.fetch(art, urgency); return isKnown }
            // These are small enough to have decoded, which puts them in the page's first frame.
            let isWhole = await withTaskGroup(of: Bool.self) { group in
                for url in art { group.addTask { await ImageLoader.shared.image(url, urgency) != nil } }
                return await group.reduce(true) { $0 && $1 }
            }
            // The one that fills the window is ten times as big, so only the title that's pointed at gets it now. The others do when they're opened.
            if urgency == .next, !Task.isCancelled, let whole = Artwork.behind(full, client: client) { await ImageLoader.shared.fetch([whole], .next) }
            return isKnown && isWhole
        }
    }

    /// Fetches a page unless there's a copy already. An old one will do, because pages get a new one when they open.
    @discardableResult
    private func have<Value>(_ request: PageRequest<Value>, _ client: JellyfinClient) async -> Bool {
        guard !PageStore.shared.has(request.key) else { return true }
        if let saved: Value = await DiskCache.shared.read(request.key) { PageStore.shared.set(saved, request.key, date: .distantPast); return true }
        // One that was given up halfway has only a part of what's on the page.
        guard let fresh = try? await request.fetch(client), !Task.isCancelled, self.client === client else { return false }
        PageStore.shared.set(fresh, request.key, date: Reach.isShort ? .distantPast : .now)
        await DiskCache.shared.write(fresh, request.key)
        return true
    }

    // MARK: The pointer and the open page

    /// The pointer is over a title, or left it. What's needed to open it comes before everything else, and playing it is next.
    /// - Parameter plays: whether clicking this card plays immediately (such as Continue Watching or Next Up).
    func point(at item: Item, _ isOver: Bool, plays: Bool = false) {
        guard isOver else {
            if pointed?.id == item.id { pointed?.task.cancel(); pointed = nil }
            // Back to what the page's own button plays, or to nothing.
            settle(after: 1)
            return
        }
        guard !isAway, !isResting, pointed?.id != item.id else { return }
        pointed?.task.cancel()
        pointed = (item.id, Task { [weak self] in
            // Passing over it on the way to something else isn't interest.
            try? await Task.sleep(for: .milliseconds(55))
            guard !Task.isCancelled, let self else { return }
            let knownTarget = self.playTarget(item)
            if plays, let knownTarget, self.canPlayHere {
                // Continue Watching cards can scroll past a stationary pointer.
                // Look up the details first. Pressing the card skips this wait.
                if Platform.isMac, knownTarget.isVideo {
                    self.model?.playback.getReady(for: knownTarget, opens: false)
                    try? await Task.sleep(for: .milliseconds(105))
                    guard !Task.isCancelled, !self.isResting, self.canPlayHere else { return }
                }
                self.leaveTask?.cancel()
                self.keepTask?.cancel()
                self.model?.playback.getReady(for: knownTarget, opens: !self.isSaving)
                await Reach().follow { await self.preparePage(item, .next) }
                guard !Task.isCancelled else { return }
                await self.decode(item)
                return
            }
            #if os(macOS)
            // A poster opens a page. Leave the video for the Play button.
            if let knownTarget, self.canPlayHere { self.model?.playback.getReady(for: knownTarget, opens: false) }
            await Reach().follow { await self.preparePage(item, .next) }
            guard !Task.isCancelled else { return }
            if knownTarget == nil, let episode = self.playTarget(item), self.canPlayHere {
                self.model?.playback.getReady(for: episode, opens: false)
            }
            await self.decode(item)
            #else
            if let knownTarget, self.canPlayHere {
                // Warm PlaybackInfo, index, and opening bytes right away instead of waiting for full-res backdrops.
                self.model?.playback.getReady(for: knownTarget, opens: false, warmBytes: !self.isSaving)
                let pagePrep = Task { [weak self] in
                    guard let self else { return }
                    await Reach().follow { await self.preparePage(item, .next) }
                    guard !Task.isCancelled else { return }
                    await self.decode(item)
                }
                try? await Task.sleep(for: .milliseconds(115))
                if !Task.isCancelled, self.canPlayHere {
                    self.leaveTask?.cancel()
                    self.keepTask?.cancel()
                    self.model?.playback.getReady(for: knownTarget, opens: !self.isSaving)
                }
                await withTaskCancellationHandler { await pagePrep.value } onCancel: { pagePrep.cancel() }
                return
            }
            await Reach().follow { await self.preparePage(item, .next) }
            guard !Task.isCancelled else { return }
            async let picture: Void = self.decode(item)
            let target = self.playTarget(item)
            if let target { self.model?.playback.getReady(for: target, opens: false, warmBytes: !self.isSaving) }
            try? await Task.sleep(for: .milliseconds(60))
            if !Task.isCancelled, let target, self.canPlayHere { self.leaveTask?.cancel(); self.keepTask?.cancel(); self.model?.playback.getReady(for: target, opens: !self.isSaving) }
            await picture
            #endif
        })
    }

    /// The pointer is over an explicit Play control (Play button, song row, tray card, download row).
    func hoverPlay(_ item: Item, _ isOver: Bool, whilePlaying: Bool = false) {
        guard isOver else {
            if pointed?.id == "play/" + item.id { pointed?.task.cancel(); pointed = nil }
            if !whilePlaying { settle(after: 1) }
            return
        }
        guard !isAway, canPlayHere, whilePlaying || !isResting, let target = playTarget(item) else { return }
        let key = "play/" + item.id
        guard pointed?.id != key else { return }
        pointed?.task.cancel()
        pointed = (key, Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(Platform.isMac && target.isVideo ? 120 : 40))
            guard !Task.isCancelled, let self, self.canPlayHere else { return }
            if !whilePlaying { self.leaveTask?.cancel(); self.keepTask?.cancel() }
            self.model?.playback.getReady(for: target, opens: !self.isSaving, afterThis: whilePlaying)
        })
    }

    /// A title's page is on its way in. On iOS it only asks for the picture that fills the screen once it has stopped moving, which is time to fetch it in.
    /// That's for a title that has its small pictures already, because those go first.
    func opening(_ item: Item) {
        guard let client, !isResting else { return }
        if !isAway, canPlayHere, let target = playTarget(item) {
            preparePagePlayback(target)
        }
        guard !isSaving else { return }
        let full = page(item, client.userID)?.item ?? item
        guard !Artwork.hasOnlyCover(full, client: client), let small = Artwork.behindAtFirst(full, client: client), let whole = Artwork.behind(full, client: client) else { return }
        Task { if await ImageLoader.shared.has(small) { await ImageLoader.shared.fetch([whole], .next) } }
    }

    /// The picture that fills the window, ready to be shown.
    private func decode(_ item: Item) async {
        guard let client, !isSaving, ["Movie", "Series", "Episode"].contains(item.type ?? ""), let url = Artwork.behind(page(item, client.userID)?.item ?? item, client: client) else { return }
        _ = await ImageLoader.shared.image(url, .next)
    }

    /// What Play would start for a title. For a show that's an episode, which its page knows.
    private func playTarget(_ item: Item) -> Item? {
        guard !item.isListed else { return nil }
        guard item.type == "Series" else { return item.isVideo || item.isAudio ? item : nil }
        return client.flatMap { page(item, $0.userID)?.upNext }
    }

    private var canPlayHere: Bool { model.map { $0.devices.target == nil && $0.preferences.externalPlayer.isEmpty } ?? false }

    /// A finger or pointer is down on something that plays when it's let go.
    func press(_ item: Item, whilePlaying: Bool = false) {
        guard canPlayHere, whilePlaying || !isResting, let target = playTarget(item) else { return }
        if !whilePlaying { leaveTask?.cancel(); keepTask?.cancel() }
        model?.playback.getReady(for: target, opens: true, afterThis: whilePlaying)
        if !whilePlaying { settle(after: 5) }
    }

    /// On Mac the Play button can start the video on hover. A page needs only the playback details.
    private func preparePagePlayback(_ target: Item) {
        model?.playback.getReady(for: target, opens: Platform.isMac && target.isAudio && !isMetered, warmBytes: !Platform.isMac && !isSaving)
    }

    /// A title's page is open, where playing it is the most likely thing to happen.
    func open(_ target: Item) {
        opened = target
        if !Platform.isMac { leaveTask?.cancel() }
        if canPlayHere, !isResting, !isAway {
            preparePagePlayback(target)
        }
        keepReady(target, after: Platform.isMac ? 0 : 0.15)
    }

    func close(_ target: Item) {
        guard opened?.id == target.id else { return }
        opened = nil
        settle(after: 1)
    }

    /// The home page came to the front with these to carry on with, the likeliest first, or went away.
    func offer(_ items: [Item]) {
        offered = items.first
        others = Array(items.dropFirst())
        if opened == nil { settle() }
    }

    /// Goes back to what's most likely to be played, or to nothing.
    private func settle(after delay: Double = Platform.isMac ? 0 : 0.4) {
        if let likely { keepReady(likely, after: delay) } else { keepTask?.cancel() }
        if Platform.isMac || likely == nil { dropSoon() } else { leaveTask?.cancel() }
    }

    /// The connection changed, or a video ended, and what was ready may be gone.
    func again() { if likely != nil, !isAway, !isResting { settle() } }

    /// What's ready gets old after a few minutes, so a page that stays open has it renewed. After twenty minutes nobody is looking.
    /// On a phone or tablet it waits until the page has come to rest, because opening a video takes a moment from everything else.
    private func keepReady(_ target: Item, after delay: Double = Platform.isMac ? 0 : 0.4) {
        keepTask?.cancel()
        guard canPlayHere else { return }
        keepTask = Task {
            if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
            for _ in 0 ..< 8 {
                guard !Task.isCancelled, !isResting, !isAway else { return }
                let metadataOnly = Platform.isMac && target.isVideo
                // On the home page nobody has shown any interest yet, so that can wait for a charged battery.
                model?.playback.getReady(for: target, opens: !metadataOnly && (opened == nil ? !isSaving : !isMetered))
                if opened == nil {
                    try? await Task.sleep(for: .milliseconds(350))
                    guard !Task.isCancelled else { return }
                    for other in others { model?.playback.getReady(for: other, opens: false, warmBytes: !Platform.isMac && !isSaving) }
                }
                if metadataOnly { return }
                try? await Task.sleep(for: .seconds(PlaybackManager.readyFor + 1))
            }
        }
    }

    private(set) var isAway = false
    /// Nothing is kept open for an app that isn't on the screen.
    func away(_ on: Bool) {
        guard isAway != on else { return }
        isAway = on
        if on {
            ImageLoader.shared.away(true)
            releaseIdleVideo()
        } else { model?.playback.warmSpare(after: 0.1); again() }
    }

    /// Cancel pending hovers as well, or they can open a new player after we release it.
    func releaseIdleVideo() {
        pointed?.task.cancel()
        pointed = nil
        keepTask?.cancel()
        leaveTask?.cancel()
        if !Platform.isMac || (model?.playback.isActive == false && model?.playback.isPreparing == false) {
            model?.playback.dropReadiness()
        }
        model?.playback.dropSpare()
    }

    /// Scrolling over more posters should not keep extending a previous player's lifetime.
    private func dropSoon() {
        if Platform.isMac, let leaveTask, !leaveTask.isCancelled { return }
        leaveTask?.cancel()
        leaveTask = Task {
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled else { return }
            leaveTask = nil
            if !isResting, Platform.isMac || likely == nil { model?.playback.closeReadiness() }
        }
    }

    // MARK: The places in the bar

    /// The first page of each library with its covers, the favourites, and what search shows.
    func preparePlaces(_ metrics: Metrics) {
        guard client != nil, let model else { return }
        let width = Artwork.pixels(metrics.poster)
        for library in model.visibleLibraries where library.collectionType != "livetv" {
            add("library/" + library.id, .places) { [weak self] in
                guard let self, let model = self.model, let client = self.client, let account = model.accounts.current?.id else { return }
                let options = model.preferences.libraryOptions(library.id, account: account) ?? LibraryOptions.usual(for: library)
                let tab = model.preferences.lastTab[account + "/" + library.id].flatMap(LibraryQuery.MusicTab.init) ?? .albums
                let list = LibraryQuery(library: library, options: options, tab: tab)
                if PageStore.shared.value(list.key(client), as: ItemsResult.self) == nil {
                    guard let first = try? await list.fetch(client, 0, PagedItems.size), self.client === client else { return }
                    PageStore.shared.set(first, list.key(client))
                    await DiskCache.shared.write(first, list.key(client))
                }
                guard let first: ItemsResult = PageStore.shared.value(list.key(client)) else { return }
                self.further(first.items, list.shape ?? first.items.first.map(Artwork.shape) ?? .poster, width: width, pages: false)
            }
        }
        add("search", .places) { [weak self] in
            await self?.model?.requests.prepare()
        }
    }
}

/// The titles in one row or grid. They count as being on the screen for as long as it does itself, which a row far down a page
/// and everything on the page under another don't. It's an object so that nothing is drawn again when that changes.
@MainActor
final class SeenTitles {
    private var titles: [(place: AnyHashable, item: Item)] = []
    /// Who's told about them, while they can be seen.
    private weak var prefetcher: Prefetcher?

    func seen(by prefetcher: Prefetcher?) {
        guard prefetcher !== self.prefetcher else { return }
        for title in titles { self.prefetcher?.hidden(title.item) }
        self.prefetcher = prefetcher
        for title in titles { prefetcher?.shown(title.item) }
    }

    /// What a place in it holds now, or nothing once that has gone.
    func set(_ item: Item?, at place: AnyHashable) {
        if let index = titles.firstIndex(where: { $0.place == place }) {
            guard titles[index].item.id != item?.id else { return }
            prefetcher?.hidden(titles.remove(at: index).item)
        }
        guard let item else { return }
        titles.append((place, item))
        prefetcher?.shown(item)
    }
}
