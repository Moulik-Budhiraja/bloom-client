import SwiftUI
import Synchronization
import XCTest
@testable import Bloom

/// What search shows when the server is slow, goes wrong or can't be reached.
@MainActor final class SearchTests: XCTestCase {
    private func row(_ title: String, _ names: String...) -> SearchPage.Group { (title, names.map { Item(id: $0, name: $0) }) }
    private func lines(_ rows: [SearchPage.Group]) -> [String] { rows.map { $0.title + ": " + $0.items.map(\.id).joined(separator: ", ") } }

    func testRowsAreInTheSameOrderWhateverComesFirst() {
        let rows = [row("People", "Friendly"), row("Artists", "Friends of Mine"), row("Songs", "Friend"), row("Shows"), row("Movies", "known"), row("Movies", "answered")]
        XCTAssertEqual(lines(SearchPage.arranged(rows, for: "frien")), ["Movies: answered", "Songs: Friend", "Artists: Friends of Mine", "People: Friendly"])
        XCTAssertEqual(lines(SearchPage.arranged(rows.reversed(), for: "friend")), ["Songs: Friend", "Movies: known", "Artists: Friends of Mine", "People: Friendly"])
    }

    func testNothingOfTheLastWordIsAboveWhatIsKnownOfTheNewOne() {
        let page = [row("Movies", "last"), row("Episodes", "last"), row("Collections", "last"), row("Artists", "Primal Scream", "Prince"), row("People", "last")]
        XCTAssertEqual(lines(SearchPage.early([row("Movies", "new")], on: page, for: "prin")), ["Movies: new", "Episodes: last", "Artists: Primal Scream, Prince", "People: last"])
        XCTAssertEqual(lines(SearchPage.early([row("Collections", "new")], on: page, for: "prin")), ["Collections: new", "Artists: Primal Scream, Prince", "People: last"])
        // A row with an exact match goes first, and its first card still is for the last word.
        XCTAssertEqual(lines(SearchPage.early([row("Movies", "Prince of Persia")], on: page, for: "prince")), ["Movies: Prince of Persia", "Episodes: last", "People: last"])
    }

    #if os(macOS)
    // MARK: The page itself

