#if os(iOS)
import PDFKit
import SwiftUI
import XCTest
@testable import Bloom

@MainActor @Observable private final class Music { var isOn = true }
/// Does what the app's own view does when the music stops. It shows something of the pages too, and that's why it's told about the music in the middle of going back.
private struct Listener: View {
    let music: Music, model: AppModel
    var body: some View { Text("\(model.stack.count)").onChange(of: music.isOn) { model.leave(.nowPlaying) } }
}

/// What tells a pull from a scroll, and what keeps its own swipes.
@MainActor final class PullTests: XCTestCase {
    /// Where a finger is after so many points at an angle: 0 is to the right, 90 is down.
    private func point(_ angle: Double, _ reach: Double) -> CGPoint { CGPoint(x: cos(angle * .pi / 180) * reach, y: sin(angle * .pi / 180) * reach) }

    func testOnlyAFairlyStraightSwipeGoesBack() {
        for angle in stride(from: -180.0, to: 180, by: 1) {
            let answer = Pull.right.answer(point(angle, 10.01))
            XCTAssertEqual(answer, abs(angle) <= 35 ? .yes : .no, "\(angle)°")
        }
    }

    /// A thumb that scrolls draws a curve. Up to half way between up and sideways it's still a scroll, however far it goes.
    func testASlantedScrollNeverPulls() {
        for slant in stride(from: -50.0, through: 50, by: 1) {
            for direction in [-90.0, 90] {
                for reach in stride(from: 0.5, through: 60, by: 0.5) { XCTAssertNotEqual(Pull.right.answer(point(direction + slant, reach)), .yes, "\(slant)° after \(reach)") }
            }
        }
    }

    /// Lists wait for the answer, so there has to be one before they'd start to move, and sooner when it's a scroll.
    func testAScrollIsLetGoBeforeAListWouldStart() {
        for angle in stride(from: 46.0, through: 314, by: 1) { XCTAssertEqual(Pull.right.answer(point(angle, 4.01)), .no, "\(angle)°") }
        for angle in stride(from: 0.0, to: 360, by: 1) {
            XCTAssertNotEqual(Pull.right.answer(point(angle, Pull.reach + 0.01)), .undecided)
            XCTAssertEqual(Pull.right.answer(point(angle, 3.9)), .undecided)
        }
    }

    /// Nothing else starts at the edge, so what counted there before still does.
    func testTheEdgeTakesASteeperSwipe() {
        XCTAssertEqual(Pull.right.answer(point(43, 11), isFromEdge: true), .yes)
        XCTAssertEqual(Pull.right.answer(point(43, 11)), .no)
        XCTAssertEqual(Pull.right.answer(point(47, 11), isFromEdge: true), .no)
        XCTAssertEqual(Pull.down.answer(point(47, 11), isFromEdge: true), .no)
    }

    func testPullingDown() {
        XCTAssertEqual(Pull.down.answer(point(90, 11)), .yes)
        XCTAssertEqual(Pull.down.answer(point(60, 11)), .yes)
        for angle in [-90.0, -45, 0, 45, 135, 180] { XCTAssertEqual(Pull.down.answer(point(angle, 11)), .no, "\(angle)°") }
    }

    func testWhatLetsAPageGo() {
        func leaves(_ moved: CGFloat, _ velocity: CGFloat, from start: CGFloat, of width: CGFloat = 400) -> Bool { Pull.right.leaves(moved: moved, velocity: velocity, start: start, length: width) }
        // From the edge it's the same as it was.
        XCTAssertTrue(leaves(181, 0, from: 5))
        XCTAssertFalse(leaves(179, 0, from: 5))
        XCTAssertTrue(leaves(60, 700, from: 5))
        XCTAssertFalse(leaves(200, -400, from: 5))
        // Further in there's less room for the finger, on an iPad most of all.
        XCTAssertTrue(leaves(150, 0, from: 200))
        XCTAssertFalse(leaves(100, 0, from: 200))
        XCTAssertTrue(leaves(160, 0, from: 600, of: 820))
        XCTAssertFalse(leaves(160, 0, from: 5, of: 820))
        // A short tug close to the other side isn't enough by itself.
        XCTAssertFalse(leaves(70, 0, from: 320))
        XCTAssertTrue(leaves(70, 500, from: 320))
        XCTAssertTrue(Pull.down.leaves(moved: 120, velocity: 900, start: 300, length: 874))
        XCTAssertFalse(Pull.down.leaves(moved: 120, velocity: 0, start: 300, length: 874))
    }

