import SwiftUI
import XCTest
@testable import Bloom

/// Which titles count as being on the screen, and what's fetched ahead for them.
@MainActor final class SeenTests: XCTestCase {
    /// What the server does with some of the requests.
    private final class Trouble: @unchecked Sendable {
        private let lock = NSLock()
        private var parts: [String] = [], seconds = 0.0
        var failing: [String] { get { lock.withLock { parts } } set { lock.withLock { parts = newValue } } }
        /// How long it takes to describe a title.
        var delay: Double { get { lock.withLock { seconds } } set { lock.withLock { seconds = newValue } } }
    }

    private var model: AppModel!
    private var server: FakeServer!
    private let trouble = Trouble()
    /// A new one each time, because pages and pictures stay on the disk.
    private let user = UUID().uuidString

    override func setUp() async throws {
        let context = CGContext(data: nil, width: 40, height: 20, bitsPerComponent: 8, bytesPerRow: 160, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        let file = NSMutableData(), destination = CGImageDestinationCreateWithData(file, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!, nil)
        CGImageDestinationFinalize(destination)
        let picture = file as Data, trouble = trouble, tag = user
        server = try FakeServer { request in
            let place = request.path + "?" + (request.query["maxWidth"] ?? "")
            if trouble.failing.contains(where: place.contains) { return trouble.delay > 0 ? .late("", seconds: trouble.delay) : .status(500) }
            if request.path.contains("/Images/") { return .data(picture) }
            guard let id = request.path.split(separator: "/").last.map(String.init), id.hasPrefix("film-") else { return .json(#"{"Items":[]}"#) }
            return .late(#"{"Id":"\#(id)","Name":"\#(id)","Type":"Movie","BackdropImageTags":["\#(tag)"],"ImageTags":{"Primary":"\#(tag)","Logo":"\#(tag)"}}"#, seconds: trouble.delay)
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
    /// The films whose pages were asked for, in that order.
    private var pages: [Int] { server.requests.compactMap { $0.path.contains("/Images/") ? nil : $0.path.split(separator: "/").last.flatMap { $0.hasPrefix("film-") ? Int($0.dropFirst(5)) : nil } } }
    /// How wide the pictures were that were asked for to go behind a film's page.
    private func backdrops(_ number: Int) -> [String] { server.requests.filter { $0.path.contains("film-\(number)/Images/Backdrop") }.compactMap { $0.query["maxWidth"] } }
    /// Until nothing new has been asked for in a while.
    private func quiet() async throws {
        var count = -1
        while count != server.requests.count { count = server.requests.count; try await Task.sleep(for: .seconds(0.6 + trouble.delay)) }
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
        XCTAssertFalse(PageStore.shared.has(PageRequest.detail("film-1", user: user).key))
        trouble.failing = []
        for number in 1 ... 2 { ahead.hidden(film(number)); ahead.shown(film(number)) }
        try await ends(backdrops(1), ["960"])
        XCTAssertTrue(PageStore.shared.has(PageRequest.detail("film-1", user: user).key))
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

    func testTheWholePictureIsOnItsWayAsATitleOpens() async throws {
        ahead.shown(film(1))
        try await ends(ImageLoader.cached(Artwork.behindAtFirst(film(1), client: model.client!)!) != nil, true)
        ahead.opening(film(1))
        // What shows first would have to share the line with it here.
        ahead.opening(film(2))
        try await ends(backdrops(1), ["960", "3840"])
        XCTAssertEqual(backdrops(2), [])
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
        #if os(macOS)
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: whole)
        window.contentView?.layoutSubtreeIfNeeded()
        #else
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: whole.ignoresSafeArea())
        window.windowLevel = .normal + 1
        window.isHidden = false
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
            XCTAssertEqual(Set(pages).count, pages.count)
        }
    }

    func testAPageBehindAnotherDoesntCount() async throws {
        let stage = Stage()
        stage.isActive = false
        try await show(stage, Rows(stage: stage, film: film)) {
            XCTAssertEqual(pages, [])
            stage.isActive = true
            try await ends(pages.contains(0), true)
            // Another page opens over it while its films are still waiting for their turn.
            let known = pages.count
            trouble.delay = 0.4
            stage.isActive = false
            try await Task.sleep(for: .milliseconds(100))
            stage.height = 1000
            try await quiet()
            XCTAssertEqual(pages.count, known)
        }
    }

    /// A library that's sorted another way has other films in the same places.
    func testOtherFilmsInTheSamePlacesTakeOver() async throws {
        let stage = Stage()
        stage.films = (0 ..< 6).map(film)
        trouble.delay = 0.4
        let grid = Grid(stage: stage)
        try await show(stage, grid) { try await ends(pages.sorted(), Array(0 ..< 6)) }
        try await show(stage, grid) {
            stage.films = (10 ..< 16).map(film)
            try await Task.sleep(for: .milliseconds(100))
            stage.films = (20 ..< 26).map(film)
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
}
