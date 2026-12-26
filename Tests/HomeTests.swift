import SwiftUI
import XCTest
@testable import Bloom

/// The home page while one of its requests takes long or fails.
@MainActor final class HomeTests: XCTestCase {
    // MARK: Putting the rows together

    /// An answer that comes when the test says so.
    private struct Held: Sendable {
        private let answers: AsyncStream<Result<[Item], any Error>>, line: AsyncStream<Result<[Item], any Error>>.Continuation
        init() { (answers, line) = AsyncStream.makeStream() }
        func answer(_ ids: String...) { line.yield(.success(HomeTests.titles(ids))) }
        func fail(_ code: Int = 500) { line.yield(.failure(JellyfinError.server(code, ""))) }
        func fetch() async throws -> [Item] {
            for await answer in answers { return try answer.get() }
            throw CancellationError()
        }
    }

    private nonisolated static func titles(_ ids: [String]) -> [Item] { ids.map { Item(id: $0, name: $0, type: "Movie") } }
    private nonisolated static func shelf(_ id: String, _ ids: String...) -> HomeData.Shelf { .init(library: Item(id: id, type: "CollectionFolder"), items: titles(ids)) }
    /// Every row with what's in it, from the top.
    private func words(_ data: HomeData?) -> String {
        guard let data else { return "nothing" }
        return ([("watching", data.resume), ("next", data.next)].filter { !$0.1.isEmpty } + data.latest.map { ($0.id, $0.items) }).map { "\($0.0): \($0.1.map(\.id).joined(separator: " "))" }.joined(separator: ", ")
    }

    /// Asks for what's being watched, what's next, films and shows.
    @MainActor private final class Gathering {
        let watching = Held(), next = Held(), films = Held(), shows = Held()
        private(set) var shown: [HomeData] = []
        private(set) var result: Result<HomeData, any Error>?
        init(onto old: HomeData = HomeData(), every moment: Duration) {
            var data = old
            data.latest = ["films", "shows"].map { id in old.latest.first { $0.id == id } ?? HomeTests.shelf(id) }
            let asks: [HomeData.Ask] = [(\.resume, { _ in true }, watching.fetch), (\.next, { _ in true }, next.fetch), (\.latest[0].items, { _ in true }, films.fetch), (\.latest[1].items, { _ in true }, shows.fetch)]
            Task {
                do { result = .success(try await HomeData.gather(asks, onto: data, every: moment) { self.shown.append($0) }) } catch { result = .failure(error) }
            }
        }
        var data: HomeData? { try? result?.get() }
        var failure: (any Error)? { if case let .failure(error) = result { error } else { nil } }
    }

    func testThePageComesInOneGoWhenEverythingAnswersInTime() async {
        let page = Gathering(every: .seconds(600))
        page.shows.answer("show")
        page.films.answer("film")
        page.next.answer("episode")
        page.watching.answer("started")
        // Without waiting for the moment to be over.
        let isDone = await eventually(within: 60) { page.result != nil }
        XCTAssertTrue(isDone)
        XCTAssertEqual(words(page.data), "watching: started, next: episode, films: film, shows: show")
        XCTAssertTrue(page.shown.isEmpty)
    }

    func testTheOthersAreShownWhileOneTakesLong() async {
        let all = [("watching", "watching: a"), ("next", "next: b"), ("films", "films: c"), ("shows", "shows: d")]
        for late in all.map(\.0) {
            let page = Gathering(every: .milliseconds(1)), held = ["watching": page.watching, "next": page.next, "films": page.films, "shows": page.shows]
            for (name, words) in all where name != late { held[name]!.answer(String(words.last!)) }
            let others = all.filter { $0.0 != late }.map(\.1).joined(separator: ", ")
            let areThere = await eventually(within: 60) { self.words(page.shown.last) == others }
            XCTAssertTrue(areThere, "without \(late): \(words(page.shown.last))")
            XCTAssertNil(page.result)
            held[late]!.answer(String(all.first { $0.0 == late }!.1.last!))
            let isDone = await eventually(within: 60) { page.result != nil }
            XCTAssertTrue(isDone)
            // In the same place as always, whenever it comes.
            XCTAssertEqual(words(page.data), all.map(\.1).joined(separator: ", "))
        }
    }

