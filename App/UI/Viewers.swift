import PDFKit
import SwiftUI
import WebKit

struct PhotoShow: Equatable {
    var items: [Item]
    var index: Int
    init(items: [Item], index: Int) { self.items = items; self.index = index }
    init(items: [Item], item: Item) {
        self.items = items.contains { $0.id == item.id } ? items : [item]
        index = self.items.firstIndex { $0.id == item.id } ?? 0
    }
}

struct PhotoViewer: View {
    @Environment(AppModel.self) private var model
    @Environment(\.metrics) private var metrics
    let show: PhotoShow
    @State private var zoom: CGFloat = 1
    @State private var baseZoom: CGFloat = 1
    @State private var offset = CGSize.zero
    @State private var baseOffset = CGSize.zero
    @State private var controlsVisible = true
    @State private var isPlaying = false
    @State private var hideTask: Task<Void, Never>?

    private var item: Item { show.items[show.index] }

    var body: some View {
        ZStack {
            Color.black
            if let client = model.client {
                Picture(url: client.imageURL(item.id, .primary, tag: item.imageTags?["Primary"], width: 3840, fill: false), contentMode: .fit)
                    .scaleEffect(zoom).offset(offset).id(item.id).transition(.opacity)
                    .gesture(MagnifyGesture().onChanged { zoom = min(8, max(1, baseZoom * $0.magnification)) }.onEnded { _ in baseZoom = zoom; if zoom == 1 { reset() } })
                    .simultaneousGesture(DragGesture().onChanged { if zoom > 1 { offset = CGSize(width: baseOffset.width + $0.translation.width, height: baseOffset.height + $0.translation.height) } }.onEnded { _ in baseOffset = offset })
                    .onTapGesture(count: 2) { withAnimation(.easeOut(duration: 0.25)) { if zoom > 1 { reset() } else { zoom = 2.5; baseZoom = 2.5 } } }
            }
            VStack {
                HStack(spacing: 8) {
                    IconButton("chevron.left", "Back", size: 20) { withAnimation(.easeOut(duration: 0.2)) { model.photo = nil } }
                    Text(item.title).font(.ui(19, 620)).foregroundStyle(Theme.ink).lineLimit(1).artShadow()
                    if let details { Text(details).font(.ui(17)).foregroundStyle(Theme.softOnArt).lineLimit(1).artShadow().padding(.leading, 6) }
                    Spacer()
                    if show.items.count > 1 {
                        Text("\(show.index + 1) of \(show.items.count)").font(.ui(17)).monospacedDigit().foregroundStyle(Theme.softOnArt).padding(.trailing, 8)
                        IconButton(isPlaying ? "pause.fill" : "play.fill", isPlaying ? "Stop the slideshow" : "Slideshow", size: 18) { isPlaying.toggle() }
                    }
                    IconButton(model.isFavorite(item) ? "heart.fill" : "heart", "Favorite", size: 19, isOn: model.isFavorite(item)) { model.setFavorite(!model.isFavorite(item), item) }
                }
                .padding(.leading, model.isFullScreen ? 24 : 84).padding(.trailing, 24).frame(height: Theme.barHeight)
                .background(alignment: .top) { LinearGradient(gradient: .eased(.black, from: 0.6, to: 0), startPoint: .top, endPoint: .bottom).frame(height: 130).allowsHitTesting(false) }
                Spacer()
            }
            .opacity(controlsVisible ? 1 : 0)
            if show.items.count > 1 {
                HStack {
                    IconButton("chevron.left", "Previous", size: 26, box: 64) { step(-1) }.opacity(show.index > 0 ? 1 : 0)
                    Spacer()
                    IconButton("chevron.right", "Next", size: 26, box: 64) { step(1) }.opacity(show.index < show.items.count - 1 ? 1 : 0)
                }
                .padding(.horizontal, 12).opacity(controlsVisible ? 1 : 0)
            }
        }
        .onContinuousHover { if case .active = $0 { wake() } }
        .onAppear { wake() }
        .task(id: "\(isPlaying)\(show.index)") {
            guard isPlaying else { return }
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled else { return }
            show.index < show.items.count - 1 ? step(1) : withAnimation(.easeOut(duration: 0.4)) { model.photo?.index = 0 }
        }
    }

