#if os(macOS)
import SwiftUI
import XCTest
@testable import Bloom

/// Which pictures on a page are asked for first. The server keeps its answers back until a test lets go of them.
@MainActor final class CoversTests: XCTestCase {
    @Observable final class Shelves {
        var count = 0
        @ObservationIgnored var made = 0
    }
    /// The pictures a page opens with and rows of covers under them, of which one and a half fit into the window.
    private struct Page: View {
        let shelves: Shelves, model: AppModel, tag: String, picture: (String) -> URL
        var body: some View {
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 0) {
                    Picture(url: picture("top"), first: picture("small")).frame(height: 100)
                    Picture(url: picture("logo")).frame(height: 100)
                    ForEach(Array(0 ..< shelves.count), id: \.self) { number in
                        Row(data: [film(number)], cellWidth: 200, label: { RowTitle("Row \(number)") }) { item in shelves.made += 1; return Card(item: item, width: 200) }.frame(height: CoversTests.height)
                    }
                }
            }
            .environment(model).environment(\.metrics, Metrics(width: 1000, height: 600))
        }
        private func film(_ number: Int) -> Item {
            var film = Item(id: "\(number)", name: "Film \(number)", type: "Movie")
            film.imageTags = ["Primary": tag]
            return film
        }
    }
    nonisolated private static let height: CGFloat = 360

    private let hold = FakeServer.Hold()
    /// What goes first in the tests that need every connection taken.
    private let others = FakeServer.Hold()
    /// The big picture behind the page.
    private let top = FakeServer.Hold()
    /// A new one each time, because pictures stay on the disk.
    private let tag = UUID().uuidString
    private var server: FakeServer!
    private var model: AppModel!
    private var window: NSWindow!
    private let shelves = Shelves()

    override func setUp() async throws {
        // A busy Mac may stop a test for longer than the usual four seconds.
        ImageLoader.pagePatience = .seconds(600)
        let context = CGContext(data: nil, width: 20, height: 30, bitsPerComponent: 8, bytesPerRow: 80, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        let file = NSMutableData(), destination = CGImageDestinationCreateWithData(file, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!, nil)
        CGImageDestinationFinalize(destination)
        let picture = file as Data, hold = hold, others = others, top = top
        server = try FakeServer { $0.path.contains("lost") ? .status(503) : $0.path.contains("/Images/") ? .held(.data(picture), by: $0.path.contains("other") ? others : $0.path.contains("top") ? top : hold) : .json(#"{"Items":[]}"#) }
    }

    override func tearDown() async throws {
        ImageLoader.pagePatience = .seconds(4)
        for hold in [hold, others, top] { hold.release() }
        window?.contentView = nil
        window?.close()
        window = nil
        // This one comes after all the others, so none of them is still on its way to a server that's gone.
        _ = await ImageLoader.shared.image(picture("end"), .last)
        if let model { model.accounts.signOut(model.accounts.current!) }
        model = nil
        server = nil
    }

    private func picture(_ name: String) -> URL { server.url.appending(path: "Items/\(name)/Images/Primary").appending(queryItems: [URLQueryItem(name: "tag", value: tag)]) }
    /// Whose pictures were asked for, in the order that the server heard of them. The wider ones are fetched ahead for the pages of the films in view.
    private var asked: [String] { server.requests.filter { $0.path.contains("/Images/") && ["400", nil].contains($0.query["maxWidth"]) }.map { String($0.path.split(separator: "/")[1]) } }

    // MARK: A page

    private func turn() async { await withCheckedContinuation { done in DispatchQueue.main.async { CATransaction.flush(); DispatchQueue.main.async { done.resume() } } } }

    /// A page in a window that nobody sees. The rows come in once its own pictures have been asked for, or along with them when the page is known already.
    @discardableResult private func show(isKnown: Bool = false) async throws -> NSScrollView {
        func scroller(_ view: NSView) -> NSScrollView? { view as? NSScrollView ?? view.subviews.lazy.compactMap(scroller).first }
        let defaults = UserDefaults(suiteName: "tests.covers")!
        defaults.removePersistentDomain(forName: "tests.covers")
        model = AppModel(defaults: defaults)
        model.requests.port = 9
        let result = try JSONDecoder.jellyfin.decode(AuthResult.self, from: Data(#"{"AccessToken":"t","User":{"Id":"\#(UUID().uuidString)","Name":"Test"}}"#.utf8))
        model.accounts.add(result, info: try JSONDecoder.jellyfin.decode(PublicInfo.self, from: Data(#"{"Id":"covers","Version":"12.4.0"}"#.utf8)), url: server.url, others: [])
        let urls = Dictionary(uniqueKeysWithValues: ["top", "small", "logo"].map { ($0, picture($0)) })
        if isKnown { shelves.count = 20 }
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 700), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: Page(shelves: shelves, model: model, tag: tag) { urls[$0]! })
        window.contentView?.layoutSubtreeIfNeeded()
        for _ in 0 ..< 5 { await turn() }
        shelves.count = 20
        for _ in 0 ..< 5 { await turn() }
        return try XCTUnwrap(window.contentView.flatMap(scroller))
    }
    private func scroll(_ view: NSScrollView, to y: CGFloat) async {
        view.contentView.scroll(to: NSPoint(x: 0, y: y))
        view.reflectScrolledClipView(view.contentView)
        for _ in 0 ..< 3 { await turn() }
    }
    /// So far down that this row is at the top.
    private func place(of row: Int) -> CGFloat { 200 + CGFloat(row) * Self.height }

    /// All of them used to ask at once, so on a slow line the picture on top waited for covers that nobody could see.
    func testWhatsOnTheScreenIsAskedForFirst() async throws {
        try await show()
        let isThere = await eventually { self.asked.count >= 5 }
        XCTAssertTrue(isThere)
        XCTAssertEqual(asked.sorted(), ["0", "1", "logo", "small", "top"])
        hold.release()
        top.release()
        let isAll = await eventually { self.asked.count == 23 }
        XCTAssertTrue(isAll, "\(asked)")
    }

    private func onlyTheBigPictureIsMissing(isKnown: Bool) async throws {
        hold.release()
        try await show(isKnown: isKnown)
        let isThere = await eventually { self.asked.count >= 5 }
        XCTAssertTrue(isThere)
        // By the time these are here, so is everything else on the screen, and there's room for more.
        for number in 0 ..< 5 { _ = await ImageLoader.shared.image(picture("then\(number)")) }
        XCTAssertEqual(asked.filter { !$0.contains("then") }.sorted(), ["0", "1", "logo", "small", "top"])
        top.release()
        let isAll = await eventually { self.asked.count == 28 }
        XCTAssertTrue(isAll, "\(asked)")
    }
    func testCoversFurtherDownWaitForThePagesOwnPicture() async throws { try await onlyTheBigPictureIsMissing(isKnown: false) }
    func testTheyWaitOnAPageThatsKnownAlready() async throws { try await onlyTheBigPictureIsMissing(isKnown: true) }

    func testARowThatComesIntoViewIsAskedForAtOnce() async throws {
        let view = try await show()
        _ = await eventually { self.asked.count >= 5 }
        await scroll(view, to: place(of: 6))
        // The server hasn't answered anything yet.
        let isThere = await eventually { self.asked.contains("6") }
        XCTAssertTrue(isThere, "\(asked)")
        XCTAssertFalse(asked.contains("12"))
    }

    func testARowThatWasOnlyScrolledPastComesAfterTheOneInView() async throws {
        for number in 0 ..< 12 { let url = picture("other\(number)"); Task { await ImageLoader.shared.image(url) } }
        // As many as go at once to one server. The last two have a place too, so nothing else starts.
        _ = await eventually { self.asked.count == 10 }
        let view = try await show()
        await scroll(view, to: place(of: 15))
        await scroll(view, to: place(of: 8))
        for hold in [hold, others, top] { hold.release() }
        let isAll = await eventually { self.asked.count == 35 }
        XCTAssertTrue(isAll, "\(asked)")
        XCTAssertLessThan(try XCTUnwrap(asked.firstIndex(of: "8")), try XCTUnwrap(asked.firstIndex(of: "15")), "\(asked)")
    }

    func testAPageIsntDrawnAgainAsItsRowsComeAndGo() async throws {
        hold.release()
        top.release()
        let view = try await show()
        _ = await eventually { self.asked.count == 23 }
        for _ in 0 ..< 20 { await turn() }
        let before = shelves.made
        for step in Array(0 ... 40) + Array((0 ... 40).reversed()) { await scroll(view, to: CGFloat(step) * 150) }
        XCTAssertEqual(shelves.made, before)
    }

    // MARK: The line

    func testWhatsFurtherDownLeavesTheConnectionToThePictureAPageOpensWith() async throws {
        let loader = ImageLoader(configuration: .ephemeral), page = picture("page"), now = picture("now")
        Task { await loader.image(page, .page) }
        _ = await eventually { self.asked == ["page"] }
        await loader.fetch([picture("below")], .soon)
        Task { await loader.image(now) }
        _ = await eventually { self.asked.count == 2 }
        XCTAssertEqual(asked, ["page", "now"])
        hold.release()
        let isThere = await eventually { self.asked.last == "below" }
        XCTAssertTrue(isThere, "\(asked)")
    }

    /// The small version and the logo may be stuck with it, and then there'd be no place left.
    func testAPageWhosePicturesNeverComeHoldsNothingUpForLong() async throws {
        ImageLoader.pagePatience = .milliseconds(300)
        let loader = ImageLoader(configuration: .ephemeral), page = picture("page"), rest = [picture("small"), picture("logo")]
        Task { await loader.image(page, .page) }
        for url in rest { Task { await loader.image(url) } }
        _ = await eventually { self.asked.count == 3 }
        await loader.fetch([picture("below")], .soon)
        let isThere = await eventually { self.asked.last == "below" }
        XCTAssertTrue(isThere, "\(asked)")
    }

    /// It's asked for again until the server has it, and that may be never. Meanwhile it isn't on its way.
    func testABigPictureWhoseConnectionFailedHoldsNothingUp() async throws {
        let loader = ImageLoader(configuration: .ephemeral), page = picture("lost")
        let opening = Task { await loader.image(page, .page, unreached: {}) }
        defer { opening.cancel() }
        _ = await eventually { !self.asked.isEmpty }
        await loader.fetch([picture("below")], .soon)
        let isThere = await eventually { self.asked.contains("below") }
        XCTAssertTrue(isThere, "\(asked)")
    }

    /// In picture in picture someone goes on browsing.
    func testCoversFurtherDownStillComeWhileAVideoPlays() async throws {
        hold.release()
        let loader = ImageLoader(configuration: .ephemeral)
        await loader.rest(true)
        await loader.fetch([picture("ahead")], .soon)
        let image = await loader.image(picture("cover"), .soon)
        XCTAssertNotNil(image)
        XCTAssertEqual(asked, ["cover"])
        await loader.rest(false)
        let isThere = await eventually { self.asked == ["cover", "ahead"] }
        XCTAssertTrue(isThere, "\(asked)")
    }
}
#endif