    @Observable fileprivate final class Front { var isActive = true }
    private struct Host: View {
        let front: Front
        var body: some View { SearchPage().environment(\.isActivePage, front.isActive) }
    }
    private let front = Front()
    private var model: AppModel!
    private var window: NSWindow!
    private var servers: [FakeServer] = []
    nonisolated private static let nothing = #"{"Items":[]}"#
    nonisolated private static func items(_ name: String) -> String { #"{"Items":[{"Id":"\#(name)","Name":"\#(name)"}]}"# }
    /// A film and a collection for the page to know before anyone types.
    nonisolated private static let titles = #"{"Items":[{"Id":"f","Name":"Silent River","Type":"Movie"},{"Id":"c","Name":"Silent Films","Type":"BoxSet"}]}"#
    nonisolated private static let info = #"{"Id":"search","ServerName":"Home","Version":"12.4.0"}"#
    nonisolated private static func kind(_ request: FakeServer.Request) -> String { request.path == "/Persons" ? "People" : request.path == "/Artists" ? "Artists" : request.query["includeItemTypes"] ?? "" }

    /// A server that answers searches like this.
    private static func server(_ answer: @escaping @Sendable (_ kind: String, _ term: String) -> FakeServer.Reply) throws -> FakeServer {
        try FakeServer { request in request.query["searchTerm"].map { answer(kind(request), $0) } ?? .json(request.path == "/System/Info/Public" ? info : titles) }
    }

    /// Opens the page with the titles it knows, in a window that isn't on the screen.
    private func open(_ server: FakeServer, other: FakeServer? = nil) async throws {
        servers = [server] + [other].compactMap { $0 }
        let defaults = UserDefaults(suiteName: "tests.search")!
        defaults.removePersistentDomain(forName: "tests.search")
        model = AppModel(defaults: defaults)
        model.requests.port = 1
        // A new one each time, because pages are kept on the disk for each user.
        let result = try JSONDecoder.jellyfin.decode(AuthResult.self, from: Data(#"{"AccessToken":"t","User":{"Id":"\#(UUID().uuidString)","Name":"Test"}}"#.utf8))
        model.accounts.add(result, info: try JSONDecoder.jellyfin.decode(PublicInfo.self, from: Data(Self.info.utf8)), url: server.url, others: servers.dropFirst().map(\.url))
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 800), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: Host(front: front).environment(model).environment(\.metrics, Metrics(width: 1200, height: 800)))
        readAloud(true)
        let isReady = await eventually { self.field != nil && server.requests.contains { Self.kind($0) == "Movie,Series,BoxSet" } }
        XCTAssertTrue(isReady)
        try await Task.sleep(for: .milliseconds(300))
    }

    private func close() {
        readAloud(false)
        window.contentView = nil
        model.accounts.all.forEach(model.accounts.signOut)
        (model, window, servers) = (nil, nil, [])
    }

    /// SwiftUI only says what's on a page when there's someone to read it to.
    private func readAloud(_ isOn: Bool) { _ = NSApp.perform(NSSelectorFromString("accessibilitySetValue:forAttribute:"), with: isOn as NSNumber, with: "AXEnhancedUserInterface") }

    private var field: NSTextField? {
        func find(_ view: NSView?) -> NSTextField? { view as? NSTextField ?? view?.subviews.lazy.compactMap(find).first }
        return find(window.contentView)
    }

    private func type(_ words: String) {
        if field?.currentEditor() == nil { window.makeFirstResponder(field) }
        let editor = field?.currentEditor() as? NSTextView
        editor?.insertText(words, replacementRange: NSRange(location: 0, length: editor!.string.utf16.count))
    }

    /// Every text on the page, with what it's on.
    private var elements: [(text: String, element: NSObject)] {
        func ask(_ element: NSObject, _ what: String) -> Any? { element.responds(to: NSSelectorFromString(what)) ? element.value(forKey: what) : nil }
        func texts(_ element: NSObject) -> [(String, NSObject)] {
            ["accessibilityLabel", "accessibilityValue"].compactMap { ask(element, $0) as? String }.map { ($0, element) } + (ask(element, "accessibilityChildren") as? [NSObject] ?? []).flatMap(texts)
        }
        return window.contentView.map(texts) ?? []
    }
    private var page: [String] { elements.map(\.text) }
    private func shows(_ texts: String...) async -> Bool { await eventually { Set(texts).isSubset(of: self.page) } }

    func testQuickSearchTakesTypingOnOpenAndReopen() async throws {
        let hold = FakeServer.Hold()
        let server = try Self.server { _, _ in .held(.json(Self.nothing), by: hold) }
        try await open(server)
        defer { hold.release(); close() }
        let setup = WindowSetup.Coordinator(model, PlayerControls())
        setup.attach(window)
        defer { withExtendedLifetime(setup) {} }
        window.contentView = NSHostingView(rootView: Color.clear.modifier(QuickSearchOverlay()).environment(model).environment(\.metrics, Metrics(width: 1200, height: 800)))
        window.contentView?.layoutSubtreeIfNeeded()
        func press(_ letter: String, _ code: UInt16, _ modifiers: NSEvent.ModifierFlags = []) throws {
            NSApp.sendEvent(try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, characters: letter, charactersIgnoringModifiers: letter, isARepeat: false, keyCode: code)))
        }