    private var details: String? {
        let date = item.premiereDate.flatMap(parseDate)?.formatted(.dateTime.day().month(.wide).year())
        let camera = item.cameraModel
        let exposure = item.exposureTime.map { $0 < 1 && $0 > 0 ? "1/\(Int((1 / $0).rounded())) s" : "\($0.formatted()) s" }
        let list = [date, camera, item.aperture.map { "f/\($0.formatted(.number.precision(.fractionLength(0 ... 1))))" }, exposure, item.isoSpeedRating.map { "ISO \($0)" }].compactMap { $0 }
        return list.isEmpty ? nil : list.joined(separator: " · ")
    }

    private func reset() { zoom = 1; baseZoom = 1; offset = .zero; baseOffset = .zero }
    private func step(_ by: Int) {
        let next = show.index + by
        guard show.items.indices.contains(next) else { return }
        reset()
        withAnimation(.easeOut(duration: 0.3)) { model.photo?.index = next }
    }
    private func wake() {
        if !controlsVisible { withAnimation(.easeOut(duration: 0.2)) { controlsVisible = true } }
        hideTask?.cancel()
        hideTask = Task { try? await Task.sleep(for: .seconds(2.5)); if !Task.isCancelled { withAnimation(.easeOut(duration: 0.35)) { controlsVisible = false } } }
    }
}

// MARK: - Books

/// Reads PDFs, EPUBs and comics without leaving the app.
struct BookReader: View {
    @Environment(AppModel.self) private var model
    @Environment(\.metrics) private var metrics
    let item: Item
    @State private var book: BookFile?
    @State private var failure: String?

    var body: some View {
        @Bindable var model = model
        let place = model.bookPlace, count = model.bookLength
        ZStack(alignment: .top) {
            Theme.background
            Group {
                switch book {
                case let .pdf(document): PDFReader(document: document, place: $model.bookPlace).padding(.top, Theme.barHeight)
                case let .pages(files): ComicPages(files: files, place: $model.bookPlace).padding(.top, Theme.barHeight)
                case let .chapters(files, root): ChapterReader(id: item.id, files: files, root: root, place: $model.bookPlace).padding(.top, Theme.barHeight)
                case nil: if let failure { EmptyMessage(text: failure).frame(maxHeight: .infinity) } else { Spinner(size: 34).frame(maxHeight: .infinity) }
                }
            }
            HStack(spacing: 8) {
                IconButton("chevron.left", "Back", size: 20) { withAnimation(.easeOut(duration: 0.2)) { model.book = nil } }
                Text(item.title).font(.ui(19, 620)).foregroundStyle(Theme.ink).lineLimit(1)
                Spacer()
                if count > 1 {
                    IconButton("arrow.left", "Previous", size: 17) { model.turnPage(-1) }.disabled(place == 0)
                    Text("\(place + 1) of \(count)").font(.ui(17)).monospacedDigit().foregroundStyle(Theme.soft)
                    IconButton("arrow.right", "Next", size: 17) { model.turnPage(1) }.disabled(place >= count - 1)
                }
            }
            .padding(.leading, model.isFullScreen ? 24 : 84).padding(.trailing, 24).frame(height: Theme.barHeight)
        }
        .task(id: item.id) { await open() }
        .onChange(of: place) { _, new in
            guard book != nil else { return }
            UserDefaults.standard.set(new, forKey: "book/" + item.id)
            if count > 1, new == count - 1, !model.isPlayed(item) { model.setPlayed(true, item) }
        }
    }

    private func open() async {
        guard let client = model.client else { return }
        do {
            let opened = try await BookFile.open(item, client: client)
            let length = switch opened { case let .pdf(document): document.pageCount; case let .pages(files): files.count; case let .chapters(files, _): files.count }
            model.bookLength = length
            model.bookPlace = min(max(0, length - 1), AppModel.savedPlace(item))
            book = opened
        } catch { failure = error is JellyfinError ? error.localizedDescription : "This book can't be opened." }
    }
}

