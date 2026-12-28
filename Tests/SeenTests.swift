import SwiftUI
import XCTest
@testable import Bloom

/// Which titles count as being on the screen, and what's fetched ahead for them.
@MainActor final class SeenTests: XCTestCase {
    /// What the server does with some of the requests.
    private final class Trouble: @unchecked Sendable {
        private let lock = NSLock()
        private var parts: [String] = [], seconds = 0.0, more = 0.0
        var failing: [String] { get { lock.withLock { parts } } set { lock.withLock { parts = newValue } } }
        /// How long it takes to describe a title.
        var delay: Double { get { lock.withLock { seconds } } set { lock.withLock { seconds = newValue } } }
        /// And everything else on its page.
        var rest: Double { get { lock.withLock { more } } set { lock.withLock { more = newValue } } }
        private var code = 500
        /// What it says to the ones that fail.
        var status: Int { get { lock.withLock { code } } set { lock.withLock { code = newValue } } }
    }

    private var model: AppModel!
    /// What's on the screen now, as a picture.
    private var look: (() -> CGImage?)?
    private var server: FakeServer!
    private let trouble = Trouble()
    /// A new one each time, because pages and pictures stay on the disk.
    private let user = UUID().uuidString

    override func setUp() async throws {
        let context = CGContext(data: nil, width: 40, height: 20, bitsPerComponent: 8, bytesPerRow: 160, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 40, height: 20))
        let file = NSMutableData(), destination = CGImageDestinationCreateWithData(file, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!, nil)
        CGImageDestinationFinalize(destination)
        let picture = file as Data, trouble = trouble, tag = user
        server = try FakeServer { request in
            let place = request.path + "?" + (request.query["maxWidth"] ?? "")
            if trouble.failing.contains(where: place.contains) { return trouble.delay > 0 ? .late("", seconds: trouble.delay) : .status(trouble.status) }
            if request.path.contains("/Images/") { return .data(picture) }
            if request.path.hasSuffix("/poster-only") {
                return .json(#"{"Id":"poster-only","Name":"Film","Type":"Movie","ImageTags":{"Primary":"\#(tag)","Logo":"\#(tag)"}}"#)
            }
            guard let id = request.path.split(separator: "/").last.map(String.init), id.hasPrefix("film-") else { return .late(#"{"Items":[]}"#, seconds: trouble.rest) }
            return .late(#"{"Id":"\#(id)","Name":"\#(id)","Type":"Movie","SpecialFeatureCount":1,"BackdropImageTags":["\#(tag)"],"ImageTags":{"Primary":"\#(tag)","Logo":"\#(tag)"}}"#, seconds: trouble.delay)
        }
        let defaults = UserDefaults(suiteName: "tests.seen")!
        defaults.removePersistentDomain(forName: "tests.seen")
        model = AppModel(defaults: defaults)
        let result = try JSONDecoder.jellyfin.decode(AuthResult.self, from: Data(#"{"AccessToken":"t","User":{"Id":"\#(user)","Name":"Test"}}"#.utf8))
        model.accounts.add(result, info: try JSONDecoder.jellyfin.decode(PublicInfo.self, from: Data(#"{"Id":"seen","Version":"12.4.0"}"#.utf8)), url: server.url, others: [])
        PageStore.shared.clear()
        // The app's own look at the network comes first.
        try await Task.sleep(for: .milliseconds(300))
    }

    override func tearDown() async throws {
        ahead.rest(false)
        model.accounts.signOut(model.accounts.current!)
        model = nil
        server = nil
    }

    private var ahead: Prefetcher { model.prefetcher }
    private func film(_ number: Int) -> Item {
        var film = Item(id: "film-\(number)", name: "film-\(number)", type: "Movie")
        film.backdropImageTags = [user]
        film.imageTags = ["Primary": user, "Logo": user]
        return film
    }
    private func small(_ number: Int) -> URL { Artwork.behindAtFirst(film(number), client: model.client!)! }
    private func isKept(_ number: Int) -> Bool { PageStore.shared.has(PageRequest.detail("film-\(number)", user: user).key) }
    /// These films, each on one card.
    private func once(_ numbers: some Sequence<Int>) -> [String: Int] { Dictionary(uniqueKeysWithValues: numbers.map { ("film-\($0)", 1) }) }
    /// The films whose pages were asked for, in that order.
    private var pages: [Int] { server.requests.compactMap { $0.path.contains("/Images/") ? nil : $0.path.split(separator: "/").last.flatMap { $0.hasPrefix("film-") ? Int($0.dropFirst(5)) : nil } } }
    /// How wide the pictures were that were asked for to go behind a film's page.
    private func backdrops(_ number: Int) -> [String] { server.requests.filter { $0.path.contains("film-\(number)/Images/Backdrop") }.compactMap { $0.query["maxWidth"] } }
    /// Until nothing new has been asked for in a while.
    private func quiet() async throws {
        var count = -1
        while count != server.requests.count { count = server.requests.count; try await Task.sleep(for: .seconds(0.6 + trouble.delay + trouble.rest)) }
    }
    /// It gets there, however busy the computer is, and nothing comes after it.
    private func ends<Value: Equatable>(_ value: @autoclosure () -> Value, _ end: Value, line: UInt = #line) async throws {
        _ = await eventually { value() == end }
        try await quiet()
        XCTAssertEqual(value(), end, line: line)
    }

    // MARK: What's fetched for them

    func testATitleThatWasOnlyScrolledPastIsntFetched() async throws {
        for number in 1 ... 30 { ahead.shown(film(number)); if number > 2 { ahead.hidden(film(number - 2)) } }
        try await ends(pages.sorted(), [29, 30])
        // It's fetched once someone comes back to it.
        ahead.shown(film(5))
        try await ends(backdrops(5), ["960"])
        XCTAssertEqual(pages.sorted(), [5, 29, 30])
    }

    func testATitleInTwoRowsIsThereUntilBothHaveGone() async throws {
        ahead.shown(film(1))
        ahead.shown(film(1))
        ahead.shown(film(2))
        ahead.shown(film(2))
        ahead.hidden(film(1))
        ahead.hidden(film(2))
        ahead.hidden(film(2))
        try await ends(pages, [1])
    }

    func testAListThatsFetchedWholeKeepsItsPages() async throws {
        ahead.further((1 ... 4).map(film), .poster, width: 400, pages: true)
        ahead.shown(film(2))
        ahead.hidden(film(2))
        try await ends((1 ... 4).map(backdrops), Array(repeating: ["960"], count: 4))
        XCTAssertEqual(pages.sorted(), [1, 2, 3, 4])
    }

    func testATitleThatFailedIsFetchedWhenItsSeenAgain() async throws {
        trouble.failing = ["Items/film-1?", "film-2/Images/Backdrop"]
        for number in 1 ... 2 { ahead.shown(film(number)) }
        _ = await eventually { !self.pages.isEmpty && !self.backdrops(2).isEmpty }
        try await quiet()
        XCTAssertFalse(isKept(1))
        trouble.failing = []
        for number in 1 ... 2 { ahead.hidden(film(number)); ahead.shown(film(number)) }
        try await ends(backdrops(1), ["960"])
        XCTAssertTrue(isKept(1))
        try await ends(backdrops(2), ["960", "960"])
        // Nothing that did arrive is asked for again.
        let count = server.requests.count
        for number in 1 ... 2 { ahead.hidden(film(number)); ahead.shown(film(number)) }
        try await quiet()
        XCTAssertEqual(server.requests.count, count)
    }

    func testATitleThatComesBackBeforeItFailsIsFetchedAgain() async throws {
        trouble.delay = 1
        trouble.failing = ["Items/film-1?", "Items/film-2?"]
        for number in 1 ... 2 { ahead.shown(film(number)) }
        _ = await eventually { self.pages.count == 2 }
        trouble.failing = []
        ahead.hidden(film(1))
        ahead.shown(film(1))
        try await ends(backdrops(1), ["960"])
        // The one that stayed isn't asked for over and over.
        XCTAssertEqual(pages.sorted(), [1, 1, 2])
    }

    func testATitleThatLeavesHalfwayGetsNoPictures() async throws {
        trouble.delay = 1
        ahead.shown(film(1))
        ahead.shown(film(2))
        _ = await eventually { self.pages.count == 2 }
        ahead.hidden(film(1))
        ahead.hidden(film(2))
        // This one is back before its page is in.
        ahead.shown(film(2))
        try await ends(backdrops(2), ["960"])
        XCTAssertEqual(backdrops(1), [])
        ahead.shown(film(1))
        try await ends(backdrops(1), ["960"])
        XCTAssertEqual(pages.sorted(), [1, 2])
    }

    func testOnlyTheTitlePointedAtGetsTheWholePicture() async throws {
        for number in 1 ... 3 { ahead.shown(film(number)) }
        try await ends((1 ... 3).map(backdrops), Array(repeating: ["960"], count: 3))
        ahead.point(at: film(1), true)
        try await ends(backdrops(1), ["960", "3840"])
        // The pointer has moved on before this one's page is in.
        trouble.delay = 1
        ahead.point(at: film(4), true)
        _ = await eventually { self.pages.contains(4) }
        ahead.point(at: film(4), false)
        try await quiet()
        XCTAssertEqual(backdrops(4), [])
    }

    /// A page has its film first and the rest a moment later.
    func testNoHalfPageIsKeptWhenThePointerLeaves() async throws {
        trouble.rest = 1
        ahead.point(at: film(1), true)
        let isHalf = await eventually { self.server.requests.contains { $0.path.hasSuffix("film-1/SpecialFeatures") } }
        XCTAssertTrue(isHalf)
        ahead.point(at: film(1), false)
        try await quiet()
        XCTAssertFalse(isKept(1))
        ahead.point(at: film(1), true)
        try await ends(isKept(1), true)
    }

    func testTheWholePictureIsOnItsWayAsATitleOpens() async throws {
        ahead.shown(film(1))
        try await ends(backdrops(1), ["960"])
        model.open(film(1))
        // What shows first would have to share the line with it here.
        ahead.opening(film(2))
        try await ends(backdrops(1), ["960", "3840"])
        XCTAssertEqual(backdrops(2), [])
        // It doesn't matter whether the small one is in memory or only on the disk, as it is for the home page's rows.
        ahead.further([film(4)], .poster, width: 400, pages: true)
        try await ends(backdrops(4), ["960"])
        XCTAssertNil(ImageLoader.cached(small(4)))
        ahead.opening(film(4))
        try await ends(backdrops(4), ["960", "3840"])
        // On a mobile connection the page's pictures aren't there ahead of time, and neither is this one.
        ahead.shown(film(3))
        try await ends(backdrops(3), ["960"])
        ahead.isMetered = true
        ahead.opening(film(3))
        try await ends(backdrops(3), ["960"])
    }

    func testOnAMobileConnectionOnlyThePageIsLookedUp() async throws {
        ahead.isMetered = true
        for _ in 1 ... 2 { ahead.shown(film(1)); try await ends(pages, [1]); ahead.hidden(film(1)) }
        XCTAssertEqual(backdrops(1), [])
        // Its pictures follow when it's seen again at home.
        ahead.isMetered = false
        ahead.shown(film(1))
        try await ends(backdrops(1), ["960"])
        XCTAssertEqual(pages, [1])
    }

    // MARK: Which they are

    @Observable final class Stage {
        var isActive = true
        var height: CGFloat = 500
        var position = ScrollPosition(edge: .top)
        var films: [Item] = []
    }

    /// Rows of ten films each, all of them made at once as on a title's page. A film's number says which row it's in.
    private struct Rows: View {
        @Bindable var stage: Stage
        let film: (Int) -> Item
        var body: some View {
            ScrollView {
                VStack(spacing: 20) {
                    ForEach(0 ..< 10, id: \.self) { row in
                        Bloom.Row(data: (0 ..< 10).map { film(row * 10 + $0) }, cellWidth: 100, label: { Text("Row") }) { Card(item: $0, shape: .poster, width: 100) }
                    }
                }
            }
            .scrollPosition($stage.position).frame(height: stage.height).frame(maxHeight: .infinity, alignment: .top)
        }
    }

    private struct Grid: View {
        let stage: Stage
        var body: some View { GridPage(width: 100, shape: .poster, count: stage.films.count) { EmptyView() } cell: { Card(item: stage.films[$0], shape: .poster) } }
    }

    private struct Page<Content: View>: View {
        let stage: Stage
        @ViewBuilder let content: Content
        var body: some View { content.environment(\.isActivePage, stage.isActive) }
    }

    /// Runs with a view on the screen, and takes it off again.
    private func show(_ stage: Stage, _ view: some View, _ work: () async throws -> Void) async throws {
        let size = CGSize(width: 700, height: 1000)
        let whole = Page(stage: stage) { view }.environment(\.metrics, Metrics(width: size.width, height: size.height)).environment(model).frame(width: size.width, height: size.height)
        defer { look = nil }
        #if os(macOS)
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: whole)
        window.contentView?.layoutSubtreeIfNeeded()
        look = { window.contentView.flatMap { view in view.bitmapImageRepForCachingDisplay(in: view.bounds).map { view.cacheDisplay(in: view.bounds, to: $0); return $0 } }?.cgImage }
        #else
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: whole.ignoresSafeArea())
        window.windowLevel = .normal + 1
        window.isHidden = false
        look = { UIGraphicsImageRenderer(bounds: window.bounds).image { _ in window.drawHierarchy(in: window.bounds, afterScreenUpdates: true) }.cgImage }
        #endif
        try await quiet()
        try await work()
        #if os(macOS)
        window.contentView = nil
        #else
        window.rootViewController = nil
        window.isHidden = true
        #endif
        try await quiet()
    }

    func testOnlyRowsOnTheScreenCount() async throws {
        let stage = Stage()
        func rows() -> [Int] { Set(pages.map { $0 / 10 }).sorted() }
        try await show(stage, Rows(stage: stage, film: film)) {
            _ = await eventually { !rows().isEmpty }
            try await quiet()
            let first = rows()
            XCTAssertEqual(first.first, 0)
            XCTAssertLessThan(first.count, 5)
            // Films further along in a row don't either.
            XCTAssertFalse(pages.contains(9))
            // A bigger window shows more of them.
            stage.height = 1000
            _ = await eventually { rows().count > first.count }
            try await quiet()
            let more = rows()
            XCTAssertGreaterThan(more.count, first.count)
            XCTAssertLessThan(more.count, 8)
            stage.position.scrollTo(edge: .bottom)
            try await ends(rows().contains(9), true)
            // The ones that were on the screen first aren't any longer.
            XCTAssertEqual(ahead.onScreen.keys.filter { $0.count < "film-10".count }, [])
            XCTAssertEqual(Set(pages).count, pages.count)
        }
    }

    func testAPageBehindAnotherDoesntCount() async throws {
        let stage = Stage()
        stage.isActive = false
        try await show(stage, Rows(stage: stage, film: film)) {
            XCTAssertEqual(ahead.onScreen, [:])
            // Another page opens over it while its films are still waiting for their turn.
            ahead.rest(true)
            stage.isActive = true
            try await ends(ahead.onScreen["film-0"], 1)
            stage.isActive = false
            try await ends(ahead.onScreen, [:])
            ahead.rest(false)
            try await quiet()
            XCTAssertEqual(pages, [])
            stage.isActive = true
            try await ends(pages.contains(0), true)
        }
    }

    // MARK: Pictures on a page kept underneath another

    private func attempts(_ url: URL) -> Int {
        let width = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "maxWidth" }?.value
        return server.requests.count { $0.path == url.path && $0.query["maxWidth"] == width }
    }

    /// The same view stays mounted. A second page still needs one of its pictures during playback.
    private func checkRetained(_ stage: Stage, _ view: some View, waiting: [URL]) async throws {
        let shared = small(99)
        let pages = ZStack {
            view
            Picture(url: shared).frame(width: 20, height: 20)
            Picture(url: shared).frame(width: 20, height: 20).environment(\.isActivePage, true)
        }
        ahead.rest(true)
        trouble.status = 503
        trouble.failing = ["Images/"]
        try await show(stage, pages) {
            let asked = await eventually { (waiting + [shared]).allSatisfy { self.attempts($0) > 0 } }
            XCTAssertTrue(asked)
            stage.isActive = false
            try await quiet()
            let before = waiting.map { attempts($0) }
            trouble.failing = []
            await ImageLoader.shared.again()
            try await ends(ImageLoader.cached(shared)?.width, 40)
            XCTAssertEqual(waiting.map { attempts($0) }, before)
            for url in waiting { XCTAssertNil(ImageLoader.cached(url)) }
            stage.isActive = true
            try await ends(waiting.allSatisfy { ImageLoader.cached($0) != nil }, true)
            XCTAssertEqual(waiting.map { attempts($0) }, before.map { $0 + 1 })
        }
    }

    func testTheBarStopsWaitingForItsPictureBehindAVideo() async throws {
        let item = film(1)
        let url = try XCTUnwrap(Artwork.wide(item, client: model.client!, width: 240))
        model.devices.take([RemoteSession(id: "tv", deviceName: "TV", nowPlayingItem: item)])
        XCTAssertTrue(model.showsFooter)
        trouble.status = 503
        trouble.failing = ["film-1/Images/"]
        try await show(Stage(), PlayingBar()) {
            try await ends(attempts(url) > 0, true)
            model.playback.showsPlayer = true
            ahead.rest(true)
            try await quiet()
            let before = attempts(url)
            trouble.failing = []
            await ImageLoader.shared.again()
            try await quiet()
            XCTAssertEqual(attempts(url), before)
            XCTAssertNil(ImageLoader.cached(url))
            // Picture in picture shows the bar again while the video still uses the connection.
            model.playback.showsPlayer = false
            try await ends(ImageLoader.cached(url)?.width, 40)
            XCTAssertEqual(attempts(url), before + 1)
        }
    }

    func testTheBarOnlyAsksForTheLatestPictureWhenABookCloses() async throws {
        let client = try XCTUnwrap(model.client)
        let first = try XCTUnwrap(Artwork.wide(film(1), client: client, width: 240))
        let second = try XCTUnwrap(Artwork.wide(film(2), client: client, width: 240))
        model.book = Item(id: "book", name: "Book", type: "Book")
        model.devices.take([RemoteSession(id: "tv", deviceName: "TV", nowPlayingItem: film(1))])
        try await show(Stage(), PlayingBar()) {
            XCTAssertEqual(attempts(first), 0)
            model.devices.take([RemoteSession(id: "tv", deviceName: "TV", nowPlayingItem: film(2))])
            try await quiet()
            XCTAssertEqual(attempts(second), 0)
            model.book = nil
            try await ends(ImageLoader.cached(second)?.width, 40)
            XCTAssertEqual(attempts(first), 0)
            XCTAssertEqual(attempts(second), 1)
        }
    }

    func testPicturesAndPreviewsWaitOnlyForTheFrontPage() async throws {
        let full = small(1), preview = small(2)
        let pictures = VStack { Picture(url: full); Picture(url: nil, first: preview) }
        try await checkRetained(Stage(), pictures, waiting: [full, preview])
    }

    func testAPageWithOnlyAPosterStopsWaitingForItAndItsLogo() async throws {
        var item = Item(id: "poster-only", name: "Film", type: "Movie")
        item.imageTags = ["Primary": user, "Logo": user]
        let client = try XCTUnwrap(model.client)
        let cover = try XCTUnwrap(Artwork.poster(item, client: client, width: 900))
        let logo = try XCTUnwrap(Artwork.logo(item, client: client))
        try await checkRetained(Stage(), DetailPage(initial: item), waiting: [cover, logo])
    }

    #if os(macOS)
    func testTheWholeBackdropWaitsForThePageToComeBack() async throws {
        let whole = try XCTUnwrap(Artwork.behind(film(1), client: model.client!))
        try await checkRetained(Stage(), Art(film: film(1)), waiting: [whole])
    }
    #else
    func testTheSameCardsResumeInAllThreeLists() async throws {
        let stage = Stage()
        func card(_ n: Int) -> Card { Card(item: film(n), shape: .poster, width: 100) }
        let lists = VStack {
            ScrollView { CardStrip(ids: [1], width: 100) { _ in card(1) } }.frame(height: 240)
            CardBlock(ids: [2], minimum: 100) { _ in card(2) }
            CardPage(count: 1, ids: nil, minimum: 100, shape: .poster, goTo: nil, looked: nil, header: EmptyView()) { _ in card(3) }
        }
        let urls = try (1...3).map { try XCTUnwrap(card($0).url(model, Metrics())) }
        try await checkRetained(stage, lists, waiting: urls)
    }

    func testACardChangedUnderAnotherPageAsksOnlyForItsNewCover() async throws {
        let stage = Stage()
        stage.films = [film(1)]
        ahead.rest(true)
        trouble.status = 503
        trouble.failing = ["Images/"]
        func count(_ n: Int) -> Int { server.requests.count { $0.path.contains("film-\(n)/Images/Primary") } }
        try await show(stage, Grid(stage: stage)) {
            try await ends(count(1) > 0, true)
            stage.isActive = false
            try await ends(ahead.onScreen, [:])
            let before = count(1)
            stage.films = [film(2)]
            try await quiet()
            XCTAssertEqual(count(2), 0)
            trouble.failing = []
            stage.isActive = true
            try await ends(count(2), 1)
            XCTAssertEqual(count(1), before)
        }
    }

    func testARowScrolledOutOfViewDoesntRetryItsCovers() async throws {
        let stage = Stage()
        ahead.rest(true)
        trouble.status = 503
        trouble.failing = ["film-0/Images/Primary"]
        let url = try XCTUnwrap(Card(item: film(0), shape: .poster, width: 100).url(model, Metrics()))
        try await show(stage, Rows(stage: stage, film: film)) {
            try await ends(attempts(url) > 0, true)
            stage.position.scrollTo(edge: .bottom)
            try await ends(ahead.onScreen["film-0"], nil)
            let before = attempts(url)
            trouble.failing = []
            await ImageLoader.shared.again()
            try await quiet()
            XCTAssertEqual(attempts(url), before)
            stage.position.scrollTo(edge: .top)
            try await ends(ImageLoader.cached(url)?.width, 40)
        }
    }

    func testACardWaitsOnlyWhileDisplayedAndKeepsWhatCame() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene), controller = UIViewController()
        window.rootViewController = controller
        window.isHidden = false
        defer { window.isHidden = true; window.rootViewController = nil }
        let list = CardList(model, SeenTitles()), metrics = Metrics()
        let view = UICollectionView(frame: .zero, collectionViewLayout: UICollectionViewFlowLayout())
        let path = IndexPath(item: 0, section: 0)
        let cards = [1, 2].map { Card(item: film($0), shape: .poster, width: 100) }
        let first = try XCTUnwrap(cards[0].url(model, metrics)), next = try XCTUnwrap(cards[1].url(model, metrics))
        let size = CardSize(cards[0], width: 100, model, metrics)
        let cell = CardCell(frame: CGRect(x: 0, y: 0, width: size.width, height: size.height))
        controller.view.addSubview(cell)
        func display(_ index: Int) {
            list.update(count: 1, ids: nil, size: size, metrics: metrics, isOnArt: false, fades: false) { _ in cards[index] }
            list.collectionView(view, willDisplay: cell, forItemAt: path)
        }
        trouble.status = 503
        trouble.failing = ["Images/"]
        display(0)
        try await ends(attempts(first) > 0, true)
        list.collectionView(view, didEndDisplaying: cell, forItemAt: path)
        let before = await settled { self.attempts(first) }
        trouble.failing = []
        await ImageLoader.shared.again()
        try await quiet()
        XCTAssertEqual(attempts(first), before)
        display(0)
        try await ends(ImageLoader.cached(first)?.width, 40)

        // A cell leaving the window can also come straight back without being reused.
        let shown = attempts(first)
        cell.removeFromSuperview()
        ImageLoader.forget()
        controller.view.addSubview(cell)
        try await quiet()
        XCTAssertEqual(attempts(first), shown)
        list.collectionView(view, didEndDisplaying: cell, forItemAt: path)
        cell.prepareForReuse()
        cell.show(CardFace(cards[1], model, metrics), size, isOnArt: false)
        try await quiet()
        XCTAssertEqual(attempts(next), 0)
        display(1)
        try await ends(ImageLoader.cached(next)?.width, 40)
    }
    #endif

    /// A library's cards are known by their place. One that's sorted another way has the same films in other places.
    func testFilmsThatMoveToOtherPlacesStillCount() async throws {
        let stage = Stage()
        stage.films = (0 ..< 6).map(film)
        ahead.rest(true)
        try await show(stage, Grid(stage: stage)) {
            try await ends(ahead.onScreen, once(0 ..< 6))
            stage.films.reverse()
            try await ends(ahead.onScreen, once(0 ..< 6))
            // Film 5 goes, and all the others move up.
            stage.films.removeFirst()
            try await ends(ahead.onScreen, once(0 ..< 5))
            ahead.rest(false)
            try await ends(pages.sorted(), Array(0 ..< 5))
        }
    }

    func testOtherFilmsInTheSamePlacesTakeOver() async throws {
        let stage = Stage()
        stage.films = (0 ..< 6).map(film)
        let grid = Grid(stage: stage)
        try await show(stage, grid) { try await ends(pages.sorted(), Array(0 ..< 6)) }
        ahead.rest(true)
        try await show(stage, grid) {
            for first in [10, 20] {
                stage.films = (first ..< first + 6).map(film)
                try await ends(ahead.onScreen, once(first ..< first + 6))
            }
            ahead.rest(false)
            try await ends(pages.dropFirst(6).sorted(), Array(20 ..< 26))
        }
    }

    func testNothingCountsOnceItsGone() async throws {
        let stage = Stage()
        stage.films = (0 ..< 6).map(film)
        try await show(stage, Grid(stage: stage)) { try await ends(ahead.onScreen.count, 6) }
        try await show(stage, Rows(stage: stage, film: film)) { try await ends(ahead.onScreen.isEmpty, false) }
        try await ends(ahead.onScreen, [:])
    }

    // MARK: Opening one without a connection

    private struct Art: View {
        let film: Item
        @State private var frost = Frost()
        #if os(iOS)
        @State private var art = ArtModel()
        var body: some View { Backdrop(item: film, frost: frost, art: art) }
        #else
        var body: some View { Backdrop(item: film, frost: frost) }
        #endif
    }
    /// How bright it is near the top of the page, where nothing lies on the art.
    private var light: Double { look?()?.brightness(in: CGRect(x: 0.4, y: 0.08, width: 0.2, height: 0.04)) ?? -1 }

    /// The small picture is here from when the title was seen, and the whole one can't be had.
    func testAPageKeepsItsSmallPictureWithoutAConnection() async throws {
        ahead.shown(film(1))
        try await ends(backdrops(1), ["960"])
        trouble.failing = ["Images/Backdrop"]
        try await show(Stage(), Art(film: film(1))) {
            let isAsked = await eventually { self.backdrops(1).contains("3840") }
            XCTAssertTrue(isAsked)
            try await quiet()
            XCTAssertGreaterThan(light, 0.9)
            // The back arrow turns black on it.
            XCTAssertTrue(model.hasBrightArt)
        }
        model.hasBrightArt = false
        // A title with neither has a dark page, and isn't asked for over and over.
        try await show(Stage(), Art(film: film(2))) {
            try await quiet()
            XCTAssertLessThan(light, 0.2)
            XCTAssertFalse(model.hasBrightArt)
            XCTAssertLessThan(backdrops(2).count, 5)
        }
        #if os(macOS)
        // The whole one shows when it's the small one that can't be had, or not yet.
        trouble.failing = ["?960"]
        for (number, status) in [(3, 500), (4, 503)] {
            trouble.status = status
            try await show(Stage(), Art(film: film(number))) {
                try await ends(model.hasBrightArt, true)
                XCTAssertGreaterThan(light, 0.9)
            }
            model.hasBrightArt = false
        }
        #endif
    }
}
