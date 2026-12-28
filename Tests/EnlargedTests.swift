import SwiftUI
import XCTest
@testable import Bloom

/// Pictures that grow out of their place on a page, and zooming in on them.
final class EnlargedTests: XCTestCase {
    private let window = CGSize(width: 1000, height: 800)

    /// Where a point of the picture, as large as it gets, ends up in the window.
    private func seen(_ point: CGPoint, _ lie: Lie) -> CGPoint {
        CGPoint(x: window.width / 2 + lie.offset.width + (point.x - lie.size.width / 2) * lie.scale, y: window.height / 2 + lie.offset.height + (point.y - lie.size.height / 2) * lie.scale)
    }

    private func seenCrop(_ lie: Lie) -> CGRect {
        let a = seen(CGPoint(x: lie.crop.minX, y: lie.crop.minY), lie), b = seen(CGPoint(x: lie.crop.maxX, y: lie.crop.maxY), lie)
        return CGRect(x: a.x, y: a.y, width: b.x - a.x, height: b.y - a.y)
    }

    private func assertEqual(_ a: CGRect, _ b: CGRect, line: UInt = #line) {
        for (x, y) in [(a.minX, b.minX), (a.minY, b.minY), (a.width, b.width), (a.height, b.height)] { XCTAssertEqual(x, y, accuracy: 0.001, line: line) }
    }

    func testItFillsTheWindowWithoutLosingAnything() {
        let tall = Lie(picture: CGSize(width: 200, height: 400), in: window), wide = Lie(picture: CGSize(width: 4000, height: 1000), in: window)
        XCTAssertEqual(tall.size, CGSize(width: 400, height: 800))
        XCTAssertEqual(wide.size, CGSize(width: 1000, height: 250))
        XCTAssertEqual(tall.crop, CGRect(x: 0, y: 0, width: 400, height: 800))
        XCTAssertEqual(tall.scale, 1)
    }

    func testItStartsExactlyOverItsPlace() {
        let place = CGRect(x: 60, y: 90, width: 200, height: 300)
        for picture in [CGSize(width: 600, height: 900), CGSize(width: 600, height: 1200), CGSize(width: 1600, height: 900), CGSize(width: 50, height: 50)] {
            for isFromTop in [true, false] {
                let lie = Lie(picture: picture, in: window, over: place, radius: 7, isFromTop: isFromTop)
                assertEqual(seenCrop(lie), place)
                XCTAssertEqual(lie.radius * lie.scale, 7, accuracy: 0.001)
                XCTAssertTrue(CGRect(origin: .zero, size: lie.size).insetBy(dx: -0.001, dy: -0.001).contains(lie.crop))
            }
        }
    }

    /// The page shows a portrait's head and cuts off the foot, and the picture has to do the same on its way.
    func testAPortraitKeepsItsHead() {
        let place = CGRect(x: 0, y: 0, width: 200, height: 300), long = CGSize(width: 600, height: 1500)
        XCTAssertEqual(Lie(picture: long, in: window, over: place, radius: 0, isFromTop: true).crop.minY, 0)
        let middle = Lie(picture: long, in: window, over: place, radius: 0, isFromTop: false)
        XCTAssertEqual(middle.crop.midY, middle.size.height / 2, accuracy: 0.001)
    }

    func testARoundPictureStartsRound() {
        let lie = Lie(picture: CGSize(width: 900, height: 600), in: window, over: CGRect(x: 10, y: 10, width: 120, height: 120), radius: 60, isFromTop: false)
        XCTAssertEqual(lie.crop.width, lie.crop.height, accuracy: 0.001)
        XCTAssertEqual(lie.radius, lie.crop.width / 2, accuracy: 0.001)
    }

    /// Up and down it's thrown away, and to the right a swipe goes back everywhere else.
    func testWhatPutsThePictureBack() {
        func isAway(_ x: CGFloat, _ y: CGFloat, thrown: CGFloat = 1) -> Bool { EnlargedView.isAway(CGSize(width: x, height: y), CGSize(width: x * thrown, height: y * thrown)) }
        for way in [(0.0, 100.0), (0, -100), (100, 0), (100, 30)] { XCTAssertTrue(isAway(way.0, way.1), "\(way)") }
        for way in [(0.0, 60.0), (0, -60), (60, 0), (-100, 0), (-100, 30), (0, 0)] { XCTAssertFalse(isAway(way.0, way.1), "\(way)") }
        // A quick flick has further to go than the finger.
        XCTAssertTrue(isAway(60, 0, thrown: 5))
        XCTAssertFalse(isAway(-60, 0, thrown: 5))
    }

