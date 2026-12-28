#if os(iOS)
import os
import SwiftUI
import XCTest
@testable import Bloom

/// The art behind a title's page, whichever of its two pictures and the page itself is ready first.
@MainActor final class ArtTests: XCTestCase {
    /// Holds back the small picture until a test lets it go, and nothing else is answered before that.
    private let gate = DispatchSemaphore(value: 0)
    private let model = ArtModel()
    private var failed: [URL] = []
    /// At three pixels to a point the whole picture is cut to 180 pixels across. The small one stays as wide as it is.
    private let small = 96, whole = Int(60 * UIScreen.main.scale)

    nonisolated private static func picture(_ width: Int, _ gray: CGFloat) -> Data {
        let context = CGContext(data: nil, width: width, height: width * 9 / 16, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(CGColor(srgbRed: gray, green: gray, blue: gray, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: width))
        return UIImage(cgImage: context.makeImage()!).pngData()!
    }

    /// - Parameters:
    ///   - holds: whether the small picture waits for the gate.
    ///   - fails: which pictures there's an error for, asked anew each time.
    private func server(holds: Bool = false, fails: @escaping @Sendable (String) -> Bool = { _ in false }) throws -> FakeServer {
        let small = Self.picture(96, 0.5), whole = Self.picture(960, 0.5), other = Self.picture(960, 1), gate = gate
        return try FakeServer { request in
            let name = String(request.path.split(separator: "/").last ?? "")
            if holds, name == "small" { gate.wait() }
            return fails(name) ? .status(500) : .data(name == "small" ? small : name == "other" ? other : whole)
        }
    }

    private func asked(_ server: FakeServer) -> [String] { server.requests.map { String($0.path.split(separator: "/").last ?? "") } }

    /// Every test has addresses of its own, so none finds what another left behind.
    private let folder = UUID().uuidString
    private func show(_ server: FakeServer, _ name: String = "whole", first: String? = "small", hash: String? = nil, isSettled: Bool, isCovered: Bool = false, isTurned: Bool = false, on model: ArtModel? = nil) {
        let url = server.url.appending(path: folder)
        let drawing = ArtDrawing(screen: isTurned ? CGSize(width: 130, height: 60) : CGSize(width: 60, height: 130), art: isTurned ? CGSize(width: 130, height: 60) : CGSize(width: 60, height: 91), isTall: !isTurned)
        (model ?? self.model).show(url.appending(path: name), first: first.map { url.appending(path: $0) }, hash: hash, drawing: drawing, isCovered: isCovered, isSettled: isSettled) { [weak self] in self?.failed.append($0) }
    }

    private func isShown(_ width: Int) async -> Bool { await eventually { self.model.art?.width == width && self.model.steps.count == ArtDrawing.steps.count } }

    // MARK: Which comes first

    func testTheWholePictureComesWhenThePageSettlesBeforeTheSmallOneIsIn() async throws {
        let server = try server(holds: true)
        show(server, isSettled: false)
        let isAsked = await eventually { self.asked(server) == ["small"] }
        XCTAssertTrue(isAsked)
        show(server, isSettled: true)
        XCTAssertNil(model.art)
        gate.signal()
        let isSharp = await isShown(whole)
        XCTAssertTrue(isSharp)
        XCTAssertEqual(asked(server), ["small", "whole"])
    }

    func testTheWholePictureWaitsUntilThePageHasSettled() async throws {
        let server = try server()
        show(server, isSettled: false)
        let isThere = await isShown(small)
        XCTAssertTrue(isThere)
        // However often the page is drawn on the way.
        for _ in 0 ..< 5 { show(server, isSettled: false); try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertEqual(asked(server), ["small"])
        show(server, isSettled: true)
        let isSharp = await isShown(whole)
        XCTAssertTrue(isSharp)
        // Coming back to a page that's complete asks for nothing.
        show(server, isSettled: true)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(asked(server), ["small", "whole"])
    }

    func testAPageThatsClosedBeforeTheSmallPictureIsInAsksForNoMore() async throws {
        let server = try server(holds: true)
        var closing: ArtModel? = ArtModel()
        show(server, isSettled: false, on: closing)
        let isAsked = await eventually { self.asked(server) == ["small"] }
        XCTAssertTrue(isAsked)
        show(server, isSettled: true, on: closing)
        weak let closed = closing
        closing = nil
        gate.signal()
        let isGone = await eventually { closed == nil }
        XCTAssertTrue(isGone)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(asked(server), ["small"])
    }

    func testAPageUnderFrostNeedsOnlyTheSmallPicture() async throws {
        let server = try server(holds: true)
        show(server, isSettled: false, isCovered: true)
        let isAsked = await eventually { self.asked(server) == ["small"] }
        XCTAssertTrue(isAsked)
        show(server, isSettled: true, isCovered: true)
        gate.signal()
        let isThere = await isShown(small)
        XCTAssertTrue(isThere)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(asked(server), ["small"])
    }

    // MARK: Changes on the way

    func testTurningTheDeviceBeforeTheSmallPictureIsInFillsTheNewShape() async throws {
        let server = try server(holds: true)
        show(server, isSettled: false)
        let isAsked = await eventually { self.asked(server) == ["small"] }
        XCTAssertTrue(isAsked)
        show(server, isSettled: true)
        show(server, isSettled: true, isTurned: true)
        gate.signal()
        let isSharp = await isShown(Int(130 * UIScreen.main.scale))
        XCTAssertTrue(isSharp)
        XCTAssertEqual(asked(server), ["small", "whole"])
    }

    /// The upright cut has only the dark middle of this picture, and the frost of the turned page has its bright sides.
    func testTurningTheDeviceMakesNothingFromTheOldCut() async throws {
        let context = CGContext(data: nil, width: 960, height: 540, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        for x in [0, 710] { context.fill(CGRect(x: x, y: 0, width: 250, height: 540)) }
        let sides = UIImage(cgImage: context.makeImage()!).pngData()!
        let server = try FakeServer { _ in .data(sides) }
        show(server, isSettled: true)
        let isSharp = await isShown(whole)
        XCTAssertTrue(isSharp)
        // Neither picture is in memory any more.
        ImageLoader.forget()
        show(server, isSettled: true, isTurned: true)
        let isTurned = await isShown(Int(130 * UIScreen.main.scale))
        XCTAssertTrue(isTurned)
        let step = try XCTUnwrap(model.steps[0])
        XCTAssertGreaterThan(step.brightness(in: CGRect(x: 0, y: 0, width: 0.1, height: 1)), step.brightness(in: CGRect(x: 0.45, y: 0, width: 0.1, height: 1)) + 0.1)
    }

    func testAnotherPictureUnderTheSamePageTakesOverCompletely() async throws {
        let server = try server()
        show(server, isSettled: true)
        let isSharp = await isShown(whole)
        XCTAssertTrue(isSharp)
        let before = try XCTUnwrap(model.steps[3]?.brightness(in: CGRect(x: 0, y: 0, width: 1, height: 1)))
        show(server, "other", first: nil, isSettled: true)
        let isOther = await eventually { (self.model.steps.last??.brightness(in: CGRect(x: 0, y: 0, width: 1, height: 1)) ?? 0) > before + 0.02 }
        XCTAssertTrue(isOther)
        XCTAssertEqual(try XCTUnwrap(model.art).brightness(in: CGRect(x: 0, y: 0, width: 1, height: 1)), 1, accuracy: 0.02)
    }

    // MARK: When one of them fails

    func testTheSmallPictureStaysWhenTheWholeOneFailsAndItIsTriedAgain() async throws {
        let isBroken = OSAllocatedUnfairLock(initialState: true)
        let server = try server(holds: true) { name in name == "whole" && isBroken.withLock { $0 } }
        show(server, isSettled: false)
        let isAsked = await eventually { self.asked(server) == ["small"] }
        XCTAssertTrue(isAsked)
        show(server, isSettled: true)
        gate.signal()
        let hasTried = await eventually { self.asked(server) == ["small", "whole"] }
        XCTAssertTrue(hasTried)
        // Another page goes over it, which isn't a reason to try again.
        for _ in 0 ..< 5 { show(server, isSettled: false); try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertEqual(asked(server), ["small", "whole"])
        XCTAssertEqual(model.art?.width, small)
        // The page comes to the front again once the server is well.
        isBroken.withLock { $0 = false }
        let isSharp = await eventually { self.show(server, isSettled: true); return self.model.art?.width == self.whole }
        XCTAssertTrue(isSharp)
        XCTAssertEqual(failed, [])
    }

    /// The connection may be back for the film that plays over it by then.
    func testTheWholePictureIsNotWaitedForUnderAnotherPage() async throws { try await expectNoWaitingUnderAnotherPage(failsBefore: true) }
    func testTheWholePictureIsNotWaitedForWhenItFailsUnderAnotherPage() async throws { try await expectNoWaitingUnderAnotherPage(failsBefore: false) }

    private func expectNoWaitingUnderAnotherPage(failsBefore: Bool) async throws {
        let isUp = OSAllocatedUnfairLock(initialState: false), small = Self.picture(96, 0.5), whole = Self.picture(960, 0.5)
        let server = try FakeServer { request in request.path.hasSuffix("small") ? .data(small) : isUp.withLock { $0 } ? .data(whole) : .after(0.3, .cut(whole, after: 10)) }
        func tries() -> Int { asked(server).filter { $0 == "whole" }.count }
        show(server, isSettled: true)
        let isAsked = await eventually(within: 5) { tries() >= 1 }
        XCTAssertTrue(isAsked)
        if failsBefore { try await Task.sleep(for: .milliseconds(700)) }
        show(server, isSettled: false)
        isUp.withLock { $0 = true }
        let before = await settled(tries)
        // The next try would be a second after the first failed.
        try await Task.sleep(for: .seconds(2))
        XCTAssertEqual(tries(), before)
        XCTAssertEqual(model.art?.width, self.small)
        show(server, isSettled: true)
        let isSharp = await isShown(self.whole)
        XCTAssertTrue(isSharp)
        XCTAssertEqual(failed, [])
    }

    /// The blurred preview alone isn't worth keeping a page lit for.
    func testAPageWithOnlyAPreviewSaysSoOnce() async throws {
        let server = try server { _ in true }
        show(server, hash: "LEHV6nWB2yk8pyo0adR*.7kCMdnj", isSettled: true)
        XCTAssertTrue(model.isPreview)
        let hasFailed = await eventually { self.failed.count == 1 }
        XCTAssertTrue(hasFailed)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(failed.count, 1)
        XCTAssertEqual(asked(server), ["small", "whole"])
    }

    func testTheWholePictureComesWhenTheSmallOneFails() async throws {
        let server = try server(holds: true) { $0 == "small" }
        show(server, isSettled: false)
        let isAsked = await eventually { self.asked(server) == ["small"] }
        XCTAssertTrue(isAsked)
        show(server, isSettled: true)
        gate.signal()
        let isSharp = await isShown(whole)
        XCTAssertTrue(isSharp)
        XCTAssertNotNil(model.veil)
        XCTAssertEqual(failed, [])
    }

    func testAPageWithoutEitherPictureSaysSo() async throws {
        let server = try server(holds: true) { _ in true }
        show(server, isSettled: false)
        let isAsked = await eventually { self.asked(server) == ["small"] }
        XCTAssertTrue(isAsked)
        show(server, isSettled: true)
        gate.signal()
        let hasFailed = await eventually { self.failed.count == 1 }
        XCTAssertTrue(hasFailed)
        XCTAssertNil(model.art)
    }

    // MARK: On the page itself

    @MainActor @Observable fileprivate final class Place {
        var isSettled = true
        var isActive = true
    }
    private struct Hosted: View {
        let place: Place, item: Item, art: ArtModel
        var body: some View { Backdrop(item: item, frost: Frost(), art: art).environment(\.isSettledPage, place.isSettled).environment(\.isActivePage, place.isActive) }
    }

    /// Shows the art of a film in a window, as its page does, for as long as the test runs.
    private func open(_ place: Place, holds: Bool = false, failsSmall: Bool = false, _ art: (@Sendable (_ isSmall: Bool, FakeServer.Reply) -> FakeServer.Reply)? = nil) throws -> (server: FakeServer, app: AppModel, window: UIWindow) {
        let small = Self.picture(960, 1), whole = Self.picture(1920, 1), gate = gate
        let server = try FakeServer { request in
            guard request.path.contains("/Images/") else { return .json("{}") }
            let isSmall = request.query["maxWidth"] == "960"
            if let art { return art(isSmall, .data(isSmall ? small : whole)) }
            guard isSmall else { return .data(whole) }
            if holds { gate.wait() }
            return failsSmall ? .status(500) : .data(small)
        }
        let app = AppModel(defaults: UserDefaults(suiteName: "tests.art")!)
        app.accounts.add(try JSONDecoder.jellyfin.decode(AuthResult.self, from: Data(#"{"AccessToken":"t","User":{"Id":"me","Name":"Test"}}"#.utf8)),
                         info: try JSONDecoder.jellyfin.decode(PublicInfo.self, from: Data(#"{"Id":"art","Version":"12.4.0"}"#.utf8)), url: server.url, others: [])
        var item = Item(id: folder, name: "Film", type: "Movie")
        item.backdropImageTags = ["tag"]
        let window = UIWindow(windowScene: try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first))
        window.rootViewController = UIHostingController(rootView: Hosted(place: place, item: item, art: model).environment(app).environment(\.metrics, Metrics(width: 300, height: 600)))
        window.isHidden = false
        addTeardownBlock { @MainActor in
            window.isHidden = true
            if let account = app.accounts.current { app.accounts.signOut(account) }
        }
        return (server, app, window)
    }

    private func widths(_ server: FakeServer) -> [String] { server.requests.filter { $0.path.contains("/Images/") }.compactMap { $0.query["maxWidth"] } }
    private func isLit(_ view: UIView) -> Bool { view is ArtStage || view.subviews.contains(where: isLit) }

    func testAPageThatComesToRestBeforeItsSmallPictureIsInGetsTheWholeOne() async throws {
        let place = Place()
        place.isSettled = false
        let page = try open(place, holds: true)
        let isAsked = await eventually { self.widths(page.server) == ["960"] }
        XCTAssertTrue(isAsked)
        place.isSettled = true
        try await Task.sleep(for: .milliseconds(200))
        gate.signal()
        let hasBoth = await eventually { self.widths(page.server) == ["960", "3840"] }
        XCTAssertTrue(hasBoth)
        let isSharp = await eventually { (self.model.art?.height ?? 0) > 540 }
        XCTAssertTrue(isSharp)
    }

    /// Under a film or another title, which need the connection for themselves.
    private func expectNothingBigUnderAnotherPage(failsSmall: Bool) async throws {
        let place = Place()
        place.isActive = false
        let page = try open(place, failsSmall: failsSmall)
        let isAsked = await eventually { self.widths(page.server).contains("960") }
        XCTAssertTrue(isAsked)
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertFalse(widths(page.server).contains("3840"))
        place.isActive = true
        let isSharp = await eventually { (self.model.art?.height ?? 0) > 540 }
        XCTAssertTrue(isSharp)
        XCTAssertEqual(widths(page.server).filter { $0 == "3840" }.count, 1)
    }

    func testAPageUnderAnotherAsksForNothingBig() async throws { try await expectNothingBigUnderAnotherPage(failsSmall: false) }
    func testAPageUnderAnotherAsksForNothingBigWithoutTheSmallPicture() async throws { try await expectNothingBigUnderAnotherPage(failsSmall: true) }

    func testThePageStaysLitWhenOnlyTheSmallPictureFails() async throws {
        let page = try open(Place(), failsSmall: true)
        let isThere = await eventually { self.model.steps.count == ArtDrawing.steps.count }
        XCTAssertTrue(isThere)
        // The clock and the arrow get their shade from the whole one then.
        let isShaded = await eventually { page.app.hasBrightArt }
        XCTAssertTrue(isShaded)
        XCTAssertTrue(isLit(page.window))
    }

    /// The server may only have been busy, so the small one is still waited for.
    func testThePageStaysLitWhileOnlyTheSmallPictureIsTurnedDown() async throws {
        let page = try open(Place()) { isSmall, picture in isSmall ? .status(503) : .after(0.5, picture) }
        let isOpen = await eventually { self.isLit(page.window) }
        XCTAssertTrue(isOpen)
        var wasDark = false
        let isShaded = await eventually(within: 5) { wasDark = wasDark || !self.isLit(page.window); return page.app.hasBrightArt }
        XCTAssertTrue(isShaded)
        let isSharp = await eventually(within: 5) { wasDark = wasDark || !self.isLit(page.window); return (self.model.art?.height ?? 0) > 540 }
        XCTAssertTrue(isSharp)
        XCTAssertFalse(wasDark)
    }

    /// Without either picture the page is dark. The small one is enough to light it up again.
    func testADarkPageShowsTheSmallPictureFirstOnceTheConnectionIsBack() async throws {
        let isUp = OSAllocatedUnfairLock(initialState: false)
        let page = try open(Place()) { isSmall, picture in !isUp.withLock { $0 } ? .status(503) : isSmall ? picture : .after(3, picture) }
        let isDark = await eventually { self.widths(page.server).contains("3840") && !self.isLit(page.window) }
        XCTAssertTrue(isDark)
        isUp.withLock { $0 = true }
        let isThere = await eventually { self.isLit(page.window) && self.model.art?.width == 960 }
        XCTAssertTrue(isThere)
        let isSharp = await eventually { (self.model.art?.height ?? 0) > 540 }
        XCTAssertTrue(isSharp)
    }

    func testADarkPageUnderAnotherAsksForNothingBig() async throws {
        let place = Place(), isUp = OSAllocatedUnfairLock(initialState: false)
        let page = try open(place) { _, picture in isUp.withLock { $0 } ? picture : .status(503) }
        func big() -> Int { widths(page.server).filter { $0 == "3840" }.count }
        let isDark = await eventually { big() > 0 && !self.isLit(page.window) }
        XCTAssertTrue(isDark)
        place.isActive = false
        let before = await settled(big)
        isUp.withLock { $0 = true }
        let isLight = await eventually { self.isLit(page.window) }
        XCTAssertTrue(isLight)
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(big(), before)
        place.isActive = true
        let isSharp = await eventually(within: 5) { (self.model.art?.height ?? 0) > 540 }
        XCTAssertTrue(isSharp)
    }
}
#endif
