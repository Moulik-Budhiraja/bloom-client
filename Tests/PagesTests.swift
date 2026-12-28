#if os(iOS)
import os
import SwiftUI
import XCTest
@testable import Bloom

/// The pages of the phone app, as they're really on the screen.
@MainActor final class PagesTests: XCTestCase {
    private var window: UIWindow!
    private var model: AppModel!
    private var pages: UIView!
    /// How often art was asked for.
    private let asked = OSAllocatedUnfairLock(initialState: 0)

    /// Someone who's signed in, with nothing on the screen yet.
    /// - Parameter film: One with art, which the server answers with `art`.
    private func signIn(_ film: Item? = nil, art: @escaping @Sendable () -> FakeServer.Reply = { .status(404) }) throws -> AppModel {
        let server = try FakeServer { [asked] request in
            if let film, request.path.contains(film.id + "/Images/") { asked.withLock { $0 += 1 }; return art() }
            if let film, request.path.hasSuffix(film.id) { return .json(#"{"Id":"\#(film.id)","Name":"Film","Type":"Movie","BackdropImageTags":["b"]}"#) }
            return request.path.hasSuffix("/alien") ? .json(#"{"Id":"alien","Name":"Alien","Type":"Movie"}"#) : request.path.hasSuffix("/ripley") ? .json(#"{"Id":"ripley","Name":"Ripley","Type":"Person"}"#) : .json(#"{"Items":[]}"#)
        }
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "tests.pages"))
        defaults.removePersistentDomain(forName: "tests.pages")
        let model = AppModel(defaults: defaults)
        // So that it doesn't find a real Seerr on this computer.
        model.requests.port = 9
        let result = try JSONDecoder.jellyfin.decode(AuthResult.self, from: Data(#"{"AccessToken":"t","User":{"Id":"\#(UUID().uuidString)","Name":"Test"}}"#.utf8))
        model.accounts.add(result, info: try JSONDecoder.jellyfin.decode(PublicInfo.self, from: Data(#"{"Id":"pages","Version":"12.4.0"}"#.utf8)), url: server.url, others: [])
        addTeardownBlock { @MainActor in
            withExtendedLifetime(server) {}
            if let account = model.accounts.current { model.accounts.signOut(account) }
        }
        return model
    }

    /// As big as a phone, wherever the test runs.
    private func show(_ controller: UIViewController) throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        window.rootViewController = controller
        window.makeKeyAndVisible()
        addTeardownBlock { @MainActor in
            self.window.isHidden = true
            self.window = nil
        }
    }

    private func open(_ film: Item? = nil, art: @escaping @Sendable () -> FakeServer.Reply = { .status(404) }) async throws {
        model = try signIn(film, art: art)
        try show(UIHostingController(rootView: RootView().environment(model)))
        let isThere = await eventually(within: 10) { self.find(PagesController.self, in: self.window.rootViewController) != nil }
        XCTAssertTrue(isThere)
        pages = find(PagesController.self, in: window.rootViewController)?.view
        XCTAssertTrue(model.usesTabs)
        try await settle()
    }

    private func find<T: UIViewController>(_: T.Type, in controller: UIViewController?) -> T? {
        guard let controller else { return nil }
        if let found = controller as? T { return found }
        for child in controller.children { if let found = find(T.self, in: child) { return found } }
        return nil
    }

    /// Until nothing has happened for a moment. A page that slides in has the shade beside it, and on a busy machine it can take its time.
    private func settle() async throws {
        try await Task.sleep(for: .milliseconds(900))
        let isStill = await eventually { !pages.subviews.contains { $0.layer.animationKeys()?.isEmpty == false || type(of: $0) == UIView.self } }
        XCTAssertTrue(isStill, state)
    }

    /// Every page there is, from the back to the front, for when a check fails.
    private var state: String {
        pages.subviews.map { "hidden \($0.isHidden), alpha \($0.alpha), x \($0.transform.tx), on screen at \($0.layer.presentation()?.position.x ?? -1), moving \($0.layer.animationKeys() ?? [])" }.joined(separator: " | ")
    }

    private func check(_ what: String, file: StaticString = #filePath, line: UInt = #line) {
        let shown = pages.subviews.filter { !$0.isHidden && $0.alpha > 0 && $0.transform.isIdentity }, about = "\(what): \(model.stack.count) open, \(state)"
        XCTAssertEqual(pages.subviews.count, model.stack.count, about, file: file, line: line)
        XCTAssertEqual(shown.count, 1, about, file: file, line: line)
        // The newest page is the last one that was added.
        XCTAssertTrue(shown.first === pages.subviews.last, about, file: file, line: line)
    }

    private let alien = Item(id: "alien", name: "Alien", type: "Movie")
    private let ripley = Item(id: "ripley", name: "Ripley", type: "Person")

    func testAPageShowsAfterAFilm() async throws {
        try await open()
        check("home")
        for route in [Route.settings, .requests, .favorites] {
            for before in [[Item](), [alien], [alien, ripley]] {
                for item in before { model.open(item); try await settle(); check("\(route) after \(item.title)") }
                // Going back changes this too when the art was bright.
                for _ in before { model.hasBrightArt = true; try await settle(); model.back(); try await settle(); check("\(route), back") }
                // Something else that changes at the same moment.
                model.user = User(id: "\(before.count)", name: "Someone"); model.open(route)
                try await settle()
                check("\(route) with \(before.count) before")
                model.back()
                try await settle()
            }
        }
    }

    private let film = {
        var film = Item(id: UUID().uuidString, name: "Film", type: "Movie")
        film.backdropImageTags = ["b"]
        return film
    }()
    private let art = UIGraphicsImageRenderer(size: CGSize(width: 64, height: 36)).pngData { UIColor.gray.setFill(); $0.fill(CGRect(x: 0, y: 0, width: 64, height: 36)) }

    /// The page has come to rest long before the small picture is there.
    func testTheWholeArtComesAfterAnOutageToo() async throws {
        let isUp = OSAllocatedUnfairLock(initialState: false)
        try await open(film) { [art] in isUp.withLock { $0 } ? .data(art) : .cut(art, after: 10) }
        model.open(film)
        try await settle()
        let isAsked = await eventually { asked.withLock { $0 } > 0 }
        XCTAssertTrue(isAsked)
        isUp.withLock { $0 = true }
        let whole = try XCTUnwrap(model.client.flatMap { Artwork.behind(film, client: $0) })
        let came = await eventually { ImageLoader.cached(whole) != nil }
        XCTAssertTrue(came)
    }

    func testTheArtOfAClosedPageIsNotWaitedFor() async throws {
        try await open(film) { [art] in .cut(art, after: 10) }
        model.open(film)
        try await settle()
        let isAsked = await eventually { asked.withLock { $0 } > 0 }
        XCTAssertTrue(isAsked)
        model.back()
        try await settle()
        let before = await settled { asked.withLock { $0 } }
        // The next tries would be 3 and 7 seconds after the first.
        try await Task.sleep(for: .seconds(5))
        XCTAssertEqual(asked.withLock { $0 }, before)
    }

    func testAPageShowsWithoutSwiftUISayingSo() async throws {
        model = try signIn()
        let controls = PlayerControls(), controller = PagesController(model: model, controls: controls)
        // This is the only time it's told anything.
        controller.update(PagesView(model: model, controls: controls, metrics: Metrics(), isCovered: false, isHidden: false))
        try show(controller)
        pages = controller.view
        try await settle()
        check("home")
        model.user = User(id: "1", name: "Someone"); model.open(.settings)
        try await settle()
        check("settings")
        model.open(alien)
        try await settle()
        check("film")
        model.finishSwipe()
        try await settle()
        check("swiped away")
        model.back()
        try await settle()
        check("home again")
        // The pages of another place come in front of these, which stay.
        model.select(.search)
        try await settle()
        XCTAssertEqual(pages.subviews.filter { !$0.isHidden }.count, 1, state)
        XCTAssertEqual(pages.subviews.count, 2, state)
    }

    // MARK: Pulled by a finger

    /// What covers the pages, with the view that watches for it being pulled down.
    private var covers: [(pull: PullRecognizer, view: UIView)] {
        func all(_ view: UIView) -> [UIView] { [view] + view.subviews.flatMap(all) }
        return all(window).compactMap { view in Mirror(reflecting: view).children.compactMap { $0.value as? PullRecognizer }.first.map { ($0, view) } }
    }

    /// One that fades out is brought back by SwiftUI, just as it was: pulled off the screen.
    func testWhatIsOpenedRightAfterAPullIsSeen() async throws {
        try await open()
        let photos = PhotoShow(items: [alien, ripley], index: 0), book = Item(id: "book", name: "Alien", type: "Book")
        for (name, isOpen, open) in [("photo", { self.model.photo != nil }, { self.model.photo = photos }), ("book", { self.model.book != nil }, { self.model.book = book })] as [(String, () -> Bool, () -> Void)] {
            open()
            // It can only be pulled when it's where it belongs.
            let isThere = await eventually { covers.contains { $0.pull.mayPull() } }
            XCTAssertTrue(isThere, name)
            let cover = try XCTUnwrap(covers.first)
            Finger(on: cover.pull, cover.view, "follow").pull(0, 600)
            let isClosed = await eventually { !isOpen() }
            XCTAssertTrue(isClosed, name)
            open()
            try await Task.sleep(for: .milliseconds(900))
            XCTAssertTrue(isOpen(), name)
            XCTAssertTrue(covers.contains { $0.pull.mayPull() }, "The \(name) that's opened next is off the screen")
            (model.photo, model.book) = (nil, nil)
            let isGone = await eventually { covers.isEmpty }
            XCTAssertTrue(isGone, name)
        }
    }

    /// On an iPad a page that's pulled to the right darkens nothing, and one that's pulled down does.
    func testPullingAPageDownLeavesNoShadeForTheNext() async throws {
        model = try signIn()
        model.useTabs(false)
        let controls = PlayerControls(), controller = PagesController(model: model, controls: controls)
        controller.update(PagesView(model: model, controls: controls, metrics: Metrics(width: 402, height: 874), isCovered: false, isHidden: false))
        try show(controller)
        pages = controller.view
        try await settle()
        model.open(.nowPlaying)
        try await settle()
        let finger = Finger(on: try XCTUnwrap(controller.view.gestureRecognizers?.compactMap { $0 as? PullRecognizer }.first), controller, "pull:")
        finger.pull(0, 60)
        try await settle()
        check("let go of early")
        finger.pull(100, 0, letsGo: false)
        XCTAssertEqual(pages.subviews.last?.transform.tx, 100, state)
        XCTAssertEqual(try XCTUnwrap(pages.subviews.first { type(of: $0) == UIView.self }).alpha, 0)
        XCTAssertEqual(pages.subviews.last?.clipsToBounds, true, "What's wider than the page is seen beside it")
    }
}
#else
import SwiftUI
import XCTest
@testable import Bloom

/// SwiftUI draws in the middle of a change when something else has changed just before, and then never hears of it. That must not happen to a page.
@MainActor final class MoveTests: XCTestCase {
    private final class Seen { var page: Page.ID?; var isSelecting = false; var count = 0 }

    /// Follows the model the way the window does.
    private struct Following: View {
        let model: AppModel
        let seen: Seen
        var body: some View {
            GeometryReader { _ in
                let _ = note(model.page.id)
                ZStack {
                    ForEach(model.stack, id: \.id) { Shown(model: model, page: $0) }
                    Text("bar").opacity(model.isImmersive ? 0 : 1).animation(.easeOut(duration: 0.2), value: model.isImmersive)
                    Bar(model: model, seen: seen)
                }
            }
            .onChange(of: model.page.id) {}
        }

        private func note(_ page: Page.ID) { seen.page = page; seen.count += 1 }
    }

    private struct Shown: View {
        let model: AppModel
        let page: Page
        var body: some View {
            let isTop = model.page.id == page.id
            ZStack {
                Color.black.opacity(isTop && model.hasBrightArt ? 1 : 0.5)
                if isTop, !model.selection.isEmpty { Text("selecting").transition(.opacity) } else { Text("page").transition(.opacity) }
                if isTop { Text(model.user?.name ?? "nobody") }
            }
        }
    }

    private struct Bar: View {
        let model: AppModel
        let seen: Seen
        var body: some View {
            let _ = seen.isSelecting = !model.selection.isEmpty
            HStack {
                if !model.selection.isEmpty { Text("\(model.selection.count) selected").transition(.opacity) } else { Text(model.user?.name ?? "nobody").transition(.opacity) }
                Text(model.user?.id ?? "")
            }
        }
    }

    func testThePageThatOpensIsTheOneThatIsSeen() async throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "tests.moves"))
        defaults.removePersistentDomain(forName: "tests.moves")
        let model = AppModel(defaults: defaults), seen = Seen(), host = NSHostingController(rootView: Following(model: model, seen: seen))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 800), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentViewController = host
        let film = Item(id: "alien", name: "Alien", type: "Movie"), person = Item(id: "ripley", name: "Ripley", type: "Person")
        var missed: [String] = [], steps = 0
        func step(_ name: String, _ change: () async -> Void) async throws {
            await change()
            for _ in 0 ..< 4 { try await Task.sleep(for: .milliseconds(12)); host.view.layoutSubtreeIfNeeded() }
            steps += 1
            if seen.page != model.page.id || seen.isSelecting == model.selection.isEmpty { missed.append(name) }
        }
        for round in 1 ... 12 {
            try await step("film \(round)") { model.open(film) }
            try await step("bright") { model.hasBrightArt = true }
            try await step("back from the film \(round)") { model.back() }
            try await step("selecting") { model.selection = [film] }
            try await step("settings while selecting \(round)") { model.open(.settings) }
            try await step("person \(round)") { model.open(person) }
            try await step("bright") { model.hasBrightArt = true }
            try await step("back from the person \(round)") { model.back() }
            try await step("selecting") { model.selection = [film] }
            try await step("home while selecting \(round)") { model.jump(to: .home) }
            try await step("settings right after something else \(round)") { model.user = User(id: "\(round)", name: "Someone else"); model.open(.settings) }
            try await step("another account \(round)") { model.user = nil; await model.connectionChanged() }
            // The selection goes on its own just before the page changes.
            try await step("selecting") { model.selection = [film] }
            try await step("settings after selecting \(round)") { model.selection = []; model.open(.settings) }
            try await step("selecting") { model.selection = [film] }
            try await step("favorites after selecting \(round)") { model.selection = []; model.jump(to: .favorites) }
            try await step("selecting") { model.selection = [film] }
            try await step("another account after selecting \(round)") { model.user = nil; model.selection = []; await model.connectionChanged() }
        }
        XCTAssertGreaterThan(seen.count, 50, "It's drawn at all")
        XCTAssertEqual(missed, [], "of \(steps)")
    }
}
#endif
