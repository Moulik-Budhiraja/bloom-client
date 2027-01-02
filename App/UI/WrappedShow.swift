import SwiftUI
import UniformTypeIdentifiers
import WebKit

/// Someone's year as a show. It's the same one on every device, made for a web page, and lives in Wrapped/.
@MainActor final class WrappedShow: NSObject {
    static func isInSeason(_ date: Date) -> Bool {
        Calendar(identifier: .gregorian).component(.month, from: date) == 12
    }

    let page: WKWebView
    private weak var model: AppModel?
    private let files: WrappedFiles

    init(_ client: JellyfinClient, name: String, model: AppModel) {
        self.model = model
        files = WrappedFiles(client)
        let configuration = WKWebViewConfiguration()
        configuration.setURLSchemeHandler(files, forURLScheme: WrappedFiles.scheme)
        // Nothing of it stays behind for the next account.
        configuration.websiteDataStore = .nonPersistent()
        configuration.mediaTypesRequiringUserActionForPlayback = []
        #if os(iOS)
        configuration.allowsInlineMediaPlayback = true
        #endif
        page = WKWebView(frame: .zero, configuration: configuration)
        super.init()
        let about = ["user": client.userID, "name": name, "device": client.deviceID]
        let words = (try? JSONEncoder().encode(about)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
        configuration.userContentController.addUserScript(WKUserScript(source: "window.about = \(words)", injectionTime: .atDocumentStart, forMainFrameOnly: true))
        configuration.userContentController.add(Listener(self), name: "bloom")
        page.hideBackground()
        page.allowsLinkPreview = false
        #if os(iOS)
        page.scrollView.isScrollEnabled = false
        page.scrollView.contentInsetAdjustmentBehavior = .never
        #endif
        #if DEBUG
        page.isInspectable = true
        #endif
        page.load(URLRequest(url: WrappedFiles.start))
    }

    /// What a key does there: `left`, `right`, `up`, `down`, `ok`, `space` or `mute`.
    func press(_ key: String) { page.evaluateJavaScript("story.key('\(key)')") }
    /// Something else is in front of it.
    func sleep() { page.evaluateJavaScript("story.sleep()") }
    /// Its sound, and what the server is making for it, end with it.
    func end() {
        page.evaluateJavaScript("story.destroy()") { [page] _, _ in
            page.configuration.userContentController.removeAllScriptMessageHandlers()
            page.loadHTMLString("", baseURL: nil)
        }
    }

    fileprivate func hear(_ message: [String: Any]) {
        switch message["does"] as? String {
        case "begin": model?.quietForWrapped()
        case "close": model?.wrapped = nil
        case "save":
            guard let picture = (message["picture"] as? String).flatMap({ Data(base64Encoded: $0) }), let name = message["name"] as? String else { return }
            save(picture, as: name.replacing("/", with: "-"))
        default: break
        }
    }

    private func save(_ picture: Data, as name: String) {
        #if os(macOS)
        guard let window = page.window else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = name
        panel.allowedContentTypes = [.png]
        panel.beginSheetModal(for: window) { [weak model] answer in
            guard answer == .OK, let url = panel.url else { return }
            do { try picture.write(to: url) } catch { model?.show("Couldn’t save the poster: \(error.localizedDescription)") }
        }
        #else
        let file = FileManager.default.temporaryDirectory.appending(path: name)
        guard (try? picture.write(to: file)) != nil, var top = page.window?.rootViewController else { return }
        while let next = top.presentedViewController { top = next }
        let sheet = UIActivityViewController(activityItems: [file], applicationActivities: nil)
        // On an iPad it hangs from what was pressed.
        sheet.popoverPresentationController?.sourceView = page
        sheet.popoverPresentationController?.sourceRect = CGRect(x: page.bounds.midX, y: page.bounds.midY, width: 1, height: 1)
        sheet.completionWithItemsHandler = { _, _, _, _ in try? FileManager.default.removeItem(at: file) }
        top.present(sheet, animated: true)
        #endif
    }

    /// A page keeps whoever listens to it, which would keep the page.
    private final class Listener: NSObject, WKScriptMessageHandler {
        private weak var show: WrappedShow?
        init(_ show: WrappedShow) { self.show = show }
        func userContentController(_: WKUserContentController, didReceive message: WKScriptMessage) {
            if let body = message.body as? [String: Any] { show?.hear(body) }
        }
    }
}

/// Gives the page its own files, and what it asks of the server in the name of the account. As one address has both, it may draw the server's pictures onto the poster.
@MainActor final class WrappedFiles: NSObject, WKURLSchemeHandler {
    static let scheme = "bloom-wrapped"
    static let start = URL(string: "\(scheme)://show/app.html")!
    private let client: JellyfinClient
    private let session: URLSession
    private var running: [ObjectIdentifier: Task<Void, Never>] = [:]

