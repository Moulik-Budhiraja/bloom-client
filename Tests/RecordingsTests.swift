#if os(iOS)
import SwiftUI
import UIKit
import XCTest
@testable import Bloom

/// The recordings of a server that has hundreds of them, where making all of their cards at once held up whatever was opened next.
@MainActor final class RecordingsTests: XCTestCase {
    /// Which recordings there are, the newest first.
    private final class Shelf: @unchecked Sendable {
        private let lock = NSLock()
        private var numbers: [Int] = [], now: Int?
        var list: [Int] { get { lock.withLock { numbers } } set { lock.withLock { numbers = newValue } } }
        /// The one that's being recorded.
        var running: Int? { get { lock.withLock { now } } set { lock.withLock { now = newValue } } }
    }

    private var model: AppModel!
    private var window: UIWindow!
    private var host: UIHostingController<AnyView>!
    private var server: FakeServer!
    private let shelf = Shelf()

    override func setUp() async throws {
        let picture = UIGraphicsImageRenderer(size: CGSize(width: 16, height: 9)).image { $0.fill(CGRect(x: 0, y: 0, width: 16, height: 9)) }.pngData()!
        let shelf = shelf
        server = try FakeServer { request in
            if request.path.contains("/Images/") { return .data(picture) }
            guard request.path == "/LiveTv/Recordings" else { return .json(#"{"Items":[]}"#) }
            let running = shelf.running
            let list = shelf.list.map { #"{"Id":"rec-\#($0)","Name":"Recording \#($0)","Type":"Video","ImageTags":{"Primary":"\#($0)"}\#($0 == running ? #","Status":"InProgress""# : "")}"# }
            return .json(#"{"Items":["# + list.joined(separator: ",") + "]}")
        }
        let defaults = UserDefaults(suiteName: "tests.recordings")!
        defaults.removePersistentDomain(forName: "tests.recordings")
        model = AppModel(defaults: defaults)
        // Nothing answers there, whatever else runs on this machine.
        model.requests.port = 9
        // Someone new each time, because lists and pictures stay on the disk.
        let result = try JSONDecoder.jellyfin.decode(AuthResult.self, from: Data(#"{"AccessToken":"t","User":{"Id":"\#(UUID().uuidString)","Name":"Test"}}"#.utf8))
        model.accounts.add(result, info: try JSONDecoder.jellyfin.decode(PublicInfo.self, from: Data(#"{"Id":"recordings","Version":"10.10.7"}"#.utf8)), url: server.url)
    }

    override func tearDown() async throws {
        window?.rootViewController = nil
        window?.isHidden = true
        window = nil
        host = nil
        if let account = model.accounts.current { model.accounts.signOut(account) }
        model = nil
        server = nil
    }

    /// What a phone has room for.
    private static let phone = CGSize(width: 390, height: 844)

    /// Live TV as it opens for someone who was at the recordings last.
    private func open(_ size: CGSize = phone) throws {
        model.preferences.lastTab[try XCTUnwrap(model.accounts.current).id + "/live"] = "Recordings"
        try open(size) { LiveTVPage(library: Item(id: "live", name: "Live TV", type: "CollectionFolder")) }
    }

    private func open(_ size: CGSize = phone, _ page: () -> some View) throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        window = UIWindow(windowScene: scene)
        window.windowLevel = .normal + 1
        host = UIHostingController(rootView: AnyView(EmptyView()))
        window.rootViewController = host
        show(size, page)
        window.makeKeyAndVisible()
    }

    /// Shows this in a window of this size, with cards of this one.
    private func show(_ size: CGSize, cards: CGFloat = 1, _ page: () -> some View) {
        window.frame = CGRect(origin: .zero, size: size)
        host.rootView = AnyView(page().environment(model).environment(\.metrics, Metrics(width: size.width, height: size.height, cards: cards)).ignoresSafeArea())
        window.layoutIfNeeded()
    }

    /// Every card there is, whether it can be seen or not, from the top.
    private var cards: [CardCell] {
        func all(_ view: UIView) -> [CardCell] { (view as? CardCell).map { [$0] } ?? view.subviews.flatMap(all) }
        return all(window).filter { !$0.isHidden }.sorted { ($0.frame.minY, $0.frame.minX) < ($1.frame.minY, $1.frame.minX) }
    }
    private var places: [CGPoint] { cards.map { $0.convert(.zero, to: window) }.filter(window.bounds.contains) }
    private var list: UICollectionView? { cards.first?.superview as? UICollectionView }
    /// What scrolls the cards.
    private var page: UIScrollView? { sequence(first: cards.first as UIView?) { $0?.superview }.compactMap { $0 as? UIScrollView }.last }
    /// Everything that scrolls, from the outside in.
    private var scrollers: [UIScrollView] {
        func all(_ view: UIView) -> [UIScrollView] { ((view as? UIScrollView).map { [$0] } ?? []) + view.subviews.flatMap(all) }
        return all(window)
    }
    /// How many lines of text there are over the first card, or on the whole page when there's none.
    private var lines: Int {
        let foot = cards.first.map { $0.convert(.zero, to: window).y } ?? window.bounds.height, width = Int(window.bounds.width), height = Int(foot)
        let look = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in window.drawHierarchy(in: window.bounds, afterScreenUpdates: true) }
        var pixels = [UInt8](repeating: 0, count: width * height)
        guard let image = look.cgImage, let context = CGContext(data: &pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return 0 }
        context.draw(image, in: CGRect(x: 0, y: CGFloat(height) - window.bounds.height, width: window.bounds.width, height: window.bounds.height))
        let isWritten = (0 ..< height).map { row in pixels[row * width ..< (row + 1) * width].contains { $0 > 70 } }
        // A few empty rows are still the same line, such as the ones under the dot of an i.
        var found = 0, empty = 9
        for row in isWritten { if row { if empty > 8 { found += 1 }; empty = 0 } else { empty += 1 } }
        return found
    }
    private func shows(_ number: Int) -> Bool { cards.contains { $0.accessibilityLabel == "Recording \(number)" } }

    /// Which recordings the server was asked for a picture of.
    private var pictures: Set<String> { Set(server.requests.map(\.path).filter { $0.contains("/rec-") && $0.contains("/Images/") }) }

    func testALongListOnlyMakesTheCardsThatCanBeSeen() async throws {
        shelf.list = Array(0 ..< 300)
        try open()
        let isThere = await eventually(within: 30) { !cards.isEmpty && !pictures.isEmpty }
        XCTAssertTrue(isThere)
        // Pictures come in the order they're asked for, so with this one here, the server knows of all that the cards wanted before.
        _ = await ImageLoader.shared.image(server.url.appending(path: "Items/last/Images/Primary"))
        XCTAssertLessThan(cards.count, 100)
        XCTAssertLessThan(pictures.count, 100)

        // The others are made on the way to them.
        let page = try XCTUnwrap(page)
        page.contentOffset.y = page.contentSize.height - page.bounds.height
        let isAtTheEnd = await eventually(within: 30) { shows(299) && pictures.contains("/Items/rec-299/Images/Primary") }
        XCTAssertTrue(isAtTheEnd)
        XCTAssertLessThan(pictures.count, 200)
    }

    func testARecordingThatStartsDoesNotMoveThePage() async throws {
        shelf.list = Array(0 ..< 300)
        try open()
        let isThere = await eventually(within: 30) { shows(0) }
        XCTAssertTrue(isThere)
        let page = try XCTUnwrap(page), list = try XCTUnwrap(list)
        page.contentOffset.y = 2000
        page.layoutIfNeeded()
        let before = places
        XCTAssertFalse(before.isEmpty)
        shelf.list.insert(300, at: 0)
        model.libraryChanged()
        let isLonger = await eventually(within: 30) { list.numberOfItems(inSection: list.numberOfSections - 1) == 301 }
        XCTAssertTrue(isLonger)
        page.layoutIfNeeded()
        XCTAssertEqual(places.count, before.count)
        for (new, old) in zip(places, before) { XCTAssertEqual(new.y, old.y, accuracy: 1) }
    }

    /// The part before leaves the bar as it is when it was scrolled.
    func testTheBarIsClearOverTheTop() async throws {
        let glass = PageGlass()
        glass.amount = 0.5
        model.barGlass = 0.5
        try open { Recordings { Text("Over the cards") }.environment(\.pageGlass, glass) }
        let isClear = await eventually(within: 30) { glass.amount == 0 && model.barGlass == 0 }
        XCTAssertTrue(isClear)
    }

    func testAnEmptyListFillsUp() async throws {
        try open()
        // The title, the names of the parts and that there's nothing yet.
        let isEmpty = await eventually(within: 30) { lines == 3 }
        XCTAssertTrue(isEmpty, "\(lines) lines")
        XCTAssertTrue(cards.isEmpty)
        shelf.list = [7]
        shelf.running = 7
        model.libraryChanged()
        let isThere = await eventually(within: 30) { cards.map(\.accessibilityLabel) == ["Recording 7, Recording now"] }
        XCTAssertTrue(isThere)
        XCTAssertEqual(lines, 2)
    }

    /// The names of the parts would be out of view after an iPad is turned.
    func testAPageAtItsTopStaysThereWhenItsSizeChanges() async throws {
        shelf.list = Array(0 ..< 300)
        let upright = CGSize(width: 820, height: 1180), onItsSide = CGSize(width: 1180, height: 820)
        try open(upright)
        let isThere = await eventually(within: 30) { shows(0) }
        XCTAssertTrue(isThere)
        let page = try XCTUnwrap(page)
        for (size, scale) in [(upright, 1.3), (upright, 1), (upright, 0.7), (onItsSide, 0.7), (onItsSide, 1), (upright, 1)] {
            show(size, cards: scale) { LiveTVPage(library: Item(id: "live", name: "Live TV", type: "CollectionFolder")) }
            // The header finds its height a moment later.
            for _ in 0 ..< 10 { try await Task.sleep(for: .milliseconds(30)); XCTAssertEqual(page.contentOffset.y, 0, "\(size) \(scale)") }
        }
    }

    /// Going from the recordings to the next part makes the names again, and the last one is out of view on a phone with large text.
    func testTheChosenPartIsInView() async throws {
        enum Part: String, CaseIterable { case first = "The first part", second = "The second part", third = "The third part" }
        try open(CGSize(width: 240, height: 600)) { TabLine(tab: .constant(Part.third)) }
        let isInView = await eventually(within: 30) { scrollers.contains { $0.contentSize.width > $0.bounds.width + 10 && $0.contentOffset.x >= $0.contentSize.width - $0.bounds.width - 1 } }
        XCTAssertTrue(isInView)
    }

    func testNothingStaysBehindWhenThePageGoes() async throws {
        shelf.list = [1]
        try open()
        let isThere = await eventually(within: 30) { shows(1) && !host.children.isEmpty }
        XCTAssertTrue(isThere)
        weak var header = host.children.first
        host.rootView = AnyView(EmptyView())
        let isGone = await eventually(within: 30) { host.children.isEmpty && header == nil }
        XCTAssertTrue(isGone)
    }

    /// The system makes the next cards ahead of time.
    func testACardMadeAheadOfTimeShowsWhatItIsNow() throws {
        var name = "Before"
        let list = CardList(model, SeenTitles(), section: 1), view = UICollectionView(frame: .zero, collectionViewLayout: UICollectionViewFlowLayout()), metrics = Metrics()
        func card() -> Card { Card(item: Item(id: "rec", name: name, type: "Video"), shape: .wide) }
        let size = CardSize(card(), width: 200, model, metrics)
        list.update(count: 1, ids: ["rec"], size: size, metrics: metrics, isOnArt: false, fades: false) { _ in card() }
        let cell = CardCell(frame: CGRect(x: 0, y: 0, width: size.width, height: size.height))
        list.collectionView(view, willDisplay: cell, forItemAt: IndexPath(item: 0, section: 1))
        XCTAssertEqual(cell.accessibilityLabel, "Before")
        name = "After"
        list.collectionView(view, willDisplay: cell, forItemAt: IndexPath(item: 0, section: 1))
        XCTAssertEqual(cell.accessibilityLabel, "After")
    }
}
#endif