        // Close before the first field appears. Its keys must never reach the next one.
        try press("k", 40, .command)
        try press("s", 1)
        let deleting = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "\u{7f}", charactersIgnoringModifiers: "\u{7f}", isARepeat: false, keyCode: 51))
        XCTAssertTrue(try XCTUnwrap(model.quickSearch).holdUntilFocused(deleting))
        try press("\u{1b}", 53)
        for _ in 0 ..< 2 {
            try press("k", 40, .command)
            let search = try XCTUnwrap(model.quickSearch)
            try press("a", 0)
            try press("b", 11)
            let typed = await eventually(within: 3) { search.text == "ab" }
            XCTAssertTrue(typed)
            let field = try XCTUnwrap(field)
            XCTAssertTrue(field.currentEditor() === window.firstResponder)
            window.makeFirstResponder(nil)
            search.focus(in: model)
            XCTAssertTrue(field.currentEditor() === window.firstResponder)
            try press("\u{1b}", 53)
            XCTAssertNil(model.quickSearch)
            let closed = await eventually(within: 3) { self.field == nil }
            XCTAssertTrue(closed)
        }

        model.remembered.change { $0.add(.init(words: "silent")) }
        try press("k", 40, .command)
        let search = try XCTUnwrap(model.quickSearch)
        try press("\r", 36)
        try press("s", 1)
        let appended = await eventually(within: 3) { search.text == "silents" }
        XCTAssertTrue(appended)
        try press("k", 40, .command)

        model.remembered.change {
            $0.add(.init(Item(id: "c", name: "Silent Films", type: "BoxSet")))
            $0.add(.init(Item(id: "f", name: "Silent River", type: "Movie")))
        }
        try press("k", 40, .command)
        try press("\r", 36)
        try press("\u{f701}", 125)
        let opened = await eventually(within: 3) { self.model.quickSearch == nil }
        XCTAssertTrue(opened)
        guard case let .detail(item) = model.page.route else { return XCTFail("Return was pressed before Down") }
        XCTAssertEqual(item.id, "f")
    }

    func testQuickSearchKeepsTheChosenTitleAsMatchesArrive() async throws {
        let server = try Self.server { kind, _ in .json(kind == "People" || kind == "Artists" ? Self.nothing : Self.titles) }
        try await open(server)
        defer { close() }
        model.toggleQuickSearch()
        let search = try XCTUnwrap(model.quickSearch)
        search.recent = [.init(title: "silent", item: nil)]
        search.open(search.choice, in: model)
        XCTAssertEqual(search.text, "silent")
        await search.search(in: model)
        search.move(1)
        XCTAssertEqual(search.choice?.id, "c")
        await search.match([Item(id: "new", name: "Silent"), Item(id: "f", name: "Silent River")], in: model)
        XCTAssertEqual(search.rows.map(\.id), ["new", "f", "c"])
        XCTAssertEqual(search.choice?.id, "c")
        search.open(search.choice, in: model)
        XCTAssertNil(model.quickSearch)
        guard case let .collection(item) = model.page.route else { return XCTFail("Expected the collection") }
        XCTAssertEqual(item.id, "c")
        XCTAssertEqual(model.remembered.memory.recent.first?.item, "c")
    }

    func testQuickSearchKeepsTheListInPlaceBetweenKeystrokes() async throws {
        let server = try Self.server { _, _ in .json(Self.nothing) }
        try await open(server)
        defer { close() }
        model.remembered.change { $0.add(.init(words: "silent")) }
        model.toggleQuickSearch()
        let search = try XCTUnwrap(model.quickSearch)
        XCTAssertEqual(search.displayedRows.first?.title, "silent")

        let titles = [Item(id: "f", name: "Silent River", type: "Movie"), Item(id: "c", name: "Silent Films", type: "BoxSet")]
        search.text = "s"
        XCTAssertEqual(search.displayedRows.first?.title, "silent")
        await search.match(titles, in: model)
        search.move(1)
        let old = try XCTUnwrap(search.choice)
        for term in ["si", "sil", "si", "river"] {
            search.text = term
            XCTAssertEqual(search.displayedRows.map(\.id), ["f", "c"])
            XCTAssertEqual(search.highlightedID, old.id)
            XCTAssertNil(search.choice)
        }
        search.open(old, in: model)
        XCTAssertTrue(model.quickSearch === search)
        search.open(search.choice, in: model)
        await search.match(titles, in: model)
        guard case let .detail(item) = model.page.route else { return XCTFail("Return should wait for the new match") }
        XCTAssertEqual(item.id, "f")
    }

    func testQuickSearchRetiresThePreviousListWhenAnEmptySearchFinishes() async throws {
        let server = try Self.server { _, _ in .json(Self.nothing) }
        try await open(server)
        defer { close() }
        model.toggleQuickSearch()
        let search = try XCTUnwrap(model.quickSearch)
        search.recent = [.init(title: "recent", item: nil)]
        search.text = "river"
        await search.match([Item(id: "f", name: "Silent River")], in: model)
        search.text = "nothing"
        await search.match([], in: model)
        XCTAssertEqual(search.displayedRows.map(\.id), ["f"])
        await search.search(in: model)
        XCTAssertTrue(search.displayedRows.isEmpty)
        XCTAssertEqual(search.emptyMessage, "No results")
        search.text = "another"
        XCTAssertTrue(search.displayedRows.isEmpty)
        XCTAssertEqual(search.emptyMessage, "No results")
        search.text = ""
        XCTAssertNil(search.emptyMessage)
        XCTAssertEqual(search.choice?.title, "recent")
    }

    func testQuickSearchDiscardsOldRepliesAndPendingReturn() async throws {
        let hold = FakeServer.Hold()
        let server = try Self.server { _, _ in .held(.json(Self.titles), by: hold) }
        try await open(server)
        defer { hold.release(); close() }
        model.toggleQuickSearch()
        let search = try XCTUnwrap(model.quickSearch)
        search.text = "silent"
        search.open(search.choice, in: model)
        let pending = Task { await search.search(in: model) }
        let asked = await eventually { server.requests.contains { $0.query["searchTerm"] == "silent" } }
        XCTAssertTrue(asked)
        search.text = "  amelie "
        await search.match([Item(id: "movie", name: "Amélie")], in: model)
        hold.release()
        await pending.value
        XCTAssertEqual(search.rows.map(\.id), ["movie"])
        XCTAssertTrue(model.quickSearch === search)
        search.text = "silent"
        XCTAssertNil(search.choice)
        search.open(nil, in: model)
        model.toggleQuickSearch()
        await search.match([Item(id: "late", name: "Silent")], in: model)
        XCTAssertEqual(model.page.route, .home)
        XCTAssertNil(model.quickSearch)
    }

    func testQuickSearchReturnBeforeAnAnswerOpensTheFirstResult() async throws {
        let server = try Self.server { kind, _ in .json(kind == "People" || kind == "Artists" ? Self.nothing : Self.titles) }
        try await open(server)
        defer { close() }
        model.toggleQuickSearch()
        let search = try XCTUnwrap(model.quickSearch)
        search.text = "silent"
        search.open(nil, in: model)
        await search.search(in: model)
        guard case let .detail(item) = model.page.route else { return XCTFail("Expected the movie") }
        XCTAssertEqual(item.id, "f")
        XCTAssertNil(model.quickSearch)
    }

    func testQuickSearchReturnDoesNotWaitForAnUnrelatedArtistLookup() async throws {
        let hold = FakeServer.Hold()
        let server = try Self.server { kind, _ in
            if kind == "Artists" { return .held(.json(Self.nothing), by: hold) }
            if kind == "People" { return .json(#"{"Items":[{"Id":"person","Name":"Cate","Type":"Person"}]}"#) }
            return .json(Self.nothing)
        }
        try await open(server)
        defer { hold.release(); close() }
        model.toggleQuickSearch()
        let search = try XCTUnwrap(model.quickSearch)
        search.text = "cate"
        search.open(nil, in: model)
        let pending = Task { await search.search(in: model) }
        let opened = await eventually(within: 3) { self.model.quickSearch == nil }
        hold.release()
        await pending.value
        XCTAssertTrue(opened)
        guard case let .person(item) = model.page.route else { return XCTFail("Expected the person") }
        XCTAssertEqual(item.id, "person")
    }

    func testTitlesThatArriveWhileTypingAreSearchedWithoutAskingAgain() async throws {
        let titles = FakeServer.Hold(), search = FakeServer.Hold()
        let server = try FakeServer { request in
            let kind = Self.kind(request)
            if kind == "Movie,Series,BoxSet" { return .held(.json(Self.titles), by: titles) }
            guard let term = request.query["searchTerm"] else { return .json(request.path == "/System/Info/Public" ? Self.info : Self.nothing) }
            if term == "s" { return .json(kind == "Movie" ? Self.items("Summer") : Self.nothing) }
            return .held(kind == "Movie" ? .status(500) : .json(kind == "Episode" ? Self.items("one") : Self.nothing), by: search)
        }
        try await open(server)
        defer { titles.release(); search.release(); close() }
        type("s")
        let isShown = await shows("Summer")
        XCTAssertTrue(isShown, "\(page)")
        type("silent")
        let asked = await eventually { server.requests.contains { $0.query["searchTerm"] == "silent" } }
        XCTAssertTrue(asked)
        titles.release()
        let early = await eventually {
            let page = self.page
            return page.contains("Silent River") && page.contains("Collections") && !page.contains("Summer")
        }
        XCTAssertTrue(early, "\(page)")
        search.release()
        // The film search failed, but the server did say there was no collection.
        let final = await eventually {
            let page = self.page
            return page.contains("Silent River") && page.contains("Episodes") && !page.contains("Collections")
        }
        XCTAssertTrue(final, "\(page)")
        let count = await settled { server.requests.filter { $0.query["searchTerm"] == "silent" }.count }
        XCTAssertEqual(count, 13)
    }

    func testLateTitlesKeepTheAnswersAlreadyOnScreen() async throws {
        let titles = FakeServer.Hold(), movie = FakeServer.Hold()
        let server = try FakeServer { request in
            let kind = Self.kind(request)
            if kind == "Movie,Series,BoxSet" { return .held(.json(Self.titles), by: titles) }
            guard request.query["searchTerm"] == "silent" else { return .json(request.path == "/System/Info/Public" ? Self.info : Self.nothing) }
            if kind == "Movie" { return .held(.json(Self.items("Silent Lake")), by: movie) }
            return .json(kind == "Episode" ? Self.items("one") : Self.nothing)
        }
        try await open(server)
        defer { titles.release(); movie.release(); close() }
        type("silent")
        let episodes = await shows("Episodes", "one")
        XCTAssertTrue(episodes, "\(page)")
        XCTAssertFalse(page.contains("Silent River"))
        let requests = { server.requests.filter { $0.query["searchTerm"] == "silent" }.count }
        let sent = await eventually { requests() == 13 }
        XCTAssertTrue(sent)
        // The server has answered for collections. Only the movie request is outstanding.
        titles.release()
        let appears = await shows("Silent River", "Episodes", "one")
        XCTAssertTrue(appears, "\(page)")
        XCTAssertFalse(page.contains("Collections"), "\(page)")
        movie.release()
        // Accessibility can still list the outgoing card while the new one fades in.
        func hasFinalRows(_ page: [String]) -> Bool {
            page.contains("Silent Lake") && page.contains("Episodes") && page.contains("one")
                && !page.contains("Silent River") && !page.contains("Collections") && !page.contains("Silent Films")
        }
        let final = await eventually { hasFinalRows(self.page) }
        XCTAssertTrue(final, "\(page)")
        let count = await settled(requests)
        XCTAssertEqual(count, 13)
        let stable = page
        XCTAssertTrue(hasFinalRows(stable), "\(stable)")
    }

    func testTitlesArrivingBetweenSearchAttemptsKeepTheEpisodeAndTheEmptyAnswer() async throws {
        try await retryWithLateTitles(betweenAttempts: true)
    }

    func testTitlesArrivingDuringARetryKeepTheEpisodeAndTheEmptyAnswer() async throws {
        try await retryWithLateTitles(betweenAttempts: false)
    }

    private func retryWithLateTitles(betweenAttempts: Bool) async throws {
        let titles = FakeServer.Hold(), movie = FakeServer.Hold()
        let calls = Mutex([String: Int]())
        let server = try FakeServer { request in
            let kind = Self.kind(request)
            if kind == "Movie,Series,BoxSet" { return .held(.json(Self.titles), by: titles) }
            guard request.query["searchTerm"] == "silent" else { return .json(request.path == "/System/Info/Public" ? Self.info : Self.nothing) }
            let first = calls.withLock { counts in
                counts[kind, default: 0] += 1
                return counts[kind] == 1
            }
            switch kind {
            case "Movie": return first ? .status(503) : .held(.json(Self.items("Silent Lake")), by: movie)
            case "Episode": return first ? .json(Self.items("one")) : .status(500)
            case "BoxSet": return first ? .json(Self.nothing) : .status(500)
            default: return .json(Self.nothing)
            }
        }
        // A page behind another can finish its first search but waits to retry until it comes back.
        front.isActive = !betweenAttempts
        try await open(server)
        defer { titles.release(); movie.release(); close() }
        model.libraries = [Item(id: "films", name: "Films", type: "CollectionFolder")]
        type("silent")
        let first = await shows("Episodes", "one")
        XCTAssertTrue(first, "\(page)")
        func movieCount() -> Int { calls.withLock { $0["Movie", default: 0] } }
        if !betweenAttempts {
            let retry = await eventually { movieCount() == 2 }
            XCTAssertTrue(retry)
        }
        titles.release()
        let local = await shows("Silent River", "Episodes", "one")
        XCTAssertTrue(local, "\(page)")
        XCTAssertFalse(page.contains("Silent Films"), "\(page)")
        if betweenAttempts {
            XCTAssertEqual(movieCount(), 1)
            front.isActive = true
            let retry = await eventually { movieCount() == 2 }
            XCTAssertTrue(retry)
        }
        movie.release()
        let replaced = await eventually {
            let page = self.page
            return page.contains("Silent Lake") && page.contains("one") && !page.contains("Silent River") && !page.contains("Collections")
        }
        XCTAssertTrue(replaced, "\(page)")
        XCTAssertEqual(movieCount(), 2)
    }

    func testEmptySearchAnswersSurviveFailuresUntilReplacedOrTheWordsChange() async throws {
        let calls = Mutex([String: Int]())
        let secondReply = FakeServer.Hold()
        let server = try Self.server { kind, term in
            guard term == "silent" else { return kind == "Movie" ? .status(500) : .json(Self.nothing) }
            let attempt = calls.withLock { counts in
                counts[kind, default: 0] += 1
                return counts[kind, default: 0]
            }
            switch (kind, attempt) {
            case ("Episode", 1): return .status(503)
            case ("Movie", 2), ("BoxSet", 2): return .status(503)
            case ("Episode", 2): return .held(.json(Self.items("second")), by: secondReply)
            case ("Movie", 3): return .json(Self.items("Silent Lake"))
            default: return .json(Self.nothing)
            }
        }
        try await open(server)
        defer { secondReply.release(); close() }
        model.libraries = [Item(id: "films", name: "Films", type: "CollectionFolder")]
        // Let the initial network notification pass before counting retries.
        _ = await eventually(within: 5) { self.model.reconnections > 0 }
        type("silent")
        let empty = await shows("Part of the search didn't work.")
        XCTAssertTrue(empty, "\(page)")
        secondReply.release()
        let second = await shows("Episodes", "second")
        XCTAssertTrue(second, "\(page)")
        XCTAssertFalse(page.contains("Movies") || page.contains("Collections"), "\(page)")
        // A second partial reply stops automatic retries. A reconnect gives the server another chance.
        try await Task.sleep(for: .seconds(3))
        XCTAssertEqual(calls.withLock { $0["Movie"] }, 2)
        model.reconnections += 1
        let third = await eventually { self.page.contains("Silent Lake") && !self.page.contains("second") }
        XCTAssertTrue(third, "\(page)")
        XCTAssertEqual(calls.withLock { $0["Movie"] }, 3)
        type("river")
        let fresh = await eventually {
            server.requests.contains { $0.query["searchTerm"] == "river" && Self.kind($0) == "Movie" }
                && self.page.contains("Silent River") && !self.page.contains("Silent Lake")
        }
        XCTAssertTrue(fresh, "\(page)")
    }

    func testOneRequestThatHangsDoesntHoldUpTheOthers() async throws {
        let server = try Self.server { kind, _ in kind == "Movie" || kind == "People" ? .after(60, .json(Self.nothing)) : .json(kind == "Episode" ? Self.items("one") : Self.nothing) }
        try await open(server)
        defer { close() }
        type("silent")
        let isShown = await shows("Episodes", "one")
        XCTAssertTrue(isShown, "\(page)")
        // The film is known, and the server says nothing about it. It does say that there's no such collection.
        XCTAssertTrue(page.contains("Movies"), "\(page)")
        XCTAssertFalse(page.contains("Collections"), "\(page)")
    }

    func testAGroupThatFailsKeepsWhatIsKnown() async throws {
        let server = try Self.server { kind, _ in kind == "Movie" ? .status(500) : .json(kind == "Episode" ? Self.items("one") : Self.nothing) }
        try await open(server)
        defer { close() }
        type("silent")
        let isShown = await shows("Episodes", "Silent River")
        XCTAssertTrue(isShown, "\(page)")
    }

    func testNotHavingItIsOnlySaidWhenTheServerSaysSo() async throws {
        let isBroken = Mutex(true)
        let server = try Self.server { kind, _ in kind == "Episode" && isBroken.withLock { $0 } ? .status(500) : .json(Self.nothing) }
        try await open(server)
        defer { close() }
        type("nowhere")
        var isSaid = await shows("Part of the search didn't work.", "Try again")
        XCTAssertTrue(isSaid, "\(page)")
        isBroken.withLock { $0 = false }
        _ = elements.first { $0.text == "Try again" }?.element.perform(NSSelectorFromString("accessibilityPerformPress"))
        isSaid = await shows("“nowhere” isn't in your library.")
        XCTAssertTrue(isSaid, "\(page)")
    }

    func testKnownTitlesAreAllThereIsWithoutAServer() async throws {
        let server = try Self.server { _, _ in .gone }
        try await open(server)
        defer { close() }
        type("silent")
        let isAsked = await eventually { server.requests.filter { $0.query["searchTerm"] != nil }.count >= 13 }
        XCTAssertTrue(isAsked)
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertTrue(page.contains("Movies") && page.contains("Collections"), "\(page)")
        type("nowhere")
        let isSaid = await shows("Can't reach Home.")
        XCTAssertTrue(isSaid, "\(page)")
    }

    func testASearchStartsAgainAtTheServersOtherAddress() async throws {
        // Away from home, where the address from last time is a dead end. The app finds the other one a second or two after it starts.
        let away = try FakeServer { _ in .after(60, .status(404)) }
        let server = try FakeServer { request in
            if request.path == "/System/Info/Public" { return .after(0.3, .json(Self.info)) }
            return .json(Self.kind(request) == "Episode" ? Self.items("one") : Self.nothing)
        }
        try await open(away, other: server)
        defer { close() }
        type("silent")
        let isAsked = await eventually { away.requests.contains { $0.query["searchTerm"] != nil } }
        XCTAssertTrue(isAsked)
        let isShown = await shows("Episodes")
        XCTAssertTrue(isShown, "\(page)")
    }

    func testRowsStayWhileSomeoneTypesOn() async throws {
        let server = try Self.server { kind, term in
            guard term != "silent riv" else { return .after(60, .json(Self.nothing)) }
            let answer = kind == "Movie" ? Self.items("Silent River") : kind == "People" ? Self.items("Riva") : Self.nothing
            return term == "silent" ? .json(answer) : .after(0.5, .json(answer))
        }
        try await open(server)
        defer { close() }
        type("silent")
        var isShown = await shows("Movies", "People")
        XCTAssertTrue(isShown, "\(page)")
        type("silent r")
        let end = Date().addingTimeInterval(1.5)
        var isGone = false
        while Date() < end { isGone = isGone || !page.contains("People"); try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertFalse(isGone, "The rows below the known titles went with the letter")
        // Without an answer they don't stay for a word they may have nothing to do with.
        type("silent riv")
        isShown = await eventually { !self.page.contains("People") }
        XCTAssertTrue(isShown, "\(page)")
        XCTAssertTrue(page.contains("Movies"), "\(page)")
    }
    #endif
}
