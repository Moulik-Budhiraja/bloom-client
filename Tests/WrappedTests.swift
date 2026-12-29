import WebKit
import XCTest
@testable import Bloom

/// The show itself is tested with the web version. This is about what the app does around it.
@MainActor final class WrappedTests: XCTestCase {
    private static let films = (0 ..< 12).map { #"{"Id":"f\#($0)","Type":"Movie","Name":"Film \#($0)","ProductionYear":\#(1990 + $0 * 2),"RunTimeTicks":72000000000,"Genres":["Drama"],"ImageTags":{},"UserData":{"Played":true,"PlayCount":\#($0 + 1),"LastPlayedDate":"2024-\#(String(format: "%02d", $0 % 12 + 1))-10T12:00:00Z"}}"# }.joined(separator: ",")

    private func model(_ name: String = #function, _ answer: @escaping @Sendable (FakeServer.Request) -> FakeServer.Reply = { _ in .json("{}") }) throws -> (AppModel, FakeServer) {
        let defaults = UserDefaults(suiteName: "tests.wrapped." + name)!
        defaults.removePersistentDomain(forName: "tests.wrapped." + name)
        let model = AppModel(defaults: defaults), server = try FakeServer(answer)
        let result = try JSONDecoder.jellyfin.decode(AuthResult.self, from: Data(#"{"AccessToken":"secret","User":{"Id":"one","Name":"Anna \"A\""}}"#.utf8))
        let info = try JSONDecoder.jellyfin.decode(PublicInfo.self, from: Data(#"{"Id":"wrapped","Version":"12.1.0","ServerName":"Home"}"#.utf8))
        model.accounts.add(result, info: info, url: server.url)
        addTeardownBlock { @MainActor in withExtendedLifetime(server) { model.wrapped = nil; for account in model.accounts.all { model.accounts.signOut(account) } } }
        return (model, server)
    }
    private func said(_ page: WKWebView, _ script: String) async -> String? { (try? await page.evaluateJavaScript("String(\(script))")) as? String }
    private func until(_ page: WKWebView, _ script: String, is wanted: String = "true") async throws {
        for _ in 0 ..< 150 { if await said(page, script) == wanted { return }; try await Task.sleep(for: .milliseconds(100)) }
        XCTFail("\(script) is \(await said(page, script) ?? "nothing")")
    }

    func testTheShowRunsInTheApp() async throws {
        let films = Self.films
        let (model, _) = try model { request in
            guard request.path == "/Items", request.query["isPlayed"] == "true" else { return request.path == "/Items" ? .json(#"{"Items":[]}"#) : .status(404) }
            return request.query["startIndex"] == "0" && request.authorization?.contains("secret") == true ? .json(#"{"Items":[\#(films)],"TotalRecordCount":12}"#) : .status(401)
        }
        model.openWrapped()
        let show = try XCTUnwrap(model.wrapped), page = show.page
        XCTAssertTrue(model.pagesAreCovered)
        page.frame = CGRect(x: 0, y: 0, width: 1200, height: 760)
        try await until(page, "!!(window.story && story.data && story.data.movies.length === 12)")
        let name = await said(page, "story.host.name"), year = await said(page, "story.data.year"), fonts = await said(page, "document.fonts.check('900 40px \"Londrina Solid\"') && document.fonts.check('700 20px \"Instrument Sans\"')")
        XCTAssertEqual(name, #"Anna "A""#)
        XCTAssertEqual(year, "2024")
        XCTAssertEqual(fonts, "true")
        // A key begins it, and the arrows go on.
        show.press("ok")
        try await until(page, "story.current.name", is: "leader")
        show.press("right")
        try await until(page, "story.current.name", is: "count")
        show.sleep()
        try await until(page, "story.isPaused")
        // The cross at the top.
        _ = try? await page.evaluateJavaScript("story.host.close()")
        for _ in 0 ..< 50 where model.wrapped != nil { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertNil(model.wrapped)
        XCTAssertFalse(model.pagesAreCovered)
    }

    func testAFailureCanBeTriedAgain() async throws {
        let isBack = Flag(), films = Self.films
        let (model, _) = try model { request in request.path == "/Items" && isBack.isSet ? .json(#"{"Items":[\#(request.query["isPlayed"] == "true" ? films : "")],"TotalRecordCount":12}"#) : .status(500) }
        model.openWrapped()
        let page = try XCTUnwrap(model.wrapped).page
        page.frame = CGRect(x: 0, y: 0, width: 390, height: 800)
        try await until(page, "document.querySelector('.w-big')?.textContent", is: "Try again")
        isBack.isSet = true
        model.wrapped?.press("ok")
        try await until(page, "!!story.data")
    }

    func testThePageHasItsFilesAndNothingElseOfTheApp() async throws {
        let (model, _) = try model(), files = WrappedFiles(try XCTUnwrap(model.client))
        for (name, kind) in [("app.html", "text/html"), ("story.js", "text/javascript"), ("moments.json", "application/json"), ("wrapped.css", "text/css"), ("LondrinaSolid-Black.woff2", "font/woff2"), ("InstrumentSans.ttf", "font/ttf")] {
            let (data, response) = try await files.answer(URLRequest(url: URL(string: "bloom-wrapped://show/\(name)")!))
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200, name)
            XCTAssertGreaterThan(data.count, 200, name)
            // Scripts only run when they're called that.
            if name.hasSuffix(".js") || name.hasSuffix(".html") || name.hasSuffix(".css") { XCTAssertEqual(response.mimeType, kind) }
        }
        let (_, missing) = try await files.answer(URLRequest(url: URL(string: "bloom-wrapped://show/../Info.plist")!))
        XCTAssertEqual((missing as? HTTPURLResponse)?.statusCode, 404)
    }

    func testItOnlyLooksAndSaysWhichSceneItsDoneWith() async throws {
        let (model, server) = try model { request in .json(#"{"path":"\#(request.path)","method":"\#(request.method)","tag":"\#(request.query["tag"] ?? "")","isMine":\#(request.authorization?.contains("secret") == true)}"#) }
        let files = WrappedFiles(try XCTUnwrap(model.client))
        func ask(_ method: String, _ path: String) async throws -> (Int, [String: Any]) {
            var request = URLRequest(url: URL(string: "bloom-wrapped://show/server" + path)!)
            request.httpMethod = method
            let (data, response) = try await files.answer(request)
            return ((response as? HTTPURLResponse)?.statusCode ?? 0, (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:])
        }
        let (status, answer) = try await ask("GET", "/Items/x/Images/Primary?tag=a%2Bb%20c")
        XCTAssertEqual(status, 200)
        XCTAssertEqual(answer["path"] as? String, "/Items/x/Images/Primary")
        XCTAssertEqual(answer["tag"] as? String, "a+b c")
        XCTAssertEqual(answer["isMine"] as? Bool, true)
        let done = try await ask("DELETE", "/Videos/ActiveEncodings?deviceId=d&playSessionId=s")
        XCTAssertEqual(done.1["method"] as? String, "DELETE")
        for (method, path) in [("DELETE", "/Items/x"), ("POST", "/Items/x"), ("POST", "/Sessions/Playing")] {
            let refused = try await ask(method, path)
            XCTAssertEqual(refused.0, 405, path)
        }
        withExtendedLifetime(server) {}
    }

    func testAnotherAccountStartsWithoutIt() async throws {
        let (model, server) = try model()
        await model.connectionChanged()
        model.openWrapped()
        let first = try XCTUnwrap(model.wrapped)
        model.openWrapped()
        XCTAssertTrue(first === model.wrapped)
        let result = try JSONDecoder.jellyfin.decode(AuthResult.self, from: Data(#"{"AccessToken":"t2","User":{"Id":"two","Name":"Ben"}}"#.utf8))
        let info = try JSONDecoder.jellyfin.decode(PublicInfo.self, from: Data(#"{"Id":"wrapped","Version":"12.1.0","ServerName":"Home"}"#.utf8))
        model.accounts.add(result, info: info, url: server.url)
        await model.connectionChanged()
        XCTAssertNil(model.wrapped)
    }
}
