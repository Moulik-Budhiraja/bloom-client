import SwiftUI
import XCTest
@testable import Bloom

private extension DiskCache {
    /// Keeps it busy, so that nothing is read until the signal.
    func hold(until signal: DispatchSemaphore, begun: () -> Void) { begun(); signal.wait() }
}

/// The search page when the app was only just started, so that none of what it needs is in memory.
@MainActor final class FirstSearchTests: XCTestCase {
    private var model: AppModel!
    private var server: FakeServer!
    private var signal: DispatchSemaphore?
    #if os(macOS)
    private var window: NSWindow?
    #else
    private var window: UIWindow?
    #endif
    /// A new one each time, because pages are kept on the disk for each user. The covers have it as their tag, because they're kept for each address.
    private let user = UUID().uuidString
    private var key: String { PageRequest.titles(user: user).key }

    /// What the server has, and how many seconds it takes for some of it. Anything else is answered with nothing.
    private struct Answers: Sendable {
        /// Much longer than a test waits for anything, however busy the Mac is.
        static let never = 60.0
        /// Without any it answers with an error.
        var titles: [String]? = [], titlesTake = 0.0
        var suggestions: [String] = [], suggestionsTake = 0.0
        /// What the server's own search finds among the films.
        var found: [String] = [], searchTakes = 0.0
        /// It never answers for these letters.
        var silentFor: String?
    }

    private func film(_ name: String) -> Item {
        var item = Item(id: name.lowercased().replacingOccurrences(of: " ", with: "-"), name: name, type: "Movie")
        item.imageTags = ["Primary": user]
        return item
    }

    /// The app may ask for the suggestions at the address the server has for them, or for titles in random order.
    private nonisolated static func isForSuggestions(_ request: FakeServer.Request) -> Bool { request.path.hasSuffix("/Suggestions") || request.query["sortBy"] == "Random" }
    private nonisolated static func isForTitles(_ request: FakeServer.Request) -> Bool { request.query["includeItemTypes"] == "Movie,Series,BoxSet" }

