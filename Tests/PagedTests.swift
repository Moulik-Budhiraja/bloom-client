import SwiftUI
import XCTest
@testable import Bloom

/// A long list that's fetched a page at a time, as it's looked at.
@MainActor final class PagedTests: XCTestCase {
    /// Has a list of films, and holds every answer until the test lets it go.
    @MainActor private final class Library {
        let count: Int
        /// The pages in the order they were asked for, and the ones nobody waits for any more.
        private(set) var asked: [Int] = [], givenUp: [Int] = []
        private var waiting: [(page: Int, answer: CheckedContinuation<Bool, any Error>)] = []
        /// Nobody can reach it.
        var isAway = false
        var isOpen = false { didSet { if isOpen { for page in pending { answer(page) } } } }
        init(_ count: Int) { self.count = count }

        var pending: [Int] { waiting.map(\.page) }
        /// A page that isn't in comes as an error.
        func answer(_ page: Int, isIn: Bool = true) {
            guard let index = waiting.firstIndex(where: { $0.page == page }) else { return XCTFail("nobody waits for page \(page), only for \(pending)") }
            waiting.remove(at: index).answer.resume(returning: isIn)
        }

        func fetch(_ start: Int, _ limit: Int) async throws -> ItemsResult {
            let page = start / limit
            asked.append(page)
            if isAway { throw JellyfinError.unreachable }
            if !isOpen {
                let isIn = try await withTaskCancellationHandler {
                    try await withCheckedThrowingContinuation { waiting.append((page, $0)) }
                } onCancel: { Task { @MainActor in self.giveUp(page) } }
                guard isIn else { throw JellyfinError.unreachable }
            }
            return ItemsResult(items: (start ..< min(count, start + limit)).map { Item(id: "\($0)", name: "Film \($0)", type: "Movie") }, totalRecordCount: count)
        }

        private func giveUp(_ page: Int) {
            guard let index = waiting.firstIndex(where: { $0.page == page }) else { return }
            givenUp.append(page)
            waiting.remove(at: index).answer.resume(throwing: CancellationError())
        }
    }

    /// A page that's still known from another test would be shown without being asked for.
    override func setUp() async throws { PageStore.shared.clear() }

    /// The list with its first page in, and without the copy that this test left on the disk the last time.
    private func open(_ library: Library, _ key: String = #function) async -> PagedItems {
        await DiskCache.shared.write(0, key)
        let list = PagedItems()
        async let reset: Void = list.reset(key: key) { try await library.fetch($0, $1) }
        if !library.isOpen { _ = await eventually { library.pending == [0] }; library.answer(0) }
        await reset
        XCTAssertEqual(list.count, library.count)
        return list
    }

    /// Everything that can go on without an answer or a clock has gone on.
    private func turns() async { for _ in 0 ..< 20 { await Task.yield() } }
    /// Long enough for anything that would still be asked for by itself.
    private func rest() async throws { try await Task.sleep(for: .milliseconds(300)) }

    /// Every page a drag went over used to be asked for, and the one it stopped at came last.
    func testADragAsksForThePageItStopsAt() async throws {
        let library = Library(20000), list = await open(library)
        for place in stride(from: 0, through: 15020, by: 20) { list.look(at: place ..< place + 28) }
        _ = await eventually { library.asked.count > 1 }
        XCTAssertEqual(library.asked, [0, 150])
        // What's next comes after it, so that scrolling on doesn't catch up.
        library.answer(150)
        _ = await eventually { library.asked.count > 2 }
        XCTAssertNotNil(list.items[15020])
        XCTAssertEqual(library.asked, [0, 150, 151])
        library.answer(151)
        try await rest()
        XCTAssertEqual(library.asked.count, 3)
    }

    func testTurningBackAtTheStartOfAPage() async throws {
        let library = Library(5000), list = await open(library)
        list.look(at: 0 ..< 18)
        list.look(at: 3000 ..< 3018)
        // The page behind must not delay either of the first two requests.
        for page in [30, 31, 29] {
            _ = await eventually { library.pending == [page] }
            XCTAssertEqual(library.pending, [page])
            guard library.pending == [page] else { return }
            library.answer(page)
        }
        _ = await eventually { list.items[2999] != nil }
        try await rest()
        XCTAssertEqual(library.asked, [0, 30, 31, 29])
        let back = 2994 ..< 3012
        list.look(at: back)
        XCTAssertTrue(back.allSatisfy { list.items[$0] != nil })
        library.isOpen = true
    }

