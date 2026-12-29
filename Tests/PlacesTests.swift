import XCTest
@testable import Bloom

/// The phone's bar of places, and what changes when a window is too narrow or wide enough for the other layout.
@MainActor final class PlacesTests: XCTestCase {
    private let films = Item(id: "films", name: "Films", type: "CollectionFolder")
    private let alien = Item(id: "alien", name: "Alien", type: "Movie")

    private func model(tabs: Bool) -> AppModel {
        let model = AppModel(defaults: UserDefaults(suiteName: "tests.places")!)
        model.libraries = [films]
        model.useTabs(tabs)
        return model
    }

    /// The shade behind the back arrow goes by the part of the art that's really there, not the part a crop took away.
    func testArtUnderTheArrowAllowsForTheCrop() {
        let wide = CGSize(width: 1600, height: 900)
        let cropped = Backdrop.part(at: CGRect(x: 80, y: 0, width: 40, height: 45), filling: CGSize(width: 1440, height: 900), with: wide)
        XCTAssertEqual(cropped.minX, 0.1, accuracy: 0.0001)
        XCTAssertEqual(cropped.width, 0.025, accuracy: 0.0001)
        XCTAssertEqual(cropped.maxY, 0.05, accuracy: 0.0001)
        let whole = Backdrop.part(at: CGRect(x: 0, y: 0, width: 400, height: 225), filling: CGSize(width: 800, height: 450), with: wide)
        XCTAssertEqual(whole, CGRect(x: 0, y: 0, width: 0.5, height: 0.5))
        // A phone held upright shows only the middle of the art.
        let phone = Backdrop.part(at: CGRect(x: 0, y: 0, width: 400, height: 600), filling: CGSize(width: 400, height: 600), with: wide)
        XCTAssertEqual(phone.midX, 0.5, accuracy: 0.0001)
        XCTAssertEqual(phone.width, 0.375, accuracy: 0.0001)
    }

    func testEachPlaceKeepsItsPages() {
        let model = model(tabs: true)
        model.open(.detail(alien))
        model.select(.search)
        XCTAssertEqual(model.page.route, .search)
        XCTAssertFalse(model.canGoBack)
        XCTAssertEqual(model.pages.count, 3)
        model.select(.home)
        XCTAssertEqual(model.page.route, .detail(alien))
        XCTAssertTrue(model.canGoBack)
    }

    func testExploreIsAPlaceAndSearchingStartsAnywhere() {
        let model = model(tabs: false)
        model.jump(to: .search)
        XCTAssertFalse(model.wantsToType, "Someone who looks around needs no keyboard")
        XCTAssertTrue(model.isAt(.search))
        XCTAssertFalse(model.isAt(.home))
        XCTAssertFalse(model.showsBack)
        model.search()
        XCTAssertTrue(model.wantsToType)
        XCTAssertEqual(model.pages.count, 2, "It's the page that's there already")
        // What's found there still belongs there, also when it's in a library.
        model.open(.category(.popular))
        XCTAssertTrue(model.isAt(.search))
        XCTAssertFalse(model.isAt(.library(films)))
        XCTAssertTrue(model.showsBack)
        // From a title it's a page on top of that, which leads back.
        model.jump(to: .library(films))
        model.open(.detail(alien))
        model.search()
        XCTAssertEqual(model.page.route, .search)
        XCTAssertTrue(model.showsBack)
        model.back()
        XCTAssertEqual(model.page.route, .detail(alien))
        XCTAssertTrue(model.isAt(.library(films)))
        XCTAssertFalse(model.isAt(.search))
        let phone = self.model(tabs: true)
        phone.search()
        XCTAssertEqual(phone.tab, .search)
        XCTAssertTrue(phone.wantsToType)
    }

    func testTappingTheOpenPlaceGoesToItsStartAndThenItsTop() {
        let model = model(tabs: true)
        model.open(.detail(alien))
        model.select(.home)
        XCTAssertEqual(model.page.route, .home)
        XCTAssertEqual(model.topRequests, 0)
        model.select(.home)
        XCTAssertEqual(model.topRequests, 1)
    }