    /// Whatever the pointer or the fingers are on stays under them.
    func testZoomingGoesToThePointer() {
        let point = CGPoint(x: 180, y: -120)
        func under(_ zoom: Zoom) -> CGPoint { CGPoint(x: (point.x - zoom.offset.width) / zoom.scale, y: (point.y - zoom.offset.height) / zoom.scale) }
        var zoom = Zoom().by(2.5, from: point, to: point)
        XCTAssertEqual(zoom.scale, 2.5)
        XCTAssertEqual(under(zoom).x, 180, accuracy: 0.001)
        XCTAssertEqual(under(zoom).y, -120, accuracy: 0.001)
        zoom = zoom.by(1.4, from: point, to: point)
        XCTAssertEqual(under(zoom).x, 180, accuracy: 0.001)
        // Two fingers that move along take the picture with them.
        let moved = Zoom().by(1, from: point, to: CGPoint(x: 200, y: -100))
        XCTAssertEqual(moved.offset, CGSize(width: 20, height: 20))
    }

    func testZoomingHasItsLimits() {
        XCTAssertEqual(Zoom().by(100, from: .zero, to: .zero).scale, Zoom.most)
        XCTAssertEqual(Zoom().by(0.2, from: .zero, to: .zero).scale, 1)
        XCTAssertEqual(Zoom().by(0.7, from: .zero, to: .zero, least: 0.5).scale, 0.7)
    }

    func testAZoomedPictureStaysInTheWindow() {
        let portrait = CGSize(width: 500, height: 800)
        // At twice its size it's as wide as the window, so it can only go up and down.
        let held = Zoom(scale: 2, offset: CGSize(width: 300, height: 900)).held(portrait, in: window)
        XCTAssertEqual(held.offset, CGSize(width: 0, height: 400))
        XCTAssertEqual(Zoom(scale: 4, offset: CGSize(width: -9999, height: 0)).held(portrait, in: window).offset, CGSize(width: -500, height: 0))
        XCTAssertEqual(Zoom(scale: 1, offset: CGSize(width: 5, height: 5)).held(portrait, in: window), Zoom())
    }

    func testTheBestPictureIsTheSameOneWithoutASize() {
        let client = JellyfinClient(base: URL(string: "http://a/jellyfin")!), small = client.imageURL("1", .primary, tag: "a+b", width: 900, fill: false)
        XCTAssertEqual(Artwork.best(small), client.imageURL("1", .primary, tag: "a+b"))
        XCTAssertEqual(Artwork.best(client.imageURL("1", .primary, tag: "a", width: 90, height: 60)), client.imageURL("1", .primary, tag: "a"))
        let file = URL(fileURLWithPath: "/tmp/cover.jpg")
        XCTAssertEqual(Artwork.best(file), file)
        // People and titles that aren't in the library have theirs from TMDB.
        XCTAssertEqual(Artwork.best(URL(string: "https://image.tmdb.org/t/p/w780/face.jpg")!).absoluteString, "https://image.tmdb.org/t/p/original/face.jpg")
    }

    #if os(macOS)
    private func picture(_ width: Int) throws -> (image: CGImage, data: Data) {
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: width, bitsPerComponent: 8, bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let image = try XCTUnwrap(context.makeImage()), data = try XCTUnwrap(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
        return (image, data)
    }

    /// The covers of a page and the one that's open large wait for the connection for as long as they're on the screen.
    @MainActor func testPicturesOnTheScreenComeOnceTheConnectionIsBack() async throws {
        let small = try picture(40).image, large = try picture(400).data, start = Date()
        let server = try FakeServer { _ in start.timeIntervalSinceNow > -1.5 ? .cut(large, after: 10) : .data(large) }
        let cover = server.url.appending(path: UUID().uuidString), best = server.url.appending(path: UUID().uuidString), model = AppModel(defaults: try XCTUnwrap(UserDefaults(suiteName: "tests.enlarged")))
        let enlarged = Enlarged(title: "Cover", image: small, best: best, radius: 7, isFromTop: false, spot: model) { CGRect(x: 10, y: 10, width: 40, height: 40) }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 400), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentViewController = NSHostingController(rootView: ZStack { Picture(url: cover); EnlargedView(enlarged) }.environment(model))
        for url in [cover, best] {
            let came = await eventually { window.contentView?.layoutSubtreeIfNeeded(); return ImageLoader.cached(url)?.width == 400 }
            XCTAssertTrue(came, "asked \(server.requests.count) times")
        }
        window.contentViewController = nil
    }
    #endif
}
