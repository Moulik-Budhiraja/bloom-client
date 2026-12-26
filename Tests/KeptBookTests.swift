import PDFKit
import SwiftUI
import XCTest
@testable import Bloom

/// Books that are opened again.
@MainActor final class KeptBookTests: XCTestCase {
    /// What the server says about the book. Tests change it between two openings.
    private final class Shelf: @unchecked Sendable {
        private let lock = NSLock()
        private var now: FakeServer.Reply, nowWhole: FakeServer.Reply?
        init(_ reply: FakeServer.Reply) { now = reply }
        var reply: FakeServer.Reply { get { lock.withLock { now } } set { lock.withLock { now = newValue } } }
        /// For whoever asks for all of it, where that's something else than what a single byte gets.
        var whole: FakeServer.Reply? { get { lock.withLock { nowWhole } } set { lock.withLock { nowWhole = newValue } } }
    }

    private let id = UUID().uuidString, token = UUID().uuidString
    private var server: FakeServer!, shelf: Shelf!

    private func serve(_ reply: FakeServer.Reply) throws {
        let shelf = Shelf(reply)
        self.shelf = shelf
        server = try FakeServer { $0.path.hasSuffix("/Download") ? ($0.range == nil ? shelf.whole ?? shelf.reply : shelf.reply) : .json(#"{"Items":[]}"#) }
    }

    /// A folder that no other run and no other copy of Bloom uses.
    private let usual = KeptBooks.root
    override func setUp() async throws { KeptBooks.root = FileManager.default.temporaryDirectory.appending(path: "books-" + UUID().uuidString) }
    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: KeptBooks.root)
        KeptBooks.root = usual
    }

    private func client(_ token: String? = nil, at address: URL? = nil) -> JellyfinClient { JellyfinClient(base: address ?? server.url, token: token ?? self.token, userID: "u", version: "12.4.0") }
    /// Nobody answers there.
    private var nowhere: URL { URL(string: "http://127.0.0.1:9")! }

    private func book(_ id: String? = nil, _ name: String = "issue.cbz") -> Item {
        var item = Item(id: id ?? self.id, name: "Issue", type: "Book")
        item.path = "/books/" + name
        return item
    }
    private func pages(_ client: JellyfinClient, _ name: String = "issue.cbz", id: String? = nil) async throws -> Int {
        switch try await BookFile.open(book(id, name), client: client) {
        case let .pages(files): return files.filter { FileManager.default.fileExists(atPath: $0.path) }.count
        case let .chapters(files, _): return files.count
        case let .pdf(document): return document.pageCount
        }
    }
    private func message(_ client: JellyfinClient) async -> String? {
        do { _ = try await pages(client); return nil } catch { return (error as? JellyfinError)?.localizedDescription ?? "\(type(of: error))" }
    }
    /// How often the whole book was asked for. The other requests want a single byte.
    private var fetched: Int { server.requests.filter { $0.path.hasSuffix("/Download") && $0.range == nil }.count }