    func testARowThatFailsStaysAsItWasAndAnEmptyOneGoes() async {
        let old = HomeData(resume: Self.titles(["a"]), next: Self.titles(["b"]), latest: [Self.shelf("films", "c"), Self.shelf("shows", "d")])
        let page = Gathering(onto: old, every: .seconds(600))
        page.watching.fail()
        page.next.answer()
        page.films.answer("c", "new")
        page.shows.fail(401)
        let isDone = await eventually(within: 60) { page.result != nil }
        XCTAssertTrue(isDone)
        XCTAssertEqual(words(page.data), "watching: a, films: c new, shows: d")
    }

    func testNothingIsInBothOfTheFirstRows() async {
        for isWatchingLast in [true, false] {
            let page = Gathering(every: .milliseconds(1))
            page.films.answer()
            page.shows.answer()
            if !isWatchingLast { page.watching.answer("a") }
            page.next.answer("a", "b")
            if isWatchingLast {
                let isThere = await eventually(within: 60) { self.words(page.shown.last) == "next: a b" }
                XCTAssertTrue(isThere)
                page.watching.answer("a")
            }
            let isDone = await eventually(within: 60) { page.result != nil }
            XCTAssertTrue(isDone)
            XCTAssertEqual(words(page.data), "watching: a, next: b")
        }
    }

    func testItSaysSoWhenThereIsNothingToShowForAFailure() async {
        // Everything fails, with a page from before and without one.
        for old in [HomeData(), HomeData(resume: Self.titles(["a"]))] {
            let page = Gathering(onto: old, every: .milliseconds(1))
            for held in [page.watching, page.next, page.films, page.shows] { held.fail() }
            let isDone = await eventually(within: 60) { page.result != nil }
            XCTAssertTrue(isDone)
            XCTAssertNotNil(page.failure)
            XCTAssertTrue(page.shown.isEmpty)
        }
        // An account with nothing in it isn't the same as one whose rows couldn't be fetched.
        for fails in [true, false] {
            let page = Gathering(every: .seconds(600))
            for held in [page.next, page.films, page.shows] { held.answer() }
            if fails { page.watching.fail() } else { page.watching.answer() }
            let isDone = await eventually(within: 60) { page.result != nil }
            XCTAssertTrue(isDone)
            XCTAssertEqual(page.failure != nil, fails)
        }
    }

    // MARK: The page itself