    private func signIn(_ answers: Answers) throws {
        func list(_ names: [String], _ seconds: Double) -> FakeServer.Reply {
            .late(#"{"Items":[\#(names.map(film).map { #"{"Id":"\#($0.id)","Name":"\#($0.name!)","Type":"Movie","ImageTags":{"Primary":"\#(user)"}}"# }.joined(separator: ","))]}"#, seconds: seconds)
        }
        let titles = answers.titles.map { list($0, answers.titlesTake) } ?? .status(500), suggestions = list(answers.suggestions, answers.suggestionsTake)
        let found = list(answers.found, answers.searchTakes), nothing = list([], answers.searchTakes), silent = list([], Answers.never)
        server = try FakeServer { request in
            if Self.isForSuggestions(request) { return suggestions }
            if let letters = request.query["searchTerm"] { return letters == answers.silentFor ? silent : request.query["includeItemTypes"] == "Movie" ? found : nothing }
            return Self.isForTitles(request) ? titles : .json(#"{"Items":[]}"#)
        }
        let defaults = UserDefaults(suiteName: "tests.firstsearch")!
        defaults.removePersistentDomain(forName: "tests.firstsearch")
        model = AppModel(defaults: defaults)
        let result = try JSONDecoder.jellyfin.decode(AuthResult.self, from: Data(#"{"AccessToken":"t","User":{"Id":"\#(user)","Name":"Test"}}"#.utf8))
        model.accounts.add(result, info: try JSONDecoder.jellyfin.decode(PublicInfo.self, from: Data(#"{"Id":"firstsearch","Version":"12.4.0"}"#.utf8)), url: server.url, others: [])
        PageStore.shared.clear()
        PageStore.shared.user = user
    }

    /// The page looks for the titles on the disk before it asks the server for them, so it does neither until `letTitlesCome`.
    private func holdTitles() async {
        let signal = DispatchSemaphore(value: 0)
        self.signal = signal
        await withCheckedContinuation { begun in Task.detached { await DiskCache.shared.hold(until: signal) { begun.resume() } } }
    }
    private func letTitlesCome() { signal?.signal(); signal = nil }

    override func tearDown() async throws {
        letTitlesCome()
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
    private func shows(_ name: String) -> Bool { server.requests.contains { $0.path.hasSuffix("/Items/" + film(name).id + "/Images/Primary") } }
    private func asked(_ test: (FakeServer.Request) -> Bool) -> Int { server.requests.filter(test).count }

    func testTheFirstLettersFindTheTitlesFromLastTime() async throws {
        try signIn(Answers(titles: ["Dark City"], suggestionsTake: Answers.never, searchTakes: Answers.never))
        await DiskCache.shared.write([film("Dark City"), film("Amélie")], key)
        open()
        try await type("dar")
        let isFound = await eventually { self.shows("Dark City") }
        XCTAssertTrue(isFound)
        XCTAssertFalse(shows("Amélie"))
        // New titles are only asked for after the suggestions. A long list would hold up the search on a slow line.
        XCTAssertEqual(asked(Self.isForTitles), 0)
        #if os(macOS)
        // Return opens the first of them.
        try pressReturn()
        XCTAssertEqual(model.page.route, .detail(film("Dark City")))
        #endif
    }

    #if os(macOS)
    private func pressReturn() throws { try XCTUnwrap(window?.firstResponder as? NSTextView).doCommand(by: #selector(NSResponder.insertNewline(_:))) }

    func testATitleThatsGoneLeavesThePageOnceTheServerHasSearched() async throws {
        try signIn(Answers(suggestionsTake: Answers.never, silentFor: "da"))
        await DiskCache.shared.write([film("Dark City")], key)
        open()
        try await type("da")
        let isFound = await eventually { self.shows("Dark City") }
        XCTAssertTrue(isFound)
        try await type("r")
        // Return opens it for as long as it's there.
        let isGone = await eventually { self.model.back(); try? self.pressReturn(); return self.model.page.route == .home }
        XCTAssertTrue(isGone)
    }
    #endif

    func testTitlesThatComeWhileTypingAreLookedThroughAtOnce() async throws {
        // Nobody has been here before, so nothing is on the disk.
        try signIn(Answers(titles: ["Dark City"], titlesTake: 1, suggestionsTake: Answers.never, searchTakes: Answers.never))
        open()
        try await type("dar")
        let isFound = await eventually { self.shows("Dark City") }
        XCTAssertTrue(isFound)
    }

    func testTitlesThatComeBetweenTwoLettersAreLookedThroughToo() async throws {
        try signIn(Answers(titles: ["Dark City"], titlesTake: 0.4, suggestionsTake: Answers.never, found: ["Day One"], silentFor: "dar"))
        await holdTitles()
        open()
        try await type("da")
        let isFound = await eventually { self.shows("Day One") }
        XCTAssertTrue(isFound)
        letTitlesCome()
        let areAsked = await eventually { self.asked(Self.isForTitles) > 0 }
        XCTAssertTrue(areAsked)
        try await type("r")
        let isKnown = await eventually { self.shows("Dark City") }
        XCTAssertTrue(isKnown)
    }

    #if os(macOS)
    func testTitlesThatDontMatchLeaveTheResultsOfTheLastLetters() async throws {
        try signIn(Answers(titles: ["Amélie"], titlesTake: 0.4, suggestionsTake: Answers.never, found: ["Day One"], silentFor: "dar"))
        await holdTitles()
        open()
        try await type("da")
        let isFound = await eventually { self.shows("Day One") }
        XCTAssertTrue(isFound)
        letTitlesCome()
        let areAsked = await eventually { self.asked(Self.isForTitles) > 0 }
        XCTAssertTrue(areAsked)
        try await type("r")
        let areHere = await eventually { PageStore.shared.has(self.key) }
        XCTAssertTrue(areHere)
        try await Task.sleep(for: .milliseconds(200))
        try pressReturn()
        XCTAssertEqual(model.page.route, .detail(film("Day One")))
    }
    #endif

    func testTitlesThatFailOnTheFirstStartArentAskedForTwice() async throws {
        try signIn(Answers(titles: nil, suggestions: ["New One"], suggestionsTake: 1))
        open()
        let isShown = await eventually { self.shows("New One") }
        XCTAssertTrue(isShown)
        try await Task.sleep(for: .milliseconds(800))
        XCTAssertEqual(asked(Self.isForTitles), 1)
    }

    func testTitlesThatComeLateLeaveWhatTheServerFound() async throws {
        try signIn(Answers(titles: ["Dark City"], found: ["Darkest Hour"]))
        await holdTitles()
        open()
        try await type("dar")
        let isFound = await eventually { self.shows("Darkest Hour") }
        XCTAssertTrue(isFound)
        XCTAssertFalse(PageStore.shared.has(key))
        letTitlesCome()
        let areHere = await eventually { PageStore.shared.has(self.key) }
        XCTAssertTrue(areHere)
        try await Task.sleep(for: .milliseconds(800))
        XCTAssertFalse(shows("Dark City"))
    }

    func testTitlesThatComeLateDontBringBackWhatTheServerDidntFind() async throws {
        try signIn(Answers(titles: ["Dark City"]))
        await holdTitles()
        open()
        try await type("dar")
        let isSearched = await eventually { self.asked { $0.query["searchTerm"] == "dar" } > 0 }
        XCTAssertTrue(isSearched)
        // The server answers at once. Nothing can be seen of it, so the page gets a second to take it in.
        try await Task.sleep(for: .seconds(1))
        XCTAssertFalse(PageStore.shared.has(key))
        letTitlesCome()
        let areHere = await eventually { PageStore.shared.has(self.key) }
        XCTAssertTrue(areHere)
        try await Task.sleep(for: .milliseconds(800))
        XCTAssertFalse(shows("Dark City"))
    }

    func testATitleThatsGoneFromTheServerIsForgotten() async throws {
        try signIn(Answers(titles: ["Amélie"]))
        await DiskCache.shared.write([film("Dark City"), film("Amélie")], key)
        open()
        let isRenewed = await eventually { PageStore.shared.isFresh(self.key, within: 60) }
        XCTAssertTrue(isRenewed)
        try await type("dar")
        try await Task.sleep(for: .milliseconds(1200))
        XCTAssertFalse(shows("Dark City"))
        let saved: [Item]? = await DiskCache.shared.read(key)
        XCTAssertEqual(saved?.map(\.name), ["Amélie"])
    }

    func testAnotherAccountsTitlesArentLookedThrough() async throws {
        try signIn(Answers(suggestionsTake: Answers.never, searchTakes: Answers.never))
        // The page is made before the app has moved over to the new account.
        PageStore.shared.user = "someone else"
        PageStore.shared.set([film("Dark City")], PageRequest.titles(user: "someone else").key)
        open()
        try await Task.sleep(for: .milliseconds(500))
        try await type("dar")
        try await Task.sleep(for: .milliseconds(1200))
        XCTAssertFalse(shows("Dark City"))
    }

    func testOpeningItAgainFetchesNothingAndKeepsTheSuggestions() async throws {
        try signIn(Answers(titles: ["Dark City"], suggestions: ["New One"]))
        await DiskCache.shared.write([film("Old One")], PageRequest.suggestions(user: user).key)
        open()
        let isRenewed = await eventually { PageStore.shared.isFresh(PageRequest.suggestions(user: self.user).key, within: 60) && PageStore.shared.isFresh(self.key, within: 60) }
        XCTAssertTrue(isRenewed)
        let isKept = await eventually { self.shows("Old One") }
        XCTAssertTrue(isKept)
        try await Task.sleep(for: .milliseconds(800))
        // They'd change under the pointer otherwise.
        XCTAssertFalse(shows("New One"))
        close()
        open()
        let isShown = await eventually { self.shows("New One") }
        XCTAssertTrue(isShown)
        XCTAssertEqual(asked(Self.isForSuggestions), 1)
        XCTAssertEqual(asked(Self.isForTitles), 1)
    }
}