    func testTurningBackNearTheEndOfAPage() async throws {
        let library = Library(5000), list = await open(library)
        library.isOpen = true
        list.look(at: 4540 ..< 4558)
        list.look(at: 2980 ..< 2998)
        _ = await eventually { list.items[3000] != nil }
        try await rest()
        XCTAssertEqual(library.asked, [0, 29, 28, 30])
        let back = 2986 ..< 3004
        list.look(at: back)
        XCTAssertTrue(back.allSatisfy { list.items[$0] != nil })
    }

    func testTurningBackToOneTitleOnTheLastPage() async throws {
        let library = Library(5001), list = await open(library)
        library.isOpen = true
        // The last title was passed before its page had time to load.
        list.look(at: 4983 ..< 5001)
        list.look(at: 4982 ..< 5000)
        _ = await eventually { list.items[5000] != nil }
        try await rest()
        XCTAssertEqual(library.asked, [0, 49, 48, 50])
        list.look(at: 4983 ..< 5001)
        XCTAssertEqual(list.items[5000]?.id, "5000")
    }

    func testStoppingAcrossTwoPagesOnlyAddsThePageAhead() async throws {
        let library = Library(20000), list = await open(library)
        library.isOpen = true
        list.look(at: 14988 ..< 15012)
        _ = await eventually { list.items[15100] != nil }
        try await rest()
        XCTAssertTrue((14988 ..< 15012).allSatisfy { list.items[$0] != nil })
        XCTAssertEqual(library.asked.sorted(), [0, 149, 150, 151])
    }

    func testTurningBackDoesNotFetchOutsideTheList() async throws {
        let library = Library(5000), list = await open(library)
        library.isOpen = true
        list.look(at: 0 ..< 18)
        list.look(at: 1 ..< 19)
        _ = await eventually { list.items[100] != nil }
        try await rest()
        XCTAssertEqual(library.asked, [0, 1])
        list.look(at: 4982 ..< 5000)
        _ = await eventually { list.items[4999] != nil }
        list.look(at: 4981 ..< 4999)
        _ = await eventually { list.items[4800] != nil }
        try await rest()
        XCTAssertEqual(library.asked, [0, 1, 49, 48])
    }

    func testScrollingOnGetsTheNextPageBeforeItsInView() async throws {
        let library = Library(20000), list = await open(library)
        library.isOpen = true
        list.look(at: 0 ..< 28)
        try await rest()
        XCTAssertEqual(library.asked, [0], "nobody scrolls yet")
        list.look(at: 7 ..< 35)
        _ = await eventually { list.items[100] != nil }
        XCTAssertEqual(library.asked, [0, 1])
        // And back up again.
        list.look(at: 5040 ..< 5068)
        _ = await eventually { list.items[5100] != nil }
        XCTAssertEqual(library.asked, [0, 1, 50, 51])
        list.look(at: 5033 ..< 5061)
        _ = await eventually { list.items[4900] != nil }
        XCTAssertEqual(library.asked, [0, 1, 50, 51, 49])
    }

    /// A clicked letter knows where it leads, while the page is still scrolling there.
    func testALetterIsAskedForAtOnce() async {
        let library = Library(20000), list = await open(library)
        list.need(9000)
        list.look(at: 3000 ..< 3028)
        _ = await eventually { library.asked.count > 2 }
        XCTAssertEqual(library.asked, [0, 90, 30])
    }

    /// One that comes in during a drag says nothing about where the drag ends. While a letter's page is on its way what's passed waits
    /// longer, so the other list, which starts later, still gets there first.
    func testAPageThatComesInDoesntHurryWhatsPassed() async {
        let library = Library(20000), list = await open(library), other = await open(library, "another list")
        list.need(9000)
        list.look(at: 5030 ..< 5058)
        _ = await eventually { library.pending == [90, 50] }
        list.look(at: 7000 ..< 7028)
        other.look(at: 8000 ..< 8028)
        library.answer(50)
        _ = await eventually { list.items[5030] != nil }
        _ = await eventually { library.asked.count > 5 }
        XCTAssertEqual(library.asked, [0, 0, 90, 50, 80, 70])
    }

    /// What's passed on the way there waits until the scrolling is over, and never takes the place of the letter's page.
    func testWhatsPassedOnTheWayToALetterWaits() async {
        let library = Library(20000), list = await open(library), other = await open(library, "another list")
        list.need(9000)
        list.look(at: 3000 ..< 3028)
        other.look(at: 4000 ..< 4028)
        _ = await eventually { library.asked.count > 4 }
        XCTAssertEqual(library.asked, [0, 0, 90, 40, 30])
        for page in [35, 50, 65, 80] {
            list.look(at: page * 100 ..< page * 100 + 28)
            _ = await eventually { library.pending.contains(page) }
            XCTAssertTrue(library.pending.contains(page))
        }
        XCTAssertTrue(library.pending.contains(90))
        XCTAssertFalse(library.pending.contains(30))
    }