    /// What each row is answered with, which a test can change.
    private final class Answers: @unchecked Sendable {
        private let lock = NSLock()
        private var all: [String: FakeServer.Reply] = [:]
        subscript(_ row: String) -> FakeServer.Reply? { get { lock.withLock { all[row] } } set { lock.withLock { all[row] = newValue } } }
        static func row(_ request: FakeServer.Request) -> String {
            switch request.path {
            case "/UserItems/Resume": request.query["mediaTypes"] == "Video" ? "watching" : "listening"
            case "/Shows/NextUp": "next"
            default: request.query["parentId"] ?? request.path
            }
        }
        static func list(_ ids: String...) -> FakeServer.Reply { list(ids) }
        static func list(_ ids: [String]) -> FakeServer.Reply { .json(#"{"Items":[\#(ids.map { #"{"Id":"\#($0)","Name":"\#($0)","Type":"Movie"}"# }.joined(separator: ","))]}"#) }
        static let views = FakeServer.Reply.json(#"{"Items":[{"Id":"films","Name":"films","Type":"CollectionFolder","CollectionType":"movies"},{"Id":"shows","Name":"shows","Type":"CollectionFolder","CollectionType":"tvshows"},{"Id":"live","Name":"live","Type":"CollectionFolder","CollectionType":"livetv"}]}"#)
        /// Never, as far as a test is concerned.
        static let never = FakeServer.Reply.late("{}", seconds: 90)
    }

    private var key: String { "home/" + model.accounts.current!.id }
    private var home: HomeData? { PageStore.shared.value(key) }
    private var model: AppModel!
    private var server: FakeServer!
    #if os(iOS)
    private var window: UIWindow!
    #endif

    /// Opens the page by itself, in a window that nobody sees.
    private func open(_ answers: Answers, saved: HomeData? = nil) async throws {
        server = try FakeServer { $0.path == "/UserViews" ? Answers.views : answers[Answers.row($0)] ?? Answers.list() }
        let defaults = UserDefaults(suiteName: "tests.home")!
        defaults.removePersistentDomain(forName: "tests.home")
        let model = AppModel(defaults: defaults)
        model.requests.port = 9
        let result = try JSONDecoder.jellyfin.decode(AuthResult.self, from: Data(#"{"AccessToken":"t","User":{"Id":"\#(UUID().uuidString)","Name":"Test"}}"#.utf8))
        model.accounts.add(result, info: try JSONDecoder.jellyfin.decode(PublicInfo.self, from: Data(#"{"Id":"home","Version":"12.4.0"}"#.utf8)), url: server.url, others: [])
        model.libraries = [("films", "movies"), ("shows", "tvshows"), ("live", "livetv")].map { id, type in var library = Item(id: id, name: id, type: "CollectionFolder"); library.collectionType = type; return library }
        model.prefetcher.rest(true)
        self.model = model
        PageStore.shared.clear()
        if let saved { await DiskCache.shared.write(saved, key) }
        let page = HomePage().environment(model).environment(PlayerControls()).ignoresSafeArea()
        #if os(macOS)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 700), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: page)
        window.contentView?.layoutSubtreeIfNeeded()
        #else
        let window = UIWindow(windowScene: try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first))
        window.rootViewController = UIHostingController(rootView: page)
        window.frame.size.height = 400
        window.isHidden = false
        self.window = window
        #endif
        addTeardownBlock { @MainActor in
            #if os(macOS)
            window.contentView = nil
            window.close()
            #else
            window.isHidden = true
            window.rootViewController = nil
            self.window = nil
            #endif
            model.accounts.signOut(model.accounts.current!)
            // This is for every test that comes after it.
            model.prefetcher.rest(false)
            PageStore.shared.clear()
            self.model = nil
            self.server = nil
        }
    }

    func testOneRequestThatIsNeverAnsweredLeavesTheOtherRows() async throws {
        let answers = Answers()
        answers["watching"] = Answers.never
        answers["next"] = Answers.list("episode")
        answers["films"] = Answers.list("film")
        answers["shows"] = Answers.list("show")
        try await open(answers)
        // It's given up after 20 seconds.
        let areThere = await eventually(within: 15) { self.words(self.home) == "next: episode, films: film, shows: show" }
        XCTAssertTrue(areThere, words(home))
        XCTAssertEqual(server.requests(to: "/Shows/NextUp").count, 1)
    }

    func testARowThatFailsIsKeptUntilItCanBeFetched() async throws {
        let answers = Answers(), old = HomeData(resume: Self.titles(["started"]), next: Self.titles(["seen"]), latest: [Self.shelf("films", "film")])
        answers["watching"] = .status(500)
        answers["films"] = Answers.list("new", "film")
        try await open(answers, saved: old)
        let isNew = await eventually(within: 30) { self.words(self.home) == "watching: started, films: new film" }
        XCTAssertTrue(isNew, words(home))
        // That's what the next start of the app shows.
        var saved: HomeData?
        for _ in 0 ..< 200 where words(saved) != words(home) {
            try await Task.sleep(for: .milliseconds(50))
            saved = await DiskCache.shared.read(key)
        }
        XCTAssertEqual(words(saved), words(home))
        answers["watching"] = Answers.list("other", "started")
        model.libraryChanged()
        let isBack = await eventually(within: 40) { self.words(self.home) == "watching: other started, films: new film" }
        XCTAssertTrue(isBack, self.words(home))
    }

    func testATitleTakenOutStaysOutWhileItsRowFails() async throws {
        let answers = Answers(), film = Item(id: "started", name: "started", type: "Movie")
        answers["watching"] = Answers.list("started")
        answers["films"] = Answers.list("film")
        try await open(answers)
        let isThere = await eventually(within: 30) { self.words(self.home) == "watching: started, films: film" }
        XCTAssertTrue(isThere, words(home))
        answers["watching"] = .status(500)
        answers["films"] = Answers.list("new")
        model.withdraw(film, from: .watching)
        let isNew = await eventually(within: 30) { self.words(self.home) == "watching: started, films: new" }
        XCTAssertTrue(isNew, words(home))
        XCTAssertFalse(model.isShown(film, in: .watching))
        // The server's own list has it no more.
        answers["watching"] = Answers.list()
        model.libraryChanged()
        let isGone = await eventually(within: 40) { self.words(self.home) == "films: new" && self.model.isShown(film, in: .watching) }
        XCTAssertTrue(isGone, words(home))
    }

    func testOnlyWhatsStillOnStaysWhenItsRowFails() async throws {
        let answers = Answers(), programs = Self.titles(["over", "on"]).map { item in var item = item; item.endDate = Date.now.addingTimeInterval(item.id == "on" ? 3600 : -3600).ISO8601Format(); return item }
        for row in ["/LiveTv/Programs", "/LiveTv/Recordings"] { answers[row] = .status(500) }
        answers["films"] = Answers.list("new")
        try await open(answers, saved: HomeData(latest: [Self.shelf("films", "film")], recording: programs, onNow: programs))
        let isNew = await eventually(within: 30) { self.words(self.home) == "films: new" }
        XCTAssertTrue(isNew, words(home))
        let isOver = await eventually(within: 30) { self.home?.recording == [] && self.home?.onNow.map(\.id) == ["on"] }
        XCTAssertTrue(isOver, "\(home?.recording.map(\.id) ?? []) \(home?.onNow.map(\.id) ?? [])")
    }

    #if os(iOS)
    /// The part of the page that scrolls, once it's this high and the rows have come in.
    private func scroller(_ least: CGFloat) async throws -> UIScrollView {
        func find(_ view: UIView) -> UIScrollView? { view.subviews.lazy.compactMap { $0 is UICollectionView ? nil : $0 as? UIScrollView ?? find($0) }.first }
        let isThere = await eventually(within: 30) { find(self.window).map { $0.contentSize.height > least } ?? false }
        XCTAssertTrue(isThere)
        let scroll = try XCTUnwrap(find(window))
        var height = CGFloat.zero
        while height != scroll.contentSize.height { height = scroll.contentSize.height; try await Task.sleep(for: .milliseconds(300)) }
        return scroll
    }

    /// The Mac's rows do this by themselves.
    func testWhatsInViewStaysWhereItIsWhenRowsAboveItComeAndGo() async throws {
        let answers = Answers()
        for row in ["films", "shows"] { answers[row] = Answers.list(row) }
        try await open(answers)
        let scroll = try await scroller(650), height = scroll.contentSize.height
        scroll.contentOffset.y = 250
        let below = height - 250
        // Both come, one goes, one takes the place of the other, and the last one goes.
        for (watching, next) in [(["started"], ["episode"]), ([], ["episode"]), (["started"], []), ([], [])] {
            answers["watching"] = Answers.list(watching)
            answers["next"] = Answers.list(next)
            model.libraryChanged()
            let isNew = await eventually(within: 30) { self.home?.resume.map(\.id) == watching && self.home?.next.map(\.id) == next }
            XCTAssertTrue(isNew, words(home))
            let isSteady = await eventually(within: 10) { abs(scroll.contentSize.height - scroll.contentOffset.y - below) < 1 && (scroll.contentOffset.y > 251) != (watching + next).isEmpty }
            XCTAssertTrue(isSteady, "\(words(home)): at \(scroll.contentOffset.y) of \(scroll.contentSize.height), \(below) below")
        }
    }

    /// The other rows glide to their new places, so the page mustn't jump to make up for it.
    func testThePageStaysWhereItIsWhenATitleIsTakenOutAndPutBack() async throws {
        let answers = Answers(), film = Self.titles(["started"])[0]
        for (row, id) in [("watching", "started"), ("films", "film"), ("shows", "show")] { answers[row] = Answers.list(id) }
        try await open(answers)
        let scroll = try await scroller(900), height = scroll.contentSize.height
        scroll.contentOffset.y = 100
        try await Task.sleep(for: .milliseconds(100))
        model.withdraw(film, from: .watching)
        let undo = try XCTUnwrap(model.notice?.answers.first)
        let isGone = await eventually(within: 10) { scroll.contentSize.height < height - 100 }
        XCTAssertTrue(isGone, "\(scroll.contentSize.height) of \(height)")
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(scroll.contentOffset.y, 100, accuracy: 1)
        scroll.contentOffset.y = 100
        try await Task.sleep(for: .milliseconds(100))
        undo.run()
        let isBack = await eventually(within: 10) { abs(scroll.contentSize.height - height) < 1 }
        XCTAssertTrue(isBack, "\(scroll.contentSize.height) of \(height)")
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(scroll.contentOffset.y, 100, accuracy: 1)
        // Rows that a load brings are held again.
        let isOver = await eventually(within: 10) { self.model.glides == 0 }
        XCTAssertTrue(isOver)
    }
    #endif
}
