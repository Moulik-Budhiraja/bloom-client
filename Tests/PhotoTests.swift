import SwiftUI
import XCTest
@testable import Bloom

/// Stands in for the server. Every answer waits until the test gives it.
@MainActor private final class Line {
    private(set) var asked: [String] = [], stopped: [String] = []
    private var waiting: [(name: String, number: Int, reply: CheckedContinuation<CGImage?, Never>)] = []
    var open: [String] { waiting.map(\.name) }

    func photo(_ url: URL) async -> CGImage? {
        let name = url.lastPathComponent, number = asked.count
        asked.append(name)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { reply in
                waiting.append((name, number, reply))
                if Task.isCancelled { stop(number) }
            }
        } onCancel: { Task { @MainActor in self.stop(number) } }
    }

    private func stop(_ number: Int) {
        guard let place = waiting.firstIndex(where: { $0.number == number }) else { return }
        stopped.append(waiting[place].name)
        waiting.remove(at: place).reply.resume(returning: nil)
    }

    /// Without a width the photo doesn't come.
    func answer(_ name: String, width: Int?) {
        guard let place = waiting.firstIndex(where: { $0.name == name }) else { return XCTFail("nobody asked for \(name)") }
        waiting.remove(at: place).reply.resume(returning: width.map { PhotoTests.picture($0) })
    }
}

@MainActor @Observable private final class Closer { var by = 1.0 }

