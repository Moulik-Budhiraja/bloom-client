import SwiftUI
import XCTest
@testable import Bloom

/// The search page when the app was only just started, so that none of what it needs is in memory.
@MainActor final class FirstSearchTests: XCTestCase {
    private var model: AppModel!
    private var server: FakeServer!
    #if os(macOS)
    private var window: NSWindow?
    #else
    private var window: UIWindow?
    #endif
    /// A new one each time, because pages are kept on the disk for each user.
    private let user = UUID().uuidString
    private var key: String { PageRequest.titles(user: user).key }

    /// What the server has, and how many seconds it takes for each. Anything else is answered with nothing.
    private struct Answers: Sendable {
        var titles: [String] = [], titlesTake = 0.0
        var suggestions: [String] = [], suggestionsTake = 0.0
        /// What the server's own search finds among the films.
        var found: [String] = [], searchTakes = 0.0
    }

    private static func film(_ name: String) -> Item {
        var item = Item(id: name.lowercased().replacingOccurrences(of: " ", with: "-"), name: name, type: "Movie")
        item.imageTags = ["Primary": "1"]
        return item
    }

    private func signIn(_ answers: Answers) throws {
        func list(_ names: [String], _ seconds: Double) -> FakeServer.Reply {
            .late(#"{"Items":[\#(names.map(Self.film).map { #"{"Id":"\#($0.id)","Name":"\#($0.name!)","Type":"Movie","ImageTags":{"Primary":"1"}}"# }.joined(separator: ","))]}"#, seconds: seconds)
        }
        let titles = list(answers.titles, answers.titlesTake), suggestions = list(answers.suggestions, answers.suggestionsTake), found = list(answers.found, answers.searchTakes), nothing = list([], answers.searchTakes)
        server = try FakeServer { request in
            if request.path.hasSuffix("/Suggestions") { return suggestions }
            if request.query["searchTerm"] != nil { return request.query["includeItemTypes"] == "Movie" ? found : nothing }
            return request.query["includeItemTypes"] == "Movie,Series,BoxSet" ? titles : .json(#"{"Items":[]}"#)
        }
        let defaults = UserDefaults(suiteName: "tests.firstsearch")!
        defaults.removePersistentDomain(forName: "tests.firstsearch")
        model = AppModel(defaults: defaults)
        let result = try JSONDecoder.jellyfin.decode(AuthResult.self, from: Data(#"{"AccessToken":"t","User":{"Id":"\#(user)","Name":"Test"}}"#.utf8))
        model.accounts.add(result, info: try JSONDecoder.jellyfin.decode(PublicInfo.self, from: Data(#"{"Id":"firstsearch","Version":"12.4.0"}"#.utf8)), url: server.url, others: [])
        PageStore.shared.clear()
        PageStore.shared.user = user
    }

    override func tearDown() async throws {
        close()
        if let model { model.accounts.signOut(model.accounts.current!) }
        model = nil
        server = nil
    }

    private func open() {
        let metrics = Metrics(width: 1000, height: 800), page = SearchPage().environment(model).environment(\.metrics, metrics)
        #if os(macOS)
        let window = NSWindow(contentRect: NSRect(x: 40, y: 40, width: 1000, height: 800), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: page)
        window.orderBack(nil)
        #else
        let window = UIWindow(windowScene: UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first!)
        window.rootViewController = UIHostingController(rootView: page)
        window.isHidden = false
        #endif
        self.window = window
    }

    private func close() {
        #if os(macOS)
        window?.orderOut(nil); window?.contentView = nil
        #else
        window?.isHidden = true; window?.rootViewController = nil
        #endif
        window = nil
    }

    /// As the keyboard would.
    private func type(_ letters: String) async throws {
        #if os(macOS)
        func field(in view: NSView?) -> NSTextField? { (view as? NSTextField) ?? view?.subviews.lazy.compactMap(field).first }
        let isThere = await eventually { field(in: self.window?.contentView) != nil }
        XCTAssertTrue(isThere)
        let line = try XCTUnwrap(field(in: window?.contentView))
        if line.currentEditor() == nil { window?.makeFirstResponder(line) }
        let editor = try XCTUnwrap(line.currentEditor() as? NSTextView)
        editor.insertText(letters, replacementRange: NSRange(location: editor.string.utf16.count, length: 0))
        #else
        func field(in view: UIView?) -> UITextField? { (view as? UITextField) ?? view?.subviews.lazy.compactMap(field).first }
        let isThere = await eventually { field(in: self.window) != nil }
        XCTAssertTrue(isThere)
        let line = try XCTUnwrap(field(in: window))
        if !line.isFirstResponder { line.becomeFirstResponder() }
        line.insertText(letters)
        #endif
    }

    /// A card on the screen asks for its cover, which is how these tests see that it's there.
    private func shows(_ name: String) -> Bool { server.requests.contains { $0.path.hasSuffix("/Items/" + Self.film(name).id + "/Images/Primary") } }
    private func asked(_ test: (FakeServer.Request) -> Bool) -> Int { server.requests.filter(test).count }

    func testTheFirstLettersFindTheTitlesFromLastTime() async throws {
        try signIn(Answers(titles: ["Dark City"], titlesTake: 8, suggestionsTake: 8, searchTakes: 8))
        await DiskCache.shared.write([Self.film("Dark City"), Self.film("Amélie")], key)
        open()
        try await type("dar")
        let isFound = await eventually(within: 4) { self.shows("Dark City") }
        XCTAssertTrue(isFound)
        XCTAssertFalse(shows("Amélie"))
        #if os(macOS)
        // Return opens the first of them.
        try pressReturn()
        XCTAssertEqual(model.page.route, .detail(Self.film("Dark City")))
        #endif
    }

    #if os(macOS)
    private func pressReturn() throws { try XCTUnwrap(window?.firstResponder as? NSTextView).doCommand(by: #selector(NSResponder.insertNewline(_:))) }

    func testATitleThatsGoneLeavesThePageOnceTheServerHasSearched() async throws {
        try signIn(Answers(suggestionsTake: 8, searchTakes: 1))
        await DiskCache.shared.write([Self.film("Dark City")], key)
        open()
        try await type("dar")
        let isFound = await eventually(within: 4) { self.shows("Dark City") }
        XCTAssertTrue(isFound)
        try await Task.sleep(for: .seconds(2.5))
        try pressReturn()
        XCTAssertEqual(model.page.route, .home)
    }
    #endif

    func testTitlesThatComeWhileTypingAreLookedThroughAtOnce() async throws {
        // Nobody has been here before, so nothing is on the disk.
        try signIn(Answers(titles: ["Dark City"], titlesTake: 1.5, suggestionsTake: 8, searchTakes: 8))
        open()
        try await type("dar")
        XCTAssertFalse(PageStore.shared.has(key))
        let isFound = await eventually(within: 5) { self.shows("Dark City") }
        XCTAssertTrue(isFound)
    }

    func testTitlesThatComeLateLeaveWhatTheServerFound() async throws {
        try signIn(Answers(titles: ["Dark City"], titlesTake: 2.5, found: ["Darkest Hour"]))
        open()
        try await type("dar")
        let isFound = await eventually(within: 2) { self.shows("Darkest Hour") }
        XCTAssertTrue(isFound)
        XCTAssertFalse(PageStore.shared.has(key))
        let areHere = await eventually { PageStore.shared.has(self.key) }
        XCTAssertTrue(areHere)
        try await Task.sleep(for: .milliseconds(800))
        XCTAssertFalse(shows("Dark City"))
    }

    func testTitlesThatComeLateDontBringBackWhatTheServerDidntFind() async throws {
        try signIn(Answers(titles: ["Dark City"], titlesTake: 2.5))
        open()
        try await type("dar")
        let areHere = await eventually { PageStore.shared.has(self.key) }
        XCTAssertTrue(areHere)
        XCTAssertGreaterThan(asked { $0.query["searchTerm"] == "dar" }, 0)
        try await Task.sleep(for: .milliseconds(800))
        XCTAssertFalse(shows("Dark City"))
    }

    func testATitleThatsGoneFromTheServerIsForgotten() async throws {
        try signIn(Answers(titles: ["Amélie"], titlesTake: 0.5, suggestionsTake: 0.5))
        await DiskCache.shared.write([Self.film("Dark City"), Self.film("Amélie")], key)
        open()
        let isRenewed = await eventually(within: 4) { PageStore.shared.isFresh(self.key, within: 60) }
        XCTAssertTrue(isRenewed)
        try await type("dar")
        try await Task.sleep(for: .milliseconds(1200))
        XCTAssertFalse(shows("Dark City"))
        let saved: [Item]? = await DiskCache.shared.read(key)
        XCTAssertEqual(saved?.map(\.name), ["Amélie"])
    }

    func testAnotherAccountsTitlesArentLookedThrough() async throws {
        try signIn(Answers(suggestionsTake: 8, searchTakes: 8))
        // The page is made before the app has moved over to the new account.
        PageStore.shared.user = "someone else"
        PageStore.shared.set([Self.film("Dark City")], PageRequest.titles(user: "someone else").key)
        open()
        try await Task.sleep(for: .milliseconds(500))
        try await type("dar")
        try await Task.sleep(for: .milliseconds(1200))
        XCTAssertFalse(shows("Dark City"))
    }

    func testOpeningItAgainFetchesNothingAndKeepsTheSuggestions() async throws {
        try signIn(Answers(titles: ["Dark City"], suggestions: ["New One"]))
        await DiskCache.shared.write([Self.film("Old One")], PageRequest.suggestions(user: user).key)
        open()
        let isRenewed = await eventually { PageStore.shared.isFresh(PageRequest.suggestions(user: self.user).key, within: 60) && PageStore.shared.isFresh(self.key, within: 60) }
        XCTAssertTrue(isRenewed)
        try await Task.sleep(for: .milliseconds(800))
        // They'd change under the pointer otherwise.
        XCTAssertTrue(shows("Old One"))
        XCTAssertFalse(shows("New One"))
        close()
        open()
        let isShown = await eventually { self.shows("New One") }
        XCTAssertTrue(isShown)
        XCTAssertEqual(asked { $0.path.hasSuffix("/Suggestions") }, 1)
        XCTAssertEqual(asked { $0.query["includeItemTypes"] == "Movie,Series,BoxSet" }, 1)
    }
}