    // MARK: What's under the finger

    /// A page with a list that holds a row that holds a card.
    private func page(row: CGFloat, list: CGFloat) -> (page: UIView, list: UIScrollView, row: UIScrollView, card: UIView) {
        let page = UIView(frame: CGRect(x: 0, y: 0, width: 400, height: 800)), scroll = UIScrollView(frame: page.bounds)
        let line = UIScrollView(frame: CGRect(x: 0, y: 100, width: 400, height: 200)), card = UIView(frame: CGRect(x: 0, y: 0, width: 120, height: 200))
        for view in [scroll, line] { view.contentInsetAdjustmentBehavior = .never }
        scroll.contentSize = CGSize(width: 400, height: 3000)
        scroll.contentInset.top = 40
        line.contentSize = CGSize(width: 2000, height: 200)
        line.contentInset.left = 20
        page.addSubview(scroll)
        scroll.addSubview(line)
        line.addSubview(card)
        scroll.contentOffset.y = list - 40
        line.contentOffset.x = row - 20
        return (page, scroll, line, card)
    }

    func testARowScrollsUntilItsAtItsStart() {
        let middle = page(row: 300, list: 500), start = page(row: 0, list: 500)
        XCTAssertFalse(PullRecognizer.isFree(middle.card, .right, in: middle.page))
        XCTAssertTrue(PullRecognizer.isFree(start.card, .right, in: start.page))
        // Beside the row it doesn't matter where the row is, and neither does how far the page has scrolled.
        XCTAssertTrue(PullRecognizer.isFree(middle.list, .right, in: middle.page))
        // One that bounces past its start is at its start.
        start.row.contentOffset.x = -60
        XCTAssertTrue(PullRecognizer.isFree(start.card, .right, in: start.page))
    }

    func testAListScrollsUntilItsAtItsTop() {
        let top = page(row: 300, list: 0), further = page(row: 0, list: 200)
        XCTAssertTrue(PullRecognizer.isFree(top.card, .down, in: top.page))
        XCTAssertFalse(PullRecognizer.isFree(further.card, .down, in: further.page))
    }

    private final class OpenRow: UICollectionViewCell {
        var isOpen = true
        override var configurationState: UICellConfigurationState {
            var state = super.configurationState
            state.isSwiped = isOpen
            return state
        }
    }
    private final class Rows: NSObject, UICollectionViewDataSource {
        func collectionView(_: UICollectionView, numberOfItemsInSection _: Int) -> Int { 1 }
        func collectionView(_ list: UICollectionView, cellForItemAt path: IndexPath) -> UICollectionViewCell { list.dequeueReusableCell(withReuseIdentifier: "row", for: path) }
    }

    /// The finger that puts back a row with its buttons out lands where the row was, on the list itself.
    func testARowWithItsButtonsOutIsPutBack() throws {
        let layout = UICollectionViewFlowLayout(), rows = Rows(), page = UIView(frame: CGRect(x: 0, y: 0, width: 400, height: 800))
        layout.itemSize = CGSize(width: 400, height: 50)
        let list = UICollectionView(frame: page.bounds, collectionViewLayout: layout)
        list.register(OpenRow.self, forCellWithReuseIdentifier: "row")
        list.dataSource = rows
        page.addSubview(list)
        list.layoutIfNeeded()
        let row = try XCTUnwrap(list.visibleCells.first as? OpenRow)
        XCTAssertFalse(PullRecognizer.isFree(list, .right, in: page))
        XCTAssertFalse(PullRecognizer.isFree(row, .right, in: page))
        row.isOpen = false
        XCTAssertTrue(PullRecognizer.isFree(list, .right, in: page))
        XCTAssertTrue(PullRecognizer.isFree(row, .right, in: page))
    }