    init(_ client: JellyfinClient) {
        self.client = client
        let configuration = URLSessionConfiguration.ephemeral
        // The server makes the first piece of a scene when it's asked for.
        configuration.timeoutIntervalForRequest = 60
        configuration.httpMaximumConnectionsPerHost = 8
        configuration.urlCache = URLCache(memoryCapacity: 60_000_000, diskCapacity: 0)
        session = URLSession(configuration: configuration)
    }

    func webView(_: WKWebView, start task: any WKURLSchemeTask) {
        let key = ObjectIdentifier(task), request = task.request
        running[key] = Task {
            let answer: Result<(Data, URLResponse), any Error>
            do { answer = .success(try await self.answer(request)) } catch { answer = .failure(error) }
            // A page that was told of something after it had stopped asking would take the app with it.
            guard running.removeValue(forKey: key) != nil else { return }
            switch answer {
            case let .success((data, response)): task.didReceive(response); task.didReceive(data); task.didFinish()
            case let .failure(error): task.didFailWithError(error)
            }
        }
    }
    func webView(_: WKWebView, stop task: any WKURLSchemeTask) { running.removeValue(forKey: ObjectIdentifier(task))?.cancel() }

    func answer(_ request: URLRequest) async throws -> (Data, URLResponse) {
        guard let url = request.url else { throw URLError(.badURL) }
        if url.path().hasPrefix("/server/") { return try await ask(request.httpMethod ?? "GET", url) }
        let name = url.lastPathComponent
        guard let file = Self.file(name), let data = try? Data(contentsOf: file) else { return (Data(), Self.response(url, 404, "text/plain")) }
        return (data, Self.response(url, 200, UTType(filenameExtension: file.pathExtension)?.preferredMIMEType ?? "application/octet-stream"))
    }

    static func file(_ name: String) -> URL? {
        let folder = name.hasSuffix(".ttf") ? "Fonts" : "Wrapped"
        return Bundle.main.url(forResource: name, withExtension: nil, subdirectory: folder)
    }

    private func ask(_ method: String, _ url: URL) async throws -> (Data, URLResponse) {
        // It only looks, apart from saying which scene it's done with.
        guard method == "GET" || method == "DELETE" && url.path() == "/server/Videos/ActiveEncodings" else { return (Data(), Self.response(url, 405, "text/plain")) }
        let path = url.absoluteString.dropFirst("\(Self.scheme)://show/server".count)
        guard let place = client.resolve(String(path)) else { throw URLError(.badURL) }
        var request = client.request(method, "")
        request.url = place
        let (data, response) = try await session.data(for: request)
        return (data, Self.response(url, (response as? HTTPURLResponse)?.statusCode ?? 502, response.mimeType ?? "application/octet-stream"))
    }

    private static func response(_ url: URL, _ status: Int, _ kind: String) -> URLResponse {
        HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": kind])!
    }
}

struct WrappedView: PlatformViewRepresentable {
    let show: WrappedShow
    #if os(macOS)
    func makeNSView(context _: Context) -> WKWebView { show.page }
    func updateNSView(_: WKWebView, context _: Context) {}
    #else
    func makeUIView(context _: Context) -> WKWebView { show.page }
    func updateUIView(_: WKWebView, context _: Context) {}
    #endif
}

extension AppModel {
    func openWrapped() {
        guard let client, wrapped == nil else { return }
        wrapped = WrappedShow(client, name: accounts.current?.userName ?? "", model: self)
    }
    /// Two songs at once are one too many. In a group nobody else's stops.
    func quietForWrapped() {
        guard playback.isActive else { return }
        if playback.sync.isShared { playback.stop() } else { playback.pause() }
    }
}