enum BookFile {
    case pdf(PDFDocument)
    case pages([URL])
    case chapters([URL], root: URL)

    struct Unreadable: Error {}

    @MainActor static func open(_ item: Item, client: JellyfinClient) async throws -> BookFile {
        let file: URL
        if let local = Downloads.shared.file(for: item.id) { file = local } else {
            var request = client.request("GET", "/Items/\(item.id)/Download")
            request.timeoutInterval = 120
            let (temporary, response) = try await URLSession.shared.download(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard status == 200 else { throw JellyfinError.server(status, status == 403 ? "Your account isn't allowed to download books." : "") }
            let full = item.path == nil ? try await client.item(item.id) : item
            let ext = ((full.path ?? "") as NSString).pathExtension.lowercased()
            file = FileManager.default.temporaryDirectory.appending(path: "bloom-\(item.id).\(ext.isEmpty ? "epub" : ext)")
            try? FileManager.default.removeItem(at: file)
            try FileManager.default.moveItem(at: temporary, to: file)
        }
        if file.pathExtension.lowercased() == "pdf" {
            guard let document = PDFDocument(url: file) else { throw Unreadable() }
            return .pdf(document)
        }
        return try await Task.detached { try unpack(file, id: item.id) }.value
    }

    /// bsdtar reads zip and rar, and refuses entries that point outside the folder.
    private nonisolated static func unpack(_ file: URL, id: String) throws -> BookFile {
        let folder = FileManager.default.temporaryDirectory.appending(path: "bloom-book-\(id)")
        try? FileManager.default.removeItem(at: folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let tar = Process()
        tar.executableURL = URL(fileURLWithPath: "/usr/bin/bsdtar")
        tar.arguments = ["-xf", file.path, "-C", folder.path]
        tar.standardError = FileHandle.nullDevice
        try tar.run()
        tar.waitUntilExit()
        if let chapters = try epubChapters(folder), !chapters.isEmpty { return .chapters(chapters, root: folder) }
        let images = (FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL } ?? [])
            .filter { ["jpg", "jpeg", "png", "webp", "gif", "avif", "bmp"].contains($0.pathExtension.lowercased()) && !$0.path.contains("__MACOSX") }
            .sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        guard !images.isEmpty else { throw Unreadable() }
        return .pages(images)
    }

    /// The files of an EPUB in reading order.
    private nonisolated static func epubChapters(_ folder: URL) throws -> [URL]? {
        guard let container = try? XMLDocument(contentsOf: folder.appending(path: "META-INF/container.xml")),
              let path = try container.nodes(forXPath: "//*[local-name()='rootfile']/@full-path").first?.stringValue else { return nil }
        let package = folder.appending(path: path), base = package.deletingLastPathComponent()
        let document = try XMLDocument(contentsOf: package)
        var files: [String: String] = [:]
        for case let node as XMLElement in try document.nodes(forXPath: "//*[local-name()='manifest']/*[local-name()='item']") {
            if let id = node.attribute(forName: "id")?.stringValue, let href = node.attribute(forName: "href")?.stringValue { files[id] = href.removingPercentEncoding ?? href }
        }
        return try document.nodes(forXPath: "//*[local-name()='spine']/*[local-name()='itemref']/@idref").compactMap { $0.stringValue }.compactMap { files[$0] }.map { base.appending(path: $0) }
            .filter { $0.standardizedFileURL.path.hasPrefix(folder.standardizedFileURL.path) && FileManager.default.fileExists(atPath: $0.path) }
    }
}

private struct PDFReader: NSViewRepresentable {
    let document: PDFDocument
    @Binding var place: Int

