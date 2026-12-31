import SwiftUI
import XCTest
@testable import Bloom

/// A library that's fetched again while someone looks at it.
@MainActor final class LibraryTests: XCTestCase {
    /// Has films in an order of its own, and can hold its answers until the test lets them go.
    @MainActor private final class Shelf {
        var films: [Item]
        var holds = false
        /// Pages that don't come, and pages that come without a title.
        var failing = Set<Int>(), empty = Set<Int>()
        private(set) var asked: [Int] = []
        /// Titles that were asked for by their IDs.
        private(set) var again: [Set<String>] = []
        private var waiting: [(page: Int, go: CheckedContinuation<Void, Never>)] = []

        init(_ count: Int) { films = (0 ..< count).map { Shelf.film("\($0)") } }
        static func film(_ id: String) -> Item { Item(id: id, name: "Film \(id)", type: "Movie") }

        var held: [Int] { waiting.map(\.page) }
        /// An answer is what the server had when it was asked.
        func fetch(_ start: Int, _ limit: Int) async throws -> ItemsResult {
            let page = start / limit, answer = ItemsResult(items: empty.contains(page) ? [] : Array(films.dropFirst(start).prefix(limit)), totalRecordCount: films.count), fails = failing.contains(page)
            asked.append(page)
            if holds { await withCheckedContinuation { waiting.append((page, $0)) } }
            if fails { throw JellyfinError.unreachable }
            return answer
        }

        func fetch(_ ids: [String]) async throws -> [Item] {
            again.append(Set(ids))
            return films.filter { ids.contains($0.id) }
        }

        func letGo(_ page: Int) async {
            let isAsked = await eventually { self.held.contains(page) }
            guard isAsked else { return XCTFail("page \(page) wasn't asked for, only \(asked)") }
            waiting.remove(at: waiting.firstIndex { $0.page == page }!).go.resume()
        }
        func letGoOfLast() { waiting.removeLast().go.resume() }
        func forget() { asked = [] }
    }

    private func reset(_ list: PagedItems, _ shelf: Shelf, _ key: String, root: String = "", isShuffled: Bool = false) async {
        await list.reset(key: key, root: root, again: isShuffled ? { try await shelf.fetch($0) } : nil) { try await shelf.fetch($0, $1) }
    }

    /// A list without the copy that this test left on the disk the last time.
    @discardableResult private func new(_ key: String) async -> PagedItems {
        await DiskCache.shared.write(0, key)
        return PagedItems()
    }
    private func onDisk(_ key: String) -> ItemsResult? { DiskCache.shared.readNow(key) }

    /// The whole list with these places in view, and nothing asked for since.
    private func open(_ shelf: Shelf, _ key: String, at places: Range<Int>) async -> PagedItems {
        let list = await new(key)
        await reset(list, shelf, key)
        await list.needRest()
        XCTAssertEqual(list.items.count, shelf.films.count)
        list.look(at: places)
        shelf.forget()
        return list
    }

    private func ids(_ list: PagedItems) -> [String?] { (0 ..< (list.count ?? 0)).map { list.items[$0]?.id } }
    private func isRight(_ list: PagedItems, _ places: Range<Int>, _ shelf: Shelf) -> Bool { list.count == shelf.films.count && places.allSatisfy { list.items[$0]?.id == shelf.films[$0].id } }
    private func assert(_ list: PagedItems, _ places: Range<Int>? = nil, has shelf: Shelf, _ message: String = "", line: UInt = #line) {
        let there = ids(list), places = places ?? 0 ..< shelf.films.count
        XCTAssertEqual(there.count, shelf.films.count, message, line: line)
        guard there.count == shelf.films.count else { return }
        XCTAssertEqual(Array(there[places]), shelf.films[places].map(\.id), message, line: line)
    }