    /// A zip file whose entries aren't compressed.
    private func zip(_ entries: [(name: String, data: Data)]) -> Data {
        func crc(_ data: Data) -> UInt32 {
            var sum = ~UInt32(0)
            for byte in data {
                sum ^= UInt32(byte)
                for _ in 0 ..< 8 {
                    let isOdd = sum & 1 == 1
                    sum >>= 1
                    if isOdd { sum ^= 0xEDB8_8320 }
                }
            }
            return ~sum
        }
        var file = Data(), list = Data()
        func add<T: FixedWidthInteger>(_ values: T..., to data: inout Data) { for value in values { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } } }
        for (name, data) in entries {
            let place = UInt32(file.count), sum = crc(data), size = UInt32(data.count), length = UInt16(name.utf8.count)
            add(UInt32(0x0403_4B50), to: &file); add(UInt16(20), 0, 0, 0, 0x21, to: &file); add(sum, size, size, to: &file); add(length, 0, to: &file)
            file += Data(name.utf8) + data
            add(UInt32(0x0201_4B50), to: &list); add(UInt16(20), 20, 0, 0, 0, 0x21, to: &list); add(sum, size, size, to: &list); add(length, 0, 0, 0, 0, to: &list); add(UInt32(0), place, to: &list)
            list += Data(name.utf8)
        }
        let start = UInt32(file.count)
        file += list
        add(UInt32(0x0605_4B50), to: &file); add(UInt16(0), 0, UInt16(entries.count), UInt16(entries.count), to: &file); add(UInt32(list.count), start, to: &file); add(UInt16(0), to: &file)
        return file
    }
    private let user = UUID().uuidString
    private func signIn(_ accounts: Accounts, _ token: String) throws {
        let result = try JSONDecoder.jellyfin.decode(AuthResult.self, from: Data(#"{"AccessToken":"\#(token)","User":{"Id":"\#(user)","Name":"Test"}}"#.utf8))
        accounts.add(result, info: try JSONDecoder.jellyfin.decode(PublicInfo.self, from: Data(#"{"Id":"books","Version":"12.4.0"}"#.utf8)), url: server.url)
    }
    private func comic(_ count: Int) -> Data { zip((1 ... count).map { ("page \($0).jpg", Data("page \($0)".utf8)) }) }

    func testABookIsFetchedOnce() async throws {
        try serve(.file(comic(3), breaksAt: nil))
        for _ in 0 ..< 3 {
            let count = try await pages(client())
            XCTAssertEqual(count, 3)
        }
        XCTAssertEqual(server.requests.map(\.range), [nil, "bytes=0-0", "bytes=0-0"])
        // Unpacked is only the one that's open.
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: KeptBooks.unpacked.path).count, 1)
    }

    func testAllKindsOpenAgain() async throws {
        let novel = zip([("META-INF/container.xml", Data(#"<container><rootfiles><rootfile full-path="book.opf"/></rootfiles></container>"#.utf8)),
                         ("book.opf", Data(#"<package><manifest><item id="a" href="a.xhtml"/><item id="b" href="b.xhtml"/></manifest><spine><itemref idref="a"/><itemref idref="b"/></spine></package>"#.utf8)),
                         ("a.xhtml", Data("<p>1</p>".utf8)), ("b.xhtml", Data("<p>2</p>".utf8))])
        let magazine = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 100, height: 100)
        let context = CGContext(consumer: CGDataConsumer(data: magazine)!, mediaBox: &box, nil)!
        for _ in 0 ..< 4 { context.beginPDFPage(nil); context.endPDFPage() }
        context.closePDF()
        for (name, data, length) in [("novel.epub", novel, 2), ("magazine.pdf", magazine as Data, 4)] {
            KeptBooks(token: token).forget()
            try serve(.file(data, breaksAt: nil))
            for _ in 0 ..< 2 {
                let count = try await pages(client(), name)
                XCTAssertEqual(count, length, name)
            }
            XCTAssertEqual(fetched, 1, name)
            let away = try await pages(client(at: nowhere), name)
            XCTAssertEqual(away, length, name)
        }
    }

    func testAnotherFileOnTheServerIsFetched() async throws {
        try serve(.file(comic(3), breaksAt: nil))
        _ = try await pages(client())
        shelf.reply = .file(comic(5), breaksAt: nil)
        let count = try await pages(client())
        XCTAssertEqual(count, 5)
        XCTAssertEqual(fetched, 2)
        // The old one is gone, and the new one is kept instead.
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: KeptBooks(token: token).folder.path).count, 1)
        _ = try await pages(client())
        XCTAssertEqual(fetched, 2)
    }

    /// Whichever of them the folder lists first.
    func testTheNewerOfTwoCopiesCounts() throws {
        let kept = KeptBooks(token: token)
        for newer in ["one", "two"] {
            for mark in ["one", "two"] {
                let download = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
                try Data(mark.utf8).write(to: download)
                let file = try kept.keep(download, id, mark, "cbz")
                try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: mark == newer ? 2000 : 1000)], ofItemAtPath: file.path)
            }
            XCTAssertEqual(try String(contentsOf: XCTUnwrap(kept.file(id)), encoding: .utf8), newer)
        }
    }

    func testAnotherDateIsAnotherFile() {
        func answer(_ code: Int, _ headers: [String: String]) -> URLResponse? { HTTPURLResponse(url: nowhere, statusCode: code, httpVersion: nil, headerFields: headers) }
        let date = "Tue, 22 Dec 2026 10:00:00 GMT", whole = KeptBooks.mark(answer(200, ["Content-Length": "700", "Last-Modified": date]))
        XCTAssertNotNil(whole)
        XCTAssertEqual(KeptBooks.mark(answer(206, ["Content-Length": "1", "Content-Range": "bytes 0-0/700", "Last-Modified": date])), whole)
        XCTAssertNotEqual(KeptBooks.mark(answer(206, ["Content-Length": "1", "Content-Range": "bytes 0-0/700", "Last-Modified": "Mon, 21 Dec 2026 10:00:00 GMT"])), whole)
        XCTAssertNotEqual(KeptBooks.mark(answer(206, ["Content-Length": "1", "Content-Range": "bytes 0-0/701", "Last-Modified": date])), whole)
    }

    /// Without a date nobody can tell, so it's fetched as if it were new.
    func testAServerWithoutDatesSendsItAgain() async throws {
        try serve(.data(comic(3)))
        _ = try await pages(client())
        let count = try await pages(client())
        XCTAssertEqual(count, 3)
        XCTAssertEqual(fetched, 2)
    }

    func testItOpensWhenTheServerCantBeAsked() async throws {
        try serve(.file(comic(3), breaksAt: nil))
        _ = try await pages(client())
        let away = try await pages(client(at: nowhere))
        XCTAssertEqual(away, 3)
        shelf.reply = .status(503)
        let starting = try await pages(client())
        XCTAssertEqual(starting, 3)
        // One that says nothing isn't waited for long.
        shelf.reply = .late("", seconds: 60)
        let start = ContinuousClock.now, silent = try await pages(client())
        XCTAssertEqual(silent, 3)
        XCTAssertLessThan(start.duration(to: .now), .seconds(30))
        // Half of a new one doesn't replace it either.
        shelf.reply = .file(comic(5), breaksAt: 100)
        let before = fetched, half = try await pages(client())
        XCTAssertEqual(half, 3)
        XCTAssertGreaterThan(fetched, before, "the new one was never asked for")
        // Nor does one that the server announces and then fails to send.
        (shelf.reply, shelf.whole) = (.file(comic(5), breaksAt: nil), .status(500))
        let asked = fetched, failing = try await pages(client())
        XCTAssertEqual(failing, 3)
        XCTAssertGreaterThan(fetched, asked, "the new one was never asked for")
        shelf.whole = nil
        // It comes as soon as the connection is better.
        shelf.reply = .file(comic(5), breaksAt: nil)
        let new = try await pages(client())
        XCTAssertEqual(new, 5)
    }

    // MARK: Closed before it's open

    /// Puts a pipe in the place of a book that's kept. Unpacking it goes on for as long as nothing comes through.
    private func putPipe(for id: String) throws -> String {
        let file = try XCTUnwrap(KeptBooks(token: token).file(id)).path
        try FileManager.default.removeItem(atPath: file)
        XCTAssertEqual(mkfifo(file, 0o600), 0)
        return file
    }
    /// The end to write to, which is there once somebody reads.
    private func begun(_ pipe: String) async throws -> FileHandle {
        var end: Int32 = -1
        let isRead = await eventually { end = Darwin.open(pipe, O_WRONLY | O_NONBLOCK | O_CLOEXEC); return end >= 0 }
        XCTAssertTrue(isRead, "nobody unpacks it")
        return FileHandle(fileDescriptor: end, closeOnDealloc: true)
    }
    private var unpacked: [String] { (try? FileManager.default.contentsOfDirectory(atPath: KeptBooks.unpacked.path)) ?? [] }

    func testTwoThatAreUnpackedAtOnceLeaveEachOtherAlone() async throws {
        let slow = comic(3), other = UUID().uuidString
        try serve(.file(slow, breaksAt: nil))
        _ = try await pages(client())
        let pipe = try putPipe(for: id), first = Task { try await pages(client()) }
        let end = try await begun(pipe)
        shelf.reply = .file(comic(5), breaksAt: nil)
        let second = try await BookFile.open(book(other), client: client())
        try end.write(contentsOf: slow)
        try end.close()
        let count = try await first.value
        XCTAssertEqual(count, 3)
        guard case let .pages(files) = second else { return XCTFail("no comic") }
        XCTAssertEqual(files.filter { FileManager.default.fileExists(atPath: $0.path) }.count, 5)
        XCTAssertNotNil(KeptBooks(token: token).file(id))
        XCTAssertNotNil(KeptBooks(token: token).file(other))
    }

    private struct Screen: View {
        let model: AppModel
        var body: some View { ZStack { if let book = model.book { BookReader(item: book) } }.environment(model).environment(\.metrics, Metrics(width: 402, height: 874)).frame(width: 402, height: 874) }
    }

    func testABookThatsClosedWhileItsUnpackedChangesNothingInTheNextOne() async throws {
        let slow = comic(3), other = UUID().uuidString
        try serve(.file(slow, breaksAt: nil))
        let defaults = UserDefaults(suiteName: "tests.books")!
        defaults.removePersistentDomain(forName: "tests.books")
        let model = AppModel(defaults: defaults)
        model.requests.port = 9
        try signIn(model.accounts, token)
        defer { if let account = model.accounts.current { model.accounts.signOut(account) } }
        #if os(macOS)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 402, height: 874), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: Screen(model: model))
        window.contentView?.layoutSubtreeIfNeeded()
        defer { window.contentView = nil; window.close() }
        #else
        let window = UIWindow(windowScene: try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first))
        window.rootViewController = UIHostingController(rootView: Screen(model: model))
        window.isHidden = false
        defer { window.isHidden = true; window.rootViewController = nil }
        #endif
        _ = try await pages(client())
        let pipe = try putPipe(for: id)
        // It would open on its last page, which counts as read.
        UserDefaults.standard.set(2, forKey: "book/" + id)
        defer { for id in [id, other] { UserDefaults.standard.removeObject(forKey: "book/" + id) } }
        model.book = book()
        let end = try await begun(pipe)
        model.book = nil
        try await Task.sleep(for: .milliseconds(100))
        shelf.reply = .file(comic(5), breaksAt: nil)
        model.book = book(other)
        let isOpen = await eventually { model.bookLength == 5 }
        XCTAssertTrue(isOpen)
        model.bookPlace = 1
        // Only now the first one is unpacked.
        try end.write(contentsOf: slow)
        try end.close()
        let isGone = await eventually { unpacked.count == 1 }
        XCTAssertTrue(isGone, "what was unpacked for nobody is still there")
        let isChanged = await eventually(within: 0.5) { model.bookLength != 5 || model.bookPlace != 1 }
        XCTAssertFalse(isChanged, "page \(model.bookPlace + 1) of \(model.bookLength)")
        XCTAssertEqual(UserDefaults.standard.integer(forKey: "book/" + other), 1)
        XCTAssertFalse(server.requests.contains { $0.path.contains("PlayedItems") })
        // Its download was fine, so it's still there for the next time.
        XCTAssertNotNil(KeptBooks(token: token).file(id))
    }

    // MARK: Who may read it

    func testHalfABookIsntKept() async throws {
        let whole = comic(3)
        try serve(.file(whole, breaksAt: whole.count / 2))
        let failure = await message(client())
        XCTAssertNotNil(failure)
        XCTAssertNil(KeptBooks(token: token).file(id))
        shelf.reply = .file(whole, breaksAt: nil)
        _ = try await pages(client())
        // Nor half of what was unpacked, when the app ended in the middle of it.
        let half = KeptBooks.unpacked.appending(path: "half")
        try FileManager.default.createDirectory(at: half, withIntermediateDirectories: true)
        try Data("page 1".utf8).write(to: half.appending(path: "page 1.jpg"))
        let count = try await pages(client())
        XCTAssertEqual(count, 3)
        XCTAssertFalse(FileManager.default.fileExists(atPath: half.path))
    }

    /// What the system took away, or what broke on the disk, is fetched again.
    func testABrokenCopyIsReplaced() async throws {
        try serve(.file(comic(3), breaksAt: nil))
        _ = try await pages(client())
        try Data("nonsense".utf8).write(to: XCTUnwrap(KeptBooks(token: token).file(id)))
        let count = try await pages(client())
        XCTAssertEqual(count, 3)
        XCTAssertEqual(fetched, 2)
    }

    func testWhoMayNoLongerReadItLosesIt() async throws {
        try serve(.file(comic(3), breaksAt: nil))
        _ = try await pages(client())
        shelf.reply = .status(403)
        let refused = await message(client())
        XCTAssertEqual(refused, "Your account isn't allowed to download books.")
        XCTAssertNil(KeptBooks(token: token).file(id))
    }

    /// Another account, or another server that uses the same ID.
    func testNobodySeesTheBookOfAnother() async throws {
        try serve(.file(comic(3), breaksAt: nil))
        _ = try await pages(client())
        let others = await message(client(token + "2", at: nowhere))
        XCTAssertNotNil(others)
        shelf.reply = .file(comic(5), breaksAt: nil)
        let another = try await pages(client(token + "2"))
        XCTAssertEqual(another, 5)
        let mine = try await pages(client(at: nowhere))
        XCTAssertEqual(mine, 3)
    }

    func testSigningOutTakesTheBooksAlong() async throws {
        try serve(.file(comic(3), breaksAt: nil))
        let defaults = UserDefaults(suiteName: "tests.books")!
        defaults.removePersistentDomain(forName: "tests.books")
        let accounts = Accounts(defaults: defaults)
        try signIn(accounts, token)
        defer { if let account = accounts.current { accounts.signOut(account) } }
        let client = try XCTUnwrap(accounts.client), kept = KeptBooks(token: client.token)
        _ = try await pages(client)
        XCTAssertNotNil(kept.file(id))
        accounts.signOut(accounts.current!)
        XCTAssertFalse(FileManager.default.fileExists(atPath: kept.folder.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: KeptBooks.unpacked.path))
    }

    /// The server no longer takes the sign-in, and the same person signs in once more.
    func testSigningInAnewLeavesNothingOfTheLastSignIn() async throws {
        try serve(.file(comic(3), breaksAt: nil))
        let defaults = UserDefaults(suiteName: "tests.books")!
        defaults.removePersistentDomain(forName: "tests.books")
        let accounts = Accounts(defaults: defaults)
        try signIn(accounts, token)
        defer { if let account = accounts.current { accounts.signOut(account) } }
        _ = try await pages(XCTUnwrap(accounts.client))
        // The same sign-in once more takes nothing away.
        try signIn(accounts, token)
        XCTAssertNotNil(KeptBooks(token: token).file(id))
        accounts.expire()
        try signIn(accounts, token + "2")
        XCTAssertEqual(accounts.client?.token, token + "2")
        XCTAssertFalse(FileManager.default.fileExists(atPath: KeptBooks(token: token).folder.path))
    }

    func testWhatPointsOutsideIsLeftOut() async throws {
        let name = "outside-\(UUID().uuidString).jpg"
        try serve(.file(zip([("page 1.jpg", Data("1".utf8)), ("../" + name, Data("2".utf8)), ("page 2.jpg", Data("3".utf8))]), breaksAt: nil))
        let count = try await pages(client())
        XCTAssertEqual(count, 2)
        XCTAssertFalse(FileManager.default.fileExists(atPath: KeptBooks.unpacked.appending(path: name).path))
    }
}
