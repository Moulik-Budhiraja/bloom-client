import XCTest
import SwiftUI
@testable import Bloom

/// Finding Seerr, signing in to it, asking for things and following them, and what's recommended.
@MainActor final class SeerrTests: XCTestCase {
    /// Jellyfin and Seerr at one address.
    private final class House: @unchecked Sendable {
        private let lock = NSLock()
        private var sessions: Set<String> = []
        private var count = 0
        private var answers: [String: String] = [:]
        private var holds: [String: FakeServer.Hold] = [:]
        private var isClosed = false
        var library = #"{"Items":[]}"#
        var user = #"{"id":7,"permissions":32,"displayName":"Test"}"#
        /// What's kept with the account on the server about Seerr.
        var shelf: String?
        /// How long it takes to say what's in the library and to sign someone in.
        var libraryDelay = 0.0
        var signInDelay = 0.0
        /// How long one path takes.
        var delays: [String: Double] = [:]
        /// Whether Seerr doesn't answer at all.
        var isGone = false
        /// What Jellyfin says about whoever is signed in. Nothing while it doesn't answer that.
        var person: String?
        /// The same for one path.
        var isGoneFor: String?

        func set(_ path: String, _ json: String, heldBy hold: FakeServer.Hold? = nil) {
            lock.withLock { answers[path] = json; holds[path] = hold }
        }
        func forgetSessions() { lock.withLock { sessions = [] } }
        /// Turns Quick Connect off.
        func close() { lock.withLock { isClosed = true } }
        var signIns: Int { lock.withLock { count } }

