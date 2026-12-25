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
    private func show(_ server: FakeServer, _ name: String = "whole", first: String? = "small", isSettled: Bool, isCovered: Bool = false, isTurned: Bool = false, on model: ArtModel? = nil) {
        let url = server.url.appending(path: folder)
        let drawing = ArtDrawing(screen: isTurned ? CGSize(width: 130, height: 60) : CGSize(width: 60, height: 130), art: isTurned ? CGSize(width: 130, height: 60) : CGSize(width: 60, height: 91), isTall: !isTurned)
        (model ?? self.model).show(url.appending(path: name), first: first.map { url.appending(path: $0) }, hash: nil, drawing: drawing, isCovered: isCovered, isSettled: isSettled) { [weak self] in self?.failed.append($0) }
    }

    private func isShown(_ width: Int) async -> Bool { await eventually(within: 5) { self.model.art?.width == width && self.model.steps.count == ArtDrawing.steps.count } }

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
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(model.art?.width, small)
        XCTAssertEqual(failed, [])
        // The page comes to the front again once the server is well.
        isBroken.withLock { $0 = false }
        show(server, isSettled: true)
        let isSharp = await isShown(whole)
        XCTAssertTrue(isSharp)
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

    /// On the page itself, where the art is taken away once the server turns out not to have it.
    func testThePageStaysLitWhenOnlyTheSmallPictureFails() async throws {
        let whole = Self.picture(1920, 0.5)
        let server = try FakeServer { request in
            guard request.path.contains("/Images/") else { return .json("{}") }
            return request.query["maxWidth"] == "3840" ? .data(whole) : .status(500)
        }
        let app = AppModel(defaults: UserDefaults(suiteName: "tests.art")!)
        app.accounts.add(try JSONDecoder.jellyfin.decode(AuthResult.self, from: Data(#"{"AccessToken":"t","User":{"Id":"me","Name":"Test"}}"#.utf8)),
                         info: try JSONDecoder.jellyfin.decode(PublicInfo.self, from: Data(#"{"Id":"art","Version":"12.4.0"}"#.utf8)), url: server.url, others: [])
        defer { app.accounts.signOut(app.accounts.current!) }
        var item = Item(id: folder, name: "Film", type: "Movie")
        item.backdropImageTags = ["tag"]
        let window = UIWindow(windowScene: try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first))
        defer { window.isHidden = true }
        window.rootViewController = UIHostingController(rootView: Backdrop(item: item, frost: Frost(), art: model).environment(app).environment(\.metrics, Metrics(width: 300, height: 600)))
        window.isHidden = false
        let isThere = await eventually(within: 5) { self.model.steps.count == ArtDrawing.steps.count }
        XCTAssertTrue(isThere)
        try await Task.sleep(for: .milliseconds(200))
        func isLit(_ view: UIView) -> Bool { view is ArtStage || view.subviews.contains(where: isLit) }
        XCTAssertTrue(isLit(window))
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
}
#endif
