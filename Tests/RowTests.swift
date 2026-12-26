#if os(macOS)
import SwiftUI
import XCTest
@testable import Bloom

/// A row of covers that scrolls sideways.
@MainActor final class RowTests: XCTestCase {
    @Observable final class Shelf {
        var items: [Item]
        @ObservationIgnored var made = 0
        init(_ count: Int) { items = (0 ..< count).map { Item(id: "\($0)", name: "Film \($0)", type: "Movie") } }
    }
    private struct Page: View {
        let shelf: Shelf, model: AppModel
        var body: some View {
            Row(data: shelf.items, cellWidth: 200, label: { RowTitle("Films") }) { item in shelf.made += 1; return Card(item: item, width: 200) }
                .environment(model).environment(\.metrics, Metrics(width: 1000, height: 600))
        }
    }

    private var window: NSWindow!
    override func tearDown() async throws { window?.contentView = nil; window?.close(); window = nil }

    /// A row in a window that nobody sees.
    private func show(_ shelf: Shelf) async throws -> NSScrollView {
        func scroller(_ view: NSView) -> NSScrollView? { view as? NSScrollView ?? view.subviews.lazy.compactMap(scroller).first }
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: Page(shelf: shelf, model: AppModel(defaults: UserDefaults(suiteName: "tests.rows")!)))
        window.contentView?.layoutSubtreeIfNeeded()
        for _ in 0 ..< 5 { await turn() }
        return try XCTUnwrap(window.contentView.flatMap(scroller))
    }
    private func turn() async { await withCheckedContinuation { done in DispatchQueue.main.async { CATransaction.flush(); DispatchQueue.main.async { done.resume() } } } }

    /// The row's offset used to be its own state, so every card on the screen was made again in every frame.
    func testScrollingDoesntMakeTheCardsAgain() async throws {
        let shelf = Shelf(40), view = try await show(shelf), before = shelf.made
        XCTAssertGreaterThan(before, 3)
        for step in 1 ... 100 {
            view.contentView.scroll(to: NSPoint(x: step * 20, y: 0))
            view.reflectScrolledClipView(view.contentView)
            await turn()
        }
        // Nine came into view on the way.
        XCTAssertGreaterThan(shelf.made, before)
        XCTAssertLessThan(shelf.made - before, 40)
    }

    /// SwiftUI only says what's in a window while something reads it out.
    private func readAloud(_ on: Bool) { _ = NSApp.perform(NSSelectorFromString("accessibilitySetValue:forAttribute:"), with: on as NSNumber, with: "AXEnhancedUserInterface") }
    private func button(_ name: String) -> NSObject? {
        func find(_ element: NSObject) -> NSObject? {
            func ask(_ what: String) -> Any? { element.responds(to: NSSelectorFromString(what)) ? element.value(forKey: what) : nil }
            if ask("accessibilityLabel") as? String == name { return element }
            return (ask("accessibilityChildren") as? [NSObject])?.lazy.compactMap(find).first
        }
        return window.contentView.flatMap(find)
    }

    /// SwiftUI jumped there on every other click, and a margin too far, once the row wasn't made again in every frame.
    func testTheArrowsGlideToACard() async throws {
        readAloud(true)
        defer { readAloud(false) }
        let shelf = Shelf(40), view = try await show(shelf), step = 216.0, margin = 36.0
        for (name, card) in [("Forward", 4.0), ("Forward", 8), ("Forward", 12), ("Back", 8), ("Back", 4), ("Forward", 8)] {
            let end = card * step - margin, arrow = try XCTUnwrap(button(name)), pressed = ContinuousClock.now
            _ = arrow.perform(NSSelectorFromString("accessibilityPerformPress"))
            while abs(view.contentView.bounds.minX - end) > 1, pressed.duration(to: .now) < .seconds(5) {
                await turn()
                try await Task.sleep(for: .milliseconds(5))
            }
            let took = pressed.duration(to: .now)
            // It has to stay there.
            try await Task.sleep(for: .milliseconds(300))
            XCTAssertEqual(view.contentView.bounds.minX, end, accuracy: 1, "\(name) to card \(card)")
            // A glide takes about 0.2 seconds here, and a jump is there in a frame or two.
            XCTAssertGreaterThan(took, .milliseconds(100), "\(name) to card \(card) jumped")
        }
        // More films at the end leave it there.
        shelf.items = Shelf(50).items
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(view.contentView.bounds.minX, 8 * step - margin, accuracy: 1)
    }

    /// Episodes and search results come in while the row is on the screen.
    func testTheArrowsFollowTheItems() async throws {
        readAloud(true)
        defer { readAloud(false) }
        let shelf = Shelf(2), more = Shelf(40).items, few = shelf.items
        _ = try await show(shelf)
        XCTAssertNil(button("Forward"))
        shelf.items = more
        for _ in 0 ..< 5 { await turn() }
        XCTAssertNotNil(button("Forward"))
        shelf.items = few
        for _ in 0 ..< 5 { await turn() }
        XCTAssertNil(button("Forward"))
    }

    func testTheArrowsSayWhereThereIsMore() {
        let reach = RowReach()
        func arrows() -> [Bool] { [reach.isLong, reach.canGoBack, reach.canGoForward] }
        // The width comes before or after the items do.
        reach.length = 3000
        XCTAssertFalse(reach.isLong)
        reach.view = 1000
        XCTAssertEqual(arrows(), [true, false, true])
        reach.offset = 4
        XCTAssertEqual(arrows(), [true, false, true])
        reach.offset = 900
        XCTAssertEqual(arrows(), [true, true, true])
        reach.offset = 1996
        XCTAssertEqual(arrows(), [true, true, false])
        // Without a scroll: more items, a wider window, then fewer items than fill it.
        reach.length = 3200
        XCTAssertEqual(arrows(), [true, true, true])
        reach.view = 1300
        XCTAssertEqual(arrows(), [true, true, false])
        reach.length = 1304
        XCTAssertFalse(reach.isLong)
        reach.length = 1305
        XCTAssertTrue(reach.isLong)
    }

    /// A scroll that changes neither arrow has nobody draw anything again.
    func testOnlyAChangeOfAnArrowIsAnnounced() {
        let reach = RowReach()
        reach.view = 1000
        reach.length = 3000
        reach.offset = 500
        nonisolated(unsafe) var told = 0
        func watch() { withObservationTracking { _ = (reach.isLong, reach.canGoBack, reach.canGoForward) } onChange: { told += 1 } }
        watch()
        for offset in stride(from: 500.0, to: 1990, by: 10) { reach.offset = offset }
        XCTAssertEqual(told, 0)
        reach.offset = 2000
        XCTAssertEqual(told, 1)
    }
}
#endif