        func answer(_ request: FakeServer.Request) -> FakeServer.Reply {
            lock.withLock {
                if request.path == isGoneFor { return .gone }
                if isGone, request.path.hasPrefix("/api/v1/") { return .gone }
                switch request.path {
                case "/api/v1/settings/public": return .json(#"{"initialized":true,"applicationTitle":"Seerr","applicationUrl":"","mediaServerType":2,"partialRequestsEnabled":true}"#)
                case "/api/v1/auth/jellyfin/quickconnect/initiate": return isClosed ? .refusal(500, #"{"message":"Quick Connect is off"}"#) : .json(#"{"code":"123456","secret":"hidden"}"#)
                case "/QuickConnect/Authorize": return request.query["code"] == "123456" ? .json("true") : .status(404)
                case "/api/v1/auth/jellyfin/quickconnect/authenticate", "/api/v1/auth/jellyfin":
                    if request.path.hasSuffix("jellyfin"), request.json["password"] as? String != "right" { return .refusal(403, #"{"message":"Forbidden"}"#) }
                    count += 1
                    sessions.insert("s\(count)")
                    return .after(signInDelay, .signed(user, cookie: "connect.sid=s\(count)"))
                case "/Items": return .after(libraryDelay, .json(library))
                // Nothing that isn't in the list can be opened.
                case let path where path.hasPrefix("/Items/") && path.split(separator: "/").count == 2: return .status(404)
                case "/UserViews": return .json(#"{"Items":[]}"#)
                case "/Users/Me": return person.map { .json($0) } ?? .gone
                case "/DisplayPreferences/bloomrequests" where request.method == "GET":
                    return .json(String(decoding: try! JSONSerialization.data(withJSONObject: ["Client": "Bloom", "CustomPrefs": shelf.map { ["bloom": $0] } ?? [:]]), as: UTF8.self))
                case let path where path.hasPrefix("/api/v1/"):
                    guard sessions.contains(where: { request.cookie?.contains("connect.sid=\($0)") == true }) else { return .refusal(403, #"{"message":"You do not have permission to access this endpoint"}"#) }
                    if path == "/api/v1/auth/me" { return .json(user) }
                    if path == "/api/v1/request", request.method == "GET" { return .json(answers["requests/" + (request.query["filter"] ?? "")] ?? #"{"results":[]}"#) }
                    if path == "/api/v1/media", let filter = request.query["filter"], let page = answers["media/" + filter] { return .json(page) }
                    let key = request.method == "GET" ? path : request.method + path
                    guard let answer = answers[key] else { return .refusal(404, #"{"message":"Not there"}"#) }
                    if let hold = holds[key] { return .held(.json(answer), by: hold) }
                    return .after(delays[path] ?? 0, .json(answer))
                default: return .json("{}")
                }
            }
        }
    }

    private func defaults(_ name: String = #function) -> UserDefaults {
        let name = "tests.seerr." + name, defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    private func item(_ id: String, _ tmdb: Int, _ name: String, type: String = "Movie", played: Bool = false, genres: [String] = [], tags: [String] = [], set: Int? = nil, year: Int = 2010) -> Item {
        var item = Item(id: id, name: name, type: type)
        item.providerIds = ["Tmdb": "\(tmdb)"]
        if let set { item.providerIds?["TmdbCollection"] = "\(set)" }
        item.userData = UserData(played: played)
        item.genres = genres
        item.tags = tags
        item.productionYear = year
        item.premiereDate = "\(year)-01-01T00:00:00Z"
        return item
    }

    private func title(_ id: Int, _ name: String, type: String = "movie", genres: [Int] = [18], votes: Int = 5000, rating: Double = 7.5, date: String = "2012-05-01") -> SeerrTitle {
        SeerrTitle(id: id, mediaType: type, title: type == "movie" ? name : nil, name: type == "movie" ? nil : name, releaseDate: type == "movie" ? date : nil, firstAirDate: type == "movie" ? nil : date,
                   posterPath: "/\(id).jpg", genreIds: genres, voteAverage: rating, voteCount: votes, popularity: 20, originalLanguage: "en")
    }

    /// Someone who gets to see everything on the server.
    private let owner = User(id: "u", policy: UserPolicy(isAdministrator: true, enableAllFolders: true))

    private func list(_ titles: [SeerrTitle]) -> String { #"{"totalResults":\#(titles.count),"results":\#(String(decoding: try! JSONEncoder().encode(titles), as: UTF8.self))}"# }

    // MARK: Signing in

    func testItSignsInThroughJellyfinWithoutAsking() async throws {
        let house = House(), server = try FakeServer { house.answer($0) }
        let client = SeerrClient(base: server.url)
        let about = try await client.about()
        XCTAssertEqual(about.applicationTitle, "Seerr")
        let user = try await client.signIn(through: JellyfinClient(base: server.url, token: "t", userID: "u", version: "10.10.0"))
        XCTAssertEqual(user.id, 7)
        XCTAssertFalse(user.manages)
        XCTAssertTrue(user.canRequest(show: true))
        XCTAssertEqual(client.cookies, ["connect.sid": "s1"])
        let me = try await client.me()
        XCTAssertEqual(me, user)
    }

    func testASessionThatRanOutIsReplacedOnceForEveryone() async throws {
        let house = House(), server = try FakeServer { house.answer($0) }, base = server.url
        house.set("/api/v1/movie/1", #"{"id":1,"title":"One"}"#)
        let jellyfin = JellyfinClient(base: base, token: "t", userID: "u", version: "10.10.0")
        let client = SeerrClient(base: base, cookies: ["connect.sid": "old"]) {
            let fresh = SeerrClient(base: base)
            _ = try await fresh.signIn(through: jellyfin)
            return fresh.cookies
        }
        let names = try await withThrowingTaskGroup(of: String?.self) { group in
            for _ in 0 ..< 6 { group.addTask { try await client.details(TitleID(isShow: false, id: 1)).title } }
            return try await group.reduce(into: [String]()) { if let name = $1 { $0.append(name) } }
        }
        XCTAssertEqual(names, Array(repeating: "One", count: 6))
        XCTAssertLessThanOrEqual(house.signIns, 2)
        XCTAssertNotEqual(client.cookies["connect.sid"], "old")
    }

    func testWhoComesLateAfterARenewalIsAskedAgain() async throws {
        // The answer to the first one only arrives once the session has been renewed for another.
        let house = House(), server = try FakeServer { request in
            if request.path == "/api/v1/movie/2", request.cookie?.contains("old") == true { return .after(0.6, .refusal(403, #"{"message":"No"}"#)) }
            return house.answer(request)
        }
        house.set("/api/v1/movie/1", #"{"id":1,"title":"One"}"#)
        house.set("/api/v1/movie/2", #"{"id":2,"title":"Two"}"#)
        let base = server.url, client = SeerrClient(base: base, cookies: ["connect.sid": "old"]) {
            let fresh = SeerrClient(base: base)
            _ = try await fresh.signIn(name: "test", password: "right")
            return fresh.cookies
        }
        async let late = client.details(TitleID(isShow: false, id: 2)).title
        try await Task.sleep(for: .milliseconds(100))
        let first = try await client.details(TitleID(isShow: false, id: 1)).title
        XCTAssertEqual(first, "One")
        let second = try await late
        XCTAssertEqual(second, "Two")
        XCTAssertEqual(house.signIns, 1)
    }

    func testWhatSomeoneMayNotDoIsntASessionThatRanOut() async throws {
        let house = House(), server = try FakeServer { request in request.path == "/api/v1/request" && request.method == "POST" ? .refusal(403, #"{"message":"Movie quota exceeded"}"#) : house.answer(request) }
        let base = server.url, client = SeerrClient(base: base) { XCTFail("There's nothing to renew"); return [:] }
        _ = try await client.signIn(name: "test", password: "right")
        do {
            _ = try await client.request(TitleID(isShow: false, id: 1), seasons: [])
            XCTFail("It was refused")
        } catch { XCTAssertEqual(error as? SeerrError, .refused("Movie quota exceeded.")) }
    }

    func testARequestForNothingNewIsntTakenForOne() async throws {
        let house = House(), server = try FakeServer { request in request.path == "/api/v1/request" && request.method == "POST" ? .refusal(202, #"{"message":"No seasons available to request"}"#) : house.answer(request) }
        let client = SeerrClient(base: server.url)
        _ = try await client.signIn(name: "test", password: "right")
        do {
            _ = try await client.request(TitleID(isShow: true, id: 1), seasons: [2])
            XCTFail("Nothing was requested")
        } catch { XCTAssertEqual(error as? SeerrError, .refused("No seasons available to request.")) }
    }

    func testAPlainAddressIsntTakenForSeerr() async throws {
        let server = try FakeServer { _ in .json(#"{"hello":true}"#) }
        do { _ = try await SeerrClient(base: server.url).about(); XCTFail("That isn't Seerr") } catch { XCTAssertEqual(error as? SeerrError, .notSeerr) }
    }

    func testAnythingCanBeSearchedFor() async throws {
        let house = House(), server = try FakeServer { house.answer($0) }, client = SeerrClient(base: server.url)
        _ = try await client.signIn(name: "test", password: "right")
        house.set("/api/v1/search", list([title(1, "Fast & Furious")]))
        _ = try await client.search("fast & furious: 50% + café?")
        XCTAssertEqual(server.requests(to: "/api/v1/search").first?.query["query"], "fast & furious: 50% + café?")
    }

    // MARK: Finding it

    func testItLooksBesideJellyfin() {
        let near = Requests.addresses(near: [URL(string: "http://192.168.1.20:8096")!, URL(string: "https://jellyfin.example.org")!])
        XCTAssertEqual(near.likely.map(\.absoluteString), ["http://192.168.1.20:5055", "https://jellyfin.example.org:5055"])
        XCTAssertEqual(near.possible.first?.absoluteString, "https://requests.example.org")
        let known = Requests.addresses(near: [URL(string: "https://jellyfin.example.org")!], known: [URL(string: "https://requests.example.org")!])
        XCTAssertTrue(known.likely.contains(URL(string: "https://requests.example.org")!))
        XCTAssertFalse(known.possible.contains(URL(string: "https://requests.example.org")!))
        XCTAssertTrue(Requests.addresses(near: [URL(string: "http://server:8096")!]).possible.isEmpty)
    }

    private func signedIn(_ server: FakeServer, _ name: String = #function) throws -> AppModel {
        let model = AppModel(defaults: defaults(name), monitorsNetwork: false)
        model.requests.port = server.url.port!
        let result = try JSONDecoder.jellyfin.decode(AuthResult.self, from: Data(#"{"AccessToken":"t","User":{"Id":"u\#(name.hashValue)","Name":"Test"}}"#.utf8))
        model.accounts.add(result, info: try JSONDecoder.jellyfin.decode(PublicInfo.self, from: Data(#"{"Id":"seerr","Version":"10.10.0"}"#.utf8)), url: server.url)
        model.user = owner
        addTeardownBlock { @MainActor in model.requests.disconnect(); if let account = model.accounts.current { model.accounts.signOut(account) } }
        return model
    }

    func testItConnectsByItselfAndCanBeLeft() async throws {
        let house = House(), server = try FakeServer { house.answer($0) }, model = try signedIn(server), requests = model.requests
        requests.use(model.client, account: model.accounts.current)
        let isOn = await eventually { requests.isOn }
        XCTAssertTrue(isOn)
        XCTAssertEqual(requests.user?.id, 7)
        XCTAssertEqual(house.signIns, 1)
        XCTAssertNotNil(model.lookUp(for: .downloads))
        // The next time it goes on with the same session.
        let again = Requests(defaults: UserDefaults(suiteName: "tests.seerr.testItConnectsByItselfAndCanBeLeft()")!)
        again.port = requests.port
        again.use(model.client, account: model.accounts.current)
        XCTAssertTrue(again.isOn)
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(house.signIns, 1)
        requests.disconnect()
        requests.use(model.client, account: model.accounts.current)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertFalse(requests.isOn)
        XCTAssertNil(model.lookUp(for: .downloads))
        XCTAssertEqual(house.signIns, 1)
    }

    func testAPasswordWillDoWhenQuickConnectIsOff() async throws {
        let house = House(), server = try FakeServer { house.answer($0) }, model = try signedIn(server), requests = model.requests
        house.close()
        requests.use(model.client, account: model.accounts.current)
        let isLocked = await eventually { if case .locked = requests.connection { true } else { false } }
        XCTAssertTrue(isLocked)
        guard case let .locked(url) = requests.connection else { return }
        do { try await requests.connect(to: url, name: "test", password: "wrong"); XCTFail("That password is wrong") } catch { XCTAssertEqual(error as? SeerrError, .signedOut) }
        XCTAssertFalse(requests.isOn)
        try await requests.connect(to: url, name: "test", password: "right")
        XCTAssertTrue(requests.isOn)
    }

    func testARequestFromASessionThatRanOutDoesntStayRequested() async throws {
        let house = House(), server = try FakeServer { request in
            request.path == "/api/v1/request" && request.method == "POST" ? .after(0.5, .refusal(403, #"{"message":"Forbidden"}"#)) : house.answer(request)
        }
        let model = try signedIn(server), requests = model.requests, film = try XCTUnwrap(Item(title(1, "One")))
        requests.use(model.client, account: model.accounts.current)
        let isOn = await eventually { requests.isOn }
        XCTAssertTrue(isOn)
        house.forgetSessions()
        house.close()
        requests.request(film)
        XCTAssertEqual(requests.standing(film), .sending)
        // The app connects anew while that's under way, and Seerr doesn't take the sign-in.
        requests.use(model.client, account: model.accounts.current)
        let isLocked = await eventually { if case .locked = requests.connection { true } else { false } }
        XCTAssertTrue(isLocked)
        guard case let .locked(url) = requests.connection else { return }
        try await requests.connect(to: url, name: "test", password: "right")
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertEqual(requests.standing(film), .missing)
        // And what Seerr says about it from now on counts.
        var found = title(1, "One")
        found.mediaInfo = SeerrMedia(id: 3, status: 5, jellyfinMediaId: "here")
        requests.learn([found])
        XCTAssertEqual(requests.standing(film), .there("here"))
    }

    func testAnAddressCanBeTypedInShort() async throws {
        let house = House(), server = try FakeServer { house.answer($0) }, model = try signedIn(server), requests = model.requests
        requests.port = 1
        requests.use(model.client, account: model.accounts.current)
        let none = await eventually { requests.connection == .none }
        XCTAssertTrue(none)
        try await requests.connect(to: " 127.0.0.1:\(server.url.port!)/ ")
        XCTAssertTrue(requests.isOn)
    }

    func testAnotherDeviceFindsTheAddressWithTheAccount() async throws {
        let house = House(), server = try FakeServer { house.answer($0) }, model = try signedIn(server), requests = model.requests
        var wishes = Wishes()
        wishes.addresses = [server.url.absoluteString]
        house.shelf = String(decoding: try JSONEncoder().encode(wishes), as: UTF8.self)
        // It isn't beside Jellyfin.
        requests.port = 1
        requests.use(model.client, account: model.accounts.current)
        let isOn = await eventually { requests.isOn }
        XCTAssertTrue(isOn)
    }

    func testASessionStaysWithWhoItIsFor() async throws {
        let house = House(), server = try FakeServer { house.answer($0) }, model = try signedIn(server), requests = model.requests, first = model.accounts.current
        requests.use(model.client, account: first)
        let isOn = await eventually { requests.isOn }
        XCTAssertTrue(isOn)
        let result = try JSONDecoder.jellyfin.decode(AuthResult.self, from: Data(#"{"AccessToken":"t2","User":{"Id":"other\#(#function.hashValue)","Name":"Other"}}"#.utf8))
        model.accounts.add(result, info: try JSONDecoder.jellyfin.decode(PublicInfo.self, from: Data(#"{"Id":"seerr","Version":"10.10.0"}"#.utf8)), url: server.url)
        let second = try XCTUnwrap(model.accounts.current), client = try XCTUnwrap(requests.client)
        XCTAssertNotEqual(second.id, first?.id)
        // The first one's session runs out, and someone switches while it's being renewed.
        house.forgetSessions()
        house.signInDelay = 0.6
        house.set("/api/v1/movie/1", #"{"id":1,"title":"One"}"#)
        let asked = Task { try await client.details(TitleID(isShow: false, id: 1)).title }
        let isRenewing = await eventually { house.signIns == 2 }
        XCTAssertTrue(isRenewing)
        // The second one is in before the answer for the first arrives.
        house.signInDelay = 0
        requests.use(JellyfinClient(base: server.url, token: "t2", userID: second.userID, version: "10.10.0"), account: second)
        let isSecond = await eventually { requests.isOn }
        XCTAssertTrue(isSecond)
        XCTAssertEqual(requests.client?.cookies["connect.sid"], "s3")
        let answer = try? await asked.value
        XCTAssertNil(answer, "Nothing is asked in someone else's name")
        XCTAssertTrue(Keychain.read("seerr/" + second.id)?.contains("\"s3\"") ?? false, "The other session is the first one's")
        addTeardownBlock { @MainActor in Keychain.write(nil, "seerr/" + (first?.id ?? "")); if let first { model.accounts.signOut(first) } }
    }

    func testDevicesShareTheirAddresses() async throws {
        let house = House(), server = try FakeServer { house.answer($0) }, model = try signedIn(server), requests = model.requests
        var wishes = Wishes()
        wishes.addresses = ["https://seerr.example.org"]
        house.shelf = String(decoding: try JSONEncoder().encode(wishes), as: UTF8.self)
        requests.use(model.client, account: model.accounts.current)
        let isOn = await eventually { requests.isOn }
        XCTAssertTrue(isOn)
        let isShared = await eventually { Set(requests.wishes.value.addresses) == [server.url.absoluteString, "https://seerr.example.org"] }
        XCTAssertTrue(isShared, "Each device adds the ways it knows")
    }

    // MARK: Requests

    private func connected(_ house: House, _ name: String = #function) async throws -> (AppModel, FakeServer) {
        let server = try FakeServer { house.answer($0) }, model = try signedIn(server, name)
        model.requests.use(model.client, account: model.accounts.current)
        let isOn = await eventually { model.requests.isOn }
        XCTAssertTrue(isOn)
        // One that nobody holds on to goes away.
        addTeardownBlock { _ = server.url }
        return (model, server)
    }

    func testAFilmIsAskedForAndFollowedUntilItArrives() async throws {
        let house = House(), (model, server) = try await connected(house), requests = model.requests
        // Let the first refresh see an empty list before the server starts listing the film.
        await requests.refresh()
        XCTAssertTrue(requests.open.isEmpty)
        let film = try XCTUnwrap(Item(title(1, "One"))), id = TitleID(isShow: false, id: 1)
        XCTAssertEqual(requests.standing(film), .missing)
        let media = #""media":{"id":3,"tmdbId":1,"mediaType":"movie","status":3"#
        house.set("POST/api/v1/request", #"{"id":5,"status":2,"type":"movie",\#(media)}}"#)
        house.set("requests/unavailable", #"{"results":[{"id":5,"status":2,"type":"movie",\#(media)}}]}"#)
        requests.request(film)
        // The request is unconfirmed until Seerr answers.
        XCTAssertEqual(requests.standing(film), .sending)
        let isListed = await eventually { requests.open.count == 1 }
        XCTAssertTrue(isListed)
        let post = try XCTUnwrap(server.requests(to: "/api/v1/request").first { $0.method == "POST" })
        XCTAssertEqual(post.json["mediaId"] as? Int, 1)
        XCTAssertNil(post.json["seasons"])

        house.set("requests/unavailable", #"{"results":[{"id":5,"status":2,"type":"movie",\#(media),"downloadStatus":[{"size":1000,"sizeLeft":600},{"size":1000,"sizeLeft":400}]}}]}"#)
        await requests.refresh(now: true)
        XCTAssertEqual(requests.standing(film), .downloading(0.5, until: nil))

        house.set("requests/unavailable", #"{"results":[]}"#)
        house.set("/api/v1/movie/1", #"{"id":1,"title":"One","mediaInfo":{"status":5,"jellyfinMediaId":"here"}}"#)
        await requests.refresh(now: true)
        XCTAssertEqual(requests.standing(film), .there("here"))
        model.open(film)
        XCTAssertEqual(model.page.route, .detail(Item(id: "here", name: "One", type: "Movie")))
        // And once the library has it, it's a title like any other.
        await requests.use([item("here", 1, "One")])
        XCTAssertNil(requests.standing(film))
        XCTAssertEqual(requests.resolve(film).id, "here")
        XCTAssertNotNil(requests.library[id])
    }

    #if os(macOS)
    /// The button at the top of a movie page, with the same movie in its collection below.
    func testTheMoviePageWaitsForConfirmationBeforeItSaysRequested() async throws {
        let house = House(), hold = FakeServer.Hold()
        defer { hold.release() }
        let made = #"{"id":5,"status":2,"type":"movie","media":{"id":3,"tmdbId":1,"mediaType":"movie","status":3}}"#
        let server = try FakeServer { request in
            request.path == "/api/v1/request" && request.method == "POST" ? .held(.json(made), by: hold) : house.answer(request)
        }
        house.set("/api/v1/movie/1", #"{"id":1,"title":"One","collection":{"id":10,"name":"The trilogy"}}"#)
        house.set("/api/v1/collection/10", #"{"parts":[{"id":1,"title":"One"},{"id":2,"title":"Two"},{"id":3,"title":"Three"}]}"#)
        let model = try signedIn(server), film = try XCTUnwrap(Item(SeerrTitle(id: 1, mediaType: "movie", title: "One")))
        model.requests.use(model.client, account: model.accounts.current)
        let connected = await eventually { model.requests.isOn }
        XCTAssertTrue(connected)
        await model.requests.refresh()
        func readAloud(_ on: Bool) { _ = NSApp.perform(NSSelectorFromString("accessibilitySetValue:forAttribute:"), with: on as NSNumber, with: "AXEnhancedUserInterface") }
        readAloud(true)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1440, height: 900), styleMask: [.titled], backing: .buffered, defer: false)
        let page = NSHostingView(rootView: DetailPage(initial: film).environment(model))
        window.contentView = page
        defer { window.contentView = nil; readAloud(false) }
        func find(_ text: String, in view: NSObject) -> NSObject? {
            func ask(_ what: String) -> Any? { view.responds(to: NSSelectorFromString(what)) ? view.value(forKey: what) : nil }
            let words = [ask("accessibilityLabel"), ask("accessibilityValue")].compactMap { $0 as? String }
            if words.contains(where: { $0.components(separatedBy: ", ").contains(text) }) { return view }
            for child in ask("accessibilityChildren") as? [NSObject] ?? [] { if let result = find(text, in: child) { return result } }
            return nil
        }
        let ready = await eventually(within: 5) { find("Request", in: page) != nil && find("The trilogy", in: page) != nil }
        XCTAssertTrue(ready)
        let button = try XCTUnwrap(find("Request", in: page))
        let began = ContinuousClock.now
        _ = button.perform(NSSelectorFromString("accessibilityPerformPress"))
        let sending = await eventually(within: 3) { find("Sending request…", in: page) != nil && server.requests(to: "/api/v1/request").contains { $0.method == "POST" } }
        XCTAssertTrue(sending)
        XCTAssertLessThan(began.duration(to: .now), .seconds(3))
        XCTAssertNil(find("Requested", in: page))
        house.set("requests/unavailable", #"{"results":[\#(made)]}"#)
        hold.release()
        let accepted = await eventually(within: 5) { find("Requested", in: page) != nil }
        XCTAssertTrue(accepted)
        XCTAssertEqual(server.requests(to: "/api/v1/request").filter { $0.method == "POST" }.count, 1)
    }
    #endif

    func testRepeatedPressesSendOneRequestAndOnlyUpdateItsCards() async throws {
        let house = House(), hold = FakeServer.Hold()
        defer { hold.release() }
        let made = #"{"id":5,"status":2,"type":"movie","media":{"id":3,"tmdbId":1,"mediaType":"movie","status":3}}"#
        let server = try FakeServer { request in
            request.path == "/api/v1/request" && request.method == "POST" ? .held(.refusal(201, made), by: hold) : house.answer(request)
        }
        let model = try signedIn(server), requests = model.requests
        requests.use(model.client, account: model.accounts.current)
        let connected = await eventually { requests.isOn }
        XCTAssertTrue(connected)
        await requests.refresh()
        let film = try XCTUnwrap(Item(title(1, "One")))
        let press = try XCTUnwrap(model.actions(for: film).first { $0.title == "Request" }).run
        let changed = Flag(), others = Flag()
        withObservationTracking { _ = Card(item: film).mark(model) } onChange: { changed.isSet = true }
        withObservationTracking {
            for number in 2 ... 200 { _ = Card(item: Item(title(number, "Other"))!).mark(model) }
        } onChange: { others.isSet = true }
        func posts() -> Int { server.requests(to: "/api/v1/request").filter { $0.method == "POST" }.count }

        press()
        press()
        XCTAssertTrue(changed.isSet)
        XCTAssertFalse(others.isSet)
        XCTAssertEqual(Card(item: film).mark(model)?.label, "Sending request")
        XCTAssertFalse(requests.standing(film)?.isOnItsWay == true)
        XCTAssertTrue(requests.open.isEmpty)
        let sent = await eventually { posts() > 0 }
        XCTAssertTrue(sent)
        press()
        await requests.refresh(now: true)
        XCTAssertEqual(requests.standing(film)?.text(), "Sending request…")
        house.set("requests/unavailable", #"{"results":[\#(made)]}"#)
        hold.release()
        let accepted = await eventually { requests.standing(film) == .requested }
        XCTAssertTrue(accepted)
        press()
        await requests.refresh(now: true)
        XCTAssertEqual(posts(), 1)
        XCTAssertEqual(requests.open.map(\.id), [5])
        XCTAssertFalse(others.isSet)
    }

    func testAnActiveFilmWinsOverAFailedDuplicateButDifferentSeasonsStay() async throws {
        let house = House()
        house.user = #"{"id":7,"permissions":2}"#
        let (model, _) = try await connected(house), requests = model.requests
        let film = try XCTUnwrap(Item(title(1, "One"))), show = try XCTUnwrap(Item(title(2, "Two", type: "tv")))
        let failed = #"{"id":1,"status":4,"type":"movie","media":{"id":11,"tmdbId":1,"mediaType":"movie","status":3}}"#
        let live = #"{"id":2,"status":2,"type":"movie","media":{"id":12,"tmdbId":1,"mediaType":"movie","status":3}}"#
        let first = #"{"id":3,"status":4,"type":"tv","media":{"tmdbId":2},"seasons":[{"seasonNumber":1}]}"#
        let second = #"{"id":4,"status":2,"type":"tv","media":{"tmdbId":2},"seasons":[{"seasonNumber":2}]}"#
        house.set("requests/failed", #"{"results":[\#(failed),\#(first)]}"#)
        house.set("requests/unavailable", #"{"results":[\#(live),\#(second)]}"#)
        await requests.refresh(all: true, now: true)
        XCTAssertEqual(requests.standing(film), .requested)
        XCTAssertEqual(Card(item: film).mark(model), .requested)
        XCTAssertNil(requests.failure(of: film.titleID))
        let groups = Wish.all(requests.currentRequests, [:])
        XCTAssertEqual(groups.first { $0.title == film.titleID }?.requests.map(\.id), [2])
        XCTAssertEqual(groups.first { $0.title == show.titleID }?.requests.map(\.id), [3, 4])
        XCTAssertEqual(requests.failure(of: show.titleID)?.id, 3)
        XCTAssertEqual(requests.requests(for: try XCTUnwrap(film.titleID)).map(\.id), [2])

        // The failed copy stays on the server even after the other one arrives.
        house.set("requests/unavailable", #"{"results":[\#(second)]}"#)
        house.set("/api/v1/movie/1", #"{"id":1,"title":"One","mediaInfo":{"status":5,"jellyfinMediaId":"here"}}"#)
        await requests.refresh(now: true)
        XCTAssertEqual(requests.standing(film), .there("here"))
        requests.learn([])
        XCTAssertNil(requests.failure(of: film.titleID))
        XCTAssertFalse(requests.currentRequests.contains { $0.titleID == film.titleID })
        XCTAssertEqual(requests.failure(of: show.titleID)?.id, 3)
    }

    func testTwoPressesOnTheSameSeasonOnlySendItOnce() async throws {
        let house = House(), (model, server) = try await connected(house), requests = model.requests
        let show = try XCTUnwrap(Item(title(2, "Two", type: "tv")))
        house.set("/api/v1/tv/2", #"{"id":2,"name":"Two","seasons":[{"seasonNumber":1,"episodeCount":8}]}"#)
        requests.request(show)
        let picked = await eventually { requests.seasons != nil }
        XCTAssertTrue(picked)
        let choice = try XCTUnwrap(requests.seasons)
        let made = #"{"id":8,"status":1,"type":"tv","media":{"tmdbId":2,"mediaType":"tv","status":2},"seasons":[{"seasonNumber":1}]}"#
        house.set("POST/api/v1/request", made)
        house.set("requests/unavailable", #"{"results":[\#(made)]}"#)
        requests.send(choice)
        requests.send(choice)
        XCTAssertEqual(requests.standing(show), .sending)
        let waiting = await eventually { requests.standing(show) == .waiting }
        XCTAssertTrue(waiting)
        await requests.refresh(now: true)
        XCTAssertEqual(server.requests(to: "/api/v1/request").filter { $0.method == "POST" }.count, 1)
    }

    func testARefusalInASuccessfulReplyDoesntCountAsRequested() async throws {
        let house = House(), (model, _) = try await connected(house), requests = model.requests
        await requests.refresh()
        let film = try XCTUnwrap(Item(title(1, "One")))
        house.set("POST/api/v1/request", #"{"id":5,"status":3,"type":"movie","media":{"tmdbId":1}}"#)
        requests.request(film)
        let declined = await eventually { requests.standing(film) == .missing }
        XCTAssertTrue(declined)
        XCTAssertEqual(model.notice?.text, "The request was declined.")
        XCTAssertTrue(requests.open.isEmpty)

        house.set("POST/api/v1/request", #"{"id":6,"status":4,"type":"movie","media":{"tmdbId":1}}"#)
        requests.request(film)
        let failed = await eventually { requests.standing(film) == .failed }
        XCTAssertTrue(failed)
        XCTAssertEqual(requests.failed.map(\.id), [6])
        XCTAssertTrue(requests.open.isEmpty)
    }

    func testARequestThatFailsLeavesNothingBehind() async throws {
        let house = House(), (model, _) = try await connected(house), requests = model.requests, film = try XCTUnwrap(Item(title(2, "Two")))
        requests.request(film)
        XCTAssertEqual(requests.standing(film), .sending)
        let isBack = await eventually { requests.standing(film) == .missing }
        XCTAssertTrue(isBack)
        XCTAssertEqual(model.notice?.text, "Not there.")
    }

    func testARequestCanBeTakenBack() async throws {
        let house = House()
        house.set("requests/unavailable", #"{"results":[{"id":5,"status":1,"type":"movie","requestedBy":{"id":7},"media":{"tmdbId":1,"mediaType":"movie","status":2}}]}"#)
        let (model, server) = try await connected(house), requests = model.requests, film = try XCTUnwrap(Item(title(1, "One")))
        let isWaiting = await eventually { requests.standing(film) == .waiting }
        XCTAssertTrue(isWaiting)
        XCTAssertEqual(model.actions(for: film).map(\.title).first, "Cancel the request")
        house.set("requests/unavailable", #"{"results":[]}"#)
        house.set("DELETE/api/v1/request/5", "{}")
        requests.cancel(requests.requests(for: TitleID(isShow: false, id: 1)))
        XCTAssertEqual(requests.standing(film), .missing)
        let isSent = await eventually { server.requests(to: "/api/v1/request/5").contains { $0.method == "DELETE" } }
        XCTAssertTrue(isSent)
    }

    func testOnlyWhoMayTakeARequestBackIsOfferedIt() async throws {
        let house = House()
        house.user = #"{"id":7,"permissions":160}"#
        func request(_ id: Int, _ status: Int, by user: Int) -> String { #"{"id":\#(id),"status":\#(status),"type":"movie","requestedBy":{"id":\#(user)},"media":{"id":\#(id),"tmdbId":\#(id),"mediaType":"movie","status":\#(status + 1)}}"# }
        house.set("requests/unavailable", #"{"results":[\#(request(1, 2, by: 7)),\#(request(2, 1, by: 7)),\#(request(3, 1, by: 8))]}"#)
        let (model, _) = try await connected(house), requests = model.requests
        let isListed = await eventually { requests.open.count == 3 }
        XCTAssertTrue(isListed)
        XCTAssertEqual(requests.open.filter(requests.canCancel).map(\.id), [2], "Seerr only takes back what's their own and still waits")
        XCTAssertFalse(model.actions(for: try XCTUnwrap(Item(title(1, "One")))).contains { $0.title == "Cancel the request" })
        XCTAssertTrue(model.actions(for: try XCTUnwrap(Item(title(2, "Two")))).contains { $0.title == "Cancel the request" })
    }

    func testARequestThatFailsOnTheWaySaysSoAndCanBeTriedAgain() async throws {
        let house = House()
        house.user = #"{"id":1,"permissions":2}"#
        let request = #""id":5,"type":"movie","media":{"id":3,"tmdbId":1,"mediaType":"movie","status":3}"#
        house.set("requests/unavailable", #"{"results":[{\#(request),"status":2}]}"#)
        house.set("/api/v1/movie/1", #"{"id":1,"title":"One","mediaInfo":{"status":3}}"#)
        let (model, server) = try await connected(house), requests = model.requests, film = try XCTUnwrap(Item(title(1, "One")))
        let isAsked = await eventually { requests.standing(film) == .requested }
        XCTAssertTrue(isAsked)
        XCTAssertNil(requests.failure(of: film.titleID))
        house.set("requests/unavailable", #"{"results":[]}"#)
        house.set("requests/failed", #"{"results":[{\#(request),"status":4}]}"#)
        await requests.refresh(now: true)
        XCTAssertEqual(requests.standing(film), .failed)
        house.set("POST/api/v1/request/5/retry", "{}")
        let failure = try XCTUnwrap(requests.failure(of: film.titleID))
        requests.retry(failure)
        requests.retry(failure)
        let isRetried = await eventually { !server.requests(to: "/api/v1/request/5/retry").isEmpty }
        XCTAssertTrue(isRetried)
        await requests.refresh(now: true)
        XCTAssertEqual(server.requests(to: "/api/v1/request/5/retry").count, 1)
    }

    func testCancellingAFilmStopsItsDownloadAndAShowKeepsWhatItHas() async throws {
        let house = House()
        house.user = #"{"id":1,"permissions":2}"#
        house.set("requests/unavailable", #"{"results":[{"id":5,"status":2,"type":"movie","media":{"id":3,"tmdbId":1,"mediaType":"movie","status":3}},{"id":6,"status":2,"type":"tv","media":{"id":4,"tmdbId":2,"mediaType":"tv","status":3}}]}"#)
        house.set("/api/v1/movie/1", #"{"id":1,"title":"One","mediaInfo":{"id":3,"status":3,"serviceId":0}}"#)
        house.set("/api/v1/tv/2", #"{"id":2,"name":"Two","mediaInfo":{"id":4,"status":3,"serviceId":0}}"#)
        for path in ["media/3/file", "media/4/file", "request/5", "request/6"] { house.set("DELETE/api/v1/" + path, "{}") }
        let (model, server) = try await connected(house), requests = model.requests
        let isListed = await eventually { requests.open.count == 2 }
        XCTAssertTrue(isListed)
        func removed() -> [String] { server.requests.filter { $0.method == "DELETE" }.map { String($0.path.dropFirst(8)) } }

        requests.cancel(requests.requests(for: TitleID(isShow: false, id: 1)))
        let isStopped = await eventually { model.notice?.text == "Request cancelled" }
        XCTAssertTrue(isStopped)
        XCTAssertEqual(removed(), ["media/3/file", "request/5"])

        requests.cancel(requests.requests(for: TitleID(isShow: true, id: 2)))
        let isTold = await eventually { model.notice?.text.contains("may still arrive") == true }
        XCTAssertTrue(isTold)
        XCTAssertEqual(removed(), ["media/3/file", "request/5", "request/6"])
    }

    func testAFilmThatIsHereIsntDeletedWithItsRequest() async throws {
        // Everyone here gets to see the whole library, or none of this would be put to the test.
        func film(_ rest: String) -> String { #"{"Items":[{"Id":"own","Type":"Movie",\#(rest)}]}"# }
        // Once the server has it and Seerr doesn't know yet, once the other way around, and once nobody can say. Then the ones that the server doesn't know as this film.
        for (library, status) in [(film(#""Name":"One","ProviderIds":{"Tmdb":"1"}"#), 3), (#"{"Items":[]}"#, 5), ("nothing", 3),
                                  (film(#""Name":"Eins","ProviderIds":{"Imdb":"tt0000001"}"#), 3), (film(#""Name":"one! 1080p x265""#), 3), (film(#""Name":"One","ProductionYear":2011,"ProviderIds":{"Tmdb":"999"}"#), 3)] {
            let house = House()
            house.user = #"{"id":1,"permissions":2}"#
            house.set("requests/unavailable", #"{"results":[{"id":5,"status":2,"type":"movie","media":{"id":3,"tmdbId":1,"mediaType":"movie","status":3}}]}"#)
            house.set("/api/v1/movie/1", #"{"id":1,"title":"One","releaseDate":"2010-05-01","externalIds":{"imdbId":"tt0000001"},"mediaInfo":{"id":3,"status":\#(status),"serviceId":0}}"#)
            for path in ["media/3/file", "request/5"] { house.set("DELETE/api/v1/" + path, "{}") }
            let (model, server) = try await connected(house, "here\(status)\(library.count)"), requests = model.requests
            let isListed = await eventually { requests.open.count == 1 }
            XCTAssertTrue(isListed)
            // What the app knows is from before the film came.
            await requests.loadLibrary()
            house.library = library
            requests.cancel(requests.open)
            let isSent = await eventually { !server.requests(to: "/api/v1/request/5").isEmpty }
            XCTAssertTrue(isSent)
            XCTAssertTrue(server.requests(to: "/api/v1/media/3/file").isEmpty, library)
        }
    }

    func testNothingIsDeletedForSomeoneWhoDoesntSeeEverything() async throws {
        for user in [User(id: "u", policy: UserPolicy(enableAllFolders: true, maxParentalRating: 12)), nil] {
            let (_, model, server) = try await waiting("sees\(user == nil)"), requests = model.requests
            model.user = user
            requests.cancel(requests.open)
            let isSent = await eventually { model.notice?.text.contains("may still arrive") == true }
            XCTAssertTrue(isSent)
            XCTAssertEqual(server.requests(to: "/api/v1/request/5").count, 1)
            XCTAssertTrue(server.requests(to: "/api/v1/media/3/file").isEmpty, "The film may be there without this account seeing it")
        }
    }

    func testAnotherFilmOfTheSameNameIsntTakenForThisOne() {
        let film = SeerrDetails(id: 1, title: "One", releaseDate: "2010-05-01")
        XCTAssertFalse(Requests.mayHave(film, in: [item("old", 9, "One", year: 1950), item("show", 8, "One", type: "Series"), item("more", 7, "One More", year: 2010)]))
        XCTAssertTrue(Requests.mayHave(film, in: [item("same", 9, "One", year: 2009)]))
    }

    private let wanted = #"{"id":5,"status":2,"type":"movie","media":{"id":3,"tmdbId":1,"mediaType":"movie","status":3}}"#
    private func film(_ media: String) -> String { #"{"id":1,"title":"One","mediaInfo":{"id":3,"status":3\#(media)}}"# }

    /// Someone who may do everything, with one film on its way.
    private func waiting(_ name: String = #function) async throws -> (House, AppModel, FakeServer) {
        let house = House()
        house.user = #"{"id":1,"permissions":2}"#
        house.set("requests/unavailable", #"{"results":[\#(wanted)]}"#)
        house.set("/api/v1/movie/1", film(#","serviceId":0"#))
        for path in ["media/3/file", "request/5"] { house.set("DELETE/api/v1/" + path, "{}") }
        let (model, server) = try await connected(house, name)
        let isListed = await eventually { model.requests.open.count == 1 }
        XCTAssertTrue(isListed)
        return (house, model, server)
    }

    func testACancelRightAfterARequestWaitsForRadarr() async throws {
        let (house, model, server) = try await waiting(), requests = model.requests
        // It's still being told about it.
        house.set("/api/v1/movie/1", film(""))
        requests.handover = 0.1
        let asked = server.requests(to: "/api/v1/movie/1").count
        requests.cancel(requests.open)
        let isAsked = await eventually { server.requests(to: "/api/v1/movie/1").count > asked }
        XCTAssertTrue(isAsked)
        house.set("/api/v1/movie/1", film(#","serviceId":0"#))
        let isStopped = await eventually { model.notice?.text == "Request cancelled" }
        XCTAssertTrue(isStopped)
        XCTAssertEqual(server.requests(to: "/api/v1/media/3/file").count, 1)
    }

    func testACancelThatCantStopTheDownloadSaysSo() async throws {
        let (house, model, server) = try await waiting(), requests = model.requests
        house.set("/api/v1/movie/1", film(""))
        requests.handover = 0.01
        requests.cancel(requests.open)
        let isTold = await eventually { model.notice?.text.contains("may still arrive") == true }
        XCTAssertTrue(isTold)
        XCTAssertTrue(server.requests(to: "/api/v1/media/3/file").isEmpty)
        XCTAssertEqual(server.requests(to: "/api/v1/request/5").count, 1)
    }

    func testWhatIsBeingCancelledDoesntComeBackMeanwhile() async throws {
        let (house, model, server) = try await waiting(), requests = model.requests, title = TitleID(isShow: false, id: 1), listed = try XCTUnwrap(Item(self.title(1, "One")))
        house.set("/api/v1/media", #"{"results":[{"id":3,"tmdbId":1,"mediaType":"movie","status":3}]}"#)
        house.set("/api/v1/movie/1", film(""))
        requests.handover = 0.4
        requests.cancel(requests.open)
        XCTAssertEqual(requests.standing(listed), .missing)
        // Someone looks at the list while Seerr still has it.
        await requests.refresh(all: true, now: true)
        XCTAssertTrue(requests.open.isEmpty)
        XCTAssertEqual(requests.standing(listed), .missing)
        requests.cancel(requests.requests(for: title))
        house.set("requests/unavailable", #"{"results":[]}"#)
        house.set("/api/v1/media", #"{"results":[]}"#)
        let isDone = await eventually { model.notice != nil }
        XCTAssertTrue(isDone)
        XCTAssertEqual(server.requests(to: "/api/v1/request/5").count, 1)
        XCTAssertTrue(requests.open.isEmpty)
    }

    func testACancelThatDoesntGetThroughChangesNothing() async throws {
        let (house, model, _) = try await waiting(), requests = model.requests, film = try XCTUnwrap(Item(title(1, "One")))
        house.isGone = true
        requests.cancel(requests.open)
        XCTAssertEqual(requests.standing(film), .missing)
        let isBack = await eventually { requests.open.map(\.id) == [5] }
        XCTAssertTrue(isBack)
        XCTAssertEqual(requests.standing(film), .requested)
        XCTAssertEqual(model.notice?.text, "Can't reach Seerr.")
        house.isGone = false
    }

    func testNothingIsDeletedOnceSomeoneElseIsSignedIn() async throws {
        let house = House()
        house.user = #"{"id":1,"permissions":2}"#
        house.set("requests/unavailable", #"{"results":[{"id":5,"status":2,"type":"movie","media":{"id":3,"tmdbId":1,"mediaType":"movie","status":3}}]}"#)
        house.set("/api/v1/movie/1", film(#","serviceId":0"#))
        for path in ["media/3/file", "request/5"] { house.set("DELETE/api/v1/" + path, "{}") }
        // Hold the cancellation's lookup until the account has changed. The initial refresh also looks up the film.
        let hold = FakeServer.Hold(), cancelling = Flag()
        defer { hold.release() }
        let server = try FakeServer { request in
            let answer = house.answer(request)
            return cancelling.isSet && request.path == "/api/v1/movie/1" ? .held(answer, by: hold) : answer
        }
        let model = try signedIn(server), requests = model.requests, first = model.accounts.current
        requests.use(model.client, account: first)
        let isListed = await eventually { requests.open.count == 1 }
        XCTAssertTrue(isListed)
        await requests.refresh()
        await requests.loadLibrary()
        let asked = server.requests(to: "/api/v1/movie/1").count
        cancelling.isSet = true
        requests.cancel(requests.open)
        let isAsked = await eventually { server.requests(to: "/api/v1/movie/1").count > asked }
        XCTAssertTrue(isAsked)
        // A rebuilt test app cannot read another run's saved session without a Keychain prompt.
        let second = Account(serverID: "seerr", serverName: "Other", serverURL: server.url, serverVersion: "10.10.0", userID: UUID().uuidString, userName: "Other")
        defer { Keychain.write(nil, "seerr/" + second.id) }
        requests.use(JellyfinClient(base: server.url, token: "t2", userID: second.userID, version: "10.10.0"), account: second)
        hold.release()
        let isSent = await eventually { !server.requests(to: "/api/v1/request/5").isEmpty }
        XCTAssertTrue(isSent, "What was asked for is still taken back")
        XCTAssertTrue(server.requests(to: "/api/v1/media/3/file").isEmpty, "The other library says nothing about this film")
        requests.use(model.client, account: first)
    }

    func testALibraryThatWasGivenUpOnSaysNothing() async throws {
        let house = House(), (model, _) = try await connected(house), requests = model.requests
        // What was there the last time says nothing about now.
        PageStore.shared.set([Item](), PageRequest.titles(user: try XCTUnwrap(model.client).userID).key, date: .distantPast)
        house.libraryDelay = 1
        let looking = Task { await requests.loadLibrary() }
        try await Task.sleep(for: .milliseconds(200))
        looking.cancel()
        await looking.value
        XCTAssertFalse(requests.knowsLibrary)
        house.libraryDelay = 0
        await requests.loadLibrary()
        XCTAssertTrue(requests.knowsLibrary)
    }

    func testSomethingThatWasDeletedCanBeAskedForAgain() async throws {
        let house = House()
        house.user = #"{"id":1,"permissions":2}"#
        let (model, server) = try await connected(house), requests = model.requests
        var found = title(1, "One")
        found.mediaInfo = SeerrMedia(id: 3, status: 5, jellyfinMediaId: "old")
        let film = try XCTUnwrap(Item(found))
        requests.learn([found])
        XCTAssertEqual(requests.standing(film), .there("old"), "Nobody knows yet what the library has")
        await requests.loadLibrary()
        model.user = User(id: "u", policy: UserPolicy(enableAllFolders: true, maxParentalRating: 12))
        XCTAssertEqual(requests.standing(film), .there("old"), "It may only be kept from this account")
        model.open(film)
        XCTAssertEqual(model.page.route, .detail(film), "The library's page would be empty")
        do { _ = try await requests.ownCopy(of: film); XCTFail("It isn't there") } catch { XCTAssertEqual(error.localizedDescription, "Your account can't see One on the server.") }
        model.back()
        model.user = owner
        XCTAssertEqual(requests.standing(film), .missing)
        XCTAssertEqual(Card(item: film).mark(model), .missing)
        model.open(film)
        XCTAssertEqual(model.page.route, .detail(film))

        house.set("/api/v1/movie/1", #"{"id":1,"title":"One","mediaInfo":{"id":3,"status":5,"jellyfinMediaId":"old"}}"#)
        house.set("DELETE/api/v1/media/3", "{}")
        house.set("POST/api/v1/request", #"{"id":5,"status":2,"type":"movie","media":{"id":4,"tmdbId":1,"mediaType":"movie","status":3}}"#)
        requests.request(film)
        let isAsked = await eventually { server.requests(to: "/api/v1/request").contains { $0.method == "POST" } }
        XCTAssertTrue(isAsked)
        XCTAssertEqual(server.requests.filter { $0.method != "GET" && $0.path.contains("/media/") || $0.path.hasSuffix("/request") && $0.method == "POST" }.map(\.path), ["/api/v1/media/3", "/api/v1/request"])
    }

    func testWhatHasComeBackIsntForgottenAgain() async throws {
        let house = House()
        house.user = #"{"id":1,"permissions":2}"#
        let (model, server) = try await connected(house), requests = model.requests
        model.user = owner
        var found = title(1, "One")
        found.mediaInfo = SeerrMedia(id: 3, status: 5, jellyfinMediaId: "old")
        let film = try XCTUnwrap(Item(found))
        requests.learn([found])
        await requests.loadLibrary()
        XCTAssertEqual(requests.standing(film), .missing)
        // It's there again, and the app hasn't heard of it.
        house.library = #"{"Items":[{"Id":"new","Name":"One","Type":"Movie","ProviderIds":{"Tmdb":"1"}}]}"#
        house.set("/api/v1/movie/1", #"{"id":1,"title":"One","mediaInfo":{"id":3,"status":5,"jellyfinMediaId":"old"}}"#)
        requests.request(film)
        let isTold = await eventually { model.notice?.text == "It's in your library." }
        XCTAssertTrue(isTold)
        XCTAssertTrue(server.requests.filter { $0.method == "DELETE" }.isEmpty)
        XCTAssertEqual(requests.resolve(film).id, "new")
        // The list from before would still do for a minute.
        await requests.loadLibrary()
        XCTAssertEqual(requests.resolve(film).id, "new")
    }

    func testACopyWithoutANumberIsStillTheOneToOpen() async throws {
        let house = House(), (model, _) = try await connected(house), requests = model.requests
        var own = item("own", 1, "One"), found = title(1, "One")
        own.providerIds = nil
        await requests.use([own])
        found.mediaInfo = SeerrMedia(id: 3, status: 5, jellyfinMediaId: "own")
        requests.learn([found])
        let film = try XCTUnwrap(Item(found))
        XCTAssertNil(requests.standing(film))
        XCTAssertEqual(requests.resolve(film).id, "own")
    }

    func testWhatArrivedLongAgoIsFoundWithoutANumberToo() async throws {
        let house = House()
        house.set("requests/available", #"{"results":[{"id":5,"status":5,"type":"tv","media":{"id":3,"tmdbId":2,"mediaType":"tv","status":5,"jellyfinMediaId":"own"}}]}"#)
        let (model, _) = try await connected(house), requests = model.requests
        var own = item("own", 2, "Two", type: "Series")
        own.providerIds = nil
        await requests.use([own])
        await requests.refresh(all: true, now: true)
        XCTAssertEqual(requests.item(TitleID(isShow: true, id: 2))?.id, "own")
    }

    func testARequestThatFailsWhileTheAppConnectsAgainIsUndone() async throws {
        let house = House(), server = try FakeServer { request in
            request.path == "/api/v1/request" && request.method == "POST" ? .after(0.8, .refusal(403, #"{"message":"Movie quota exceeded"}"#)) : house.answer(request)
        }
        let model = try signedIn(server), requests = model.requests, film = try XCTUnwrap(Item(title(1, "One")))
        requests.use(model.client, account: model.accounts.current)
        let isOn = await eventually { requests.isOn }
        XCTAssertTrue(isOn)
        let before = requests.client
        requests.request(film)
        requests.use(model.client, account: model.accounts.current)
        let isNew = await eventually { requests.client !== before }
        XCTAssertTrue(isNew)
        XCTAssertEqual(requests.standing(film), .sending)
        let isBack = await eventually { requests.standing(film) == .missing }
        XCTAssertTrue(isBack)
        XCTAssertEqual(model.notice?.text, "Movie quota exceeded.")
    }

    /// The first word about the network comes a second after the start, and Seerr is found anew then.
    /// Seerr where nobody hears about a title over the first connection, so that something is still under way there when it's found again, however long that takes.
    private func silent(_ house: House) throws -> FakeServer {
        try FakeServer { $0.path.hasPrefix("/api/v1/movie/") && $0.cookie?.contains("connect.sid=s1") == true ? .after(60, house.answer($0)) : house.answer($0) }
    }

    func testWhatAReconnectBreaksOffIsAskedAgain() async throws {
        let house = House(), server = try silent(house), model = try signedIn(server), requests = model.requests
        requests.use(model.client, account: model.accounts.current)
        let isOn = await eventually { requests.isOn }
        XCTAssertTrue(isOn)
        await requests.refresh(now: true)
        func asked(_ id: Int) -> String { #"{"results":[{"id":\#(id),"status":2,"type":"movie","media":{"tmdbId":\#(id),"mediaType":"movie","status":3}}]}"# }
        house.set("requests/unavailable", asked(1))
        house.set("requests/available", asked(2))
        house.set("/api/v1/movie/1", #"{"id":1,"title":"One"}"#)
        house.set("/api/v1/movie/2", #"{"id":2,"title":"Two"}"#)
        async let list: Void = requests.refresh(all: true, now: true)
        let isLooking = await eventually { !server.requests(to: "/api/v1/movie/2").isEmpty }
        XCTAssertTrue(isLooking)
        let before = requests.client
        house.forgetSessions()
        requests.use(model.client, account: model.accounts.current)
        await list
        XCTAssertFalse(requests.client === before)
        XCTAssertEqual(requests.item(TitleID(isShow: false, id: 1))?.name, "One")
        XCTAssertEqual(requests.item(TitleID(isShow: false, id: 2))?.name, "Two")
    }

    func testRecommendationsArentCollectedOverAnOldConnection() async throws {
        let house = House(), server = try silent(house), model = try signedIn(server), requests = model.requests
        quiet(house)
        house.set("/api/v1/discover/trending", list((20 ..< 50).map { title($0, "Name\($0)") }))
        requests.use(model.client, account: model.accounts.current)
        let isOn = await eventually { requests.isOn }
        XCTAssertTrue(isOn)
        await requests.refresh(now: true)
        house.set("requests/unavailable", #"{"results":[{"id":1,"status":2,"type":"movie","media":{"tmdbId":1,"mediaType":"movie","status":3}}]}"#)
        house.set("/api/v1/movie/1", #"{"id":1,"title":"One"}"#)
        async let first: Void = requests.prepare()
        let isLooking = await eventually { !server.requests(to: "/api/v1/movie/1").isEmpty }
        XCTAssertTrue(isLooking)
        house.forgetSessions()
        requests.use(model.client, account: model.accounts.current)
        await first
        let hasGathered = await eventually { requests.hasGathered }
        XCTAssertTrue(hasGathered)
        XCTAssertFalse(requests.rows.isEmpty)
        let asked = server.requests.filter { $0.path.hasPrefix("/api/v1/discover/") }
        XCTAssertFalse(asked.isEmpty)
        XCTAssertTrue(asked.allSatisfy { $0.cookie?.contains("connect.sid=s1") == false }, "It went on asking over the connection that was given up")
    }

    func testDownloadsFallbackKeepsOnlyOwnSeasonsAndRequests() async throws {
        let house = House(), (model, _) = try await connected(house), requests = model.requests
        house.set("requests/unavailable", #"""
        {"results":[
            {"id":1,"status":2,"type":"tv","requestedBy":{"id":7},"seasons":[{"seasonNumber":1}],
             "media":{"tmdbId":9,"mediaType":"tv","status":3,"downloadStatus":[
                {"downloadId":"a","episode":{"seasonNumber":1,"episodeNumber":3}},
                {"downloadId":"b","episode":{"seasonNumber":2,"episodeNumber":1}}]}},
            {"id":2,"status":2,"type":"movie","requestedBy":{"id":8},"media":{"tmdbId":9,"mediaType":"movie","status":3}}
        ]}
        """#)
        house.set("/api/v1/media", #"{"results":[{"tmdbId":3,"mediaType":"movie","status":3,"downloadStatus":[{"downloadId":"c"}]}]}"#)
        await requests.refresh(now: true)
        XCTAssertEqual(requests.wished.map(\.title), [TitleID(isShow: true, id: 9)])
        XCTAssertEqual(requests.wished.first?.seasons, [1])
        XCTAssertEqual(requests.wished.first?.arrivals.map(\.id), ["a"])
    }

    func testWhatNobodyHereAskedForIsFollowedToo() async throws {
        let house = House(), (model, _) = try await connected(house), requests = model.requests, film = try XCTUnwrap(Item(title(1, "One")))
        func media(_ left: Int) -> String { #"{"results":[{"id":3,"tmdbId":1,"mediaType":"movie","status":3,"downloadStatus":[{"size":100,"sizeLeft":\#(left)}]}]}"# }
        house.set("/api/v1/media", media(75))
        await requests.refresh(now: true)
        XCTAssertEqual(requests.standing(film), .downloading(0.25, until: nil))
        house.set("/api/v1/media", media(50))
        await requests.refresh(now: true)
        XCTAssertEqual(requests.standing(film), .downloading(0.5, until: nil))
        // It has been taken out of Radarr.
        house.set("/api/v1/media", #"{"results":[]}"#)
        house.set("/api/v1/movie/1", #"{"id":1,"title":"One"}"#)
        await requests.refresh(now: true)
        XCTAssertEqual(requests.standing(film), .missing)
    }

    func testAListThatIsCutShortDoesntSayWhatIsMissing() async throws {
        let house = House()
        // Keep all 300 other films on the lists. Only "One" should need a lookup.
        func lists(pending: Int) {
            func page(_ ids: Range<Int>, status: Int) -> String {
                let results = ids.map { #"{"id":\#($0),"tmdbId":\#($0),"mediaType":"movie","status":\#(status)}"# }
                return #"{"results":[\#(results.joined(separator: ","))]}"#
            }
            house.set("media/pending", page(1000 ..< 1000 + pending, status: 2))
            house.set("media/processing", page(1000 + pending ..< 1300, status: 3))
        }
        lists(pending: 0)
        let (model, server) = try await connected(house), requests = model.requests
        var old = title(1, "One")
        old.mediaInfo = SeerrMedia(id: 1, status: 3)
        requests.learn([old])
        let film = try XCTUnwrap(Item(old))
        // First the processing list is full, then the pending list.
        for pending in [0, 100] {
            lists(pending: pending)
            await requests.refresh(now: true)
            XCTAssertEqual(requests.standing(film), .requested)
            XCTAssertTrue(server.requests(to: "/api/v1/movie/1").isEmpty)
        }
        lists(pending: 99)
        await requests.refresh(now: true)
        XCTAssertEqual(server.requests.filter { $0.path.hasPrefix("/api/v1/movie/") }.map(\.path), ["/api/v1/movie/1"])
        // Seerr doesn't know it any more, so there's nothing to wait for.
        XCTAssertEqual(requests.standing(film), .missing)
        await requests.refresh(now: true)
        XCTAssertEqual(server.requests(to: "/api/v1/movie/1").count, 1)
    }

    func testWhatArrivesIsAnnouncedEvenWhenSeerrStumbles() async throws {
        let (house, model, server) = try await waiting(), requests = model.requests, title = TitleID(isShow: false, id: 1)
        let isNamed = await eventually { requests.item(title) != nil }
        XCTAssertTrue(isNamed)
        house.set("requests/unavailable", #"{"results":[]}"#)
        // The first time it doesn't get to say what became of it.
        house.isGoneFor = "/api/v1/movie/1"
        let asked = server.requests(to: "/api/v1/movie/1").count
        await requests.refresh(now: true)
        XCTAssertGreaterThan(server.requests(to: "/api/v1/movie/1").count, asked)
        XCTAssertNil(model.notice)
        house.isGoneFor = nil
        house.set("/api/v1/movie/1", #"{"id":1,"title":"One","mediaInfo":{"id":3,"status":5,"jellyfinMediaId":"here"}}"#)
        await requests.refresh(now: true)
        XCTAssertEqual(model.notice?.text, "One is in your library now.")
    }

    func testASeasonIsAnnouncedWhileAnotherIsStillOnItsWay() async throws {
        func request(_ id: Int, _ season: Int) -> String { #"{"id":\#(id),"status":2,"type":"tv","seasons":[{"seasonNumber":\#(season)}],"media":{"id":3,"tmdbId":2,"mediaType":"tv","status":4}}"# }
        func show(_ second: Int) -> String { #"{"id":2,"name":"Two","mediaInfo":{"id":3,"status":4,"seasons":[{"seasonNumber":1,"status":5},{"seasonNumber":2,"status":\#(second)},{"seasonNumber":3,"status":3}]}}"# }
        let house = House()
        house.set("requests/unavailable", #"{"results":[\#(request(6, 3)),\#(request(5, 2))]}"#)
        house.set("/api/v1/tv/2", show(3))
        let (model, _) = try await connected(house), requests = model.requests, listed = try XCTUnwrap(Item(title(2, "Two", type: "tv")))
        let isListed = await eventually { requests.open.count == 2 && requests.item(TitleID(isShow: true, id: 2)) != nil }
        XCTAssertTrue(isListed)
        house.set("requests/unavailable", #"{"results":[\#(request(6, 3))]}"#)
        house.set("/api/v1/tv/2", show(5))
        await requests.refresh(now: true)
        XCTAssertEqual(model.notice?.text, "Season 2 of Two is in your library now.")
        XCTAssertEqual(requests.standing(listed), .requested, "The other one is still on its way")
    }

    func testAnAnswerFromBeforeDoesntUndoARequest() async throws {
        let house = House(), server = try FakeServer { request in
            request.path == "/api/v1/request" && request.method == "POST" ? .after(0.5, .json(#"{"id":5,"status":2,"type":"movie","media":{"id":3,"tmdbId":1,"mediaType":"movie","status":3}}"#)) : house.answer(request)
        }
        let model = try signedIn(server), requests = model.requests, found = title(1, "One"), film = try XCTUnwrap(Item(found))
        requests.use(model.client, account: model.accounts.current)
        let isOn = await eventually { requests.isOn }
        XCTAssertTrue(isOn)
        requests.request(film)
        requests.learn([found])
        XCTAssertEqual(requests.standing(film), .sending)
        house.set("requests/unavailable", #"{"results":[{"id":5,"status":2,"type":"movie","media":{"id":3,"tmdbId":1,"mediaType":"movie","status":3}}]}"#)
        // A simultaneous refresh can list it before the delayed POST answers.
        let accepted = await eventually { requests.open.count == 1 && requests.standing(film) == .requested }
        XCTAssertTrue(accepted)
    }

    func testASeasonThatWasTurnedDownHasntArrived() async throws {
        let house = House()
        house.set("requests/unavailable", #"{"results":[{"id":5,"status":1,"type":"tv","seasons":[{"seasonNumber":3}],"media":{"id":3,"tmdbId":2,"mediaType":"tv","status":4}}]}"#)
        func show(_ status: Int) -> String { #"{"id":2,"name":"Two","mediaInfo":{"id":3,"status":4,"seasons":[{"seasonNumber":1,"status":5},{"seasonNumber":3,"status":\#(status)}]}}"# }
        house.set("/api/v1/tv/2", show(1))
        let (model, _) = try await connected(house), requests = model.requests
        let isListed = await eventually { requests.open.count == 1 && requests.item(TitleID(isShow: true, id: 2)) != nil }
        XCTAssertTrue(isListed)
        let asked = requests.open
        house.set("requests/unavailable", #"{"results":[]}"#)
        await requests.refresh(now: true)
        XCTAssertNil(model.notice)
        // The same again, and this time it's there.
        house.set("requests/unavailable", #"{"results":\#(String(decoding: try JSONEncoder().encode(asked), as: UTF8.self))}"#)
        await requests.refresh(now: true)
        house.set("requests/unavailable", #"{"results":[]}"#)
        house.set("/api/v1/tv/2", show(5))
        await requests.refresh(now: true)
        XCTAssertEqual(model.notice?.text, "Season 3 of Two is in your library now.")
    }

    func testTheSeasonsPanelIsOnlyForWhoAskedForIt() async throws {
        let house = House(), server = try FakeServer { request in request.path == "/api/v1/tv/2" ? .late(#"{"id":2,"name":"Two","seasons":[{"seasonNumber":1,"episodeCount":3}]}"#, seconds: 0.4) : house.answer(request) }
        let model = try signedIn(server), requests = model.requests, show = try XCTUnwrap(Item(title(2, "Two", type: "tv")))
        requests.use(model.client, account: model.accounts.current)
        let isOn = await eventually { requests.isOn }
        XCTAssertTrue(isOn)
        requests.request(show)
        XCTAssertEqual(requests.asking, show.titleID)
        model.open(.downloads)
        let isDone = await eventually { requests.asking == nil }
        XCTAssertTrue(isDone)
        XCTAssertNil(requests.seasons, "They have gone on to another page")
        requests.request(show)
        let isThere = await eventually { requests.seasons != nil }
        XCTAssertTrue(isThere)
    }

    func testTheLastShowThatWasAskedForIsTheOneThatCounts() async throws {
        // Seerr takes longer for the first than for the second.
        let house = House(), server = try FakeServer { request in
            func show(_ id: Int) -> String { #"{"id":\#(id),"name":"Show \#(id)","seasons":[{"seasonNumber":1,"episodeCount":3}]}"# }
            return request.path == "/api/v1/tv/2" ? .late(show(2), seconds: 0.6) : request.path == "/api/v1/tv/3" ? .late(show(3), seconds: 0.1) : house.answer(request)
        }
        let model = try signedIn(server), requests = model.requests
        requests.use(model.client, account: model.accounts.current)
        let isOn = await eventually { requests.isOn }
        XCTAssertTrue(isOn)
        requests.request(try XCTUnwrap(Item(title(2, "Two", type: "tv"))))
        requests.request(try XCTUnwrap(Item(title(3, "Three", type: "tv"))))
        let isThere = await eventually { requests.seasons != nil }
        XCTAssertTrue(isThere)
        XCTAssertEqual(requests.seasons?.title.id, 3)
        try await Task.sleep(for: .milliseconds(700))
        XCTAssertEqual(requests.seasons?.title.id, 3)
        XCTAssertNil(requests.asking)
    }

    func testAskingWithoutSeerrOffersToConnect() async throws {
        let house = House(), (model, _) = try await connected(house)
        model.requests.disconnect()
        model.requests.request(try XCTUnwrap(Item(title(1, "One"))))
        XCTAssertEqual(model.notice?.answers.map(\.title), ["Connect"])
    }

    func testASeasonWhoseRequestFailedCantBeAskedForAgain() throws {
        let details = try JSONDecoder().decode(SeerrDetails.self, from: Data(#"""
        {"id":9,"name":"Show","seasons":[{"seasonNumber":1,"episodeCount":10},{"seasonNumber":2,"episodeCount":8}],"mediaInfo":{"status":3,"requests":[{"id":1,"status":4,"seasons":[{"seasonNumber":1}]}]}}
        """#.utf8))
        let choice = try XCTUnwrap(SeasonChoice(Item(details, isShow: true), details, withSpecials: false))
        XCTAssertEqual(choice.seasons.map(\.state), ["The request failed", nil])
        XCTAssertEqual(choice.open, [2])
        XCTAssertEqual(choice.chosen, [2])
    }

    func testTheFirstSeasonThatIsntThereIsChosen() throws {
        let show = try XCTUnwrap(Item(title(9, "Show", type: "tv")))
        let details = try JSONDecoder().decode(SeerrDetails.self, from: Data(#"""
        {"id":9,"name":"Show","seasons":[{"seasonNumber":0,"name":"Specials","episodeCount":3},{"seasonNumber":1,"name":"Season 1","episodeCount":10,"airDate":"2015-01-01"},{"seasonNumber":2,"name":"Season 2","episodeCount":8,"airDate":"2016-01-01"},{"seasonNumber":3,"name":"","episodeCount":6,"airDate":"2017-01-01"}],
        "mediaInfo":{"status":4,"seasons":[{"seasonNumber":1,"status":5}],"requests":[{"id":1,"status":2,"seasons":[{"seasonNumber":2}]},{"id":2,"status":3,"seasons":[{"seasonNumber":3}]}]}}
        """#.utf8))
        let choice = try XCTUnwrap(SeasonChoice(show, details, withSpecials: false))
        XCTAssertEqual(choice.seasons.map(\.name), ["Season 1", "Season 2", "Season 3"])
        XCTAssertEqual(choice.seasons.map(\.state), ["In your library", "Requested", nil])
        XCTAssertEqual(choice.chosen, [3])
        XCTAssertEqual(SeasonChoice(show, details, withSpecials: true)?.seasons.first?.name, "Specials")
    }

    func testAFilmWithTwoNumbersIsListedOnce() {
        let coco = Item(id: "coco", name: "Coco", type: "Movie"), dune = Item(id: "dune", name: "Dune", type: "Movie")
        XCTAssertEqual(Wish.once([coco, coco, dune]).map(\.id), ["coco", "dune"])
    }

    func testTheRequestsOfAShowAreTogether() {
        func request(_ id: Int, _ title: Int, season: Int, status: Int = 2, _ left: Double? = nil) -> SeerrRequest {
            SeerrRequest(id: id, status: status, type: "tv", media: SeerrMedia(tmdbId: title, status: 3, downloadStatus: left.map { [SeerrDownload(size: 10, sizeLeft: $0)] }), seasons: [.init(seasonNumber: season)])
        }
        let groups = Wish.all([request(1, 1, season: 1), request(2, 2, season: 1, 5), request(3, 1, season: 2)], [:])
        // What still has to be approved is told apart from the rest of the show.
        let partly = Wish.all([request(1, 5, season: 1), request(2, 5, season: 2), request(3, 5, season: 3)].enumerated().map { place, one in var one = one; one.status = place == 0 ? 2 : 1; return one }, [:])[0]
        XCTAssertTrue(partly.isPartlyDecided)
        XCTAssertEqual(partly.undecided.map(\.id), [2, 3])
        XCTAssertEqual(partly.decided.seasons, [1])
        XCTAssertEqual(partly.decided.standing, .requested)
        let undecided = Wish(title: partly.title, requests: partly.undecided)
        XCTAssertFalse(undecided.isPartlyDecided)
        XCTAssertTrue(Wish(title: partly.title, requests: partly.undecided, arrivals: [Arrival(id: "a")]).isPartlyDecided)
        XCTAssertEqual(groups.map(\.title.id), [1, 2])
        XCTAssertEqual(groups[0].requests.map(\.id), [1, 3])
        XCTAssertEqual(groups[0].seasons, [1, 2])
    }

    func testWhatTheButtonSays() {
        let now = ISO8601DateFormatter().date(from: "2026-12-25T12:00:00Z")!
        XCTAssertEqual(Standing.missing.text(now: now), "Request")
        XCTAssertEqual(Standing.requested.text(release: now.addingTimeInterval(-86400), now: now), "Requested")
        XCTAssertTrue(Standing.requested.text(release: now.addingTimeInterval(86400 * 20), now: now).hasPrefix("Requested, out "))
        XCTAssertFalse(Standing.requested.text(release: now.addingTimeInterval(86400 * 20), now: now).contains("2027"))
        XCTAssertEqual(Standing.downloading(0.426, until: now.addingTimeInterval(700)).text(now: now), "42%, 12 min left")
        XCTAssertEqual(Standing.downloading(0.426, until: now.addingTimeInterval(-5)).text(now: now), "42%")
        XCTAssertEqual(Standing.downloading(1, until: nil).text(now: now), "Adding to your library")
        XCTAssertEqual(CardMark(.downloading(0.42, until: nil)), .downloading(21))
        XCTAssertNil(CardMark(.there(nil)))
        XCTAssertNil(CardMark(nil))
    }

    // MARK: Taste

    func testWhatGoesWithWatchedTitlesComesFirst() {
        let items = [item("a", 1, "Seen", played: true, genres: ["Crime"], tags: ["heist"]), item("b", 2, "Close", genres: ["Crime"], tags: ["heist"]), item("c", 3, "Far", genres: ["Romance"], tags: ["wedding"]), item("d", 4, "Linked", genres: ["Drama"]),
                     item("e", 5, "Drama", played: true, genres: ["Drama"]), item("f", 6, "Wedding", genres: ["Romance"], tags: ["wedding"])]
        let links = [TitleID(isShow: false, id: 1): [TitleID(isShow: false, id: 4)]]
        let found = Taste.suggestions(Taste.Shelf(items), links: links, day: 1).map(\.id)
        XCTAssertEqual(Set(found.prefix(2)), ["b", "d"])
        XCTAssertFalse(found.contains("a"), "It has been watched")
        XCTAssertEqual(Taste.suggestions(Taste.Shelf(items), links: links, day: 1).map(\.id), found, "It's the same all day")
    }

    func testEpisodesFromLongAgoStillCount() {
        // The history only goes back three hundred films and episodes.
        var show = item("show", 1, "Long ago", type: "Series"), new = item("new", 2, "New", type: "Series")
        show.recursiveItemCount = 60
        show.userData = UserData(unplayedItemCount: 50, played: false)
        new.recursiveItemCount = 60
        new.userData = UserData(unplayedItemCount: 60, played: false)
        XCTAssertTrue(Taste.isLiked(show))
        XCTAssertFalse(Taste.isLiked(new))
        XCTAssertTrue(Taste.isLiked(new, .init(date: .now, count: 3)))
    }

    func testAShowThatWasStartedIsntSuggestedAndSaysWhatTheyLike() async throws {
        // The server only says how many episodes are left.
        var show = item("show", 1, "Started", type: "Series", genres: ["Crime"], tags: ["heist"]), tried = item("tried", 2, "Tried", type: "Series", genres: ["Romance"], tags: ["wedding"])
        show.userData = UserData(unplayedItemCount: 2, played: false)
        tried.userData = UserData(unplayedItemCount: 9, played: false)
        let shelf = Taste.Shelf([show, tried, item("close", 3, "Close", genres: ["Crime"], tags: ["heist"]), item("far", 4, "Far", genres: ["Romance"], tags: ["wedding"])])
        XCTAssertEqual(Taste.suggestions(shelf, links: [:], history: ["show": .init(date: .now, count: 3), "tried": .init(date: .now, count: 1)]).map(\.id), ["close", "far"])
        let recommender = Recommender()
        await recommender.use(account: "started" + UUID().uuidString)
        await recommender.use(library: shelf.items)
        await recommender.use(history: (1 ... 3).map { number in
            var episode = Item(id: "e\(number)", name: "Episode", type: "Episode")
            episode.seriesId = "show"
            episode.userData = UserData(played: true, lastPlayedDate: isoString(.now))
            return episode
        })
        let found = await recommender.suggestions().map(\.id)
        XCTAssertFalse(found.contains("show"))
        XCTAssertEqual(found.first, "close")
    }

    func testAFavouriteThatHasntBeenWatchedCanBeSuggested() {
        var loved = item("b", 2, "Loved", genres: ["Crime"])
        loved.userData = UserData(isFavorite: true)
        XCTAssertEqual(Taste.suggestions(Taste.Shelf([item("a", 1, "Seen", played: true, genres: ["Crime"]), loved]), links: [:]).map(\.id), ["b"])
    }

    func testASeriesStartsWithItsFirstUnseenPart() {
        let third = item("3", 3, "Three", set: 1, year: 2003), second = item("2", 2, "Two", set: 1, year: 2002), other = item("x", 9, "Other")
        XCTAssertEqual(Taste.inOrder([third, other, second]).map(\.id), ["2", "x", "3"])
    }

    func testPartsOfOneThingAreKnownByTheirNames() {
        for (a, b) in [("Toy Story 2", "Toy Story 3"), ("The Godfather Part II", "The Godfather Part III"), ("Guardians of the Galaxy Vol. 2", "Guardians of the Galaxy Vol. 3"), ("Toy Story", "Toy Story 4"),
                       ("John Wick: Chapter 2", "John Wick: Chapter 4")] { XCTAssertTrue(Taste.isSameSeries(a, b), "\(a), \(b)") }
        for (a, b) in [("Apollo 11", "Apollo 13"), ("Se7en", "Seven Samurai"), ("Movie 43", "Movie 3")] { XCTAssertFalse(Taste.isSameSeries(a, b), "\(a), \(b)") }
        XCTAssertTrue(Taste.isSameSeries("Dune", "Dune: Part Two"))
        XCTAssertTrue(Taste.isSameSeries("Spider-Man", "Spider-Man 2"))
        XCTAssertTrue(Taste.isSameSeries("Mission: Impossible", "Mission: Impossible – Fallout"))
        XCTAssertTrue(Taste.isSameSeries("Harry Potter and the Goblet of Fire", "Harry Potter and the Prisoner of Azkaban"))
        XCTAssertFalse(Taste.isSameSeries("The Lord of the Rings: The Two Towers", "The Lord of the Flies"))
        XCTAssertFalse(Taste.isSameSeries("Star Wars", "Star Trek"))
        XCTAssertFalse(Taste.isSameSeries("Heat", "Heathers"))
        XCTAssertFalse(Taste.isSameSeries("It", "It Follows"))
        XCTAssertTrue(Taste.isSameSeries("Indiana Jones and the Last Crusade", "Indiana Jones and the Temple of Doom"))
        for (a, b) in [("Once Upon a Time in America", "Once Upon a Time in Hollywood"), ("The Secret Life of Pets", "The Secret Life of Walter Mitty"), ("Saturday Night Live", "Saturday Night Fever"),
                       ("High School Musical", "High School DxD"), ("Little Miss Sunshine", "Little Miss Marker")] { XCTAssertFalse(Taste.isSameSeries(a, b), "\(a), \(b)") }
    }

    func testMoreLikeThisHasSomeOfBothAndNothingTwice() throws {
        let here = (10 ..< 16).map { item("own\($0)", $0, "Own \($0)", genres: ["Crime"], tags: ["heist"]) }
        let library = Dictionary(uniqueKeysWithValues: here.map { ($0.titleID!, $0) })
        let details = try JSONDecoder().decode(SeerrDetails.self, from: Data(#"{"id":1,"title":"The Job","releaseDate":"2010-01-01","originalLanguage":"en","genres":[{"id":80,"name":"Crime"}]}"#.utf8))
        let elsewhere = (30 ..< 44).map { title($0, "Elsewhere \($0)", genres: [80]) } + [title(10, "Own 10", genres: [80]), title(1, "The Job", genres: [80])]
        let around = Taste.Surroundings(title: TitleID(isShow: false, id: 1), details: details, subjects: [.init(name: "heist", total: 300, titles: elsewhere)], recommended: elsewhere, parts: [title(2, "The Job 2", genres: [80])])
        let found = Taste.related(around, library: library, dismissed: [Item.listedID("movie", 31)])
        XCTAssertEqual(found.count, 20)
        XCTAssertEqual(Set(found.map(\.id)).count, 20)
        XCTAssertFalse(found.contains { $0.titleID?.id == 1 }, "It isn't like itself")
        XCTAssertFalse(found.contains { $0.titleID?.id == 31 }, "They said they don't want it")
        XCTAssertTrue(found.contains { $0.titleID?.id == 2 })
        XCTAssertGreaterThanOrEqual(found.prefix(10).filter(\.isListed).count, 2)
        XCTAssertGreaterThanOrEqual(found.prefix(10).filter { !$0.isListed }.count, 2)
        XCTAssertTrue(found.first { $0.titleID?.id == 10 }?.isListed == false, "The copy in the library is the one to open")
    }

    func testRowsHaveOnlyWhatIsntThereAndEachTitleOnce() async throws {
        let house = House(), (model, _) = try await connected(house)
        let seen = item("a", 1, "Seen", played: true, genres: ["Drama"], set: 77), client = try XCTUnwrap(model.requests.client), recommender = Recommender()
        house.set("/api/v1/movie/1/recommendations", list((1 ..< 30).map { title($0, "Name\($0)") }))
        house.set("/api/v1/discover/trending", list((20 ..< 50).map { title($0, "Name\($0)") }))
        for path in ["/discover/movies", "/discover/tv", "/discover/tv/upcoming"] { house.set("/api/v1" + path, list([])) }
        house.set("/api/v1/discover/movies/upcoming", list((60 ..< 70).map { title($0, "Soon\($0)", date: "2099-01-01") }))
        house.set("/api/v1/collection/77", #"{"parts":\#(String(decoding: try JSONEncoder().encode([title(1, "Seen"), title(2, "Name2"), title(70, "Unmade", date: "2099-01-01")]), as: UTF8.self))}"#)
        await recommender.use(account: "rows" + UUID().uuidString)
        var played = seen
        played.userData = UserData(played: true, lastPlayedDate: isoString(.now))
        await recommender.use(library: [seen])
        await recommender.use(history: [played])
        await recommender.gather(client)
        let rows = await recommender.rows(asked: [], skip: [TitleID(isShow: false, id: 5)], dismissed: [Item.listedID("movie", 6)])
        XCTAssertEqual(rows.first?.title, "For you")
        XCTAssertEqual(rows.first { $0.title == "Missing from your collections" }?.items.compactMap { $0.titleID?.id }, [2])
        XCTAssertEqual(rows.last?.title, "Coming soon")
        let all = rows.flatMap(\.items).compactMap { $0.titleID?.id }
        XCTAssertEqual(all.count, Set(all).count)
        XCTAssertTrue(Set(all).isDisjoint(with: [1, 5, 6]))
        XCTAssertTrue(rows.flatMap(\.items).allSatisfy(\.isListed))
    }

    /// Everything that's collected first and says nothing.
    private func quiet(_ house: House) { for path in ["/discover/trending", "/discover/movies", "/discover/tv", "/discover/tv/upcoming", "/discover/movies/upcoming"] { house.set("/api/v1" + path, list([])) } }

    func testWhatWasCollectedIsntAskedForAgain() async throws {
        let house = House(), (model, server) = try await connected(house), client = try XCTUnwrap(model.requests.client), account = "again" + UUID().uuidString
        quiet(house)
        house.set("/api/v1/discover/trending", list((20 ..< 50).map { title($0, "Name\($0)") }))
        // Seerr has nothing on most of what's here, and that's no reason to stop.
        let library = (1 ..< 40).map { item("i\($0)", $0, "Own \($0)", played: true, genres: ["Drama"]) }
        house.set("/api/v1/movie/39/recommendations", list([title(80, "Late")]))
        let first = Recommender()
        await first.use(account: account)
        await first.use(library: library)
        await first.gather(client)
        XCTAssertEqual(server.requests(to: "/api/v1/movie/39/recommendations").count, 1)
        // The app itself asks for some things as well.
        func count() -> Int { server.requests.filter { request in ["discover", "movie", "tv", "collection"].contains { request.path.hasPrefix("/api/v1/" + $0) } }.count }
        let asked = count()

        // Someone looks at the page while it's being read from the disk.
        let second = Recommender()
        await second.use(account: account)
        await second.use(library: library)
        async let suggestions = second.suggestions()
        async let rows = second.rows(asked: [], skip: [], dismissed: [])
        await second.gather(client)
        _ = await suggestions
        let found = await rows
        XCTAssertFalse(found.isEmpty)
        XCTAssertEqual(count(), asked)
    }

    func testWhatSomeoneElseAskedForIsntRecommended() async throws {
        let house = House(), (model, _) = try await connected(house), client = try XCTUnwrap(model.requests.client), recommender = Recommender()
        quiet(house)
        // Few enough to be in the rows all together.
        house.set("/api/v1/discover/trending", list((20 ..< 40).map {
            var title = title($0, "Name\($0)")
            if $0 < 28 { title.mediaInfo = SeerrMedia(status: $0 - 20) }
            return title
        }))
        await recommender.use(account: "taken" + UUID().uuidString)
        await recommender.gather(client)
        let found = Set(await recommender.rows(asked: [], skip: [], dismissed: []).flatMap(\.items).compactMap { $0.titleID?.id })
        // 1 is one that nobody asked for, and 7 one that was deleted.
        XCTAssertTrue(found.isSuperset(of: [21, 27, 28]))
        XCTAssertTrue(found.isDisjoint(with: 22 ... 26))
    }

    func testAnEmptyLibraryGetsRecommendationsToo() async throws {
        let house = House(), (model, _) = try await connected(house)
        quiet(house)
        house.set("/api/v1/discover/trending", list((20 ..< 50).map { title($0, "Name\($0)") }))
        await model.requests.prepare()
        XCTAssertFalse(model.requests.rows.isEmpty)
    }

    func testTheFirstRecommendationsGrowIntoTheProperOnes() async throws {
        let house = House(), films = 1 ... 32
        house.library = #"{"Items":["# + films.map { #"{"Id":"i\#($0)","Name":"Film \#($0)","Type":"Movie","ProviderIds":{"Tmdb":"\#($0)"},"UserData":{"Played":true}}"# }.joined(separator: ",") + "]}"
        // This has to be the first visit even on a repeat run. Recommendations are cached on disk per account.
        let (model, _) = try await connected(house, #function + UUID().uuidString), requests = model.requests
        // Let the sign-in refresh finish before asking for recommendations, so it doesn't start another collection.
        await requests.refresh()
        quiet(house)
        house.set("/api/v1/discover/trending", list((20 ..< 50).map { title($0, "Name\($0)") }))
        // Only let the later films arrive once the first rows are on screen.
        let later = FakeServer.Hold()
        defer { later.release() }
        for film in films {
            house.set("/api/v1/movie/\(film)", #"{"id":\#(film),"title":"Film \#(film)","releaseDate":"2010-01-01","keywords":[{"id":\#(film < 25 ? 10051 : 14544),"name":"Word"}]}"#, heldBy: film > 24 ? later : nil)
        }
        // One of the last to be asked about has something to recommend that nothing else has.
        house.set("/api/v1/movie/9/recommendations", list((200 ..< 230).map { title($0, "Close\($0)") }))
        requests.look(true)
        let gathering = Task { await requests.prepare() }
        let isEarly = await eventually { !requests.tastes.isEmpty && !requests.rows.isEmpty }
        XCTAssertTrue(isEarly)
        let first = requests.tastes.map(\.category), robots = Bloom.Category.subject(Subject.named["Robots"]!)
        XCTAssertTrue(first.contains(.subject(Subject.named["Heists"]!)))
        XCTAssertFalse(first.contains(robots))
        later.release()
        let hasGrown = await eventually { requests.tastes.contains { $0.category == robots } }
        XCTAssertTrue(hasGrown)
        XCTAssertEqual(Array(requests.tastes.map(\.category).prefix(first.count)), first, "Nothing moves while it's being looked at")
        await gathering.value
        while let last = requests.recommending {
            await last.value
            if last == requests.recommending { break }
        }

        // Coming back leads to the proper ones, also after scrolling down. From then on they stay where they are.
        house.set("/api/v1/discover/movies", list((700 ..< 760).map { title($0, "Other\($0)") }))
        await requests.explorer.more()
        XCTAssertFalse(requests.explorer.rows.isEmpty)
        requests.look(false)
        requests.look(true)
        XCTAssertTrue(requests.explorer.rows.isEmpty)
        await requests.explorer.more()
        let scrolled = requests.explorer.rows
        XCTAssertFalse(scrolled.isEmpty)
        requests.look(false)
        requests.look(true)
        XCTAssertEqual(requests.explorer.rows, scrolled)
        XCTAssertEqual(model.reconnections, 0)
    }

    func testTheVeryFirstRowsWaitForWhatGoesWithSomeonesTitles() async throws {
        let house = House()
        house.library = #"{"Items":[{"Id":"i1","Name":"Film 1","Type":"Movie","ProviderIds":{"Tmdb":"1"},"UserData":{"Played":true}}]}"#
        let (model, _) = try await connected(house), requests = model.requests
        quiet(house)
        house.set("/api/v1/discover/trending", list((20 ..< 50).map { title($0, "Name\($0)") }))
        house.set("/api/v1/movie/1/recommendations", list((60 ..< 80).map { title($0, "Close\($0)") }))
        house.delays["/api/v1/movie/1/recommendations"] = 1.5
        requests.look(true)
        let gathering = Task { await requests.prepare() }
        let isThere = await eventually { !requests.rows.isEmpty }
        XCTAssertTrue(isThere)
        XCTAssertTrue(requests.rows.flatMap(\.items).contains { $0.titleID?.id ?? 0 >= 60 })
        await gathering.value
    }

    func testOnlyWhatSeerrHasJustSaidIsLearned() async throws {
        let house = House(), (model, _) = try await connected(house), client = try XCTUnwrap(model.requests.client), recommender = Recommender()
        for film in [1, 2] {
            house.set("/api/v1/movie/\(film)", #"{"id":\#(film),"title":"Film \#(film)","releaseDate":"2010-01-01","genres":[{"id":18,"name":"Drama"}],"keywords":[{"id":50,"name":"heist"}]}"#)
            house.set("/api/v1/movie/\(film)/recommendations", list([]))
        }
        var wanted = title(9, "Nine")
        wanted.mediaInfo = SeerrMedia(status: 3)
        house.set("/api/v1/discover/movies", list([wanted] + (10 ..< 20).map { title($0, "Name\($0)") }))
        let first = await recommender.related(to: item("a", 1, "Film 1"), client, dismissed: [])
        XCTAssertEqual(first.fresh.first { $0.id == 9 }?.mediaInfo?.status, 3)
        // The list is remembered, and what it says about requests is from before.
        let second = await recommender.related(to: item("b", 2, "Film 2"), client, dismissed: [])
        XCTAssertFalse(second.items.isEmpty)
        XCTAssertTrue(second.fresh.isEmpty)
    }

    func testAFilmThatIsThereTwiceIsSuggestedOnce() {
        var short = item("s", 5, "Short", genres: ["Crime"], tags: ["heist"])
        short.runTimeTicks = 180 * 10_000_000
        let shelf = Taste.Shelf([item("seen", 1, "Seen", played: true, genres: ["Crime"], tags: ["heist"]), item("hd", 2, "Two", genres: ["Crime"], tags: ["heist"]), item("4k", 2, "Two", genres: ["Crime"], tags: ["heist"]), short, item("x", 3, "Three", genres: ["Romance"])])
        let found = Taste.suggestions(shelf, links: [:]).map(\.id)
        XCTAssertEqual(found.count, 3)
        XCTAssertEqual(found.last, "s", "Three minutes aren't what anyone looks for")
        XCTAssertTrue(Set(Taste.alike(item("hd", 2, "Two"), in: shelf).map(\.id)).isDisjoint(with: ["hd", "4k"]), "It isn't like itself")
        XCTAssertEqual(Set(Taste.alike(item("seen", 1, "Seen"), in: shelf).map(\.titleID)).count, 3)
        // And not at all once one of the two has been watched.
        XCTAssertEqual(Taste.suggestions(Taste.Shelf([item("hd", 2, "Two", played: true), item("4k", 2, "Two"), item("x", 3, "Three")]), links: [:]).map(\.id), ["x"])
    }

    func testMoreLikeThisWithoutSeerrIsMadeFromTheLibraryEachTime() async throws {
        let house = House(), (model, _) = try await connected(house), requests = model.requests, film = item("own", 1, "One", genres: ["Crime"], tags: ["heist"])
        house.set("/api/v1/movie/1", #"{"id":1,"title":"One","releaseDate":"2010-01-01","genres":[{"id":80,"name":"Crime"}]}"#)
        house.set("/api/v1/movie/1/recommendations", list((30 ..< 40).map { title($0, "Name\($0)", genres: [80]) } + [title(2, "Two", genres: [80])]))
        house.library = #"{"Items":[{"Id":"own","Name":"One","Type":"Movie","ProviderIds":{"Tmdb":"1"},"Genres":["Crime"],"Tags":["heist"]},{"Id":"two","Name":"Two","Type":"Movie","ProviderIds":{"Tmdb":"2"},"Genres":["Crime"],"Tags":["heist"]}]}"#
        let mixed = await requests.related(to: film)
        XCTAssertTrue(mixed.contains { $0.isListed })
        XCTAssertFalse(requests.knownRelated(to: film).isEmpty)
        requests.disconnect()
        XCTAssertTrue(requests.knownRelated(to: film).isEmpty)
        let own = await requests.related(to: film)
        XCTAssertEqual(own.map(\.id), ["two"])
        // What comes later is there the next time.
        await requests.use([film, item("two", 2, "Two", genres: ["Crime"], tags: ["heist"]), item("three", 3, "Three", genres: ["Crime"], tags: ["heist"])])
        let more = await requests.related(to: film)
        XCTAssertEqual(Set(more.map(\.id)), ["two", "three"])
    }

    func testMoreLikeThisKeepsTheLibrarysOwnCopy() async throws {
        let house = House(), (model, _) = try await connected(house), requests = model.requests, film = item("own", 1, "One", genres: ["Crime"])
        var two = title(2, "Two", genres: [80])
        // The server has no number for this one, but Seerr knows which it is.
        two.mediaInfo = SeerrMedia(id: 9, status: 5, jellyfinMediaId: "two")
        house.set("/api/v1/movie/1", #"{"id":1,"title":"One","releaseDate":"2010-01-01","genres":[{"id":80,"name":"Crime"}]}"#)
        house.set("/api/v1/movie/1/recommendations", list((30 ..< 40).map { title($0, "Name\($0)", genres: [80]) } + [two]))
        house.library = #"{"Items":[{"Id":"own","Name":"One","Type":"Movie","ProviderIds":{"Tmdb":"1"},"Genres":["Crime"]},{"Id":"two","Name":"Two","Type":"Movie"}]}"#
        _ = await requests.related(to: film)
        XCTAssertTrue(requests.knownRelated(to: film).contains { $0.id == "two" })
    }

    func testMoreLikeThisKnowsWhenSomethingIsLacking() async throws {
        let house = House(), (model, _) = try await connected(house), client = try XCTUnwrap(model.requests.client), recommender = Recommender()
        house.set("/api/v1/movie/1", #"{"id":1,"title":"One","releaseDate":"2010-01-01","genres":[{"id":18,"name":"Drama"}],"collection":{"id":7,"name":"Ones"}}"#)
        house.set("/api/v1/movie/1/recommendations", list((2 ..< 12).map { title($0, "Name\($0)") }))
        let film = item("a", 1, "One")
        let first = await recommender.related(to: film, client, dismissed: [])
        XCTAssertFalse(first.items.isEmpty)
        XCTAssertFalse(first.isWhole, "The other parts couldn't be had")
        house.set("/api/v1/collection/7", #"{"parts":[]}"#)
        let second = await recommender.related(to: film, client, dismissed: [])
        XCTAssertTrue(second.isWhole)
    }

    func testRecommendationsComeBackAfterConnectingAgain() async throws {
        let house = House(), (model, server) = try await connected(house), requests = model.requests
        for path in ["/discover/movies", "/discover/tv", "/discover/tv/upcoming", "/discover/movies/upcoming"] { house.set("/api/v1" + path, list([])) }
        house.set("/api/v1/discover/trending", list((20 ..< 50).map { title($0, "Name\($0)") }))
        house.library = #"{"Items":[{"Id":"own","Name":"One","Type":"Movie","ProviderIds":{"Tmdb":"1"},"UserData":{"Played":true}}]}"#
        await requests.prepare()
        XCTAssertFalse(requests.rows.isEmpty)
        XCTAssertTrue(requests.hasGathered)
        requests.disconnect()
        XCTAssertTrue(requests.rows.isEmpty)
        XCTAssertFalse(requests.hasGathered)
        try await requests.connect(to: server.url.absoluteString)
        for _ in 0 ..< 100 where requests.rows.isEmpty { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertFalse(requests.rows.isEmpty)
    }

    func testWhatWasAskedForLeavesTheRecommendations() async throws {
        let house = House(), (model, _) = try await connected(house), requests = model.requests
        quiet(house)
        house.set("/api/v1/discover/trending", list((20 ..< 50).map { title($0, "Name\($0)") }))
        await requests.prepare()
        let film = try XCTUnwrap(requests.rows.first?.items.first), number = try XCTUnwrap(film.titleID?.id)
        let request = #"{"id":5,"status":2,"type":"movie","media":{"id":3,"tmdbId":\#(number),"mediaType":"movie","status":3}}"#
        house.set("POST/api/v1/request", request)
        house.set("requests/unavailable", #"{"results":[\#(request)]}"#)
        requests.request(film)
        let isLess = await eventually { !requests.rows.flatMap(\.items).contains { $0.id == film.id } }
        XCTAssertTrue(isLess)
        XCTAssertFalse(requests.rows.isEmpty)
    }

    func testAFilmThatWasJustWatchedIsntSuggestedOnTheWayBack() async throws {
        let house = House()
        house.library = #"{"Items":[{"Id":"one","Name":"One","Type":"Movie","ProviderIds":{"Tmdb":"1"}},{"Id":"two","Name":"Two","Type":"Movie","ProviderIds":{"Tmdb":"2"}}]}"#
        let (model, _) = try await connected(house), requests = model.requests
        await requests.loadLibrary()
        let isThere = await eventually { requests.suggested.count == 2 }
        XCTAssertTrue(isThere)
        requests.look(true)
        requests.look(false)
        model.setPlayed(true, item("one", 1, "One"))
        requests.look(true)
        XCTAssertEqual(requests.suggested.map(\.id), ["two"])
    }

    func testNobodyIsToldThereIsNothingBeforeAnyoneHasLooked() async throws {
        let house = House(), (model, _) = try await connected(house), requests = model.requests
        house.libraryDelay = 1
        let looking = Task { await requests.prepare() }
        try await Task.sleep(for: .milliseconds(200))
        looking.cancel()
        await looking.value
        XCTAssertFalse(requests.hasGathered)
    }

    func testEverySeasonThatIsntThereIsOpen() throws {
        let details = try JSONDecoder().decode(SeerrDetails.self, from: Data(#"{"id":5,"name":"Show","seasons":[{"seasonNumber":1,"episodeCount":3},{"seasonNumber":2,"episodeCount":3},{"seasonNumber":3,"episodeCount":3}],"mediaInfo":{"status":4,"seasons":[{"seasonNumber":1,"status":5}]}}"#.utf8))
        let show = Item(details, isShow: true), choice = try XCTUnwrap(SeasonChoice(show, details, withSpecials: false))
        XCTAssertEqual(choice.open, [2, 3])
        XCTAssertEqual(choice.chosen, [2])
    }

    func testWhoSomeoneIsIsAskedAgainOnceTheServerIsBack() async throws {
        let house = House(), (model, _) = try await connected(house), requests = model.requests
        // The app was opened while the server was off.
        model.user = nil
        XCTAssertFalse(requests.seesAll)
        house.person = #"{"Id":"u","Name":"Test","Policy":{"IsAdministrator":true,"EnableAllFolders":true}}"#
        model.libraryChanged()
        let isKnown = await eventually { requests.seesAll }
        XCTAssertTrue(isKnown)
    }

    func testSuggestionsWaitForTheLibrary() async throws {
        let house = House(), (model, _) = try await connected(house), requests = model.requests
        house.set("requests/unavailable", #"{"results":[\#(wanted)]}"#)
        house.libraryDelay = 1.5
        let looking = Task { await requests.prepare() }
        // By now it knows what was asked for, but not what's in the library.
        await requests.refresh(now: true)
        XCTAssertEqual(requests.open.count, 1)
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertFalse(requests.knowsLibrary)
        XCTAssertNil(requests.recommending, "It would recommend what's there already")
        await looking.value
        XCTAssertTrue(requests.knowsLibrary)
    }

    func testAListFromBeforeKeepsUpWithTheLibrary() async throws {
        let house = House(), (model, _) = try await connected(house), requests = model.requests
        let own = item("own", 1, "One"), gone = item("gone", 2, "Two"), wanted = try XCTUnwrap(Item(title(3, "Three"))), arrived = try XCTUnwrap(Item(title(4, "Four")))
        await requests.use([own, item("four", 4, "Four")])
        XCTAssertEqual(requests.current([own, gone, wanted, arrived]).map(\.id), ["own", wanted.id, "four"])
        requests.dismiss(wanted)
        XCTAssertEqual(requests.current([own, wanted]).map(\.id), ["own"])
    }

    func testAnEmptiedLibrarySuggestsNothingAnyMore() async throws {
        let house = House(), film = #"{"Id":"NAME","Name":"NAME","Type":"Movie","RunTimeTicks":60000000000,"ProviderIds":{"Tmdb":"1"}}"#
        house.library = #"{"Items":[\#(film.replacingOccurrences(of: "NAME", with: "one")),\#(film.replacingOccurrences(of: "NAME", with: "two").replacingOccurrences(of: #""1""#, with: #""2""#))]}"#
        let (model, _) = try await connected(house), requests = model.requests
        await requests.loadLibrary()
        let isThere = await eventually { !requests.suggested.isEmpty }
        XCTAssertTrue(isThere)
        let before = requests.suggested
        // The last films are deleted.
        house.library = #"{"Items":[]}"#
        model.libraryChanged(titles: true)
        let isGone = await eventually { requests.current(before).isEmpty }
        XCTAssertTrue(isGone)
        let isEmpty = await eventually { requests.suggested.isEmpty }
        XCTAssertTrue(isEmpty)
        // And one that comes after that is noticed.
        house.library = #"{"Items":[\#(film.replacingOccurrences(of: "NAME", with: "three"))]}"#
        model.libraryChanged(titles: true)
        let isBack = await eventually { requests.suggested.map(\.id) == ["three"] }
        XCTAssertTrue(isBack)
    }

    // MARK: Pages

    func testATitleFromSeerrHasEverythingAPageNeeds() throws {
        let details = try JSONDecoder().decode(SeerrDetails.self, from: Data(#"""
        {"id":603,"title":"The Film","tagline":"Yes.","overview":"About.","releaseDate":"1999-03-30","runtime":136,"voteAverage":8.2,"voteCount":900,"posterPath":"/p.jpg","backdropPath":"/b.jpg","genres":[{"id":28,"name":"Action"}],
        "credits":{"cast":[{"id":1,"name":"Lead","character":"Hero","profilePath":"/l.jpg"}],"crew":[{"id":2,"name":"Maker","job":"Director"},{"id":3,"name":"Cook","job":"Catering"}]},
        "releases":{"results":[{"iso_3166_1":"US","release_dates":[{"certification":"","type":1},{"certification":"R","type":3,"release_date":"1999-03-31T00:00:00.000Z"},{"certification":"R","type":4,"release_date":"1999-09-21T00:00:00.000Z"}]}]},
        "relatedVideos":[{"site":"YouTube","key":"k1","name":"Clip","type":"Clip","url":"https://youtube.com/watch?v=k1"},{"site":"YouTube","key":"k2","name":"Official Trailer","type":"Trailer","url":"https://youtube.com/watch?v=k2"}],"externalIds":{"imdbId":"tt0133093"}}
        """#.utf8))
        let film = Item(details, isShow: false, region: "CA")
        XCTAssertEqual(film.id, "tmdb/movie/603")
        XCTAssertTrue(film.isListed)
        XCTAssertEqual(film.productionYear, 1999)
        XCTAssertEqual(film.runtime, 136 * 60)
        XCTAssertEqual(film.officialRating, "R")
        XCTAssertEqual(film.people?.map(\.name), ["Maker", "Lead"])
        XCTAssertEqual(film.remoteTrailers?.first?.url, "https://youtube.com/watch?v=k2")
        XCTAssertEqual(film.titleID, TitleID(isShow: false, id: 603))
        XCTAssertEqual(details.homeRelease("CA").map { dayString($0) }, "1999-09-21")
        let client = JellyfinClient(base: URL(string: "http://127.0.0.1:1")!)
        XCTAssertEqual(Artwork.poster(film, client: client, width: 400)?.absoluteString, "https://image.tmdb.org/t/p/w342/p.jpg")
        XCTAssertEqual(Artwork.behindAtFirst(film, client: client)?.absoluteString, "https://image.tmdb.org/t/p/w1280/b.jpg")
        XCTAssertNil(Artwork.logo(film, client: client))
        XCTAssertFalse(Artwork.hasOnlyCover(film, client: client))
        // It's kept between starts like everything else.
        XCTAssertEqual(try JSONDecoder().decode(Item.self, from: JSONEncoder().encode(film)), film)
    }

    func testADayIsTheSameDayEverywhere() throws {
        addTeardownBlock { unsetenv("TZ"); NSTimeZone.resetSystemTimeZone() }
        for zone in ["America/Vancouver", "UTC", "Pacific/Auckland"] {
            setenv("TZ", zone, 1)
            NSTimeZone.resetSystemTimeZone()
            XCTAssertEqual(TimeZone.current.identifier.replacingOccurrences(of: "GMT", with: "UTC"), zone)
            let film = try XCTUnwrap(Item(title(1, "One", date: "2027-03-05"))), date = try XCTUnwrap(film.premiereDate.flatMap(parseDate))
            XCTAssertEqual(date.formatted(.verbatim("\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits)", timeZone: .current, calendar: Calendar(identifier: .gregorian))), "2027-03-05", zone)
            XCTAssertEqual(dayString(date), "2027-03-05", zone)
            XCTAssertEqual(film.productionYear, 2027, zone)
        }
    }

    func testAPersonIsKnownForTheirWorkAndNotForTalkShows() {
        var talk = title(1, "Late Show", type: "tv", genres: [10767], votes: 90000), selfie = title(2, "Documentary", votes: 80000), best = title(3, "Best", votes: 50000), directed = title(4, "Directed", votes: 100), fed = title(5, "Fed", votes: 100)
        talk.character = "Guest"; selfie.character = "Self (archive footage)"; best.character = "Hero"; directed.job = "Director"; fed.job = "Catering"
        XCTAssertEqual(Requests.known(for: SeerrWork(cast: [talk, selfie, best], crew: [directed, best, fed])).map(\.title), ["Best", "Directed"])
    }

    func testWhatMatchesBestIsOnTop() {
        let person = SeerrTitle(id: 8, mediaType: "person", name: "Tom", profilePath: "/t.jpg")
        let groups = SeerrClient.groups([title(1, "Tom's Show", type: "tv"), person, title(2, "Tom's Film"), SeerrTitle(id: 9, mediaType: "movie", title: "No cover")], "tom")
        XCTAssertEqual(groups.map(\.title), ["Shows", "Movies", "People"])
        XCTAssertEqual(groups[1].items.count, 1)
        XCTAssertNil(groups[2].items[0].titleID)
    }

    func testNothingCanBeDoneToSeveralTitlesThatArentThere() async throws {
        let house = House(), (model, _) = try await connected(house), film = try XCTUnwrap(Item(title(1, "One")))
        XCTAssertFalse(Card(item: film).canSelect)
        model.selection = [item("a", 2, "A")]
        Card(item: film).tap(picture: true, model)
        XCTAssertEqual(model.selection.map(\.id), ["a"])
        XCTAssertEqual(model.actions(for: film).map(\.title), ["Request", "Not interested", "Open in Seerr"])
        XCTAssertEqual(Card(item: film).mark(model), .missing)
        var show = item("s", 3, "Show", type: "Series")
        show.providerIds = nil
        await model.requests.use([item("s", 3, "Show", type: "Series")])
        XCTAssertTrue(model.actions(for: show).contains { $0.title == "Request more seasons…" })
    }
}
