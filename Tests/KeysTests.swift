#if os(macOS)
import XCTest
@testable import Bloom

/// What Escape, the back button of a mouse and the keys for scrolling do.
@MainActor final class KeysTests: XCTestCase {
    private var window: NSWindow!
    private var model: AppModel!
    private var setup: WindowSetup.Coordinator!

    override func setUp() async throws {
        model = AppModel(defaults: UserDefaults(suiteName: "tests.keys")!)
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        setup = WindowSetup.Coordinator(model, PlayerControls())
        setup.attach(window)
    }

    override func tearDown() async throws {
        setup = nil
        window.close()
    }

    private func press(_ code: UInt16) throws {
        let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code))
        NSApp.sendEvent(event)
    }

    func testQuickSearchTakesTheArrowsAndEscapeBeforeThePage() throws {
        model.toggleQuickSearch()
        XCTAssertNil(model.quickSearch, "Sign in first")
        model.open(.favorites)
        let search = QuickSearch()
        model.quickSearch = search
        search.recent = ["One", "Two"].map { QuickSearch.Row(title: $0, item: nil) }
        try press(125)
        try press(125)
        XCTAssertEqual(search.choice?.title, "Two")
        try press(126)
        XCTAssertEqual(search.choice?.title, "One")
        try press(53)
        XCTAssertNil(model.quickSearch)
        XCTAssertEqual(model.page.route, .favorites)
        try press(53)
        XCTAssertEqual(model.page.route, .home)
    }

    func testEscapeClosesWhatsOpenBeforeItLeavesThePage() throws {
        model.open(.detail(Item(id: "1", name: "Alien", type: "Movie")))
        var closed: [String] = []
        for name in ["filters", "options"] {
            let part = Unfolded()
            part.close = { [weak self] in closed.append(name); self?.model.unfolded.removeAll { $0 === part } }
            model.unfolded.append(part)
        }
        try press(53)
        XCTAssertEqual(closed, ["options"])
        try press(53)
        XCTAssertEqual(closed, ["options", "filters"])
        XCTAssertTrue(model.canGoBack)
        try press(53)
        XCTAssertFalse(model.canGoBack)
    }

    func testEscapeSendsAnEnlargedPictureBackFirst() throws {
        let picture = try XCTUnwrap(CGContext(data: nil, width: 2, height: 3, bitsPerComponent: 8, bytesPerRow: 8, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)?.makeImage())
        model.open(.person(Item(id: "1", name: "Ripley", type: "Person")))
        let enlarged = Enlarged(title: "Ripley", image: picture, best: nil, radius: 7, isFromTop: true, spot: self) { .zero }
        model.enlarged = enlarged
        try press(53)
        XCTAssertTrue(enlarged.isLeaving)
        XCTAssertTrue(model.canGoBack)
        // It's on its way, so the next one is for the page.
        try press(53)
        XCTAssertFalse(model.canGoBack)
        XCTAssertNil(model.enlarged)
    }

    func testWhereTheKeysGo() {
        let range: ClosedRange<CGFloat> = 0 ... 3000
        func place(_ key: PageKey, _ now: CGFloat) -> CGFloat { key.place(from: now, height: 800, hidden: 52, in: range) }
        XCTAssertEqual(place(.pageDown, 0), 688)
        // Nothing that was under the bar or cut off at the bottom is skipped.
        XCTAssertLessThanOrEqual(place(.pageDown, 0) + 52, 800)
        XCTAssertEqual(place(.pageUp, place(.pageDown, 500)), 500)
        XCTAssertEqual(place(.pageUp, 100), 0)
        XCTAssertEqual(place(.pageDown, 2900), 3000)
        XCTAssertEqual(place(.down, 0), 60)
        XCTAssertEqual(place(.top, 1234), 0)
        XCTAssertEqual(place(.bottom, 0), 3000)
        XCTAssertNil(PageKey(123))
    }

    func testTheKeysScrollThePageInFront() async throws {
        final class Page: NSView { override var isFlipped: Bool { true } }
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 900, height: 600)), page = Page(frame: NSRect(x: 0, y: 0, width: 900, height: 5000)), mark = NSView()
        page.addSubview(mark)
        scroll.documentView = page
        window.contentView = scroll
        func settle(_ y: CGFloat, line: UInt = #line) async throws {
            for _ in 0 ..< 100 where abs(scroll.contentView.bounds.minY - y) > 0.5 { try await Task.sleep(for: .milliseconds(20)) }
            XCTAssertEqual(scroll.contentView.bounds.minY, y, accuracy: 0.5, line: line)
        }
        model.scrolled = mark
        window.layoutIfNeeded()
        let height = scroll.contentView.bounds.height, step = height - Theme.barHeight - 60
        try press(121)
        try await settle(step)
        // A second press before the first has arrived goes on from where that one was going.
        try press(121)
        try press(121)
        try await settle(3 * step)
        try press(119)
        try await settle(5000 - height)
        try press(115)
        try await settle(0)
        // In a big library it doesn't go past everything that's in between.
        page.setFrameSize(NSSize(width: 900, height: 100_000))
        try press(119)
        XCTAssertEqual(scroll.contentView.bounds.minY, 100_000 - 2 * height, accuracy: height)
        try await settle(100_000 - height)
        try press(115)
        XCTAssertEqual(scroll.contentView.bounds.minY, height, accuracy: height)
        try await settle(0)
    }
}
#endif