    /// A finger along the letters asks for each of them, and the one it stops at doesn't wait for the others.
    func testOnlyAFewAreOnTheirWay() async {
        let library = Library(20000), list = await open(library)
        for letter in 1 ... 26 { list.need(letter * 700); await turns() }
        _ = await eventually { library.pending == [168, 175, 182] }
        XCTAssertEqual(library.pending, [168, 175, 182])
        XCTAssertEqual(library.givenUp.count, 23)
        // One that was given up is asked for again once somebody is there.
        list.look(at: 700 ..< 728)
        _ = await eventually { library.pending == [175, 182, 7] }
        XCTAssertEqual(library.pending, [175, 182, 7])
        for letter in 30 ... 34 { list.need(letter * 500); await turns() }
        _ = await eventually { library.pending == [7, 165, 170] }
        XCTAssertEqual(library.pending, [7, 165, 170], "what's in view has to stay")
        library.answer(7)
        _ = await eventually { list.items[700] != nil }
        XCTAssertNotNil(list.items[700])
    }

    /// While someone looks at it, the page of the library asks for it again after a pause, and each pause is longer than the one before.
    func testAPageThatFailedIsAskedForAgainWhenItsLookedAt() async throws {
        let key = "failed in view", library = Library(20000), list = await open(library, key), reach = Reach()
        await load(list, library, reach, key)
        list.look(at: 5030 ..< 5058)
        for attempt in 1 ... 3 {
            _ = await eventually { library.pending == [50] }
            library.answer(50, isIn: false)
            _ = await eventually { reach.misses == attempt }
            XCTAssertEqual(reach.misses, attempt, "that's how long the pause is")
            try await rest()
            XCTAssertEqual(library.asked.filter { $0 == 50 }.count, attempt, "it didn't wait for the pause")
            // A song that ended has made every copy old by then, which is no reason to start again.
            PageStore.shared.expire()
            await load(list, library, reach, key)
        }
        _ = await eventually { library.pending == [50] }
        library.answer(50, isIn: false)
        _ = await eventually { reach.misses == 4 }
        // Whoever scrolls a row further doesn't wait.
        list.look(at: 5037 ..< 5065)
        _ = await eventually { library.pending == [50] }
        library.answer(50)
        _ = await eventually { list.items[5051] != nil }
        XCTAssertNotNil(list.items[5051])
        XCTAssertEqual(library.asked.filter { $0 == 0 }.count, 1, "the beginning was there all along")
    }

    func testAListOfTwoThousandComesInWholeAfterWhatsLookedAt() async throws {
        let library = Library(2000), list = await open(library), all = Task { await list.needRest() }
        _ = await eventually { library.pending == [1] }
        for place in stride(from: 0, through: 1540, by: 20) { list.look(at: place ..< place + 28) }
        _ = await eventually { library.pending == [1, 15] }
        library.answer(1)
        try await rest()
        XCTAssertEqual(library.pending, [15], "the rest went on before what's looked at was in")
        library.answer(15)
        _ = await eventually { library.pending == [16] }
        library.answer(16)
        _ = await eventually { library.pending == [2] }
        XCTAssertEqual(library.pending, [2])
        // Letters that were given up again belong to the rest too.
        for letter in 4 ... 12 { list.need(letter * 100); await turns() }
        library.isOpen = true
        await all.value
        XCTAssertEqual(list.items.count, 2000)
        XCTAssertEqual(list.loaded.map(\.id), (0 ..< 2000).map(String.init))
        XCTAssertEqual(library.asked.count - library.givenUp.count, 20, "a page was asked for twice")
    }

    /// These have no second page, or hardly one.
    func testShortListsComeInWhole() async {
        for count in [0, 40, 100, 101] {
            let library = Library(count), list = await open(library, "\(#function)\(count)")
            library.isOpen = true
            await list.needRest()
            XCTAssertEqual(list.items.count, count)
            XCTAssertEqual(library.asked, count > 100 ? [0, 1] : [0])
        }
    }