    func testAFieldThatsTypedInKeepsItsCursor() throws {
        let window = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first), field = UITextField(frame: CGRect(x: 0, y: 200, width: 300, height: 44))
        window.addSubview(field)
        defer { field.removeFromSuperview() }
        XCTAssertTrue(PullRecognizer.isFree(field, .right, in: window))
        XCTAssertTrue(field.becomeFirstResponder())
        XCTAssertFalse(PullRecognizer.isFree(field, .right, in: window))
        field.resignFirstResponder()
    }

    /// A PDF counts as something to type in for the system, and has the keyboard's attention as soon as it's open.
    func testAPDFIsPulledDownFromItsTop() throws {
        let window = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first), reader = PDFView(frame: CGRect(x: 0, y: 0, width: 300, height: 400))
        let data = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 300, height: 400)).pdfData { page in for _ in 0 ..< 5 { page.beginPage(); ("Alien" as NSString).draw(at: .zero) } }
        reader.document = PDFDocument(data: data)
        window.addSubview(reader)
        defer { reader.removeFromSuperview() }
        reader.layoutIfNeeded()
        let pages = try XCTUnwrap(reader.documentView), scroll = try XCTUnwrap(pages.superview as? UIScrollView)
        pages.becomeFirstResponder()
        scroll.contentOffset.y = -scroll.adjustedContentInset.top
        XCTAssertTrue(PullRecognizer.isFree(pages, .down, in: window))
        scroll.contentOffset.y = 200
        XCTAssertFalse(PullRecognizer.isFree(pages, .down, in: window))
    }

    /// SwiftUI has one gesture for the whole view, and it may notice the finger first. It mustn't keep a cover from being pulled.
    func testACoverComesBeforeWhatElseIsOnItsView() {
        let view = UIView(), inside = UIView(), pull = PullRecognizer(), other = UIPanGestureRecognizer(), further = UIPanGestureRecognizer()
        view.addSubview(inside)
        for gesture in [pull, other] { view.addGestureRecognizer(gesture) }
        inside.addGestureRecognizer(further)
        XCTAssertTrue(pull.canBePrevented(by: other))
        pull.goesFirst = true
        XCTAssertFalse(pull.canBePrevented(by: other))
        XCTAssertTrue(pull.canBePrevented(by: further))
    }

    /// The second finger is there to zoom, so what's being pulled comes back. A page isn't zoomed, and goes on.
    func testASecondFingerStopsPullingACover() {
        let view = UIView(), pull = PullRecognizer(), finger = Finger(on: pull, NSObject(), "description")
        view.addGestureRecognizer(pull)
        pull.ways = [.down]
        finger.pull(0, 60, letsGo: false)
        XCTAssertFalse(pull.gestureRecognizer(pull, shouldReceive: UITouch()))
        pull.goesFirst = true
        XCTAssertTrue(pull.gestureRecognizer(pull, shouldReceive: UITouch()))
        pull.touchesBegan([UITouch()], with: UIEvent())
        XCTAssertEqual(finger.state, .cancelled)
    }

    private final class Moment: UIEvent {
        private let time: TimeInterval
        init(_ time: TimeInterval) { self.time = time }
        override var timestamp: TimeInterval { time }
    }

    /// Whoever stops half way and then lets go has thought better of it.
    func testAFingerThatRestsThrowsNothingAway() {
        for (rest, leaves) in [(0.02, true), (0.3, false)] {
            let view = UIView(), pull = PullRecognizer(), finger = Finger(on: pull, NSObject(), "description")
            view.addGestureRecognizer(pull)
            finger.speed = CGPoint(x: 1200, y: 0)
            finger.pull(60, 2, letsGo: false)
            pull.touchesMoved([], with: Moment(1))
            pull.touchesEnded([], with: Moment(1 + rest))
            XCTAssertEqual(pull.leaves(of: 400), leaves, "after \(rest) s")
        }
    }

    /// A trackpad's scroll counts from its first point on, and the first ones can go a little to the right in any scroll.
    func testATrackpadPullsOnlyOnceItsClear() {
        for (way, next) in [([(3, 1), (12, 2), (90, 5)], [nil, .began, .changed]), ([(3, 1), (4, -12), (60, -200), (400, -210)], [nil, nil, nil, nil]), ([(0, 6), (80, 9)], [nil, nil])] as [([(CGFloat, CGFloat)], [UIGestureRecognizer.State?])] {
            let view = UIView(), pull = PullRecognizer(isTrackpad: true), finger = Finger(on: pull, NSObject(), "description")
            view.addGestureRecognizer(pull)
            XCTAssertEqual(way.map { finger.goes($0.0, $0.1) }, next)
        }
    }

    // MARK: Going back

    private func model() -> AppModel {
        let model = AppModel(defaults: UserDefaults(suiteName: "tests.pulls")!)
        model.useTabs(true)
        return model
    }

    func testWhatWasSelectedOnAPageGoesWithIt() {
        let model = model(), alien = Item(id: "alien", name: "Alien", type: "Movie")
        model.open(.favorites)
        model.selection = [alien]
        model.finishSwipe()
        XCTAssertEqual(model.page.route, .home)
        XCTAssertTrue(model.selection.isEmpty)
    }

    /// The music can stop at the very moment somebody goes back, and then the page about it is asked to leave twice.
    func testHomeStaysWhenTheMusicStopsWhileGoingBack() throws {
        let window = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first)
        for swiped in [false, true] {
            let model = model(), music = Music(), host = UIHostingController(rootView: Listener(music: music, model: model))
            host.view.frame = CGRect(x: 0, y: 0, width: 10, height: 10)
            window.addSubview(host.view)
            defer { host.view.removeFromSuperview() }
            model.open(.nowPlaying)
            RunLoop.main.run(until: .now + 0.2)
            music.isOn = false
            swiped ? model.finishSwipe() : model.back()
            RunLoop.main.run(until: .now + 0.2)
            XCTAssertEqual(model.stack.map(\.route), [.home])
        }
    }

    /// The model can change before the controller sees it, even between the last movement and lifting a finger.
    func testOnlyThePageUnderTheFingerLeavesWhenMusicStops() throws {
        for tabs in [true, false] {
            for songOnTop in [true, false] {
                let model = model(), controls = PlayerControls()
                model.useTabs(tabs)
                let controller = PagesController(model: model, controls: controls)
                controller.view.frame = CGRect(x: 0, y: 0, width: 400, height: 800)
                func show() {
                    controller.update(PagesView(model: model, controls: controls, metrics: Metrics(width: 400, height: 800), isCovered: false, isHidden: false))
                }
                show()
                let routes: [Route] = songOnTop ? [.favorites, .nowPlaying] : [.nowPlaying, .favorites, .settings]
                for route in routes { model.open(route); show() }
                let pull = try XCTUnwrap(controller.view.gestureRecognizers?.compactMap { $0 as? PullRecognizer }.first)
                let finger = Finger(on: pull, controller, "pull:")
                finger.pull(240, 0, letsGo: false)
                model.leave(.nowPlaying)
                // When the song was further back, even an immediate update must leave the swipe alone.
                if !songOnTop { show() }
                finger.letGo()
                show()
                XCTAssertEqual(model.stack.map(\.route), [.home, .favorites], "tabs: \(tabs), song on top: \(songOnTop)")
            }
        }
    }

    func testVoiceOversGestureGoesBack() {
        let model = model(), controller = PagesController(model: model, controls: PlayerControls())
        func show(isCovered: Bool = false) {
            controller.update(PagesView(model: model, controls: PlayerControls(), metrics: Metrics(width: 400, height: 800), isCovered: isCovered, isHidden: false))
        }
        show()
        XCTAssertFalse(controller.accessibilityPerformEscape())
        model.open(.settings)
        show(isCovered: true)
        XCTAssertFalse(controller.accessibilityPerformEscape())
        show()
        XCTAssertTrue(controller.accessibilityPerformEscape())
        XCTAssertEqual(model.page.route, .home)
    }
}
#endif