    /// Fits the page to the window without letting a wide window blow it up, until the reader zooms for themselves.
    final class PageView: PDFView {
        private var fitted: CGFloat = 0
        override func layout() {
            super.layout()
            guard let page = currentPage ?? document?.page(at: 0), bounds.width > 100 else { return }
            let width = page.bounds(for: displayBox).width
            let fit = min(bounds.width - 40, max(860, bounds.height * 1.05)) / max(1, width)
            guard abs(fit - fitted) > 0.001 else { return }
            if fitted == 0 || abs(scaleFactor - fitted) < 0.01 { scaleFactor = fit }
            fitted = fit
        }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            DispatchQueue.main.async { [weak self] in self?.window?.makeFirstResponder(self?.documentView) }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeNSView(context: Context) -> PDFView {
        let view = PageView()
        view.document = document
        view.displayMode = .singlePageContinuous
        view.backgroundColor = NSColor(Theme.background)
        context.coordinator.observer = NotificationCenter.default.addObserver(forName: .PDFViewPageChanged, object: view, queue: .main) { [weak view, coordinator = context.coordinator] _ in
            MainActor.assumeIsolated {
                guard let view, let page = view.currentPage, let index = view.document?.index(for: page), coordinator.parent.place != index else { return }
                coordinator.parent.place = index
            }
        }
        if let page = document.page(at: place) { DispatchQueue.main.async { view.go(to: page) } }
        return view
    }

    func updateNSView(_ view: PDFView, context: Context) {
        context.coordinator.parent = self
        if let page = document.page(at: place), view.currentPage !== page { view.go(to: page) }
    }

    static func dismantleNSView(_: PDFView, coordinator: Coordinator) { if let observer = coordinator.observer { NotificationCenter.default.removeObserver(observer) } }
    final class Coordinator { var parent: PDFReader; var observer: NSObjectProtocol?; init(_ parent: PDFReader) { self.parent = parent } }
}

private struct ComicPages: View {
    @Environment(\.metrics) private var metrics
    let files: [URL]
    @Binding var place: Int

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                if files.indices.contains(place) {
                    Picture(url: files[place], contentMode: .fit).id(place).transition(.opacity)
                }
                HStack(spacing: 0) {
                    Color.clear.contentShape(Rectangle()).onTapGesture { place = max(0, place - 1) }
                    Color.clear.contentShape(Rectangle()).onTapGesture { place = min(files.count - 1, place + 1) }
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
        }
        .padding(.bottom, 16)
        .task(id: place) { if files.indices.contains(place + 1) { _ = await ImageLoader.shared.image(files[place + 1]) } }
    }
}

/// Shows an EPUB chapter as a column of text in the app's colours.
private struct ChapterReader: NSViewRepresentable {
    let id: String
    let files: [URL]
    let root: URL
    @Binding var place: Int

    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        configuration.websiteDataStore = .nonPersistent()
        let css = """
        html{background:#0d0e0f!important}body{background:#0d0e0f!important;color:#eceae6!important;font:400 20px/1.65 ui-serif,Georgia,serif!important;max-width:38em;margin:0 auto!important;padding:40px 32px 140px!important}
        body *{color:inherit!important;background:transparent!important}p{font-size:inherit!important;line-height:inherit!important}a{color:#eceae6!important}img,svg,image{max-width:100%!important;height:auto!important}
        """.replacingOccurrences(of: "\n", with: "")
        configuration.userContentController.addUserScript(WKUserScript(
            source: "var s=document.createElement('style');s.textContent='\(css)';(document.head||document.documentElement).appendChild(s);", injectionTime: .atDocumentEnd, forMainFrameOnly: true
        ))
        configuration.userContentController.addUserScript(WKUserScript(
            source: "addEventListener('scroll',function(){webkit.messageHandlers.scrolled.postMessage(scrollY/Math.max(1,document.documentElement.scrollHeight-innerHeight))},{passive:true})",
            injectionTime: .atDocumentEnd, forMainFrameOnly: true
        ))
        configuration.userContentController.add(context.coordinator, name: "scrolled")
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = context.coordinator
        view.setValue(false, forKey: "drawsBackground")
        return view
    }

    func updateNSView(_ view: WKWebView, context: Context) {
        context.coordinator.reader = self
        guard files.indices.contains(place), context.coordinator.shown != place else { return }
        context.coordinator.shown = place
        view.loadFileURL(files[place], allowingReadAccessTo: root)
    }