    /// After song 1,699 came song 2,900 when nothing in between had been looked at.
    func testAQueueEndsWhereTheNextTitleIsntIn() async {
        let library = Library(3000), list = await open(library)
        library.isOpen = true
        for page in [15, 16, 29] { list.need(page * 100) }
        _ = await eventually { list.items.count == 400 }
        for (place, places) in [(0, 0 ..< 100), (99, 0 ..< 100), (1500, 1500 ..< 1700), (1650, 1500 ..< 1700), (2999, 2900 ..< 3000)] {
            let run = list.run(around: place)
            XCTAssertEqual(run.items.map(\.id), places.map(String.init))
            XCTAssertEqual(run.index, place - places.lowerBound)
        }
        XCTAssertTrue(list.run(around: 2000).items.isEmpty)
    }

    /// Another order puts other films in the places that are looked at.
    func testAnotherOrderAsksForWhatsInViewAgain() async {
        let library = Library(20000), list = await open(library), other = Library(12000)
        await DiskCache.shared.write(0, "other")
        list.look(at: 5030 ..< 5058)
        _ = await eventually { library.pending == [50] }
        async let reset: Void = list.reset(key: "other") { try await other.fetch($0, $1) }
        _ = await eventually { other.pending == [0] && library.pending.isEmpty }
        XCTAssertEqual(library.givenUp, [50])
        other.answer(0)
        await reset
        _ = await eventually { other.pending == [50] }
        XCTAssertEqual(other.asked, [0, 50])
        other.answer(50)
        _ = await eventually { list.items[5030] != nil }
        XCTAssertNotNil(list.items[5030])
        // Back to the first one, which is still known.
        await list.reset(key: "testAnotherOrderAsksForWhatsInViewAgain()") { try await library.fetch($0, $1) }
        _ = await eventually { library.pending == [50] }
        XCTAssertEqual(library.asked, [0, 50, 50])
    }

    /// Opening a film and going back within a minute doesn't fetch the first page again. What's on its way still comes, and what didn't come is asked for again.
    func testComingBackAsksForWhatsStillMissing() async throws {
        let library = Library(20000), list = await open(library)
        func back() async { await list.reset(key: "testComingBackAsksForWhatsStillMissing()") { try await library.fetch($0, $1) } }
        list.look(at: 5030 ..< 5058)
        _ = await eventually { library.pending == [50] }
        await back()
        try await rest()
        XCTAssertEqual(library.asked, [0, 50])
        library.answer(50, isIn: false)
        try await rest()
        await back()
        _ = await eventually { library.pending == [50] }
        XCTAssertEqual(library.asked, [0, 50, 50])
        library.answer(50)
        _ = await eventually { list.items[5030] != nil }
        XCTAssertNotNil(list.items[5030])
    }

