import XCTest
@testable import Bloom

/// Finding Seerr, signing in to it, asking for things and following them, and what's recommended.
@MainActor final class SeerrTests: XCTestCase {
    /// Jellyfin and Seerr at one address.
    private final class House: @unchecked Sendable {
        private let lock = NSLock()
        private var sessions: Set<String> = []
        private var count = 0
        private var answers: [String: String] = [:]
        private var isClosed = false
        var library = #"{"Items":[]}"#
        var user = #"{"id":7,"permissions":32,"displayName":"Test"}"#
        /// What's kept with the account on the server about Seerr.
        var shelf: String?
        /// How long it takes to say what's in the library and to sign someone in.
        var libraryDelay = 0.0
        var signInDelay = 0.0

        func set(_ path: String, _ json: String) { lock.withLock { answers[path] = json } }
        func forgetSessions() { lock.withLock { sessions = [] } }
        /// Turns Quick Connect off.
        func close() { lock.withLock { isClosed = true } }
        var signIns: Int { lock.withLock { count } }

        func answer(_ request: FakeServer.Request) -> FakeServer.Reply {
            lock.withLock {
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
                case "/DisplayPreferences/bloomrequests" where request.method == "GET":
                    return .json(String(decoding: try! JSONSerialization.data(withJSONObject: ["Client": "Bloom", "CustomPrefs": shelf.map { ["bloom": $0] } ?? [:]]), as: UTF8.self))
                case let path where path.hasPrefix("/api/v1/"):
                    guard sessions.contains(where: { request.cookie?.contains("connect.sid=\($0)") == true }) else { return .refusal(403, #"{"message":"You do not have permission to access this endpoint"}"#) }
                    if path == "/api/v1/auth/me" { return .json(user) }
                    if path == "/api/v1/request", request.method == "GET" { return .json(answers["requests/" + (request.query["filter"] ?? "")] ?? #"{"results":[]}"#) }
                    return answers[request.method == "GET" ? path : request.method + path].map { .json($0) } ?? .refusal(404, #"{"message":"Not there"}"#)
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
        let model = AppModel(defaults: defaults(name))
        model.requests.port = server.url.port!
        let result = try JSONDecoder.jellyfin.decode(AuthResult.self, from: Data(#"{"AccessToken":"t","User":{"Id":"u\#(name.hashValue)","Name":"Test"}}"#.utf8))
        model.accounts.add(result, info: try JSONDecoder.jellyfin.decode(PublicInfo.self, from: Data(#"{"Id":"seerr","Version":"10.10.0"}"#.utf8)), url: server.url)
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
        let line = model.parts(of: .account)[0].entries.first { $0.title == "Requests" }
        try XCTUnwrap(line?.run)()
        XCTAssertEqual(model.page.route, .requests)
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
        XCTAssertFalse(model.parts(of: .account)[0].entries.contains { $0.title == "Requests" })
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
        requests.use(JellyfinClient(base: server.url, token: "t2", userID: second.userID, version: "10.10.0"), account: second)
        let answer = try? await asked.value
        XCTAssertNil(answer, "Nothing is asked in someone else's name")
        XCTAssertFalse(Keychain.read("seerr/" + second.id)?.contains("\"s2\"") ?? false, "That session is the first one's")
        let isSecond = await eventually { requests.isOn }
        XCTAssertTrue(isSecond)
        XCTAssertEqual(requests.client?.cookies["connect.sid"], "s3")
        addTeardownBlock { @MainActor in Keychain.write(nil, "seerr/" + (first?.id ?? "")); if let first { model.accounts.signOut(first) } }
    }

    func testDevicesShareTheirAddresses() async throws {
        let house = House(), server = try FakeServer { house.answer($0) }, model = try signedIn(server), requests = model.requests
        requests.wishes.change { $0.addresses = ["https://seerr.example.org"] }
        requests.use(model.client, account: model.accounts.current)
        let isOn = await eventually { requests.isOn }
        XCTAssertTrue(isOn)
        let isShared = await eventually { requests.wishes.value.addresses.contains(server.url.absoluteString) }
        XCTAssertTrue(isShared)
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
        let film = try XCTUnwrap(Item(title(1, "One"))), id = TitleID(isShow: false, id: 1)
        XCTAssertEqual(requests.standing(film), .missing)
        let media = #""media":{"id":3,"tmdbId":1,"mediaType":"movie","status":3"#
        house.set("POST/api/v1/request", #"{"id":5,"status":2,"type":"movie",\#(media)}}"#)
        house.set("requests/unavailable", #"{"results":[{"id":5,"status":2,"type":"movie",\#(media)}}]}"#)
        requests.request(film)
        // It says so before Seerr has answered.
        XCTAssertEqual(requests.standing(film), .requested)
        let isListed = await eventually { requests.open.count == 1 }
        XCTAssertTrue(isListed)
        XCTAssertEqual(server.requests(to: "/api/v1/request").first { $0.method == "POST" }?.json["mediaId"] as? Int, 1)
        XCTAssertNil(server.requests(to: "/api/v1/request").first { $0.method == "POST" }?.json["seasons"])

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

    func testARequestThatFailsLeavesNothingBehind() async throws {
        let house = House(), (model, _) = try await connected(house), requests = model.requests, film = try XCTUnwrap(Item(title(2, "Two")))
        requests.request(film)
        XCTAssertEqual(requests.standing(film), .requested)
        let isBack = await eventually { requests.standing(film) == .missing }
        XCTAssertTrue(isBack)
        XCTAssertEqual(model.notice?.text, "Not there.")
    }

    func testARequestCanBeTakenBack() async throws {
        let house = House()
        house.set("requests/unavailable", #"{"results":[{"id":5,"status":1,"type":"movie","canRemove":true,"requestedBy":{"id":7},"media":{"tmdbId":1,"mediaType":"movie","status":2}}]}"#)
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
        func request(_ id: Int, _ status: Int, by user: Int) -> String { #"{"id":\#(id),"status":\#(status),"type":"movie","canRemove":true,"requestedBy":{"id":\#(user)},"media":{"id":\#(id),"tmdbId":\#(id),"mediaType":"movie","status":\#(status + 1)}}"# }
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
        house.set("requests/unavailable", #"{"results":[{\#(request),"status":2,"canRemove":true}]}"#)
        house.set("/api/v1/movie/1", #"{"id":1,"title":"One","mediaInfo":{"status":3}}"#)
        let (model, server) = try await connected(house), requests = model.requests, film = try XCTUnwrap(Item(title(1, "One")))
        let isAsked = await eventually { requests.standing(film) == .requested }
        XCTAssertTrue(isAsked)
        XCTAssertNil(requests.failure(of: film.titleID))
        house.set("requests/unavailable", #"{"results":[]}"#)
        house.set("requests/failed", #"{"results":[{\#(request),"status":4,"canRemove":false}]}"#)
        await requests.refresh(now: true)
        XCTAssertEqual(requests.standing(film), .failed)
        house.set("POST/api/v1/request/5/retry", "{}")
        requests.retry(try XCTUnwrap(requests.failure(of: film.titleID)))
        let isRetried = await eventually { server.requests(to: "/api/v1/request/5/retry").count == 1 }
        XCTAssertTrue(isRetried)
    }

    func testCancellingAFilmStopsItsDownloadAndAShowKeepsWhatItHas() async throws {
        let house = House()
        house.user = #"{"id":1,"permissions":2}"#
        house.set("requests/unavailable", #"{"results":[{"id":5,"status":2,"type":"movie","canRemove":true,"media":{"id":3,"tmdbId":1,"mediaType":"movie","status":3}},{"id":6,"status":2,"type":"tv","canRemove":true,"media":{"id":4,"tmdbId":2,"mediaType":"tv","status":3}}]}"#)
        house.set("/api/v1/movie/1", #"{"id":1,"title":"One","mediaInfo":{"id":3,"status":3}}"#)
        house.set("/api/v1/tv/2", #"{"id":2,"name":"Two","mediaInfo":{"id":4,"status":3}}"#)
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
        let film = #"{"Items":[{"Id":"own","Name":"One","Type":"Movie","ProviderIds":{"Tmdb":"1"}}]}"#
        // Once the server has it and Seerr doesn't know yet, once the other way around, and once nobody can say.
        for (library, status, delay) in [(film, 3, 0.0), (#"{"Items":[]}"#, 5, 0), ("nothing", 3, 0)] {
            let house = House()
            house.user = #"{"id":1,"permissions":2}"#
            house.set("requests/unavailable", #"{"results":[{"id":5,"status":2,"type":"movie","canRemove":true,"media":{"id":3,"tmdbId":1,"mediaType":"movie","status":3}}]}"#)
            house.set("/api/v1/movie/1", #"{"id":1,"title":"One","mediaInfo":{"id":3,"status":\#(status)}}"#)
            for path in ["media/3/file", "request/5"] { house.set("DELETE/api/v1/" + path, "{}") }
            let (model, server) = try await connected(house, "here\(status)\(library.count)"), requests = model.requests
            let isListed = await eventually { requests.open.count == 1 }
            XCTAssertTrue(isListed)
            // What the app knows is from before the film came.
            await requests.loadLibrary()
            house.library = library
            house.libraryDelay = delay
            requests.cancel(requests.open)
            let isSent = await eventually { !server.requests(to: "/api/v1/request/5").isEmpty }
            XCTAssertTrue(isSent)
            XCTAssertTrue(server.requests(to: "/api/v1/media/3/file").isEmpty)
        }
    }

    func testALibraryThatWasGivenUpOnSaysNothing() async throws {
        let house = House(), (model, _) = try await connected(house), requests = model.requests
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
        XCTAssertEqual(requests.standing(film), .requested)
        let isBack = await eventually { requests.standing(film) == .missing }
        XCTAssertTrue(isBack)
        XCTAssertEqual(model.notice?.text, "Movie quota exceeded.")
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
        model.open(.requests)
        let isDone = await eventually { requests.asking == nil }
        XCTAssertTrue(isDone)
        XCTAssertNil(requests.seasons, "They have gone on to another page")
        requests.request(show)
        let isThere = await eventually { requests.seasons != nil }
        XCTAssertTrue(isThere)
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

    func testTheRequestsOfAShowAreTogether() {
        func request(_ id: Int, _ title: Int, season: Int, status: Int = 2, _ left: Double? = nil) -> SeerrRequest {
            SeerrRequest(id: id, status: status, type: "tv", media: SeerrMedia(tmdbId: title, status: 3, downloadStatus: left.map { [SeerrDownload(size: 10, sizeLeft: $0)] }), seasons: [.init(seasonNumber: season)])
        }
        let groups = RequestsPage.together([request(1, 1, season: 1), request(2, 2, season: 1, 5), request(3, 1, season: 2)])
        XCTAssertEqual(groups.map(\.title.id), [2, 1])
        XCTAssertEqual(groups[1].requests.map(\.id), [1, 3])
    }

    func testWhatTheButtonSays() {
        let now = ISO8601DateFormatter().date(from: "2026-12-25T12:00:00Z")!
        XCTAssertEqual(Standing.missing.text(now: now), "Request")
        XCTAssertEqual(Standing.requested.text(release: now.addingTimeInterval(-86400), now: now), "Requested")
        XCTAssertTrue(Standing.requested.text(release: now.addingTimeInterval(86400 * 20), now: now).hasPrefix("Requested, out "))
        XCTAssertFalse(Standing.requested.text(release: now.addingTimeInterval(86400 * 20), now: now).contains("2027"))
        XCTAssertEqual(Standing.downloading(0.426, until: now.addingTimeInterval(700)).text(now: now), "42%, 12 min left")
        XCTAssertEqual(Standing.downloading(0.426, until: now.addingTimeInterval(-5)).text(now: now), "42%")
        XCTAssertEqual(Standing.downloading(1, until: nil).text(now: now), "Adding it to the library")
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
        XCTAssertTrue(Taste.isSameSeries("Dune", "Dune: Part Two"))
        XCTAssertTrue(Taste.isSameSeries("Spider-Man", "Spider-Man 2"))
        XCTAssertTrue(Taste.isSameSeries("Mission: Impossible", "Mission: Impossible – Fallout"))
        XCTAssertTrue(Taste.isSameSeries("Harry Potter and the Goblet of Fire", "Harry Potter and the Prisoner of Azkaban"))
        XCTAssertFalse(Taste.isSameSeries("The Lord of the Rings: The Two Towers", "The Lord of the Flies"))
        XCTAssertFalse(Taste.isSameSeries("Star Wars", "Star Trek"))
        XCTAssertFalse(Taste.isSameSeries("Heat", "Heathers"))
        XCTAssertFalse(Taste.isSameSeries("It", "It Follows"))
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

    func testEverySeasonThatIsntThereIsOpen() throws {
        let details = try JSONDecoder().decode(SeerrDetails.self, from: Data(#"{"id":5,"name":"Show","seasons":[{"seasonNumber":1,"episodeCount":3},{"seasonNumber":2,"episodeCount":3},{"seasonNumber":3,"episodeCount":3}],"mediaInfo":{"status":4,"seasons":[{"seasonNumber":1,"status":5}]}}"#.utf8))
        let show = Item(details, isShow: true), choice = try XCTUnwrap(SeasonChoice(show, details, withSpecials: false))
        XCTAssertEqual(choice.open, [2, 3])
        XCTAssertEqual(choice.chosen, [2])
    }

    func testAListFromBeforeKeepsUpWithTheLibrary() async throws {
        let house = House(), (model, _) = try await connected(house), requests = model.requests
        let own = item("own", 1, "One"), gone = item("gone", 2, "Two"), wanted = try XCTUnwrap(Item(title(3, "Three"))), arrived = try XCTUnwrap(Item(title(4, "Four")))
        await requests.use([own, item("four", 4, "Four")])
        XCTAssertEqual(requests.current([own, gone, wanted, arrived]).map(\.id), ["own", wanted.id, "four"])
        requests.dismiss(wanted)
        XCTAssertEqual(requests.current([own, wanted]).map(\.id), ["own"])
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