    func testTheOpenPageSurvivesAChangeOfLayout() {
        let model = model(tabs: false)
        model.jump(to: .library(films))
        model.open(.detail(alien))
        let open = model.page
        model.useTabs(true)
        XCTAssertEqual(model.tab, .library)
        XCTAssertEqual(model.page, open)
        XCTAssertEqual(model.stack.map(\.route), [.library(films), .detail(alien)])
        model.useTabs(false)
        XCTAssertEqual(model.page, open)
        XCTAssertEqual(model.stack.map(\.route), [.home, .library(films), .detail(alien)])
        XCTAssertEqual(model.pages.count, 3)
    }

    func testAPageOpenedFromHomeStaysWithHome() {
        let model = model(tabs: false)
        model.open(.detail(alien))
        model.useTabs(true)
        XCTAssertEqual(model.tab, .home)
        XCTAssertEqual(model.stack.map(\.route), [.home, .detail(alien)])
        model.back()
        XCTAssertEqual(model.page.route, .home)
        XCTAssertFalse(model.canGoBack)
    }

    func testJumpingToALibrary() {
        let model = model(tabs: true)
        model.open(.detail(alien))
        model.jump(to: .favorites)
        XCTAssertEqual(model.tab, .library)
        XCTAssertEqual(model.stack.map(\.route), [.favorites])
        model.jump(to: .home)
        XCTAssertEqual(model.stack.map(\.route), [.home])
    }

    func testLibraryStartsWhereItWasLeft() {
        let defaults = UserDefaults(suiteName: "tests.places.last")!
        defaults.removePersistentDomain(forName: "tests.places.last")
        let empty = Item(id: "empty", name: "Empty", type: "CollectionFolder")
        func launch() -> AppModel {
            let model = AppModel(defaults: defaults)
            model.libraries = [empty, films]
            model.useTabs(true)
            return model
        }
        let first = launch()
        first.select(.library)
        XCTAssertEqual(first.page.route, .library(empty))
        first.jump(to: .library(films))
        let second = launch()
        second.select(.library)
        XCTAssertEqual(second.page.route, .library(films))
    }
}

final class NearbyTests: XCTestCase {
    func testEveryNeighbourIsAskedOnce() {
        let found = Discovery.neighbours(of: in_addr(s_addr: inet_addr("192.168.1.17"))).map { String(cString: inet_ntoa($0)) }
        XCTAssertEqual(found.count, 253)
        XCTAssertEqual(Set(found).count, 253)
        XCTAssertEqual(found.first, "192.168.1.1")
        XCTAssertEqual(found.last, "192.168.1.254")
        XCTAssertFalse(found.contains("192.168.1.17"))
    }
}

final class BookTests: XCTestCase {
    func testChaptersFollowTheReadingOrder() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "bloom-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        func write(_ path: String, _ text: String) throws {
            let file = folder.appending(path: path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: file, atomically: true, encoding: .utf8)
        }
        try write("META-INF/container.xml", #"<container xmlns="urn:c"><rootfiles><rootfile full-path="OPS/book.opf"/></rootfiles></container>"#)
        try write("OPS/book.opf", """
        <opf:package xmlns:opf="http://www.idpf.org/2007/opf"><opf:manifest>
        <opf:item id="b" href="text/second.xhtml"/><opf:item href="text/chapter%20one.xhtml" id="a"/>
        <opf:item id="gone" href="text/gone.xhtml"/><opf:item id="out" href="../../outside.xhtml"/>
        </opf:manifest><opf:spine><opf:itemref idref="a"/><opf:itemref idref="gone"/><opf:itemref idref="out"/><opf:itemref idref="b"/></opf:spine></opf:package>
        """)
        try write("OPS/text/chapter one.xhtml", "<p>1</p>")
        try write("OPS/text/second.xhtml", "<p>2</p>")
        XCTAssertEqual(BookFile.epubChapters(folder)?.map(\.lastPathComponent), ["chapter one.xhtml", "second.xhtml"])
    }
}