    /// The first page can take long, and what's missing in view has nothing to do with it.
    func testWhatsMissingInViewDoesntWaitForTheFirstPage() async {
        let library = Library(20000), list = await open(library)
        list.look(at: 5030 ..< 5058)
        _ = await eventually { library.pending == [50] }
        library.answer(50, isIn: false)
        await turns()
        PageStore.shared.expire()
        async let reset: Void = list.reset(key: #function) { try await library.fetch($0, $1) }
        _ = await eventually { library.pending.count == 2 }
        XCTAssertEqual(library.pending.sorted(), [0, 50])
        library.isOpen = true
        await reset
        _ = await eventually { list.items[5030] != nil }
        XCTAssertNotNil(list.items[5030])
        XCTAssertEqual(library.asked.filter { $0 == 50 }.count, 2)
    }

    /// After a change in a long list, what's in view is fetched again and nothing else, and what's missing further on still comes ahead of time.
    func testOnlyWhatsMissingComesAheadOnceTheListIsFetchedAgain() async throws {
        let library = Library(20000), list = await open(library)
        library.isOpen = true
        list.look(at: 5030 ..< 5058)
        _ = await eventually { list.items[5100] != nil }
        PageStore.shared.expire()
        await list.reset(key: #function) { try await library.fetch($0, $1) }
        list.look(at: 5037 ..< 5065)
        try await rest()
        XCTAssertEqual(library.asked, [0, 50, 51, 0, 50])
        XCTAssertNotNil(list.items[5100], "it went away")
        list.look(at: 5110 ..< 5138)
        _ = await eventually { list.items[5200] != nil }
        XCTAssertEqual(library.asked, [0, 50, 51, 0, 50, 51, 52])
    }

    // MARK: When the server couldn't be reached

    /// What the page of a library does when it loads, and when it asks again.
    private func load(_ list: PagedItems, _ library: Library, _ reach: Reach, _ key: String) async {
        await reach.follow {
            await list.reset(key: key) { try await library.fetch($0, $1) }
            await list.needRest()
        }
    }

    /// The beginning and what's in view are asked for at once, and only one of them may hang.
    func testWhatsOnItsWayStaysWhenThePageAsksAgain() async throws {
        let key = "on its way", library = Library(20000), list = await open(library, key), reach = Reach()
        list.look(at: 5030 ..< 5058)
        _ = await eventually { library.pending == [50] }
        PageStore.shared.expire()
        async let first: Void = load(list, library, reach, key)
        _ = await eventually { library.givenUp == [50] && library.pending.sorted() == [0, 50] }
        library.answer(0, isIn: false)
        await first
        XCTAssertNotNil(list.failure)
        XCTAssertEqual(reach.misses, 1)
        async let second: Void = load(list, library, reach, key)
        _ = await eventually { library.pending == [50, 0] }
        XCTAssertEqual(library.pending, [50, 0])
        library.answer(50)
        _ = await eventually { list.items[5030] != nil }
        XCTAssertNotNil(list.items[5030])
        library.answer(0)
        await second
        XCTAssertNil(list.failure)
        XCTAssertEqual(reach.misses, 0)
        try await rest()
        XCTAssertEqual(library.asked.filter { $0 == 50 }.count, 2)
        XCTAssertEqual(library.givenUp, [50], "only the change itself starts again")
    }

    func testOnlyAFewAreOnTheirWayOnceTheServerIsBack() async throws {
        let key = "server is back", library = Library(2000), list = await open(library, key), reach = Reach()
        library.isAway = true
        list.look(at: 80 ..< 330)
        _ = await eventually { library.asked.count == 4 }
        await load(list, library, reach, key)
        XCTAssertEqual(reach.misses, 1)
        XCTAssertEqual(library.asked, [0, 1, 2, 3, 1, 2, 3, 1], "there's no use in asking for the others")
        library.isAway = false
        let all = Task { await load(list, library, reach, key) }
        _ = await eventually { library.pending == [1, 2, 3] }
        library.answer(1)
        try await rest()
        XCTAssertEqual(library.pending, [2, 3], "the others went on before what's looked at was in")
        library.isOpen = true
        await all.value
        XCTAssertEqual(list.items.count, 2000)
        XCTAssertEqual(reach.misses, 0)
    }

    // MARK: What the page says is in view

    /// Reads from a list, as a library does.
    private struct Page: View {
        let list: PagedItems, place: GridPlace, model: AppModel, told: (Range<Int>) -> Void
        var body: some View {
            let items = list.items
            GridPage(width: 180, shape: .poster, count: list.count ?? 0, goTo: place, looked: { told($0); list.look(at: $0) }) { Text("Films") } cell: { index in items[index].map { Card(item: $0) } }
                .environment(model).environment(\.metrics, Metrics(width: 1000, height: 800))
        }
    }

    /// The grid goes through every place it made whenever a page comes in. On the way down that's hundreds of pages that nobody looks at.
    func testOnlyWhatsOnTheScreenIsInView() async throws {
        let library = Library(20000), list = await open(library), place = GridPlace(), model = AppModel(defaults: UserDefaults(suiteName: "tests.paged")!)
        model.requests.port = 9
        library.isOpen = true
        var told: [Range<Int>] = []
        let page = Page(list: list, place: place, model: model) { told.append($0) }
        #if os(macOS)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 800), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: page)
        window.contentView?.layoutSubtreeIfNeeded()
        defer { window.contentView = nil; window.close() }
        #else
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first), window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: page)
        window.isHidden = false
        defer { window.isHidden = true; window.rootViewController = nil }
        #endif
        _ = await eventually { told.last?.lowerBound == 0 }
        XCTAssertLessThan(told.last?.count ?? 0, 100)
        place.go(to: 15050)
        _ = await eventually { told.last?.contains(15050) == true && list.items[15050] != nil }
        let there = try XCTUnwrap(told.last)
        XCTAssertTrue(there.contains(15050), "\(there)")
        XCTAssertLessThan(there.count, 100)
        // A place that was passed and has no title yet has to be in view again when somebody comes back to it.
        place.go(to: 15450)
        _ = await eventually { told.last?.contains(15450) == true && list.items[15450] != nil }
        place.go(to: 15250)
        _ = await eventually { told.last?.contains(15250) == true && list.items[15250] != nil }
        XCTAssertNotNil(list.items[15250])
        XCTAssertLessThan(library.asked.count, 20)
    }
}