    static func dismantleNSView(_ view: WKWebView, coordinator _: Coordinator) { view.configuration.userContentController.removeScriptMessageHandler(forName: "scrolled") }

    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        /// How far down the chapter the reader is, kept so the book opens where it was left.
        func userContentController(_: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let reader, let shown, let depth = message.body as? Double else { return }
            UserDefaults.standard.set([Double(shown), depth], forKey: "book/\(reader.id)/depth")
        }

        func webView(_ view: WKWebView, didFinish _: WKNavigation!) {
            view.window?.makeFirstResponder(view)
            guard let reader, let shown, let saved = UserDefaults.standard.array(forKey: "book/\(reader.id)/depth") as? [Double], saved.count == 2, Int(saved[0]) == shown, saved[1] > 0.001 else { return }
            view.evaluateJavaScript("scrollTo(0,\(saved[1])*(document.documentElement.scrollHeight-innerHeight))")
        }

        var shown: Int?
        var reader: ChapterReader?
        func webView(_: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            guard let url = action.request.url else { return .cancel }
            if url.isFileURL {
                // A link to another chapter turns to it, so the page count stays right.
                if action.navigationType == .linkActivated, let index = reader?.files.firstIndex(where: { $0.standardizedFileURL.path == url.standardizedFileURL.path }), index != shown { reader?.place = index; return .cancel }
                return .allow
            }
            if action.navigationType == .linkActivated { NSWorkspace.shared.open(url) }
            return .cancel
        }
    }
}

// MARK: - Web trailers

struct TrailerView: View {
    @Environment(AppModel.self) private var model
    let url: URL

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.black
            if let id = Self.youTubeID(url) { YouTubeView(id: id) }
            HStack(spacing: 8) {
                IconButton("chevron.left", "Back", size: 20) { withAnimation(.easeOut(duration: 0.2)) { model.trailer = nil } }
                Spacer()
                TextOption(title: "Open in browser", size: 17, dim: 0.85) { NSWorkspace.shared.open(url); model.trailer = nil }.artShadow()
            }
            .padding(.leading, model.isFullScreen ? 24 : 84).padding(.trailing, 24).frame(height: Theme.barHeight)
        }
        .onAppear { if Self.youTubeID(url) == nil { NSWorkspace.shared.open(url); model.trailer = nil } }
    }

    static func youTubeID(_ url: URL) -> String? {
        guard let host = url.host()?.lowercased() else { return nil }
        let id: String?
        if host.hasSuffix("youtu.be") { id = url.pathComponents.dropFirst().first }
        else if host.hasSuffix("youtube.com") {
            id = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "v" }?.value ?? (["embed", "shorts"].contains(url.pathComponents.dropFirst().first ?? "") ? url.lastPathComponent : nil)
        } else { return nil }
        return id.flatMap { $0.range(of: "^[A-Za-z0-9_-]{6,20}$", options: .regularExpression) == nil ? nil : $0 }
    }
}

private struct YouTubeView: NSViewRepresentable {
    let id: String
    func makeNSView(context _: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.mediaTypesRequiringUserActionForPlayback = []
        configuration.preferences.isElementFullscreenEnabled = true
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.setValue(false, forKey: "drawsBackground")
        // YouTube only plays embeds that say which site they're on.
        view.loadHTMLString("""
        <!doctype html><meta name="referrer" content="strict-origin-when-cross-origin"><style>html,body{margin:0;height:100%;background:#000;overflow:hidden}iframe{border:0;width:100%;height:100%}</style>
        <iframe src="https://www.youtube-nocookie.com/embed/\(id)?autoplay=1&rel=0&modestbranding=1&playsinline=1" allow="autoplay; encrypted-media; fullscreen" allowfullscreen></iframe>
        """, baseURL: URL(string: "https://bloom.moulik.dev"))
        return view
    }

    func updateNSView(_: WKWebView, context _: Context) {}
    static func dismantleNSView(_ view: WKWebView, coordinator _: ()) { view.loadHTMLString("", baseURL: nil) }
}