    /// Marking a film as watched used to leave the first hundred titles and empty places for all the others.
    func testNothingGoesAwayWhileTheListIsFetchedAgain() async {
        let shelf = Shelf(350), list = await open(shelf, #function, at: 210 ..< 240)
        shelf.films[220].userData = UserData(played: true)
        shelf.holds = true
        PageStore.shared.expire()
        async let again: Void = reset(list, shelf, #function)
        await shelf.letGo(0)
        _ = await eventually { shelf.held == [2] }
        assert(list, has: shelf, "while the page in view is on its way")
        await shelf.letGo(2)
        await again
        assert(list, has: shelf)
        XCTAssertEqual(list.items[220]?.userData?.played, true)
        XCTAssertEqual(shelf.asked, [0, 2])
        XCTAssertEqual(list.moves, 0)
    }

    func testATitleThatLeavesGoesAtOnceAndTheRestMovesUp() async {
        let shelf = Shelf(1000), list = await open(shelf, #function, at: 410 ..< 440)
        shelf.films.remove(at: 420)
        PageStore.shared.expire()
        await reset(list, shelf, #function)
        assert(list, has: shelf)
        XCTAssertEqual(shelf.asked, [0, 4])
        XCTAssertEqual(list.moves, 1)
        // The place at the end of what's there belongs to a title of a page that isn't.
        shelf.films.insert(Shelf.film("new"), at: 415)
        PageStore.shared.expire()
        await reset(list, shelf, #function)
        assert(list, has: shelf)
        XCTAssertEqual(list.moves, 2)
    }

    /// The film played last is the first when they're in that order, and everything up to where it was is one further.
    func testAFilmThatMovesToTheFrontMovesWhatItPassed() async {
        let shelf = Shelf(1000), list = await open(shelf, #function, at: 510 ..< 540)
        shelf.films.insert(shelf.films.remove(at: 520), at: 0)
        PageStore.shared.expire()
        await reset(list, shelf, #function)
        assert(list, has: shelf)
        XCTAssertEqual(shelf.asked, [0, 5])
    }

    /// As many titles as before, and the first and the last page are the same, so only looking there shows it.
    /// The last title of a page can come from anywhere, which says nothing about those behind it.
    func testATitleThatMovesToTheEndOfAPageLeavesTheRest() async {
        for place in [3, 520] {
            let shelf = Shelf(600), list = await open(shelf, "\(#function)\(place)", at: 0 ..< 30)
            shelf.films.insert(shelf.films.remove(at: place), at: 99)
            PageStore.shared.expire()
            await reset(list, shelf, "\(#function)\(place)")
            assert(list, 0 ..< 100, has: shelf)
            let right = Dictionary(uniqueKeysWithValues: shelf.films.enumerated().map { ($1.id, $0) })
            XCTAssertTrue(list.items.allSatisfy { abs(right[$1.id]! - $0) <= 1 }, "titles are far from where they belong")
            XCTAssertGreaterThanOrEqual(list.items.count, 599)
            await list.needRest()
            XCTAssertEqual(list.items.count, 600)
        }
    }

    func testAPageFurtherOffIsFetchedOnceItComesIntoView() async {
        let shelf = Shelf(1000), list = await open(shelf, #function, at: 900 ..< 930)
        shelf.films.remove(at: 650)
        shelf.films.insert(Shelf.film("new"), at: 250)
        PageStore.shared.expire()
        await reset(list, shelf, #function)
        XCTAssertEqual(shelf.asked, [0, 9])
        shelf.holds = true
        list.look(at: 270 ..< 310)
        _ = await eventually { Set(shelf.held) == [2, 3] }
        XCTAssertFalse(ids(list).contains(nil), "titles went away while theirs were on the way")
        shelf.holds = false
        await shelf.letGo(2)
        await shelf.letGo(3)
        let isIn = await eventually { self.isRight(list, 200 ..< 400, shelf) }
        XCTAssertTrue(isIn)
        XCTAssertGreaterThan(list.moves, 0)
        // They're up to date now, and so is what's in between.
        let asked = shelf.asked.count
        for places in [280 ..< 320, 210 ..< 240, 390 ..< 399, 0 ..< 20, 300 ..< 330] { list.look(at: places) }
        try? await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(shelf.asked.count, asked, "asked for \(shelf.asked)")
        // Page by page, everything is as the server has it.
        for page in 0 ..< 10 {
            list.look(at: page * 100 + 10 ..< page * 100 + 40)
            _ = await eventually { self.isRight(list, page * 100 ..< page * 100 + 100, shelf) }
        }
        assert(list, has: shelf)
    }

    func testAPageThatsOnlyPassedIsntAskedFor() async {
        let shelf = Shelf(1000), list = await open(shelf, #function, at: 0 ..< 30)
        PageStore.shared.expire()
        await reset(list, shelf, #function)
        XCTAssertEqual(shelf.asked, [0])
        for page in 1 ..< 10 { list.look(at: page * 100 ..< page * 100 + 30) }
        _ = await eventually { shelf.asked.count > 1 }
        try? await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(shelf.asked, [0, 9])
    }

    /// The app's own change and the server's word about it come close together.
    func testAnAnswerThatComesTooLateIsntUsed() async {
        let shelf = Shelf(300), list = await open(shelf, #function, at: 110 ..< 140)
        shelf.holds = true
        PageStore.shared.expire()
        async let first: Void = reset(list, shelf, #function)
        _ = await eventually { shelf.held == [0] }
        shelf.films.remove(at: 120)
        PageStore.shared.expire()
        async let second: Void = reset(list, shelf, #function)
        _ = await eventually { shelf.held == [0, 0] }
        shelf.holds = false
        // The one asked for last is in first.
        shelf.letGoOfLast()
        await second
        assert(list, has: shelf)
        await shelf.letGo(0)
        await first
        assert(list, has: shelf)
        XCTAssertEqual((PageStore.shared.value(#function) as ItemsResult?)?.totalRecordCount, 299)
    }

    func testAChangeOfOrderWhileAPageIsOnItsWay() async {
        let shelf = Shelf(300), turned = Shelf(300), list = await open(shelf, #function, at: 110 ..< 140)
        turned.films.reverse()
        await new(#function + "turned")
        shelf.holds = true
        PageStore.shared.expire()
        async let again: Void = reset(list, shelf, #function)
        await shelf.letGo(0)
        _ = await eventually { shelf.held == [1] }
        await reset(list, turned, #function + "turned")
        await shelf.letGo(1)
        await again
        XCTAssertEqual(list.items[0]?.id, "299")
        list.need(110)
        list.need(210)
        _ = await eventually { list.items.count == 300 }
        assert(list, has: turned)
        // And back again, where the last copy shows at once.
        shelf.holds = false
        await reset(list, shelf, #function)
        XCTAssertEqual(list.items[0]?.id, "0")
        XCTAssertNil(list.items[110], "a title of the other order is still there")
    }

    /// What's on the screen must not be taken for the other order's when the server is back.
    func testAnOrderThatDoesntComeLeavesTheOneBefore() async {
        let shelf = Shelf(300), turned = Shelf(300), list = await open(shelf, #function, at: 110 ..< 140)
        turned.films.reverse()
        turned.failing = [0]
        await new(#function + "turned")
        await reset(list, turned, #function + "turned")
        assert(list, has: shelf)
        XCTAssertNotNil(list.failure)
        XCTAssertEqual(list.key, #function)
        // Nothing is wrong any more once that's the one that's wanted.
        await reset(list, shelf, #function)
        XCTAssertNil(list.failure)
        turned.failing = []
        await reset(list, turned, #function + "turned")
        XCTAssertEqual(list.items[0]?.id, "299")
        XCTAssertNil(list.items[110])
        list.need(110)
        list.need(210)
        _ = await eventually { list.items.count == 300 }
        assert(list, has: turned)
    }

    /// What went wrong with one list says nothing about another.
    func testAFailureStaysWithItsList() async {
        let shelf = Shelf(300), turned = Shelf(300), other = #function + "turned", list = await open(shelf, #function, at: 110 ..< 140)
        await new(other)
        shelf.failing = [0, 1]
        PageStore.shared.expire()
        await reset(list, shelf, #function)
        XCTAssertNotNil(list.failure(of: #function))
        XCTAssertNil(list.failure(of: other))
        // Another order doesn't come, and then a page of the list that's still there does.
        shelf.films[120].userData = UserData(played: true)
        shelf.failing = []
        turned.failing = [0]
        await reset(list, turned, other)
        let isRenewed = await eventually { list.items[120]?.userData?.played == true }
        XCTAssertTrue(isRenewed)
        XCTAssertNotNil(list.failure(of: other))
        XCTAssertNil(list.failure(of: #function))
        await reset(list, shelf, #function)
        XCTAssertNil(list.failure)
    }

    func testWhatDoesntComeStaysAndIsAskedForAgain() async {
        let shelf = Shelf(500), list = await open(shelf, #function, at: 210 ..< 240)
        shelf.films.remove(at: 220)
        // Nothing comes at all.
        shelf.failing = [0, 1, 2, 3, 4]
        PageStore.shared.expire()
        await reset(list, shelf, #function)
        XCTAssertEqual(list.items.count, 500)
        XCTAssertEqual(list.items[220]?.id, "220")
        _ = await eventually { shelf.asked.count == 2 }
        // The first page comes, and the one in view doesn't.
        shelf.failing = [2]
        await reset(list, shelf, #function)
        XCTAssertEqual(list.count, 499)
        XCTAssertFalse(ids(list).contains(nil))
        shelf.failing = []
        list.look(at: 0 ..< 30)
        list.look(at: 210 ..< 240)
        _ = await eventually { list.items[220]?.id == "221" }
        assert(list, 0 ..< 498, has: shelf)
        // The last one had no place while there seemed to be one more before it.
        list.look(at: 470 ..< 499)
        _ = await eventually { self.isRight(list, 0 ..< 499, shelf) }
        assert(list, has: shelf)
    }

    /// A server that's starting again can say that there's something and send nothing.
    func testAPageWithoutTitlesDoesntTakeAnyAway() async {
        let shelf = Shelf(300), list = await open(shelf, #function, at: 110 ..< 140)
        shelf.empty = [0, 1]
        PageStore.shared.expire()
        await reset(list, shelf, #function)
        assert(list, has: shelf)
        shelf.empty = []
        shelf.films = []
        PageStore.shared.expire()
        await reset(list, shelf, #function)
        XCTAssertEqual(list.count, 0)
        XCTAssertTrue(list.items.isEmpty)
    }

    /// Another order each time it's asked for would swap everything on the screen for a film that was marked.
    func testAShuffledListKeepsItsTitles() async {
        let shelf = Shelf(300), list = await open(shelf, #function, at: 110 ..< 140), before = ids(list)
        for place in shelf.films.indices { shelf.films[place].userData = UserData(played: true) }
        shelf.films.shuffle()
        shelf.holds = true
        PageStore.shared.expire()
        async let again: Void = reset(list, shelf, #function, isShuffled: true)
        _ = await eventually { shelf.held == [0] }
        list.look(at: 190 ..< 220)
        await shelf.letGo(0)
        await again
        _ = await eventually { shelf.again.count == 2 && (100 ..< 300).allSatisfy { list.items[$0]?.userData?.played == true } }
        XCTAssertEqual(ids(list), before)
        XCTAssertEqual(shelf.asked, [0])
        XCTAssertEqual((PageStore.shared.value(#function) as ItemsResult?)?.items.map(\.id), shelf.films.prefix(100).map(\.id))
        // What's in view is asked for by the titles that are there, and the rest once it comes into view.
        func page(_ number: Int) -> Set<String> { Set(before[number * 100 ..< number * 100 + 100].compactMap { $0 }) }
        XCTAssertEqual(Set(shelf.again), [page(1), page(2)])
        XCTAssertTrue((100 ..< 300).allSatisfy { list.items[$0]?.userData?.played == true })
        list.look(at: 0 ..< 30)
        _ = await eventually { shelf.again.count == 3 && list.items[0]?.userData?.played == true }
        XCTAssertEqual(shelf.again.last, page(0))
        XCTAssertTrue((0 ..< 100).allSatisfy { list.items[$0]?.userData?.played == true })
        XCTAssertEqual(ids(list), before)
    }

    /// The copy from before is for the next time the page opens. Someone who asks for a random order again wants another one.
    func testAskingForRandomOrderAgainBringsAnother() async {
        let shelf = Shelf(300), other = #function + "other", list = await new(#function)
        await new(other)
        await reset(list, shelf, #function, isShuffled: true)
        await reset(list, shelf, other, isShuffled: true)
        shelf.films.reverse()
        shelf.holds = true
        async let again: Void = reset(list, shelf, #function, isShuffled: true)
        _ = await eventually { shelf.held == [0] }
        XCTAssertEqual(list.items[0]?.id, "0")
        await shelf.letGo(0)
        await again
        assert(list, 0 ..< 100, has: shelf)
        let next = PagedItems()
        async let opened: Void = reset(next, shelf, #function, isShuffled: true)
        _ = await eventually { next.count != nil }
        assert(next, 0 ..< 100, has: shelf)
        shelf.holds = false
        await opened
    }

    /// Going to the artists of a library and back to its albums isn't asking for another order.
    func testAShuffledListIsThereAgainAfterAnotherTab() async {
        let albums = Shelf(300), artists = Shelf(50), one = #function + "albums/", other = #function + "artists/", list = await new(one)
        await new(other)
        artists.films.reverse()
        await reset(list, albums, one, root: one, isShuffled: true)
        let before = ids(list)
        await reset(list, artists, other, root: other, isShuffled: true)
        XCTAssertEqual(list.items[0]?.id, "49")
        // Nothing comes this time.
        albums.films.reverse()
        albums.failing = [0]
        PageStore.shared.expire()
        await reset(list, albums, one, root: one, isShuffled: true)
        XCTAssertEqual(list.key, one)
        XCTAssertEqual(ids(list), before)
        // Another order of the same titles doesn't show the one from before.
        await reset(list, artists, one + "turned", root: one, isShuffled: true)
        artists.failing = [0]
        PageStore.shared.expire()
        await reset(list, artists, one, root: one, isShuffled: true)
        XCTAssertEqual(list.key, one + "turned")
    }

    func testAShuffledListStartsAgainWhenATitleIsGone() async {
        let shelf = Shelf(300), list = await open(shelf, #function, at: 110 ..< 140), before = ids(list)
        shelf.films.remove(at: 120)
        shelf.films.shuffle()
        // Nothing comes at first.
        shelf.failing = [0]
        PageStore.shared.expire()
        await reset(list, shelf, #function, isShuffled: true)
        list.look(at: 190 ..< 220)
        try? await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(ids(list), before)
        shelf.failing = []
        shelf.holds = true
        async let again: Void = reset(list, shelf, #function, isShuffled: true)
        _ = await eventually { shelf.held == [0] }
        list.look(at: 110 ..< 140)
        XCTAssertEqual(ids(list), before)
        XCTAssertEqual(shelf.asked, [0, 0])
        shelf.holds = false
        await shelf.letGo(0)
        await again
        _ = await eventually { list.items.count == 200 }
        assert(list, 0 ..< 200, has: shelf)
        XCTAssertEqual(list.items.count, 200)
    }

    /// Genres come all at once, whatever is asked for.
    func testAListThatComesWholeIsAskedForOnce() async {
        let shelf = Shelf(300), list = await new(#function)
        func reset() async { await list.reset(key: #function) { _, _ in try await shelf.fetch(0, 1000) } }
        await reset()
        list.look(at: 210 ..< 240)
        shelf.films.remove(at: 5)
        shelf.forget()
        PageStore.shared.expire()
        await reset()
        assert(list, has: shelf)
        list.look(at: 110 ..< 140)
        try? await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(shelf.asked, [0])
        // The first page doesn't come, so it's for one further down that all of them are asked for.
        shelf.films[150].userData = UserData(played: true)
        shelf.films.removeLast()
        shelf.failing = [0]
        PageStore.shared.expire()
        await reset()
        XCTAssertNotNil(list.failure)
        shelf.failing = []
        list.look(at: 210 ..< 240)
        _ = await eventually { list.items[150]?.userData?.played == true }
        XCTAssertEqual(list.items[150]?.userData?.played, true)
        XCTAssertNil(list.failure)
        assert(list, has: shelf)
        // It can be much shorter by then, down to less than a page.
        for count in [150, 90] {
            shelf.films.removeLast(shelf.films.count - count)
            shelf.failing = [0]
            PageStore.shared.expire()
            list.look(at: 110 ..< 140)
            await reset()
            shelf.failing = []
            shelf.forget()
            _ = await eventually { list.count == count }
            try? await Task.sleep(for: .milliseconds(300))
            assert(list, has: shelf)
            XCTAssertEqual(shelf.asked, [0])
        }
    }

    /// A server can have a title on two pages. The one that came in last used to take it away from the other, which left an empty place.
    func testATitleOnTwoPagesStaysOnBoth() async {
        let shelf = Shelf(300), list = await open(shelf, #function, at: 0 ..< 30)
        shelf.films[210] = shelf.films[190]
        PageStore.shared.expire()
        await reset(list, shelf, #function)
        list.look(at: 180 ..< 220)
        _ = await eventually { self.isRight(list, 100 ..< 300, shelf) }
        try? await Task.sleep(for: .milliseconds(300))
        assert(list, has: shelf)
        XCTAssertEqual(shelf.asked, [0, 1, 2])
    }

    /// The last page has room for more, so one that's there already can lack its end when the list turns out to be longer.
    func testTheEndOfALongerListIsAskedFor() async {
        for place in [350, 220] {
            let key = "\(#function)\(place)", shelf = Shelf(350), list = await open(shelf, key, at: 310 ..< 340)
            PageStore.shared.expire()
            await reset(list, shelf, key)
            XCTAssertEqual(shelf.asked, [0, 3])
            shelf.films.insert(Shelf.film("new"), at: place)
            list.look(at: 210 ..< 240)
            _ = await eventually { list.count == 351 }
            list.look(at: 321 ..< 351)
            _ = await eventually { shelf.asked.count == 4 && self.isRight(list, 0 ..< 351, shelf) }
            assert(list, has: shelf)
            XCTAssertEqual(shelf.asked, [0, 3, 2, 3])
        }
    }

    /// A page can come from a moment when there were more titles.
    func testNothingComesInBehindTheEndOfAShorterList() async {
        let shelf = Shelf(2201), list = await new(#function)
        await reset(list, shelf, #function)
        list.need(500)
        _ = await eventually { list.items[500] != nil }
        PageStore.shared.expire()
        await reset(list, shelf, #function)
        shelf.holds = true
        list.need(2200)
        _ = await eventually { shelf.held == [22] }
        shelf.films.remove(at: 520)
        list.look(at: 510 ..< 540)
        await shelf.letGo(5)
        _ = await eventually { list.count == 2200 }
        XCTAssertEqual(list.count, 2200)
        await shelf.letGo(22)
        try? await Task.sleep(for: .milliseconds(200))
        XCTAssertNil(list.items[2200])
        // The one after what's in view.
        await shelf.letGo(6)
    }

    /// A title that moved to the second page doesn't mean that page is there. In a list this long only scrolling brings it.
    func testAPageWithOnlyATitleThatMovedThereComesAhead() async {
        let shelf = Shelf(2500), list = await new(#function)
        await reset(list, shelf, #function)
        shelf.films.insert(Shelf.film("new"), at: 5)
        PageStore.shared.expire()
        await reset(list, shelf, #function)
        XCTAssertEqual(list.items.count, 101)
        list.look(at: 0 ..< 30)
        list.look(at: 7 ..< 37)
        _ = await eventually { list.items.count == 200 }
        assert(list, 0 ..< 200, has: shelf)
    }

    /// Songs go on to the next one, so a list of them has to be right to its end.
    func testAListOfSongsIsRightToItsEnd() async {
        let shelf = Shelf(500)
        for place in shelf.films.indices { shelf.films[place].type = "Audio" }
        let list = await open(shelf, #function, at: 0 ..< 30)
        shelf.films.insert(shelf.films.remove(at: 420), at: 250)
        PageStore.shared.expire()
        await reset(list, shelf, #function)
        await list.needRest()
        assert(list, has: shelf)
        XCTAssertEqual(shelf.asked, [0, 1, 2, 3, 4])
    }

    /// Back to the order before while the other one is still on its way.
    func testGoingBackBeforeTheOtherOrderIsIn() async {
        let shelf = Shelf(300), turned = Shelf(300), other = #function + "turned", list = await new(#function)
        await new(other)
        turned.films.reverse()
        turned.holds = true
        await reset(list, shelf, #function)
        // A page is on its way as well.
        shelf.holds = true
        list.need(110)
        _ = await eventually { shelf.held == [1] }
        let change = Task { await reset(list, turned, other) }
        _ = await eventually { turned.held == [0] }
        change.cancel()
        await reset(list, shelf, #function)
        await turned.letGo(0)
        await change.value
        shelf.holds = false
        await shelf.letGo(1)
        shelf.forget()
        list.look(at: 80 ..< 110)
        list.need(210)
        _ = await eventually { list.items.count == 300 }
        assert(list, has: shelf)
        try? await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(shelf.asked.sorted(), [1, 2], "what was up to date was asked for again")
    }

    /// Anything can happen to a list, and looking at it always ends with what the server has.
    func testAnythingThatHappensEndsWithWhatTheServerHas() async { await anything() }
    /// Also when the server is away right after it happened, and the page asks again while someone goes on looking.
    func testADropoutEndsWithWhatTheServerHas() async { await anything(thenDropsOut: true) }

    private func anything(thenDropsOut: Bool = false, _ name: String = #function) async {
        var dice = Dice(state: 7)
        for round in 0 ..< 12 {
            let key = "\(name)\(round)", shelf = Shelf(Int.random(in: 150 ... 900, using: &dice))
            func somewhere() -> Range<Int> { let start = Int.random(in: 0 ..< max(1, shelf.films.count - 30), using: &dice); return start ..< start + 30 }
            let list = await open(shelf, key, at: somewhere())
            for step in 0 ..< 4 {
                for _ in 0 ..< Int.random(in: 1 ... 3, using: &dice) {
                    let place = Int.random(in: 0 ..< shelf.films.count, using: &dice)
                    switch Int.random(in: 0 ..< 3, using: &dice) {
                    case 0: shelf.films.remove(at: place)
                    case 1: shelf.films.insert(Shelf.film("\(round) \(step) \(place) \(shelf.films.count)"), at: place)
                    default: shelf.films.insert(shelf.films.remove(at: place), at: Int.random(in: 0 ..< shelf.films.count, using: &dice))
                    }
                }
                PageStore.shared.expire()
                if thenDropsOut {
                    let reach = Reach()
                    shelf.failing = Set(0 ... shelf.films.count / 100)
                    await reach.follow { await reset(list, shelf, key) }
                    XCTAssertEqual(reach.misses, 1)
                    list.look(at: somewhere())
                    if Bool.random(using: &dice) { try? await Task.sleep(for: .milliseconds(60)) }
                    shelf.failing = []
                    await reach.follow { await reset(list, shelf, key) }
                } else { await reset(list, shelf, key) }
                let places = somewhere()
                list.look(at: places)
                let end = min(places.upperBound, shelf.films.count), pages = places.lowerBound / 100 * 100 ..< min(shelf.films.count, (end - 1) / 100 * 100 + 100)
                let isRight = await eventually { self.isRight(list, pages, shelf) }
                if !isRight { return assert(list, pages, has: shelf, "round \(round), step \(step)") }
            }
        }
    }
    private struct Dice: RandomNumberGenerator { var state: UInt64; mutating func next() -> UInt64 { state = state &* 6364136223846793005 &+ 1442695040888963407; return state ^ (state >> 29) } }

    // MARK: The next time the app starts

    /// The first opening after a start used to wait for the network.
    func testTheFirstOpeningAfterAStartShowsTheLastCopy() async {
        let shelf = Shelf(300)
        _ = await open(shelf, #function, at: 0 ..< 30)
        let isKept = await eventually { self.onDisk(#function)?.items.count == 100 }
        XCTAssertTrue(isKept)
        PageStore.shared.clear()
        shelf.films.insert(Shelf.film("new"), at: 5)
        shelf.holds = true
        let list = PagedItems()
        async let opened: Void = reset(list, shelf, #function)
        _ = await eventually { shelf.held == [0] }
        XCTAssertEqual(list.count, 300)
        XCTAssertEqual((0 ..< 100).map { list.items[$0]?.id }, (0 ..< 100).map { "\($0)" })
        await shelf.letGo(0)
        await opened
        XCTAssertTrue(isRight(list, 0 ..< 101, shelf))
        // The second page begins with a title that moved there, and the rest of it comes all the same.
        shelf.holds = false
        await list.needRest()
        assert(list, has: shelf)
        let isNew = await eventually { self.onDisk(#function)?.totalRecordCount == 301 }
        XCTAssertTrue(isNew)
    }

    func testWithoutAConnectionTheLastCopyIsThereAndTheRestComesLater() async {
        let shelf = Shelf(177)
        _ = await open(shelf, #function, at: 0 ..< 30)
        _ = await eventually { self.onDisk(#function) != nil }
        PageStore.shared.clear()
        shelf.failing = [0, 1]
        let list = PagedItems()
        await reset(list, shelf, #function)
        list.look(at: 90 ..< 120)
        XCTAssertEqual(list.count, 177)
        XCTAssertEqual(list.items.count, 100)
        _ = await eventually { shelf.asked.contains(1) }
        // The server is back.
        shelf.failing = []
        PageStore.shared.expire()
        await reset(list, shelf, #function)
        _ = await eventually { list.items.count == 177 }
        assert(list, has: shelf)
    }

    func testAnEmptyCopyDoesntSayThatTheresNothing() async {
        let shelf = Shelf(0)
        await reset(new(#function), shelf, #function)
        let isKept = await eventually { self.onDisk(#function)?.items.isEmpty == true }
        XCTAssertTrue(isKept)
        PageStore.shared.clear()
        shelf.failing = [0]
        let list = PagedItems()
        await reset(list, shelf, #function)
        XCTAssertNil(list.count)
        XCTAssertNotNil(list.failure)
    }

    /// Another list is asked for while the disk is read for the one before.
    func testOnlyTheListAskedForLastIsShown() async {
        let shelf = Shelf(300), turned = Shelf(200), one = #function, other = #function + "other"
        turned.films.reverse()
        _ = await open(shelf, one, at: 0 ..< 30)
        _ = await open(turned, other, at: 0 ..< 30)
        _ = await eventually { self.onDisk(one) != nil && self.onDisk(other) != nil }
        PageStore.shared.clear()
        shelf.failing = [0]
        turned.failing = [0]
        let list = PagedItems()
        let first = Task { await reset(list, shelf, one) }, second = Task { await reset(list, turned, other) }
        await first.value
        await second.value
        XCTAssertEqual(list.count, 200)
        XCTAssertEqual(list.items[0]?.id, "199")
        // Nobody else's list is shown for one that isn't on the disk.
        let empty = await new(one + "nobody's")
        await reset(empty, shelf, one + "nobody's")
        XCTAssertNil(empty.count)
        XCTAssertNotNil(empty.failure)
    }

    /// At home a library is there before it's opened, so opening it never asks for it. It has to be on the disk all the same.
    func testWhatsFetchedAheadIsKeptToo() async throws {
        let films = Films(150), rig = try Rig(FakeServer { films.answer($0) }, "ahead")
        defer { rig.close() }
        let key = rig.key(.usual(for: Rig.library))
        PageStore.shared.clear()
        rig.model.libraries = [Rig.library]
        rig.model.prefetcher.preparePlaces(Metrics(width: 1200, height: 800))
        let isKept = await eventually { self.onDisk(key)?.items.count == 100 }
        XCTAssertTrue(isKept)
        XCTAssertEqual(onDisk(key)?.totalRecordCount, 150)
    }

    /// Genres come whole and always in the same order, with the covers of their albums. On their own they have none.
    func testGenresKeepTheirCoversInRandomOrder() async throws {
        let rig = try Rig(FakeServer { request in
            let genres = #"{"Id":"calm","Name":"Calm","Type":"MusicGenre"},{"Id":"loud","Name":"Loud","Type":"MusicGenre"}"#
            if request.path.hasSuffix("Genres") || request.query["ids"] != nil { return .json(#"{"Items":[\#(genres)],"TotalRecordCount":2}"#) }
            guard request.query["includeItemTypes"] == "MusicAlbum" else { return .json(#"{"Items":[],"TotalRecordCount":0}"#) }
            return .json(#"{"Items":[{"Id":"one","Name":"One","Type":"MusicAlbum","Genres":["Calm"],"ImageTags":{"Primary":"a"}},{"Id":"two","Name":"Two","Type":"MusicAlbum","Genres":["Loud"],"ImageTags":{"Primary":"b"}}]}"#)
        }, "genres")
        defer { rig.close() }
        var library = Item(id: "music", name: "Music", type: "CollectionFolder")
        library.collectionType = "music"
        let query = LibraryQuery(library: library, options: LibraryOptions(sort: .random), tab: .genres), client = try XCTUnwrap(rig.model.client), list = PagedItems()
        func reset() async { await list.reset(key: query.key(client), root: query.root(client), again: query.again(client)) { try await query.fetch(client, $0, $1) } }
        var covers: [String?] { [0, 1].map { list.items[$0]?.parentPrimaryImageItemId } }
        await reset()
        XCTAssertEqual(covers, ["one", "two"])
        list.look(at: 0 ..< 2)
        PageStore.shared.expire()
        await reset()
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(covers, ["one", "two"])
        XCTAssertEqual(rig.again, 0)
    }

    // MARK: The page itself

    /// Films from A to Z with a server of their own, which counts letters as Jellyfin does.
    private final class Films: @unchecked Sendable {
        private let lock = NSLock()
        private var films: [Item], refused: String?, offline = false
        init(_ names: [String]) {
            films = names.enumerated().map { index, name in
                var film = Item(id: String(index), name: name, type: "Movie")
                film.imageTags = ["Primary": String(index)]
                return film
            }
        }
        convenience init(_ count: Int) {
            let letters = Array("abcdefghijklmnopqrstuvwxyz")
            self.init((0 ..< count).map { number in "\(letters[number * 26 / count]) film " + String(format: "%05d", number) })
        }
        func remove(at place: Int) { _ = lock.withLock { films.remove(at: place) } }
        func edit(at place: Int, _ change: (inout Item) -> Void) { lock.withLock { change(&films[place]) } }
        /// A letter that isn't counted.
        func refuse(_ letter: String?) { lock.withLock { refused = letter } }
        func setOffline(_ value: Bool) { lock.withLock { offline = value } }

        func answer(_ request: FakeServer.Request) -> FakeServer.Reply {
            if lock.withLock({ offline }) { return .status(503) }
            guard request.path == "/Items" else { return .json(#"{"Items":[],"TotalRecordCount":0}"#) }
            let (all, refused) = lock.withLock { (self.films, self.refused) }
            var films = all
            if let ids = request.query["ids"]?.components(separatedBy: ",") { films = films.filter { ids.contains($0.id) } } else if request.query["parentId"] != "films" { films = [] }
            if request.query["sortBy"] == "Random" { films.shuffle() }
            if let letter = request.query["nameLessThan"] {
                if letter == refused { return .status(500) }
                let count = films.prefix { ($0.sortName ?? $0.name ?? "") < letter.lowercased() }.count
                return .json(#"{"Items":[],"TotalRecordCount":\#(count)}"#)
            }
            let items = films.dropFirst(Int(request.query["startIndex"] ?? "") ?? 0).prefix(Int(request.query["limit"] ?? "") ?? 100)
            let result = ItemsResult(items: Array(items), totalRecordCount: films.count)
            guard let data = try? encodeJSON(result) else { return .status(500) }
            return .json(String(decoding: data, as: UTF8.self))
        }
    }

    /// The page of a library in a window of its own, for someone who's signed in to this server.
    private final class Rig {
        let model: AppModel, server: FakeServer
        #if os(macOS)
        private let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 800), styleMask: [.titled], backing: .buffered, defer: false)
        #else
        private let window: UIWindow
        #endif

        static let library: Item = { var library = Item(id: "films", name: "Films", type: "CollectionFolder"); library.collectionType = "movies"; return library }()

        @MainActor init(_ server: FakeServer, _ name: String, monitorsNetwork: Bool = true) throws {
            let defaults = UserDefaults(suiteName: "tests.library." + name)!
            defaults.removePersistentDomain(forName: "tests.library." + name)
            let result = try JSONDecoder.jellyfin.decode(AuthResult.self, from: Data(#"{"AccessToken":"mine","User":{"Id":"\#(UUID().uuidString)","Name":"Test"}}"#.utf8))
            let info = try JSONDecoder.jellyfin.decode(PublicInfo.self, from: Data(#"{"Id":"tests.library","Version":"10.10.7"}"#.utf8))
            Accounts(defaults: defaults).add(result, info: info, url: server.url, others: [])
            self.server = server
            model = AppModel(defaults: defaults, monitorsNetwork: monitorsNetwork)
            // There's no Seerr beside this server, whatever else runs on this machine.
            model.requests.port = 9
            #if os(macOS)
            window.isReleasedWhenClosed = false
            #else
            window = UIWindow(windowScene: try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first))
            #endif
        }

        @MainActor func key(_ options: LibraryOptions) -> String { LibraryQuery(library: Self.library, options: options).key(model.client!) }

        /// Opens the library in this order.
        @MainActor func open(_ options: LibraryOptions = .usual(for: library)) {
            model.preferences.setLibraryOptions(options, Self.library.id, account: model.accounts.current!.id)
            let page = LibraryPage(library: Self.library).environment(model).environment(\.metrics, Metrics(width: 1200, height: 800))
            #if os(macOS)
            window.contentView = NSHostingView(rootView: page)
            window.contentView?.layoutSubtreeIfNeeded()
            #else
            window.rootViewController = UIHostingController(rootView: page)
            window.isHidden = false
            #endif
        }

        @MainActor func close() {
            #if os(macOS)
            window.contentView = nil
            window.close()
            #else
            window.isHidden = true
            window.rootViewController = nil
            #endif
            if let account = model.accounts.current { model.accounts.signOut(account) }
        }

        /// Goes this part of the way to the end. It's whether that's where it was already, which it may not be the first time, as the grid only finds out how long it is on the way.
        @MainActor func scroll(to part: CGFloat) -> Bool {
            #if os(macOS)
            func find(_ view: NSView) -> NSScrollView? { view as? NSScrollView ?? view.subviews.lazy.compactMap(find).first }
            guard let view = window.contentView.flatMap(find), let content = view.documentView else { return false }
            let end = (content.frame.height - view.contentView.bounds.height) * part, before = view.contentView.bounds.minY
            content.scroll(NSPoint(x: 0, y: end))
            window.contentView?.layoutSubtreeIfNeeded()
            #else
            func find(_ view: UIView) -> UICollectionView? { view as? UICollectionView ?? view.subviews.lazy.compactMap(find).first }
            guard let view = find(window) else { return false }
            let end = (view.contentSize.height - view.bounds.height) * part, before = view.contentOffset.y
            view.contentOffset.y = end
            #endif
            return end > 0 && abs(end - before) < 1
        }

        private var asked: [[String: String]] { server.requests.filter { $0.path == "/Items" && $0.query["parentId"] == "films" }.map(\.query) }
        /// Where the pages began that were asked for, and how often letters were counted.
        var pages: [Int] { asked.filter { $0["nameLessThan"] == nil }.compactMap { $0["startIndex"].flatMap { Int($0) } } }
        var letters: Int { asked.filter { $0["nameLessThan"] != nil }.count }
        var catalogs: Int { server.requests.filter { $0.path == "/Items" && $0.query["includeItemTypes"] == "Movie,Series,BoxSet" }.count }
        @MainActor var first: ItemsResult? { PageStore.shared.value(key(.usual(for: Self.library))) }
        @MainActor var offsets: [String: Int]? {
            let saved: [(letter: String, index: Int)]? = PageStore.shared.value("letters/" + key(.usual(for: Self.library)))
            return saved.map { Dictionary(uniqueKeysWithValues: $0.map { ($0.letter, $0.index) }) }
        }
        /// How often titles were asked for by their IDs.
        var again: Int { server.requests.filter { $0.query["ids"] != nil }.count }
    }

    /// Every change used to ask for 26 letters and the whole list again, wherever someone was in it.
    func testAChangeAsksForWhatsInViewAndForLettersOnlyWhenTitlesMove() async throws {
        let films = Films(600), rig = try Rig(FakeServer { films.answer($0) }, "change")
        defer { rig.close() }
        rig.open()
        _ = await eventually { Set(rig.pages) == [0, 100, 200, 300, 400, 500] && PageStore.shared.has("letters/" + rig.key(.usual(for: Rig.library))) }
        XCTAssertEqual(rig.letters, 26)
        let isAtTheEnd = await eventually { rig.scroll(to: 1) }
        XCTAssert(isAtTheEnd)
        let before = rig.pages.count
        // Nothing in the list is another one.
        rig.model.libraryChanged()
        _ = await eventually { rig.pages.count == before + 2 }
        XCTAssertEqual(Array(rig.pages.dropFirst(before)), [0, 500])
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(rig.pages.count, before + 2)
        XCTAssertEqual(rig.letters, 26, "letters were counted for a list that's the same")
        // One of them is gone, and another one is new.
        films.remove(at: 550)
        films.edit(at: 250) { $0.id = "replacement" }
        rig.model.libraryChanged()
        _ = await eventually { rig.letters == 52 }
        XCTAssertEqual(Array(rig.pages.dropFirst(before)), [0, 500, 0, 500])
        // The new one shows when it comes into view, and the letters were counted with it.
        let isThere = await eventually { rig.scroll(to: 0.42) && rig.pages.count == before + 5 }
        XCTAssert(isThere, "asked for \(rig.pages.dropFirst(before))")
        XCTAssertEqual(rig.pages.last, 200)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(rig.pages.count, before + 5)
        XCTAssertEqual(rig.letters, 52)
    }

    private var titles: [String] { ["a only", "b first", "c", "d", "e", "f"] + (100 ..< 175).map { "g \($0)" } }

    func testARenameCanRemoveALetterWithoutMovingAFilm() async throws {
        let films = Films(titles), rig = try Rig(FakeServer { films.answer($0) }, "rename")
        defer { rig.close() }
        rig.open()
        _ = await eventually { rig.offsets?["B"] == 1 }
        let before = try XCTUnwrap(rig.first)
        XCTAssertEqual(rig.offsets?["A"], 0)
        XCTAssertEqual(before.items.count, titles.count)
        films.edit(at: 0) { $0.name = "b earlier" }
        rig.model.libraryChanged()
        _ = await eventually(within: 5) { rig.offsets?["B"] == 0 }
        XCTAssertEqual(rig.first?.items.first?.name, "b earlier")
        XCTAssertEqual(rig.first?.items.map(\.id), before.items.map(\.id))
        XCTAssertEqual(rig.first?.totalRecordCount, before.totalRecordCount)
        XCTAssertEqual(rig.offsets, ["B": 0, "C": 2, "D": 3, "E": 4, "F": 5, "G": 6])
        XCTAssertEqual(rig.letters, 52)
    }

    func testChangingOnlyTheSortNameMovesALetter() async throws {
        let films = Films(titles), rig = try Rig(FakeServer { films.answer($0) }, "sort-name")
        defer { rig.close() }
        rig.open()
        _ = await eventually { rig.offsets?["B"] == 1 }
        let before = try XCTUnwrap(rig.first)
        films.edit(at: 0) { $0.sortName = "b earlier" }
        rig.model.libraryChanged()
        _ = await eventually(within: 5) { rig.offsets?["B"] == 0 }
        XCTAssertEqual(rig.first?.items.map(\.name), before.items.map(\.name))
        XCTAssertEqual(rig.first?.items.map(\.id), before.items.map(\.id))
        XCTAssertEqual(rig.first?.items.first?.sortName, "b earlier")
        XCTAssertNil(rig.offsets?["A"])
        XCTAssertEqual(rig.offsets?["B"], 0)
        XCTAssertEqual(rig.letters, 52)
    }

    private var longList: Films { Films((1000 ..< 3100).map { "b \($0)" } + ["y only", "z last"]) }

    func testARenameOnAnUnseenPageSurvivesAWatchedUpdate() async throws {
        let films = longList
        let rig = try Rig(FakeServer { films.answer($0) }, "unseen")
        defer { rig.close() }
        rig.open()
        _ = await eventually { rig.offsets?["Z"] == 2101 }
        let before = try XCTUnwrap(rig.first)
        XCTAssertEqual(rig.offsets?["Y"], 2100)
        films.edit(at: 2100) { $0.name = "z first" }
        rig.model.handle(.init(type: "LibraryChanged", data: Data()))
        rig.model.libraryChanged()
        _ = await eventually(within: 5) { rig.offsets?["Z"] == 2100 }
        XCTAssertEqual(rig.first?.items, before.items)
        XCTAssertEqual(rig.first?.totalRecordCount, 2102)
        XCTAssertEqual(rig.offsets, ["B": 0, "Z": 2100])
        XCTAssertEqual(rig.letters, 52)
        films.edit(at: 0) { $0.userData = UserData(played: true) }
        rig.model.handle(.init(type: "UserDataChanged", data: Data(#"{"UserDataList":[{"ItemId":"0","Played":true}]}"#.utf8)))
        _ = await eventually { rig.first?.items.first?.userData?.played == true }
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(rig.first?.items.first?.userData?.played, true)
        XCTAssertEqual(rig.pages, [0, 0, 0])
        XCTAssertEqual(rig.letters, 52)
    }

    func testReturningAfterAMissedRenameChecksLettersWithoutLoadingTheCatalog() async throws {
        let films = longList, rig = try Rig(FakeServer { films.answer($0) }, "return")
        defer { rig.close() }
        rig.model.requests.use(rig.model.client, account: rig.model.accounts.current)
        await rig.model.requests.loadLibrary()
        XCTAssertTrue(rig.model.requests.knowsLibrary)
        XCTAssertEqual(rig.catalogs, 1)
        rig.open()
        _ = await eventually { rig.offsets?["Z"] == 2101 }
        let before = try XCTUnwrap(rig.first)
        XCTAssertEqual(rig.offsets?["Y"], 2100)
        films.edit(at: 2100) { $0.name = "z first" }
        rig.model.returned()
        // A watched update replaces the pending reload before it starts.
        rig.model.libraryChanged()
        _ = await eventually(within: 5) { rig.offsets?["Z"] == 2100 }
        XCTAssertEqual(rig.first?.items, before.items)
        XCTAssertEqual(rig.first?.totalRecordCount, 2102)
        XCTAssertEqual(rig.offsets, ["B": 0, "Z": 2100])
        XCTAssertEqual(rig.pages, [0, 0])
        XCTAssertEqual(rig.letters, 52)
        XCTAssertEqual(rig.catalogs, 1)
        // An actual title notification still reloads the catalog.
        rig.model.libraryChanged(titles: true)
        _ = await eventually(within: 5) { rig.catalogs == 2 && rig.letters == 78 }
        XCTAssertEqual(rig.catalogs, 2)
    }

    func testATitleChangeDuringAListRefreshStillUpdatesTheCatalog() async throws {
        let waiting = Flag()
        let rig = try Rig(FakeServer { request in
            if request.query["includeItemTypes"] == "Playlist", !waiting.isSet {
                waiting.isSet = true
                return .late(#"{"Items":[]}"#, seconds: 10)
            }
            if waiting.isSet, request.query["includeItemTypes"] == "Movie,Series,BoxSet" {
                return .json(#"{"Items":[{"Id":"new","Name":"New","Type":"Movie"}]}"#)
            }
            return .json(#"{"Items":[]}"#)
        }, "pending-title")
        defer { rig.close() }
        rig.model.requests.use(rig.model.client, account: rig.model.accounts.current)
        await rig.model.requests.loadLibrary()
        XCTAssertTrue(rig.model.requests.knowsLibrary)
        rig.model.libraryChanged()
        let started = await eventually { waiting.isSet }
        guard started else { return XCTFail("The first refresh never asked for playlists") }
        rig.model.libraryChanged(titles: true)
        let refreshed = await eventually(within: 5) { rig.model.requests.catalog.first?.id == "new" }
        XCTAssertTrue(refreshed)
    }

    func testAWatchedUpdateDuringACatalogRequestKeepsTheTitleChange() async throws {
        let removed = Flag(), waiting = Flag()
        let rig = try Rig(FakeServer { request in
            guard request.query["includeItemTypes"] == "Movie,Series,BoxSet" else { return .json(#"{"Items":[]}"#) }
            if !removed.isSet { return .json(#"{"Items":[{"Id":"old","Name":"Old","Type":"Movie"}]}"#) }
            if waiting.isSet { return .json(#"{"Items":[]}"#) }
            waiting.isSet = true
            return .late(#"{"Items":[]}"#, seconds: 10)
        }, "pending-catalog")
        defer { rig.close() }
        rig.model.requests.use(rig.model.client, account: rig.model.accounts.current)
        await rig.model.requests.loadLibrary()
        XCTAssertEqual(rig.model.requests.catalog.first?.id, "old")
        removed.isSet = true
        rig.model.libraryChanged(titles: true)
        let started = await eventually { waiting.isSet }
        guard started else { return XCTFail("The catalog request never started") }
        rig.model.libraryChanged()
        let retried = await eventually(within: 5) { rig.model.requests.catalog.isEmpty }
        XCTAssertTrue(retried)
        XCTAssertEqual(rig.catalogs, 3)
    }

    func testReconnectingTheSameAccountChecksUnseenLetters() async throws {
        let films = longList, rig = try Rig(FakeServer { films.answer($0) }, "reconnect")
        defer { rig.close() }
        await rig.model.connectionChanged()
        rig.open()
        _ = await eventually { rig.offsets?["Z"] == 2101 }
        XCTAssertEqual(rig.offsets?["Y"], 2100)
        films.edit(at: 2100) { $0.sortName = "z first" }
        // The account reload cancels a pending watched update and refreshes the page itself.
        rig.model.libraryChanged()
        await rig.model.connectionChanged()
        _ = await eventually(within: 5) { rig.offsets?["Z"] == 2100 }
        XCTAssertEqual(rig.offsets, ["B": 0, "Z": 2100])
        XCTAssertEqual(rig.pages, [0, 0])
        XCTAssertEqual(rig.letters, 52)
    }

    func testAnOfflineRefreshChecksUnseenLettersWhenTheServerAnswers() async throws {
        let films = longList, rig = try Rig(FakeServer { films.answer($0) }, "offline-refresh", monitorsNetwork: false)
        defer { rig.close() }
        rig.open()
        _ = await eventually { rig.offsets?["Z"] == 2101 }
        XCTAssertEqual(rig.offsets?["Y"], 2100)
        films.setOffline(true)
        await rig.model.loadLibraries()
        XCTAssertTrue(rig.model.isOffline)
        films.edit(at: 2100) { $0.name = "z first" }
        films.setOffline(false)
        rig.model.libraryChanged()
        _ = await eventually(within: 5) { !rig.model.isOffline && rig.offsets?["Z"] == 2100 }
        XCTAssertFalse(rig.model.isOffline)
        XCTAssertEqual(rig.offsets, ["B": 0, "Z": 2100])
        XCTAssertEqual(rig.pages, [0, 0])
        XCTAssertEqual(rig.letters, 52)
    }

    func testAnOldPageCanInvalidateFreshLetterCounts() async throws {
        let films = Films(titles), rig = try Rig(FakeServer { films.answer($0) }, "old-page")
        defer { rig.close() }
        rig.open()
        _ = await eventually { rig.offsets?["B"] == 1 }
        let before = try XCTUnwrap(rig.first)
        PageStore.shared.set(before, rig.key(.usual(for: Rig.library)), date: .now.addingTimeInterval(-90))
        films.edit(at: 0) { $0.name = "b earlier" }
        rig.open()
        _ = await eventually(within: 5) { rig.offsets?["B"] == 0 }
        XCTAssertEqual(rig.first?.items.first?.name, "b earlier")
        XCTAssertEqual(rig.offsets?["B"], 0)
        XCTAssertEqual(rig.letters, 52)
    }

    func testLettersThatDontAllComeLeaveTheOnesBefore() async throws {
        let films = Films(600), rig = try Rig(FakeServer { films.answer($0) }, "letters")
        defer { rig.close() }
        let key = "letters/" + rig.key(.usual(for: Rig.library))
        var kept: [Int]? { (PageStore.shared.value(key) as [(letter: String, index: Int)]?)?.map(\.index) }
        rig.open()
        _ = await eventually { kept != nil && Set(rig.pages) == [0, 100, 200, 300, 400, 500] }
        let before = try XCTUnwrap(kept)
        XCTAssertEqual(before.count, 26)
        films.refuse("M")
        films.remove(at: 5)
        rig.model.libraryChanged()
        _ = await eventually { rig.letters == 52 }
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(kept, before)
        // They're counted again at the next occasion, although no title has moved since.
        films.refuse(nil)
        rig.model.libraryChanged()
        _ = await eventually { kept != before }
        XCTAssertEqual(kept, before.map { max(0, $0 - 1) })
        XCTAssertEqual(rig.letters, 78)
    }

    /// The server draws another order each time it's asked.
    func testInRandomOrderTheTitlesStayUntilThereAreMoreOrFewer() async throws {
        let films = Films(600), rig = try Rig(FakeServer { films.answer($0) }, "random")
        defer { rig.close() }
        rig.open(LibraryOptions(sort: .random, descending: false))
        _ = await eventually { Set(rig.pages) == [0, 100, 200, 300, 400, 500] }
        let isAtTheEnd = await eventually { rig.scroll(to: 1) }
        XCTAssert(isAtTheEnd)
        let before = rig.pages.count
        rig.model.libraryChanged()
        _ = await eventually { rig.again == 1 }
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(Array(rig.pages.dropFirst(before)), [0])
        XCTAssertEqual(rig.again, 1)
        films.remove(at: 5)
        rig.model.libraryChanged()
        _ = await eventually { rig.pages.count == before + 7 }
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(rig.pages.dropFirst(before + 1).sorted(), [0, 100, 200, 300, 400, 500])
        XCTAssertEqual(rig.again, 1)
    }
}