/// Looking through photos.
@MainActor final class PhotoTests: XCTestCase {
    nonisolated static func picture(_ width: Int) -> CGImage {
        CGContext(data: nil, width: width, height: width * 2 / 3, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!.makeImage()!
    }

    private let line = Line()
    private lazy var photos = NearPhotos { [line] in await line.photo($0) }
    private func copy(_ photo: Int, _ width: Int) -> NearPhotos.Copy { .init(id: "\(photo)", width: width, url: URL(string: "http://photos/\(photo)-\(width)")!) }
    /// Looks at a photo as large as the screen, among many.
    private func look(at photo: Int, isZoomed: Bool = false, fetchesNext: Bool = true) -> Task<Void, Never> {
        Task { await photos.look(at: [copy(photo, 1280)] + (isZoomed ? [copy(photo, 3840)] : []), first: copy(photo, 400), next: [copy(photo + 1, 1280), copy(photo - 1, 1280)], fetchesNext: fetchesNext) }
    }
    private func asks(_ names: String..., file: StaticString = #filePath, line place: UInt = #line) async {
        let isSo = await eventually { Set(line.open) == Set(names) }
        XCTAssertTrue(isSo, "\(line.open) instead of \(names)", file: file, line: place)
    }
    /// What a task comes to. One that never ends fails here, and doesn't keep the whole run waiting.
    private func end<T: Sendable>(of task: Task<T, Never>, file: StaticString = #filePath, line place: UInt = #line) async -> T {
        let limit = Task {
            try? await Task.sleep(for: .seconds(10))
            guard !Task.isCancelled else { return }
            XCTFail("it never ends", file: file, line: place)
            task.cancel()
            photos.stop()
        }
        defer { limit.cancel() }
        return await task.value
    }
    private func width(_ photo: Int) -> Int? { photos.here["\(photo)"]?.image.width }

    func testTheNextOnesComeAfterTheOneOnTheScreen() async {
        let looking = look(at: 5)
        await asks("5-400", "5-1280")
        line.answer("5-400", width: 400)
        let isThere = await eventually { self.width(5) == 400 }
        XCTAssertTrue(isThere)
        await asks("5-1280")
        line.answer("5-1280", width: 1280)
        await asks("6-1280")
        XCTAssertEqual(width(5), 1280)
        line.answer("6-1280", width: 1280)
        await asks("4-1280")
        line.answer("4-1280", width: 1280)
        await end(of: looking)
        XCTAssertEqual(line.asked, ["5-400", "5-1280", "6-1280", "4-1280"])
        // The next one is there at once, and only what's next to it stays.
        let next = look(at: 6)
        await asks("7-1280")
        XCTAssertEqual(width(6), 1280)
        XCTAssertNil(width(4))
        next.cancel()
    }

    func testTheNextOnesStayButArentFetchedWhenTheyWouldCostData() async {
        let looking = look(at: 5)
        await asks("5-400", "5-1280")
        line.answer("5-1280", width: 1280)
        await asks("6-1280")
        line.answer("6-1280", width: 1280)
        await asks("4-1280")
        looking.cancel()
        let metered = look(at: 6, fetchesNext: false)
        await end(of: metered)
        XCTAssertEqual(width(6), 1280)
        XCTAssertEqual(width(5), 1280)
        XCTAssertEqual(line.asked, ["5-400", "5-1280", "6-1280", "4-1280"])
    }

    func testASmallCopyThatComesLateChangesNothing() async {
        let looking = look(at: 5)
        await asks("5-400", "5-1280")
        line.answer("5-1280", width: 1280)
        await asks("6-1280")
        XCTAssertEqual(line.stopped, ["5-400"])
        XCTAssertEqual(width(5), 1280)
        looking.cancel()
    }

    func testFlickingThroughFiftyLeavesNothingBehind() async {
        for photo in 1 ... 50 {
            let looking = look(at: photo)
            try? await Task.sleep(for: .milliseconds(20))
            looking.cancel()
        }
        let last = look(at: 51)
        await asks("51-400", "51-1280")
        XCTAssertLessThan(line.asked.count, 20)
        XCTAssertEqual(photos.here.count, 0)
        // And closing the viewer ends that too.
        last.cancel()
        photos.stop()
        await asks()
    }

    func testAPhotoOnItsWayAheadIsWaitedFor() async {
        let looking = look(at: 5)
        await asks("5-400", "5-1280")
        line.answer("5-1280", width: 1280)
        await asks("6-1280")
        looking.cancel()
        let next = look(at: 6)
        await asks("6-400", "6-1280")
        XCTAssertEqual(line.asked.filter { $0 == "6-1280" }.count, 1)
        next.cancel()
    }

    func testZoomingInBringsTheWholePicture() async {
        let looking = look(at: 5, isZoomed: true)
        await asks("5-400", "5-1280")
        line.answer("5-1280", width: 1280)
        await asks("5-3840")
        XCTAssertEqual(width(5), 1280)
        // Zooming out again before it's in ends it.
        looking.cancel()
        let small = look(at: 5)
        await asks("6-1280")
        small.cancel()
        let again = look(at: 5, isZoomed: true)
        await asks("5-3840", "6-1280")
        line.answer("5-3840", width: 2622)
        let isWhole = await eventually { self.width(5) == 2622 }
        XCTAssertTrue(isWhole)
        again.cancel()
    }

    func testThereIsNothingSharperThanTheOriginal() async {
        let looking = look(at: 5, isZoomed: true)
        await asks("5-400", "5-1280")
        line.answer("5-1280", width: 800)
        await asks("6-1280")
        XCTAssertFalse(line.asked.contains("5-3840"))
        looking.cancel()
    }

    func testOneThatDidntComeIsAskedForAgain() async {
        let looking = look(at: 5)
        await asks("5-400", "5-1280")
        line.answer("5-400", width: nil)
        line.answer("5-1280", width: nil)
        await asks("6-1280")
        line.answer("6-1280", width: nil)
        await asks("4-1280")
        line.answer("4-1280", width: nil)
        await asks("5-400", "5-1280")
        line.answer("5-1280", width: 1280)
        let isThere = await eventually { self.width(5) == 1280 }
        XCTAssertTrue(isThere)
        looking.cancel()
    }

    // MARK: The slideshow

    private func goOn(from place: Int, of count: Int, stay: Duration) -> Task<Int?, Never> { Task { await photos.next(after: place, of: count, stay: stay) { copy($0, 1280) } } }

    func testASlideshowWaitsForTheNextPhoto() async {
        let start = ContinuousClock.now, next = goOn(from: 1, of: 3, stay: .milliseconds(400))
        await asks("1-1280")
        line.answer("1-1280", width: 1280)
        await asks("2-1280")
        // Long after its time the next one still isn't in.
        try? await Task.sleep(for: .milliseconds(600))
        XCTAssertEqual(line.open, ["2-1280"])
        line.answer("2-1280", width: 1280)
        let place = await end(of: next)
        XCTAssertEqual(place, 2)
        XCTAssertGreaterThan(start.duration(to: .now), .milliseconds(600))
        // And one that's in at once doesn't make it go faster. After the last one it starts over.
        let again = ContinuousClock.now, first = goOn(from: 2, of: 3, stay: .milliseconds(400))
        await asks("0-1280")
        line.answer("0-1280", width: 1280)
        let start2 = await end(of: first)
        XCTAssertEqual(start2, 0)
        XCTAssertGreaterThanOrEqual(again.duration(to: .now), .milliseconds(400))
    }

    func testASlideshowPassesOverABrokenPhotoAndGoesOnAfterAnOutage() async {
        let next = goOn(from: 1, of: 9, stay: .milliseconds(100))
        await asks("1-1280")
        line.answer("1-1280", width: 1280)
        await asks("2-1280")
        line.answer("2-1280", width: nil)
        await asks("2-1280")
        line.answer("2-1280", width: nil)
        await asks("3-1280")
        line.answer("3-1280", width: 1280)
        let place = await end(of: next)
        XCTAssertEqual(place, 3)
        // Nothing comes for a while. Then it goes on with the one it was waiting for.
        let later = goOn(from: 3, of: 9, stay: .milliseconds(100))
        for name in ["4-1280", "4-1280", "5-1280", "4-1280", "5-1280", "6-1280"] {
            await asks(name)
            line.answer(name, width: nil)
        }
        await asks("4-1280")
        line.answer("4-1280", width: 1280)
        let after = await end(of: later)
        XCTAssertEqual(after, 4)
        // Whoever stops it stops the waiting too, here with the next one in and most of a minute to go.
        let stopped = goOn(from: 4, of: 9, stay: .seconds(60))
        await asks("5-1280")
        line.answer("5-1280", width: 1280)
        let isIn = await eventually { self.width(5) == 1280 }
        XCTAssertTrue(isIn)
        let start = ContinuousClock.now
        stopped.cancel()
        let nowhere = await stopped.value
        XCTAssertNil(nowhere)
        XCTAssertLessThan(start.duration(to: .now), .seconds(20))
    }

    /// However many are broken, no round has more than twenty, and there's always a pause before the next one.
    func testASlideshowOfBrokenPhotosTakesItsTime() async {
        @MainActor final class Diary { var asked: [(name: String, at: ContinuousClock.Instant)] = [] }
        let diary = Diary()
        let photos = NearPhotos { url in
            await MainActor.run { diary.asked.append((url.lastPathComponent, .now)) }
            try? await Task.sleep(for: .milliseconds(2))
            return nil
        }
        let show = Task { await photos.next(after: 0, of: 500, stay: .milliseconds(20)) { copy($0, 1280) } }
        func rounds() -> [Int] { diary.asked.indices.filter { diary.asked[$0].name == "1-1280" } }
        let isLong = await eventually(within: 30) { rounds().count > 23 }
        XCTAssertTrue(isLong)
        show.cancel()
        _ = await show.value
        XCTAssertEqual(Set(diary.asked.map(\.name)), Set((0 ... 20).map { "\($0)-1280" }))
        for start in rounds().dropFirst() { XCTAssertGreaterThanOrEqual(diary.asked[start - 1].at.duration(to: diary.asked[start].at), .milliseconds(20)) }
    }

    // MARK: The viewer

    /// The viewer as on a phone. Zooming is done from outside: what counts is how large the photo is on the screen.
    private struct Screen: View {
        let model: AppModel, zoom: Closer
        var body: some View {
            if let show = model.photo {
                PhotoViewer(show: show).frame(width: 402, height: 874).scaleEffect(zoom.by)
                    .environment(model).environment(\.metrics, Metrics(width: 402, height: 874)).environment(\.displayScale, 3)
            }
        }
    }

    func testTheViewerAsksForWhatTheScreenShows() async throws {
        let server = try FakeServer { request in
            guard request.path.hasSuffix("/Images/Primary"), let width = request.query["maxWidth"].flatMap({ Int($0) }) else { return .json(#"{"Items":[]}"#) }
            let data = NSMutableData(), destination = CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil)!
            CGImageDestinationAddImage(destination, PhotoTests.picture(width), nil)
            CGImageDestinationFinalize(destination)
            return .data(data as Data)
        }
        let defaults = UserDefaults(suiteName: "tests.photos")!
        defaults.removePersistentDomain(forName: "tests.photos")
        let model = AppModel(defaults: defaults)
        model.requests.port = 9
        let result = try JSONDecoder.jellyfin.decode(AuthResult.self, from: Data(#"{"AccessToken":"t","User":{"Id":"\#(UUID().uuidString)","Name":"Test"}}"#.utf8))
        model.accounts.add(result, info: try JSONDecoder.jellyfin.decode(PublicInfo.self, from: Data(#"{"Id":"photos","Version":"12.4.0"}"#.utf8)), url: server.url)
        defer { model.accounts.signOut(model.accounts.current!) }
        // Other names each time, because the pictures on the disk are still there in the next run.
        let run = UUID().uuidString
        model.photo = PhotoShow(items: (0 ..< 9).map { Item(id: "\(run)-\($0)", name: "Photo \($0)", type: "Photo") }, index: 4)
        let zoom = Closer(), screen = Screen(model: model, zoom: zoom)
        #if os(macOS)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 402, height: 874), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: screen)
        window.contentView?.layoutSubtreeIfNeeded()
        defer { window.contentView = nil; window.close() }
        #else
        let window = UIWindow(windowScene: try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first))
        window.rootViewController = UIHostingController(rootView: screen)
        window.isHidden = false
        defer { window.isHidden = true; window.rootViewController = nil }
        #endif
        func asked(_ photo: Int) -> Set<String> { Set(server.requests(to: "/Items/\(run)-\(photo)/Images/Primary").compactMap { $0.query["maxWidth"] }) }

        let isAhead = await eventually { asked(3) == ["1280"] && asked(5) == ["1280"] }
        XCTAssertTrue(isAhead, "\(server.requests.map { $0.path + " " + ($0.query["maxWidth"] ?? "") })")
        XCTAssertTrue(asked(4).isSubset(of: ["240", "400", "1280"]) && asked(4).contains("1280"), "\(asked(4))")
        // The whole picture is only for someone who looks closer.
        zoom.by = 2.5
        let isWhole = await eventually { asked(4).contains("3840") }
        XCTAssertTrue(isWhole)
        zoom.by = 1
        model.photo?.index = 5
        let isNext = await eventually { asked(6) == ["1280"] }
        XCTAssertTrue(isNext)
        XCTAssertEqual(asked(5), ["1280"])
        // On a mobile connection only the one that's looked at.
        model.prefetcher.isMetered = true
        model.photo?.index = 1
        let isAlone = await eventually { asked(1).contains("1280") }
        XCTAssertTrue(isAlone)
        // Time enough for it to come in, also on a busy machine.
        try await Task.sleep(for: .seconds(2))
        XCTAssertEqual(asked(0).union(asked(2)), [])
        // The one that was looked at last is sharp at once the next time.
        let url = model.client!.imageURL("\(run)-1", .primary, tag: nil, width: 1280, fill: false)
        XCTAssertNil(ImageLoader.cached(url))
        model.photo = nil
        let isKept = await eventually { ImageLoader.cached(url) != nil }
        XCTAssertTrue(isKept)
    }
}
